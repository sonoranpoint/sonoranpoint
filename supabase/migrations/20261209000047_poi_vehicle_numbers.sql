-- POI: send each vehicle's asset number to the phone, so two vehicles with the same name (two "Lav Truck"s) can be told apart.
-- Same as migration 46's mobile_home, plus 'asset' and sorted by name then asset number.
create or replace function public.mobile_home(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.employees;
begin
  e := private.mobile_employee(p_token);
  if e.id is null then return jsonb_build_object('ok', false, 'error', 'signed_out'); end if;
  return jsonb_build_object('ok', true,
    'me', jsonb_build_object('id', e.id, 'name', trim(e.first_name || ' ' || e.last_name)),
    'company', (select jsonb_build_object('name', name, 'logo_url', logo_url) from public.organizations where id = e.org_id),
    'vehicles', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name, 'asset', q.asset_tag, 'status', q.status, 'barcode', q.barcode,
        'category', (select name from public.equipment_categories where id = q.category_id),
        'checked_out_by', (select trim(first_name || ' ' || last_name) from public.employees where id = q.current_employee_id),
        'mine', q.current_employee_id = e.id,
        'checklist', (select jsonb_build_object('id', c.id, 'name', c.name, 'items', c.items) from public.checklists c where c.id = q.checklist_id),
        'problems', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'reason', p.reason, 'notes', p.notes, 'at', p.reported_at) order by p.reported_at desc)
            from public.equipment_problems p where p.equipment_id = q.id and p.cleared_at is null), '[]'::jsonb)) || private.vehicle_state(q) order by q.name, q.asset_tag)
      from public.equipment q where private.mobile_vehicle_ok(e, q)), '[]'::jsonb),
    'reasons', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label) order by sort_order, label)
      from public.problem_reasons where org_id = e.org_id and archived_at is null), '[]'::jsonb));
end $$;
