-- Migration 49: lend equipment to guests at the station.
-- Visitors with no badge (inspectors, auditors, contractors) borrow flashlights, mirrors and so on. A supervisor or manager
-- (the Visitors box) opens the admin menu, picks "Lend to a guest", types the guest's name and company, and taps the items.
-- The guest is kept as an employee row (is_guest) so every list, report and alert that names a holder keeps working;
-- they have no badge, so they never appear on the station's badge list and can't tap anything themselves.
-- Due back: the end of the shift running at the station when the item goes out (the station's contract first), else the
-- item's normal limit, else midnight. Anyone can tap an item back in; a guest's item coming back isn't flagged "returned by
-- someone else" because that's the normal way for it.

alter table public.employees add column if not exists is_guest boolean not null default false;
alter table public.employees add column if not exists guest_company text check (char_length(guest_company) <= 80);
alter table public.employees add column if not exists guest_added_by uuid references public.employees(id) on delete set null;
create index if not exists employees_guests on public.employees (org_id) where is_guest;

-- The shift running at this moment for a station's contract (its own shifts first, then company-wide or shared ones).
create or replace function private.station_shift_now(p_org uuid, p_contract uuid, p_at timestamptz,
  out o_end timestamptz, out o_name text)
language sql stable security definer set search_path = public as $$
  select w.shift_end, s.name
  from public.shifts s
  join public.organizations o on o.id = s.org_id
  cross join lateral (values ((p_at at time zone o.timezone)::date), ((p_at at time zone o.timezone)::date - 1)) d(day)
  cross join lateral (select
      (d.day + s.start_time) at time zone o.timezone as shift_start,
      (d.day + s.end_time + case when s.end_time < s.start_time then interval '1 day' else interval '0' end) at time zone o.timezone as shift_end) w
  where s.org_id = p_org and s.active
    and (s.contract_id is null or p_contract is null or private.contracts_share(p_org, p_contract, s.contract_id))
    and (s.days_of_week is null or extract(isodow from d.day)::smallint = any(s.days_of_week))
    and p_at >= w.shift_start - make_interval(mins => s.early_checkout_minutes) and p_at < w.shift_end
  order by (s.contract_id is not distinct from p_contract) desc, w.shift_end
  limit 1
$$;

-- Lend one item to a guest. First call: p_guest null + name/company makes the guest; later items pass p_guest.
create or replace function public.station_lend_guest(p_device_key text, p_badge_uid text, p_pin text, p_guest uuid, p_name text,
  p_company text, p_equipment_uid text, p_client_txn_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare ss jsonb; s public.stations; m public.employees; g public.employees; eq public.equipment; ln public.equipment_loans;
  r jsonb; t public.transactions; v_end timestamptz; v_shift text; v_name text := btrim(coalesce(p_name, ''));
  v_co text := nullif(btrim(coalesce(p_company, '')), '');
begin
  ss := private.staff_with(p_device_key, p_badge_uid, p_pin, 'visitors');
  if not (ss->>'ok')::boolean then return ss; end if;
  s := private.station_from_key(p_device_key);
  select * into m from public.employees where id = (ss->'staff'->>'id')::uuid;
  if not private.contracts_share(s.org_id, s.contract_id, m.contract_id) then return jsonb_build_object('ok', false, 'error', 'not_your_station'); end if;
  if p_client_txn_id is null then return jsonb_build_object('ok', false, 'error', 'missing_client_txn_id'); end if;
  select * into t from public.transactions where station_id = s.id and client_txn_id = p_client_txn_id;
  if found then return jsonb_build_object('ok', true, 'duplicate', true, 'transaction_id', t.id, 'guest', jsonb_build_object('id', t.employee_id)); end if;

  if p_guest is null then
    if v_name = '' or char_length(v_name) > 80 then return jsonb_build_object('ok', false, 'error', 'name_required'); end if;
    if v_co is null or char_length(v_co) > 80 then return jsonb_build_object('ok', false, 'error', 'company_required'); end if;
  end if;
  select * into eq from public.equipment where org_id = s.org_id and nfc_uid = private.normalize_uid(p_equipment_uid);
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_equipment'); end if;
  if eq.status in ('lost', 'maintenance', 'retired') then
    return jsonb_build_object('ok', false, 'error', 'item_unavailable', 'equipment', jsonb_build_object('id', eq.id, 'name', eq.name, 'status', eq.status));
  end if;
  if eq.current_employee_id is not null then
    return jsonb_build_object('ok', false, 'error', 'already_out', 'equipment', jsonb_build_object('id', eq.id, 'name', eq.name),
      'holder', (select trim(first_name || ' ' || last_name) from public.employees where id = eq.current_employee_id));
  end if;
  ln := private.open_loan(eq.id);
  if not private.contracts_share(s.org_id, s.contract_id, eq.contract_id)
     and not (ln.id is not null and private.contracts_share(s.org_id, s.contract_id, ln.to_contract_id)) then
    return jsonb_build_object('ok', false, 'error', 'other_contract_item', 'equipment', jsonb_build_object('id', eq.id, 'name', eq.name),
      'item_contract', (select name from public.contracts where id = eq.contract_id));
  end if;

  if p_guest is not null then
    select * into g from public.employees where id = p_guest and org_id = s.org_id and is_guest;
    if not found then return jsonb_build_object('ok', false, 'error', 'unknown_guest'); end if;
  else
    insert into public.employees (org_id, first_name, last_name, is_guest, guest_company, guest_added_by, contract_id)
    values (s.org_id, v_name, '', true, v_co, m.id, s.contract_id) returning * into g;
  end if;

  r := private.record_event(s.org_id, eq.id, g.id, 'checkout', null, 'station', s.id, p_client_txn_id, null,
         'Lent by ' || trim(m.first_name || ' ' || m.last_name), true);
  if not (r->>'ok')::boolean then return r; end if;
  update public.transactions set flags = array_append(flags, 'guest') where id = (r->>'transaction_id')::uuid;

  select o_end, o_name into v_end, v_shift from private.station_shift_now(s.org_id, s.contract_id, now());
  if v_end is null and r->>'due_at' is null then v_end := private.end_of_today(s.org_id); end if;
  if v_end is not null then
    update public.equipment set due_at = v_end where id = eq.id;
    r := r || jsonb_build_object('due_at', v_end, 'due_rule', case when v_shift is null then 'end_of_day' else 'shift_end' end);
  end if;
  return r || jsonb_build_object('flags', (r->'flags') || '["guest"]'::jsonb, 'shift', v_shift,
    'equipment', jsonb_build_object('id', eq.id, 'name', eq.name),
    'guest', jsonb_build_object('id', g.id, 'name', trim(g.first_name || ' ' || g.last_name), 'company', g.guest_company));
exception when unique_violation then
  select * into t from public.transactions where station_id = s.id and client_txn_id = p_client_txn_id;
  return jsonb_build_object('ok', true, 'duplicate', true, 'transaction_id', t.id, 'guest', jsonb_build_object('id', t.employee_id));
end $$;
revoke all on function public.station_lend_guest(text, text, text, uuid, text, text, text, uuid) from public;
grant execute on function public.station_lend_guest(text, text, text, uuid, text, text, text, uuid) to anon, authenticated;

-- A guest's item handed back and tapped in by staff is the normal way: don't flag it "returned by someone else".
create or replace function private.guest_return_flag() returns trigger language plpgsql as $$
begin
  if new.action = 'checkin' and 'returned_by_other' = any(new.flags) and new.previous_employee_id is not null
     and exists (select 1 from public.employees where id = new.previous_employee_id and is_guest) then
    new.flags := array_append(array_remove(new.flags, 'returned_by_other'), 'guest_return');
  end if;
  return new;
end $$;
drop trigger if exists guest_return_flag on public.transactions;
create trigger guest_return_flag before insert on public.transactions for each row execute function private.guest_return_flag();

-- Guests never show on the station's employee list (same as migration 48 otherwise).
CREATE OR REPLACE FUNCTION public.station_staff_login(p_device_key text, p_badge_uid text, p_pin text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ss jsonb; v_org uuid;
begin
  ss := private.staff_with(p_device_key, p_badge_uid, p_pin, null);
  if not (ss->>'ok')::boolean then return ss; end if;
  v_org := (ss->>'org_id')::uuid;
  return jsonb_build_object(
    'ok', true,
    'staff', ss->'staff',
    -- Roles this person can give at the station (migration 43): built-ins below theirs, and the company's own roles they cover.
    'roles', (select coalesce(jsonb_agg(x order by x->>'sort'), '[]'::jsonb) from (
        select jsonb_build_object('value', r::text, 'label', private.access_label(r, null), 'station', private.station_powers(private.role_perms(r)), 'sort', 'a' || array_position(enum_range(null::public.member_role), r)) x
        from unnest(array['viewer', 'supervisor', 'admin']::public.member_role[]) r
        where private.emp_can_give((ss->'staff'->>'id')::uuid, r, null)
        union all
        select jsonb_build_object('value', 'role:' || c.id, 'label', c.name, 'station', private.station_powers(c.perms), 'sort', 'z' || c.name)
        from public.custom_roles c where c.org_id = v_org and private.emp_can_give((ss->'staff'->>'id')::uuid, 'viewer', c.id)) q),
    'categories', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'name', c.name,
        'names', coalesce((select jsonb_agg(q.name order by q.name) from public.equipment q where q.category_id = c.id), '[]'::jsonb))
        order by c.sort_order, c.name)
      from public.equipment_categories c where c.org_id = v_org), '[]'::jsonb),
    'employees', coalesce((select jsonb_agg(jsonb_build_object(
        'id', e.id, 'name', trim(e.first_name || ' ' || e.last_name),
        'first_name', e.first_name, 'last_name', e.last_name, 'employee_number', e.employee_number,
        'role', e.station_role, 'access', private.access_value(e.access_role, e.custom_role_id), 'role_label', private.access_label(e.access_role, e.custom_role_id),
        'can_manage', private.emp_can_manage((ss->'staff'->>'id')::uuid, e.id) and e.id <> (ss->'staff'->>'id')::uuid,
        'can_badge', private.emp_can_badge((ss->'staff'->>'id')::uuid, e.id),
        'active', e.active, 'has_badge', e.badge_uid is not null,
        'has_pin', exists (select 1 from private.staff_pins p where p.employee_id = e.id))
        order by e.active desc, e.first_name, e.last_name)
      from public.employees e where e.org_id = v_org and not e.is_guest), '[]'::jsonb),
    -- Equipment added on the dashboard without a tag yet, so it can be tagged here.
    'untagged', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name,
        'category', (select name from public.equipment_categories where id = q.category_id)) order by q.name)
      from public.equipment q where q.org_id = v_org and q.nfc_uid is null and q.status <> 'retired'), '[]'::jsonb));
end $function$;
