-- Badges at the station (Dez, 2026-12-11): you can give yourself a new badge, and people at the same level can badge each other
-- (Supervisors can badge Supervisors). Still needs the People box, and never someone above you (a role with boxes you don't have).
-- Changing a role, PIN or active status keeps the stricter rule (emp_can_manage).

create or replace function private.emp_can_badge(p_actor uuid, p_target uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select 'people' = any (ap)
     and (t.id = a.id
          or private.emp_can_manage(a.id, t.id)
          or (t.access_role is distinct from 'owner' and private.emp_perms(t.id) <@ ap)
          or a.access_role = 'owner')
  from public.employees a join public.employees t on t.org_id = a.org_id and t.id = p_target,
       lateral (select private.emp_perms(a.id) ap) x
  where a.id = p_actor
$$;
revoke execute on function private.emp_can_badge(uuid, uuid) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.station_replace_uid(p_device_key text, p_badge_uid text, p_pin text, p_kind text, p_target uuid, p_new_uid text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ss jsonb; v_org uuid; v_owner jsonb; v_role public.station_role;
begin
  ss := private.staff_with(p_device_key, p_badge_uid, p_pin, null);
  if not (ss->>'ok')::boolean then return ss; end if;
  v_org := (ss->>'org_id')::uuid;
  if private.normalize_uid(p_new_uid) is null then return jsonb_build_object('ok', false, 'error', 'no_tag'); end if;
  v_owner := private.uid_owner(v_org, p_new_uid, p_target);
  if v_owner is not null then
    return jsonb_build_object('ok', false, 'error', case when v_owner->>'kind' = 'badge' then 'badge_in_use' else 'tag_in_use' end,
                              'used_by', v_owner->>'name');
  end if;
  if p_kind = 'employee' then
    select station_role into v_role from public.employees where id = p_target and org_id = v_org;
    if not found then return jsonb_build_object('ok', false, 'error', 'unknown_employee'); end if;
    -- Badges need the People box, and the person can't be above you: yourself, anyone you manage, or someone at your level (migration 48).
    if not private.emp_can_badge((ss->'staff'->>'id')::uuid, p_target) then
      return jsonb_build_object('ok', false, 'error', 'admin_only');
    end if;
    update public.employees set badge_uid = private.normalize_uid(p_new_uid) where id = p_target;
  elsif p_kind = 'equipment' then
    if not (ss->'staff'->'perms' ? 'status') then return jsonb_build_object('ok', false, 'error', 'admin_only'); end if;
    update public.equipment set nfc_uid = private.normalize_uid(p_new_uid) where id = p_target and org_id = v_org;
    if not found then return jsonb_build_object('ok', false, 'error', 'unknown_equipment'); end if;
  else
    return jsonb_build_object('ok', false, 'error', 'bad_kind');
  end if;
  return jsonb_build_object('ok', true);
end $function$;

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
      from public.employees e where e.org_id = v_org), '[]'::jsonb),
    -- Equipment added on the dashboard without a tag yet, so it can be tagged here.
    'untagged', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name,
        'category', (select name from public.equipment_categories where id = q.category_id)) order by q.name)
      from public.equipment q where q.org_id = v_org and q.nfc_uid is null and q.status <> 'retired'), '[]'::jsonb));
end $function$;
