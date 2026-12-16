-- Migration 50: master cards.
-- Company master cards: an NFC card with its own PIN that opens the full Admin menu on every station the company (or the card's
-- contract) has. It is stored as an employees row (is_master_card, Admin role, no number) so every station function that checks
-- "who is this and what can they do" works unchanged; it never checks anything out and stays off every people list.
-- Sonoran Point adds them in the console (one ships with each unit); a customer's Admin can add spares at the station.
-- Tech cards: Sonoran Point's own cards (console only). They open the station's settings on any customer's station (Wi-Fi, sync,
-- sounds, server, unpair), never the customer's people or items. Offline the station checks the PIN against a slow hash in its
-- saved lists and only lets the tech fix the Wi-Fi and sync.

alter table public.employees add column if not exists is_master_card boolean not null default false;

create table if not exists private.tech_cards (
  id uuid primary key default gen_random_uuid(),
  label text not null check (char_length(label) between 1 and 60),
  nfc_uid text not null,
  pin_hash text not null,
  offline_hash text not null,
  failures int not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  created_by uuid,
  revoked_at timestamptz,
  last_used_at timestamptz,
  last_station_id uuid
);
create unique index if not exists tech_cards_uid on private.tech_cards (nfc_uid) where revoked_at is null;
revoke all on private.tech_cards from public, anon, authenticated;

-- Slow hash for the offline check: 4000 rounds of sha256, mirrored by the station's techHash().
create or replace function private.tech_offline_hash(p_id uuid, p_pin text) returns text
language plpgsql immutable set search_path = public as $$
declare h text := p_id::text || ':' || p_pin;
begin
  for i in 1..4000 loop h := encode(extensions.digest(h || p_pin, 'sha256'), 'hex'); end loop;
  return h;
end $$;

create or replace function private.has_box(p_emp uuid, p_box text) returns boolean
language sql stable security definer set search_path = public as $$
  select p_box = any(private.emp_perms(p_emp))
$$;

-- A tag that is already something else in this company can't become a master card.
create or replace function private.uid_taken(p_org uuid, p_uid text) returns text
language sql stable security definer set search_path = public as $$
  select case
    when exists (select 1 from public.employees where org_id = p_org and badge_uid = p_uid) then 'badge_in_use'
    when exists (select 1 from public.equipment where org_id = p_org and nfc_uid = p_uid) then 'tag_in_use'
    when exists (select 1 from private.tech_cards where nfc_uid = p_uid and revoked_at is null) then 'tech_card'
  end
$$;

