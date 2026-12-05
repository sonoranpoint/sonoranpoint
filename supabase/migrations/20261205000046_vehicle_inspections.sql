-- Migration 46: vehicle inspections on phones.
--
-- * A vehicle is equipment with an inspection checklist (equipment.checklist_id). Checklists are made on the dashboard.
-- * Crews sign in to the phone app (app.sonoranpoint.com/m) with their employee number and a phone PIN that a supervisor sets
--   (private.mobile_pins); the app gets a session token (private.mobile_sessions, 14 hours).
-- * Pre-shift and post-shift inspections (public.inspections): every item OK or not OK; a not-OK item needs a note and a photo and
--   becomes an open problem on the vehicle. Problems can also be reported any time. Either can take the vehicle out of service
--   (status 'maintenance') and carry a photo of the out-of-service tag.
-- * Photos live in private.photos and are deleted after 90 days (private.purge_photos, daily). The records stay.

-- Checklists --------------------------------------------------------------------------------------------------------------
create table if not exists public.checklists (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  contract_id uuid,
  name text not null check (length(btrim(name)) between 1 and 60),
  items jsonb not null default '[]'::jsonb check (jsonb_typeof(items) = 'array' and jsonb_array_length(items) <= 80),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, org_id),
  foreign key (contract_id, org_id) references public.contracts(id, org_id) on delete cascade
);
alter table public.checklists enable row level security;
drop policy if exists checklist_select on public.checklists;
create policy checklist_select on public.checklists for select to authenticated
  using (private.has_org_role(org_id) and (contract_id is null or private.can_see(org_id, contract_id)));
drop policy if exists checklist_write on public.checklists;
create policy checklist_write on public.checklists for all to authenticated
  using (private.has_perm(org_id, 'equipment') and (case when contract_id is null then private.unscoped(org_id) else private.can_see(org_id, contract_id) end))
  with check (private.has_perm(org_id, 'equipment') and (case when contract_id is null then private.unscoped(org_id) else private.can_see(org_id, contract_id) end));

alter table public.equipment add column if not exists checklist_id uuid;
do $$ begin
  alter table public.equipment add constraint equipment_checklist_fk foreign key (checklist_id, org_id)
    references public.checklists(id, org_id) on delete set null (checklist_id);
exception when duplicate_object then null; end $$;

grant update (checklist_id) on public.equipment to authenticated;   -- picking the vehicles that use a checklist (RLS: equipment box)

-- Photos -----------------------------------------------------------------------------------------------------------------
create table if not exists private.photos (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  employee_id uuid,
  user_id uuid,
  mime text not null check (mime in ('image/jpeg', 'image/png', 'image/webp')),
  data bytea not null check (octet_length(data) <= 3 * 1024 * 1024),
  created_at timestamptz not null default now()
);
create index if not exists photos_org_created on private.photos (org_id, created_at);
create index if not exists photos_employee_created on private.photos (employee_id, created_at);

alter table public.equipment_problems add column if not exists photos uuid[] not null default '{}';
alter table public.equipment_problems add column if not exists oos_tag_photo uuid;
alter table public.equipment_problems add column if not exists inspection_id uuid;

-- Inspections ------------------------------------------------------------------------------------------------------------
create table if not exists public.inspections (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  equipment_id uuid not null,
  checklist_id uuid,
  checklist_name text,
  kind text not null check (kind in ('pre', 'post')),
  employee_id uuid,
  employee_name text,
  results jsonb not null default '[]'::jsonb,   -- [{item, text, ok, note, photos: [photo id]}]
  problems int not null default 0,
  out_of_service boolean not null default false,
  oos_tag_photo uuid,
  notes text check (notes is null or length(notes) <= 1000),
  submitted_at timestamptz not null default now(),
  foreign key (equipment_id, org_id) references public.equipment(id, org_id) on delete cascade,
  foreign key (employee_id, org_id) references public.employees(id, org_id) on delete set null (employee_id)
);
create index if not exists inspections_org_time on public.inspections (org_id, submitted_at desc);
create index if not exists inspections_equipment_time on public.inspections (equipment_id, submitted_at desc);
alter table public.inspections enable row level security;
drop policy if exists inspection_select on public.inspections;
create policy inspection_select on public.inspections for select to authenticated using (private.can_see_equipment(equipment_id));
grant select on public.inspections to authenticated;
grant select, insert, update, delete on public.checklists to authenticated;
revoke all on public.inspections, public.checklists from anon;