create or replace function private.make_master_card(p_org uuid, p_contract uuid, p_label text, p_uid text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid text := private.normalize_uid(p_uid); v_label text := nullif(btrim(coalesce(p_label, '')), ''); e public.employees;
  v_prev text := coalesce(current_setting('app.access_ok', true), ''); v_n int; v_err text;
begin
  if v_uid is null or length(v_uid) < 8 then return jsonb_build_object('ok', false, 'error', 'bad_tag'); end if;
  if p_pin !~ '^[0-9]{4,8}$' then return jsonb_build_object('ok', false, 'error', 'bad_pin'); end if;
  v_err := private.uid_taken(p_org, v_uid);
  if v_err is not null then return jsonb_build_object('ok', false, 'error', v_err); end if;
  if v_label is null then
    select count(*) + 1 into v_n from public.employees where org_id = p_org and is_master_card;
    v_label := 'Master card ' || v_n;
  end if;
  perform set_config('app.access_ok', '1', true);
  insert into public.employees (org_id, first_name, last_name, badge_uid, contract_id, is_master_card, access_role)
  values (p_org, left(v_label, 60), '', v_uid, p_contract, true, 'owner') returning * into e;
  perform set_config('app.access_ok', v_prev, true);
  insert into private.staff_pins (employee_id, pin_hash) values (e.id, private.sha256_hex(e.id::text || ':' || p_pin));
  return jsonb_build_object('ok', true, 'card', jsonb_build_object('id', e.id, 'label', e.first_name, 'contract_id', e.contract_id));
end $$;

create or replace function private.drop_master_card(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_prev text := coalesce(current_setting('app.access_ok', true), '');
begin
  perform set_config('app.access_ok', '1', true);
  update public.employees set active = false, badge_uid = null where id = p_id and is_master_card;
  perform set_config('app.access_ok', v_prev, true);
  delete from private.staff_pins where employee_id = p_id;
end $$;

-- Station: an Admin (stations box) adds a spare, in their own contract (none = whole company).
create or replace function public.station_add_master_card(p_device_key text, p_badge_uid text, p_pin text, p_new_uid text, p_new_pin text, p_label text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare ss jsonb; m public.employees;
begin
  ss := private.staff_with(p_device_key, p_badge_uid, p_pin, 'stations');
  if not (ss->>'ok')::boolean then return ss; end if;
  select * into m from public.employees where id = (ss->'staff'->>'id')::uuid;
  return private.make_master_card(m.org_id, m.contract_id, p_label, p_new_uid, p_new_pin);
end $$;

create or replace function public.station_remove_master_card(p_device_key text, p_badge_uid text, p_pin text, p_card uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare ss jsonb; m public.employees; c public.employees;
begin
  ss := private.staff_with(p_device_key, p_badge_uid, p_pin, 'stations');
  if not (ss->>'ok')::boolean then return ss; end if;
  select * into m from public.employees where id = (ss->'staff'->>'id')::uuid;
  select * into c from public.employees where id = p_card and org_id = m.org_id and is_master_card and active;
  if not found or not private.contracts_share(m.org_id, m.contract_id, c.contract_id) then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if c.id = m.id then return jsonb_build_object('ok', false, 'error', 'in_use'); end if;
  perform private.drop_master_card(c.id);
  return jsonb_build_object('ok', true);
end $$;

-- Dashboard: Admins see and remove their master cards (adding happens at a station or through Sonoran Point).
create or replace function public.remove_master_card(p_card uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.employees;
begin
  select * into c from public.employees where id = p_card and is_master_card and active;
  if not found or not private.has_perm(c.org_id, 'stations') or not private.can_see(c.org_id, c.contract_id) then
    return jsonb_build_object('ok', false, 'error', 'not_allowed'); end if;
  perform private.drop_master_card(c.id);
  return jsonb_build_object('ok', true);
end $$;

-- Console: company master cards.
create or replace function public.platform_master_cards(p_org uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform private.require_operator();
  return coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'label', e.first_name, 'tag', e.badge_uid, 'contract_id', e.contract_id,
      'contract', (select name from public.contracts where id = e.contract_id), 'added', e.created_at) order by e.created_at)
    from public.employees e where e.org_id = p_org and e.is_master_card and e.active), '[]'::jsonb);
end $$;

create or replace function public.platform_add_master_card(p_org uuid, p_label text, p_uid text, p_pin text, p_contract uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  perform private.require_operator();
  if p_contract is not null and not exists (select 1 from public.contracts where id = p_contract and org_id = p_org) then
    return jsonb_build_object('ok', false, 'error', 'bad_contract'); end if;
  r := private.make_master_card(p_org, p_contract, p_label, p_uid, p_pin);
  if (r->>'ok')::boolean then perform private.plog(p_org, 'master card added', jsonb_build_object('card', r->'card'->>'label')); end if;
  return r;
end $$;

create or replace function public.platform_remove_master_card(p_card uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.employees;
begin
  perform private.require_operator();
  select * into c from public.employees where id = p_card and is_master_card and active;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  perform private.drop_master_card(c.id);
  perform private.plog(c.org_id, 'master card removed', jsonb_build_object('card', c.first_name));
  return jsonb_build_object('ok', true);
end $$;

-- Console: tech cards.
create or replace function public.platform_tech_cards() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform private.require_operator();
  return coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label, 'tag', t.nfc_uid, 'added', t.created_at,
      'last_used', t.last_used_at, 'last_station', (select s.name || coalesce(' · ' || o.name, '') from public.stations s join public.organizations o on o.id = s.org_id where s.id = t.last_station_id))
      order by t.created_at) from private.tech_cards t where t.revoked_at is null), '[]'::jsonb);
end $$;

create or replace function public.platform_add_tech_card(p_label text, p_uid text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid text := private.normalize_uid(p_uid); t private.tech_cards; v_id uuid := gen_random_uuid();
begin
  perform private.require_operator();
  if nullif(btrim(coalesce(p_label, '')), '') is null then return jsonb_build_object('ok', false, 'error', 'label_required'); end if;
  if v_uid is null or length(v_uid) < 8 then return jsonb_build_object('ok', false, 'error', 'bad_tag'); end if;
  if p_pin !~ '^[0-9]{6,8}$' then return jsonb_build_object('ok', false, 'error', 'bad_pin'); end if;
  if exists (select 1 from private.tech_cards where nfc_uid = v_uid and revoked_at is null) then return jsonb_build_object('ok', false, 'error', 'tech_card'); end if;
  if exists (select 1 from public.employees where badge_uid = v_uid) or exists (select 1 from public.equipment where nfc_uid = v_uid) then
    return jsonb_build_object('ok', false, 'error', 'badge_in_use'); end if;
  insert into private.tech_cards (id, label, nfc_uid, pin_hash, offline_hash, created_by)
  values (v_id, btrim(p_label), v_uid, private.sha256_hex(v_id::text || ':' || p_pin), private.tech_offline_hash(v_id, p_pin), auth.uid()) returning * into t;
  return jsonb_build_object('ok', true, 'card', jsonb_build_object('id', t.id, 'label', t.label));
end $$;

create or replace function public.platform_revoke_tech_card(p_card uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform private.require_operator();
  update private.tech_cards set revoked_at = now() where id = p_card and revoked_at is null;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- Station: a tech card + PIN opens the settings. Works on a station that has been disconnected too, so a tech can fix it.
create or replace function public.station_tech_login(p_device_key text, p_uid text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t private.tech_cards; s public.stations;
begin
  s := private.station_from_key(p_device_key);
  select * into t from private.tech_cards where nfc_uid = private.normalize_uid(p_uid) and revoked_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_tech'); end if;
  if t.locked_until > now() then return jsonb_build_object('ok', false, 'error', 'pin_locked', 'locked_until', t.locked_until); end if;
  if p_pin is null or t.pin_hash <> private.sha256_hex(t.id::text || ':' || p_pin) then
    update private.tech_cards set failures = case when failures + 1 >= 5 then 0 else failures + 1 end,
      locked_until = case when failures + 1 >= 5 then now() + interval '15 minutes' end where id = t.id;
    return jsonb_build_object('ok', false, 'error', case when t.failures + 1 >= 5 then 'pin_locked' else 'wrong_pin' end, 'tries_left', greatest(0, 4 - t.failures));
  end if;
  update private.tech_cards set failures = 0, last_used_at = now(), last_station_id = s.id where id = t.id;
  return jsonb_build_object('ok', true, 'tech', jsonb_build_object('id', t.id, 'label', t.label));
end $$;

revoke execute on function private.tech_offline_hash(uuid, text), private.has_box(uuid, text), private.uid_taken(uuid, text),
  private.make_master_card(uuid, uuid, text, text, text), private.drop_master_card(uuid) from public, anon, authenticated;
revoke execute on function public.station_add_master_card(text, text, text, text, text, text), public.station_remove_master_card(text, text, text, uuid),
  public.station_tech_login(text, text, text) from public;
grant execute on function public.station_add_master_card(text, text, text, text, text, text), public.station_remove_master_card(text, text, text, uuid),
  public.station_tech_login(text, text, text) to anon, authenticated;
revoke execute on function public.remove_master_card(uuid), public.platform_master_cards(uuid), public.platform_add_master_card(uuid, text, text, text, uuid),
  public.platform_remove_master_card(uuid), public.platform_tech_cards(), public.platform_add_tech_card(text, text, text), public.platform_revoke_tech_card(uuid) from public, anon;
grant execute on function public.remove_master_card(uuid), public.platform_master_cards(uuid), public.platform_add_master_card(uuid, text, text, text, uuid),
  public.platform_remove_master_card(uuid), public.platform_tech_cards(), public.platform_add_tech_card(text, text, text), public.platform_revoke_tech_card(uuid) to authenticated;

-- The station's saved lists carry tech cards and mark master cards (same as migration 46 otherwise).
CREATE OR REPLACE FUNCTION public.station_sync_cache(p_device_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s public.stations;
begin
  s := private.station_from_key(p_device_key);
  if s.id is null then return private.station_denied(p_device_key); end if;
  return jsonb_build_object(
    'ok', true,
    'generated_at', now(),
    -- Sonoran Point tech cards (migration 50): the slow hash lets a tech change the Wi-Fi when the station can't reach the server.
    'tech', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'uid', t.nfc_uid, 'label', t.label, 'hash', t.offline_hash))
              from private.tech_cards t where t.revoked_at is null), '[]'::jsonb),
    'contract_names', coalesce((select jsonb_object_agg(id, name) from public.contracts where org_id = s.org_id), '{}'::jsonb),
    'reach', case when s.contract_id is null then null else
               coalesce((select jsonb_agg(c.id) from public.contracts c where c.org_id = s.org_id and private.contracts_share(s.org_id, s.contract_id, c.id)), '[]'::jsonb) end,
    'visitors', case when s.contract_id is null then '{}'::jsonb else
               coalesce((select jsonb_object_agg(employee_id, ends_at) from (
                  select p.employee_id, max(p.ends_at) ends_at from public.visitor_passes p
                  where p.org_id = s.org_id and p.ended_at is null and p.ends_at > now() and p.starts_at <= now() + interval '1 day'
                    and private.contracts_share(s.org_id, p.contract_id, s.contract_id) group by p.employee_id) v), '{}'::jsonb) end,
    'employees', coalesce((select jsonb_agg(jsonb_build_object(
                    'id', e.id, 'badge_uid', e.badge_uid, 'barcode', e.barcode,
                    'name', trim(e.first_name || ' ' || e.last_name),
                    'role', e.station_role, 'perms', to_jsonb(private.emp_perms(e.id)), 'contract_id', e.contract_id,
                    'has_pin', exists (select 1 from private.staff_pins p where p.employee_id = e.id), 'master', e.is_master_card))
                  from public.employees e
                  where e.org_id = s.org_id and e.active and e.badge_uid is not null), '[]'::jsonb),
    'equipment', coalesce((select jsonb_agg(jsonb_build_object(
                    'id', e.id, 'nfc_uid', e.nfc_uid, 'barcode', e.barcode, 'name', e.name,
                    'category_id', e.category_id, 'status', e.status, 'contract_id', e.contract_id,
                    'loan_to', (private.open_loan(e.id)).to_contract_id,
                    'current_employee_id', e.current_employee_id,
                    'checked_out_at', e.checked_out_at, 'due_at', e.due_at,
                    'extended_alert_hours', private.extended_hours(e.id),
                    'problem', private.open_problem(e.id), 'vehicle', e.checklist_id is not null))
                  from public.equipment e
                  where e.org_id = s.org_id and e.nfc_uid is not null and e.status <> 'retired'), '[]'::jsonb)
  );