-- Phone sign-in ----------------------------------------------------------------------------------------------------------
create table if not exists private.mobile_pins (
  employee_id uuid primary key references public.employees(id) on delete cascade,
  pin_hash text not null,
  failures int not null default 0,
  locked_until timestamptz,
  updated_at timestamptz not null default now()
);
create table if not exists private.mobile_sessions (
  token_hash text primary key,
  employee_id uuid not null references public.employees(id) on delete cascade,
  org_id uuid not null references public.organizations(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  last_used_at timestamptz not null default now()
);
create index if not exists mobile_sessions_employee on private.mobile_sessions (employee_id);

-- A supervisor sets someone's phone PIN (null removes it and signs them out everywhere).
create or replace function public.set_mobile_pin(p_employee uuid, p_pin text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.employees;
begin
  select * into e from public.employees where id = p_employee;
  if not found or not (private.is_platform_operator() or (private.has_perm(e.org_id, 'people') and private.can_see(e.org_id, e.contract_id))) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if p_pin is null or p_pin = '' then
    delete from private.mobile_pins where employee_id = e.id;
    delete from private.mobile_sessions where employee_id = e.id;
    return jsonb_build_object('ok', true);
  end if;
  if not private.valid_pin(p_pin) then return jsonb_build_object('ok', false, 'error', 'pin_needed'); end if;
  insert into private.mobile_pins (employee_id, pin_hash) values (e.id, private.sha256_hex('m:' || e.id || ':' || p_pin))
  on conflict (employee_id) do update set pin_hash = excluded.pin_hash, failures = 0, locked_until = null, updated_at = now();
  delete from private.mobile_sessions where employee_id = e.id;
  return jsonb_build_object('ok', true);
end $$;

-- Which employees have a phone PIN (dashboard shows "Phone PIN set").
create or replace function public.mobile_pin_holders(p_org uuid)
returns setof uuid language sql stable security definer set search_path = public as $$
  select m.employee_id from private.mobile_pins m join public.employees e on e.id = m.employee_id
   where e.org_id = p_org and private.has_perm(p_org, 'people') and private.can_see(e.org_id, e.contract_id)
$$;

create or replace function public.mobile_sign_in(p_company text, p_number text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare o public.organizations; e public.employees; pin private.mobile_pins; v_token text;
begin
  select * into o from public.organizations where slug = lower(btrim(coalesce(p_company, '')));
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_company'); end if;
  if o.status in ('paused', 'cancelled') then return jsonb_build_object('ok', false, 'error', 'account_paused'); end if;
  select * into e from public.employees where org_id = o.id and active and employee_number = btrim(coalesce(p_number, ''));
  if not found then return jsonb_build_object('ok', false, 'error', 'wrong_pin'); end if;   -- same answer: don't reveal who exists
  select * into pin from private.mobile_pins where employee_id = e.id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'wrong_pin'); end if;   -- no PIN yet: same answer as a wrong one
  if pin.locked_until > now() then return jsonb_build_object('ok', false, 'error', 'pin_locked', 'locked_until', pin.locked_until); end if;
  if pin.pin_hash <> private.sha256_hex('m:' || e.id || ':' || coalesce(p_pin, '')) then
    update private.mobile_pins set failures = case when failures + 1 >= 5 then 0 else failures + 1 end,
      locked_until = case when failures + 1 >= 5 then now() + interval '15 minutes' end where employee_id = e.id;
    return jsonb_build_object('ok', false, 'error', case when pin.failures + 1 >= 5 then 'pin_locked' else 'wrong_pin' end);
  end if;
  update private.mobile_pins set failures = 0 where employee_id = e.id and failures <> 0;
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  delete from private.mobile_sessions where employee_id = e.id and expires_at < now();
  insert into private.mobile_sessions (token_hash, employee_id, org_id, expires_at)
  values (private.sha256_hex(v_token), e.id, o.id, now() + interval '14 hours');
  return jsonb_build_object('ok', true, 'token', v_token, 'expires_at', now() + interval '14 hours',
    'name', trim(e.first_name || ' ' || e.last_name), 'company', o.name);
end $$;

-- The employee behind a phone session (null when signed out, expired, deactivated or the account is paused).
create or replace function private.mobile_employee(p_token text)
returns public.employees language plpgsql security definer set search_path = public as $$
declare s private.mobile_sessions; e public.employees;
begin
  select * into s from private.mobile_sessions where token_hash = private.sha256_hex(coalesce(p_token, '')) and expires_at > now();
  if not found then return null; end if;
  select * into e from public.employees where id = s.employee_id and active;
  if not found or exists (select 1 from public.organizations where id = e.org_id and status in ('paused', 'cancelled')) then return null; end if;
  if s.last_used_at < now() - interval '1 minute' then update private.mobile_sessions set last_used_at = now() where token_hash = s.token_hash; end if;
  perform set_config('app.actor_employee', e.id::text, true);
  return e;
end $$;

create or replace function public.mobile_sign_out(p_token text)
returns jsonb language sql security definer set search_path = public as $$
  delete from private.mobile_sessions where token_hash = private.sha256_hex(coalesce(p_token, ''));
  select jsonb_build_object('ok', true);
$$;

create or replace function public.mobile_change_pin(p_token text, p_old text, p_new text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.employees;
begin
  e := private.mobile_employee(p_token);
  if e.id is null then return jsonb_build_object('ok', false, 'error', 'signed_out'); end if;
  if not exists (select 1 from private.mobile_pins where employee_id = e.id and pin_hash = private.sha256_hex('m:' || e.id || ':' || coalesce(p_old, ''))) then
    return jsonb_build_object('ok', false, 'error', 'wrong_pin');
  end if;
  if not private.valid_pin(p_new) then return jsonb_build_object('ok', false, 'error', 'pin_needed'); end if;
  update private.mobile_pins set pin_hash = private.sha256_hex('m:' || e.id || ':' || p_new), updated_at = now() where employee_id = e.id;
  return jsonb_build_object('ok', true);
end $$;

-- Vehicles this person works with: their contract's, ones shared with it, and company-wide ones.
create or replace function private.mobile_vehicle_ok(e public.employees, eq public.equipment)
returns boolean language sql stable security definer set search_path = public as $$
  select eq.org_id = e.org_id and eq.checklist_id is not null and eq.status <> 'retired'
     and (e.contract_id is null or eq.contract_id is null or private.contracts_share(e.org_id, e.contract_id, eq.contract_id))
$$;

-- What a vehicle needs attention for (same rules on the phone and the dashboard):
--   out of service; open problems; out now without a pre-shift since it was taken; brought back without a post-shift after its
--   last checkout; a pre-shift with no post-shift after it for more than 12 hours.
create or replace function private.vehicle_state(eq public.equipment)
returns jsonb language sql stable security definer set search_path = public as $$
  with t as (select (private.end_of_today(eq.org_id) - interval '1 day') day_start),
       pre as (select * from public.inspections where equipment_id = eq.id and kind = 'pre' order by submitted_at desc limit 1),
       post as (select * from public.inspections where equipment_id = eq.id and kind = 'post' order by submitted_at desc limit 1),
       lastout as (select max(occurred_at) at from public.transactions where equipment_id = eq.id and action = 'checkout'),
       lastin as (select max(occurred_at) at from public.transactions where equipment_id = eq.id and action = 'checkin')
  select jsonb_build_object(
    'pre', (select jsonb_build_object('at', submitted_at, 'by', employee_name, 'problems', problems) from pre),
    'post', (select jsonb_build_object('at', submitted_at, 'by', employee_name, 'problems', problems) from post),
    'pre_today', exists (select 1 from pre, t where pre.submitted_at >= t.day_start),
    'post_today', exists (select 1 from post, t where post.submitted_at >= t.day_start),
    'flags', to_jsonb(array_remove(array[
      case when eq.status = 'maintenance' then 'out_of_service' end,
      case when exists (select 1 from public.equipment_problems where equipment_id = eq.id and cleared_at is null) then 'open_problems' end,
      case when eq.current_employee_id is not null and not exists (select 1 from pre, lastout where pre.submitted_at >= lastout.at - interval '2 hours')
           then 'out_without_pre' end,
      case when eq.current_employee_id is null and (select at from lastin) >= (select day_start from t)
                and not exists (select 1 from post, lastout where post.submitted_at >= lastout.at) then 'returned_without_post' end,
      case when exists (select 1 from pre where pre.submitted_at < now() - interval '12 hours' and pre.submitted_at >= now() - interval '36 hours')
                and not exists (select 1 from pre, post where post.submitted_at > pre.submitted_at) then 'post_overdue' end
    ], null)))
$$;

-- Home screen: who I am, my vehicles with their checklists and state, and the problem reasons.
create or replace function public.mobile_home(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.employees;
begin
  e := private.mobile_employee(p_token);
  if e.id is null then return jsonb_build_object('ok', false, 'error', 'signed_out'); end if;
  return jsonb_build_object('ok', true,
    'me', jsonb_build_object('id', e.id, 'name', trim(e.first_name || ' ' || e.last_name)),
    'company', (select jsonb_build_object('name', name, 'logo_url', logo_url) from public.organizations where id = e.org_id),
    'vehicles', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name, 'status', q.status, 'barcode', q.barcode,
        'category', (select name from public.equipment_categories where id = q.category_id),
        'checked_out_by', (select trim(first_name || ' ' || last_name) from public.employees where id = q.current_employee_id),
        'mine', q.current_employee_id = e.id,
        'checklist', (select jsonb_build_object('id', c.id, 'name', c.name, 'items', c.items) from public.checklists c where c.id = q.checklist_id),
        'problems', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'reason', p.reason, 'notes', p.notes, 'at', p.reported_at) order by p.reported_at desc)
            from public.equipment_problems p where p.equipment_id = q.id and p.cleared_at is null), '[]'::jsonb)) || private.vehicle_state(q) order by q.name)
      from public.equipment q where private.mobile_vehicle_ok(e, q)), '[]'::jsonb),
    'reasons', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label) order by sort_order, label)
      from public.problem_reasons where org_id = e.org_id and archived_at is null), '[]'::jsonb));
end $$;

-- Photos from the phone: up to 3 MB each, 120 an hour per person.
create or replace function public.mobile_upload_photo(p_token text, p_data text, p_mime text default 'image/jpeg')
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.employees; v_id uuid; v_bytes bytea;
begin
  e := private.mobile_employee(p_token);
  if e.id is null then return jsonb_build_object('ok', false, 'error', 'signed_out'); end if;
  if p_mime not in ('image/jpeg', 'image/png', 'image/webp') then return jsonb_build_object('ok', false, 'error', 'not_a_photo'); end if;
  if (select count(*) from private.photos where employee_id = e.id and created_at > now() - interval '1 hour') >= 120 then
    return jsonb_build_object('ok', false, 'error', 'too_many_photos');
  end if;
  begin v_bytes := decode(p_data, 'base64'); exception when others then return jsonb_build_object('ok', false, 'error', 'not_a_photo'); end;
  if octet_length(v_bytes) > 3 * 1024 * 1024 then return jsonb_build_object('ok', false, 'error', 'photo_too_big'); end if;
  insert into private.photos (org_id, employee_id, mime, data) values (e.org_id, e.id, p_mime, v_bytes) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

-- Only photos this person uploaded can be attached (so nobody attaches another company's photo by its id).
create or replace function private.own_photos(e public.employees, p_ids uuid[])
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(bool_and(exists (select 1 from private.photos p where p.id = x and p.employee_id = e.id)), true) from unnest(p_ids) x where x is not null
$$;

create or replace function private.take_out_of_service(eq public.equipment, p_note text)
returns void language sql security definer set search_path = public as $$
  update public.equipment set status = 'maintenance', notes = coalesce(nullif(left(btrim(p_note), 500), ''), notes) where id = eq.id and status <> 'retired';
$$;

create or replace function public.mobile_submit_inspection(p_token text, p_equipment uuid, p_kind text, p_results jsonb,
  p_out_of_service boolean default false, p_oos_tag uuid default null, p_notes text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.employees; eq public.equipment; c public.checklists; it jsonb; r jsonb; v_out jsonb := '[]'::jsonb; v_problems int := 0;
        v_id uuid; v_photos uuid[]; v_all uuid[] := '{}';
begin
  e := private.mobile_employee(p_token);
  if e.id is null then return jsonb_build_object('ok', false, 'error', 'signed_out'); end if;
  select * into eq from public.equipment where id = p_equipment for update;
  if not found or not private.mobile_vehicle_ok(e, eq) then return jsonb_build_object('ok', false, 'error', 'unknown_vehicle'); end if;
  if p_kind not in ('pre', 'post') then return jsonb_build_object('ok', false, 'error', 'bad_kind'); end if;
  select * into c from public.checklists where id = eq.checklist_id;
  -- Every item answered; a not-OK item needs a note and a photo.
  for it in select * from jsonb_array_elements(c.items) loop
    select x into r from jsonb_array_elements(coalesce(p_results, '[]'::jsonb)) x where x->>'item' = it->>'id' limit 1;
    if r is null or jsonb_typeof(r->'ok') <> 'boolean' then return jsonb_build_object('ok', false, 'error', 'unanswered', 'item', it->>'text'); end if;
    v_photos := coalesce((select array_agg(x::uuid) from jsonb_array_elements_text(coalesce(r->'photos', '[]'::jsonb)) x), '{}');
    if not (r->>'ok')::boolean then
      if coalesce(btrim(r->>'note'), '') = '' then return jsonb_build_object('ok', false, 'error', 'note_needed', 'item', it->>'text'); end if;
      if cardinality(v_photos) = 0 then return jsonb_build_object('ok', false, 'error', 'photo_needed', 'item', it->>'text'); end if;
      v_problems := v_problems + 1;
    end if;
    v_all := v_all || v_photos;
    v_out := v_out || jsonb_build_array(jsonb_build_object('item', it->>'id', 'text', it->>'text', 'ok', (r->>'ok')::boolean,
      'note', nullif(left(btrim(coalesce(r->>'note', '')), 500), ''), 'photos', to_jsonb(v_photos)));
  end loop;
  if not private.own_photos(e, v_all || coalesce(array[p_oos_tag], '{}')) then return jsonb_build_object('ok', false, 'error', 'bad_photo'); end if;

  insert into public.inspections (org_id, equipment_id, checklist_id, checklist_name, kind, employee_id, employee_name, results, problems,
      out_of_service, oos_tag_photo, notes)
  values (eq.org_id, eq.id, c.id, c.name, p_kind, e.id, trim(e.first_name || ' ' || e.last_name), v_out, v_problems,
      coalesce(p_out_of_service, false), p_oos_tag, nullif(left(btrim(coalesce(p_notes, '')), 1000), ''))
  returning id into v_id;
  -- Each not-OK item becomes an open problem on the vehicle, with its note and photos.
  insert into public.equipment_problems (org_id, equipment_id, reason, notes, reported_by_employee, photos, oos_tag_photo, inspection_id)
  select eq.org_id, eq.id, left((case p_kind when 'pre' then 'Pre-shift: ' else 'Post-shift: ' end) || (x->>'text'), 200), x->>'note', e.id,
         coalesce((select array_agg(y::uuid) from jsonb_array_elements_text(x->'photos') y), '{}'), p_oos_tag, v_id
    from jsonb_array_elements(v_out) x where not (x->>'ok')::boolean;
  if p_out_of_service then perform private.take_out_of_service(eq, 'Out of service after ' || case p_kind when 'pre' then 'pre-shift' else 'post-shift' end || ' inspection'); end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'problems', v_problems);
end $$;

create or replace function public.mobile_report_problem(p_token text, p_equipment uuid, p_reason uuid, p_text text, p_notes text,
  p_photos uuid[] default '{}', p_out_of_service boolean default false, p_oos_tag uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.employees; eq public.equipment; rr public.problem_reasons; v_reason text; v_id uuid;
begin
  e := private.mobile_employee(p_token);
  if e.id is null then return jsonb_build_object('ok', false, 'error', 'signed_out'); end if;
  select * into eq from public.equipment where id = p_equipment for update;
  if not found or not private.mobile_vehicle_ok(e, eq) then return jsonb_build_object('ok', false, 'error', 'unknown_vehicle'); end if;
  if p_reason is not null then select * into rr from public.problem_reasons where id = p_reason and org_id = eq.org_id; end if;
  v_reason := coalesce(rr.label, nullif(left(btrim(coalesce(p_text, '')), 200), ''));
  if v_reason is null then return jsonb_build_object('ok', false, 'error', 'reason_needed'); end if;
  if not private.own_photos(e, coalesce(p_photos, '{}') || coalesce(array[p_oos_tag], '{}')) then return jsonb_build_object('ok', false, 'error', 'bad_photo'); end if;
  insert into public.equipment_problems (org_id, equipment_id, reason_id, reason, blocks_checkout, notes, reported_by_employee, photos, oos_tag_photo)
  values (eq.org_id, eq.id, rr.id, v_reason, coalesce(rr.blocks_checkout, false), nullif(left(btrim(coalesce(p_notes, '')), 500), ''), e.id,
          coalesce(p_photos, '{}'), p_oos_tag)
  returning id into v_id;
  if p_out_of_service then perform private.take_out_of_service(eq, 'Out of service: ' || v_reason); end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

-- Dashboard: a photo, if it belongs to an inspection or problem on equipment you can see.
create or replace function public.get_photo(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare ph private.photos;
begin
  select * into ph from private.photos where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'gone'); end if;
  if not (private.is_platform_operator()
          or exists (select 1 from public.equipment_problems p where p.org_id = ph.org_id and (ph.id = any (p.photos) or p.oos_tag_photo = ph.id) and private.can_see_equipment(p.equipment_id))
          or exists (select 1 from public.inspections i where i.org_id = ph.org_id and (i.oos_tag_photo = ph.id or i.results @> jsonb_build_array(jsonb_build_object('photos', jsonb_build_array(ph.id))))
                     and private.can_see_equipment(i.equipment_id))) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return jsonb_build_object('ok', true, 'mime', ph.mime, 'data', encode(ph.data, 'base64'), 'at', ph.created_at);
end $$;

-- Dashboard: each vehicle's state for the Vehicles page and the overview flags.
create or replace function public.vehicle_states(p_org uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(q.id, private.vehicle_state(q)), '{}'::jsonb)
    from public.equipment q where q.org_id = p_org and q.checklist_id is not null and q.status <> 'retired' and private.can_see(q.org_id, q.contract_id)
$$;

-- Photos go after 90 days; the inspections and problems that pointed at them stay.
create or replace function private.purge_photos()
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from private.photos where created_at < now() - interval '90 days';
  get diagnostics n = row_count;
  delete from private.mobile_sessions where expires_at < now() - interval '1 day';
  return n;
end $$;
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    execute 'create extension if not exists pg_cron';
    execute $q$select cron.schedule('purge-photos', '17 3 * * *', 'select private.purge_photos()')$q$;
  else
    raise notice 'pg_cron not available: call private.purge_photos() daily another way';
  end if;
end $$;

-- Stations remind people about inspections when they take or bring back a vehicle (cache: 'vehicle').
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
                    'has_pin', exists (select 1 from private.staff_pins p where p.employee_id = e.id)))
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