end $function$;

-- Master cards don't show on the station's employee list; Admins get the list of cards (same as migration 49 otherwise).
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
    'staff', (ss->'staff') || jsonb_build_object('master', (select is_master_card from public.employees where id = (ss->'staff'->>'id')::uuid)),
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
      from public.employees e where e.org_id = v_org and not e.is_guest and not e.is_master_card), '[]'::jsonb),
    -- Master cards (migration 50): Admins see the company's cards in their reach, to add a spare or remove a lost one.
    'masters', case when private.has_box((ss->'staff'->>'id')::uuid, 'stations') then coalesce((select jsonb_agg(jsonb_build_object(
        'id', e.id, 'label', e.first_name, 'contract', (select name from public.contracts where id = e.contract_id), 'added', e.created_at,
        'mine', e.id = (ss->'staff'->>'id')::uuid) order by e.created_at)
      from public.employees e where e.org_id = v_org and e.is_master_card and e.active
        and private.contracts_share(v_org, (select contract_id from public.employees where id = (ss->'staff'->>'id')::uuid), e.contract_id)), '[]'::jsonb) end,
    -- Equipment added on the dashboard without a tag yet, so it can be tagged here.
    'untagged', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name,
        'category', (select name from public.equipment_categories where id = q.category_id)) order by q.name)
      from public.equipment q where q.org_id = v_org and q.nfc_uid is null and q.status <> 'retired'), '[]'::jsonb));
end $function$;