revoke all on private.photos, private.mobile_pins, private.mobile_sessions from public, anon, authenticated;
revoke execute on function private.mobile_employee(text), private.mobile_vehicle_ok(public.employees, public.equipment),
  private.vehicle_state(public.equipment), private.own_photos(public.employees, uuid[]), private.take_out_of_service(public.equipment, text),
  private.purge_photos() from public, anon, authenticated;
-- The phone app is signed in with its own token, so its functions are open to anon and check the token themselves.
revoke execute on function public.mobile_sign_in(text, text, text), public.mobile_sign_out(text), public.mobile_change_pin(text, text, text),
  public.mobile_home(text), public.mobile_upload_photo(text, text, text),
  public.mobile_submit_inspection(text, uuid, text, jsonb, boolean, uuid, text),
  public.mobile_report_problem(text, uuid, uuid, text, text, uuid[], boolean, uuid) from public;
grant execute on function public.mobile_sign_in(text, text, text), public.mobile_sign_out(text), public.mobile_change_pin(text, text, text),
  public.mobile_home(text), public.mobile_upload_photo(text, text, text),
  public.mobile_submit_inspection(text, uuid, text, jsonb, boolean, uuid, text),
  public.mobile_report_problem(text, uuid, uuid, text, text, uuid[], boolean, uuid) to anon, authenticated;
revoke execute on function public.set_mobile_pin(uuid, text), public.mobile_pin_holders(uuid), public.get_photo(uuid), public.vehicle_states(uuid) from public, anon;
grant execute on function public.set_mobile_pin(uuid, text), public.mobile_pin_holders(uuid), public.get_photo(uuid), public.vehicle_states(uuid) to authenticated;
