-- Scenario tests. Run on a fresh DB after local_supabase_stub.sql, the migration and seed.sql:
--   psql -v ON_ERROR_STOP=1 -d <db> -f tests/smoke_test.sql
\set QUIET on
\pset tuples_only on
\pset format unaligned

create function pg_temp.ok(cond boolean, msg text) returns text language plpgsql as $$
begin
  if cond is distinct from true then raise exception 'FAIL: %', msg; end if;
  return 'pass  ' || msg;
end $$;

-- Two dashboard users: A owns the demo company, B will make their own company.
insert into auth.users (id, email) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'owner-a@example.com'),
  ('bbbbbbbb-0000-0000-0000-000000000002', 'owner-b@example.com'),
  ('cccccccc-0000-0000-0000-000000000003', 'viewer@example.com');
insert into org_members (org_id, user_id, role) values
  ('00000000-0000-0000-0000-00000000d3e0', 'aaaaaaaa-0000-0000-0000-000000000001', 'owner'),
  ('00000000-0000-0000-0000-00000000d3e0', 'cccccccc-0000-0000-0000-000000000003', 'viewer');

\echo '--- Station activation'
set role anon;
select pg_temp.ok((activate_station('WRONG-CODE')->>'ok')::boolean = false, 'wrong activation code rejected');
select activate_station('demo 0001', 'station-0.1.0') as act \gset
select pg_temp.ok((:'act'::jsonb->>'ok')::boolean, 'activation code works (any case/spacing)');
select :'act'::jsonb->>'device_key' as key \gset
select pg_temp.ok(:'act'::jsonb->'organization'->>'name' = 'Demo Air Services', 'activation returns company branding');
select pg_temp.ok(jsonb_array_length(:'act'::jsonb->'categories') = 6, 'activation returns 6 categories');
select pg_temp.ok((activate_station('DEMO-0001')->>'ok')::boolean = false, 'activation code is single-use');
select pg_temp.ok((station_config('not-a-real-key')->>'ok')::boolean = false, 'bad device key rejected');
select pg_temp.ok(jsonb_array_length(station_sync_cache(:'key')->'employees') = 5, 'offline cache has 5 badges (3 staff + manager + admin fobs)');

\echo '--- Checkout and return'
select station_tap(:'key', '11111111-0000-0000-0000-000000000001', '04:ba:00:00:00:01', '04DE000101') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkout', 'Alex taps Vacuum 01 -> checkout');
select pg_temp.ok(:'r'::jsonb->>'due_at' is not null, 'due time set from category (8h)');
select pg_temp.ok(:'r'::jsonb->'flags' = '[]'::jsonb, 'no flags on a clean checkout');
select station_tap(:'key', '11111111-0000-0000-0000-000000000001', '04:ba:00:00:00:01', '04DE000101') as r \gset
select pg_temp.ok((:'r'::jsonb->>'duplicate')::boolean, 're-upload of same event is a harmless duplicate');
select station_tap(:'key', '11111111-0000-0000-0000-000000000002', '04BA00000001', '04DE000101') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkin', 'Alex taps it again -> return');

\echo '--- Someone else has it: return it for them, never grab it'
select station_tap(:'key', '11111111-0000-0000-0000-000000000003', '04BA00000002', '04DE000501') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkout', 'Jordan checks out Radio 01');
select station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000501', null, 'checkout') as r \gset
select pg_temp.ok(:'r'::jsonb->>'error' = 'checked_out_to_other' and :'r'::jsonb->'holder'->>'name' = 'Jordan Lee',
                  'Alex tries to check out Jordan''s radio -> refused, names Jordan');
reset role;
select pg_temp.ok((select count(*) from transactions t join equipment e on e.id = t.equipment_id where e.nfc_uid = '04DE000501') = 1,
                  'refused tap is not recorded');
set role anon;
select station_tap(:'key', gen_random_uuid(), '04BA00000003', '04DE000501') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkin' and :'r'::jsonb->'flags' ? 'returned_by_other'
                  and :'r'::jsonb->'previous_holder'->>'name' = 'Jordan Lee',
                  'Sam taps Jordan''s radio -> returns it for Jordan (response names Jordan)');
select station_tap(:'key', gen_random_uuid(), '04BA00000003', '04DE000501') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkout', 'Sam taps it again -> now checked out to Sam');
reset role;
update organizations set settings = settings || '{"allow_return_by_other": false}' where slug = 'demo';
set role anon;
select station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000501') as r \gset
select pg_temp.ok(:'r'::jsonb->>'error' = 'checked_out_to_other',
                  'company turns off returning for others -> Alex''s tap is refused');
select station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000501', now(), 'checkout', true) as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkout' and :'r'::jsonb->'flags' ? 'conflict_already_held',
                  'a tap saved offline is still recorded (it already happened), flagged as a conflict');
reset role;
update organizations set settings = settings || '{"allow_return_by_other": true}' where slug = 'demo';
insert into equipment (org_id, category_id, name, nfc_uid)
select org_id, id, 'Radio 09', '04DE000509' from equipment_categories where name = 'Radio';
set role anon;
select pg_temp.ok((station_item_status(:'key', '04:de:00:05:01')->'holder'->>'name') = 'Alex Rivera'
                  and (station_item_status(:'key', '04DE000509')->'holder') = 'null'::jsonb
                  and (station_item_status(:'key', '04DE000509')->'equipment'->>'status') = 'available',
                  'tap an item with no badge -> shows who has it, or that it''s available');
select pg_temp.ok(station_item_status(:'key', 'FFFFFFFF')->>'error' = 'unknown_equipment', 'item lookup: unknown tag');
select pg_temp.ok((station_item_status('bad-key', '04DE000509')->>'error') = 'station_not_authorized', 'item lookup needs a valid station');

\echo '--- Lost and found, maintenance'
select station_tap(:'key', gen_random_uuid(), '04BA00000002', '04DE000509') \g /dev/null
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select set_equipment_status((select id from equipment where nfc_uid = '04DE000509'), 'lost', 'Jordan lost it on the ramp') \g /dev/null
reset role;
set role anon;
select pg_temp.ok((station_item_status(:'key', '04DE000509')->'equipment'->>'status') = 'lost', 'supervisor marks Radio 09 lost');
select pg_temp.ok(station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000509', null, 'checkout')->>'error' = 'item_lost',
                  'a lost item can''t be checked out');
select station_tap(:'key', gen_random_uuid(), '04BA00000003', '04DE000509') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkin' and :'r'::jsonb->'flags' ? 'found_lost_item',
                  'Sam finds it and taps it -> returned as found');
select pg_temp.ok((station_item_status(:'key', '04DE000509')->'equipment'->>'status') = 'available'
                  and (station_item_status(:'key', '04DE000509')->'holder') = 'null'::jsonb,
                  'found item is back to available, nobody holds it');
reset role;
set role authenticated;
select set_equipment_status((select id from equipment where nfc_uid = '04DE000509'), 'maintenance') \g /dev/null
reset role;
set role anon;
select pg_temp.ok(station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000509')->>'error' = 'item_unavailable',
                  'item in maintenance can''t be checked out');
reset role;
set role authenticated;
select set_equipment_status((select id from equipment where nfc_uid = '04DE000509'), 'available') \g /dev/null
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
do $$ begin
  perform set_equipment_status((select id from equipment where nfc_uid = '04DE000509'), 'lost');
  raise exception 'FAIL: viewer marked lost';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'viewer cannot mark items lost');
reset role;
set role anon;
select pg_temp.ok(station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000509')->>'action' = 'checkout',
                  'back in service -> can be checked out again');
select station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000509') \g /dev/null
select pg_temp.ok((station_tap(:'key', gen_random_uuid(), '04BA00000099', '04DE000501')->>'error') = 'unknown_badge', 'unknown badge rejected');
select pg_temp.ok((station_tap(:'key', gen_random_uuid(), '04BA00000001', 'FFFFFFFF')->>'error') = 'unknown_equipment', 'unknown tag rejected');

\echo '--- Offline station catching up'
select station_tap(:'key', gen_random_uuid(), '04BA00000002', '04DE000201', now() - interval '10 minutes') as r \gset
select station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000201', now() - interval '1 hour') as r \gset
select pg_temp.ok(:'r'::jsonb->'flags' ? 'late_sync', 'older event uploaded late is flagged late_sync');
select station_tap(:'key', gen_random_uuid(), '04BA00000003', '04DE000301', now() + interval '2 hours') as r \gset
select pg_temp.ok(:'r'::jsonb->'flags' ? 'clock_skew', 'event from the future is clamped + flagged');
reset role;
select pg_temp.ok((select trim(e.first_name) from equipment q join employees e on e.id = q.current_employee_id
                   where q.nfc_uid = '04DE000201') = 'Jordan', 'late event did NOT overwrite current holder of Blower 01');
select pg_temp.ok((select current_employee_id is null and status = 'available' from equipment where nfc_uid = '04DE000101'),
                  'Vacuum 01 back to available after return');

\echo '--- Data isolation between companies'
set role anon;
select pg_temp.ok((select count(*) from equipment) = 0, 'anonymous API key sees no equipment');
select pg_temp.ok((select count(*) from transactions) = 0, 'anonymous API key sees no history');
reset role;

-- Only platform operators create companies; make B one just long enough to create theirs.
set role authenticated;
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', false) \g /dev/null
do $$ begin perform create_organization('Sneaky Co', 'sneaky'); raise exception 'FAIL: anyone could create a company'; exception when insufficient_privilege then null; end $$;
reset role;
insert into private.platform_operators (user_id) values ('bbbbbbbb-0000-0000-0000-000000000002');
set role authenticated;
select create_organization('Other Ground Co', 'otherco') as org_b \gset
reset role;
delete from private.platform_operators;
set role authenticated;
select pg_temp.ok((select count(*) from equipment) = 0, 'company B sees none of company A''s equipment');
select pg_temp.ok((select count(*) from organizations) = 1, 'company B sees only its own company');
select pg_temp.ok((select count(*) from employees) = 0, 'company B sees none of company A''s employees');
update equipment set name = 'hacked' where org_id = '00000000-0000-0000-0000-00000000d3e0';
reset role;
select pg_temp.ok((select count(*) from equipment where name = 'hacked') = 0, 'company B cannot edit company A''s equipment');
set role authenticated;
do $$ begin
  perform create_station('00000000-0000-0000-0000-00000000d3e0', 'sneaky');
  raise exception 'FAIL: company B created a station in company A';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'company B cannot add a station to company A');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok((select count(*) from equipment) = 13, 'company A owner sees all 13 items');
select pg_temp.ok((select count(*) from equipment_overview where current_holder is not null) = 3, 'overview shows 3 items out');
select pg_temp.ok((select count(*) from transactions where flags && array['conflict_already_held','late_sync','clock_skew']) = 3,
                  'owner can list the 3 problem transactions');

\echo '--- Permissions inside a company'
do $$ begin
  update equipment set current_employee_id = null;
  raise exception 'FAIL: custody edited directly';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'nobody can edit custody columns directly (only taps / manual events)');
do $$ begin
  delete from transactions;
  raise exception 'FAIL: history deleted';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'checkout history cannot be deleted, even by the owner');
select dashboard_record_event((select id from equipment where nfc_uid = '04DE000501'),
                              (select id from employees where employee_number = 'E1003'),
                              'checkin', null, 'returned at desk') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkin', 'owner can record a manual return');

select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
update equipment set name = 'viewer-edit';
select pg_temp.ok((select count(*) from equipment where name = 'viewer-edit') = 0, 'viewer cannot edit equipment');
do $$ begin
  perform dashboard_record_event((select id from equipment limit 1), (select id from employees limit 1), 'checkout');
  raise exception 'FAIL: viewer recorded event';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'viewer cannot record checkouts');
reset role;

\echo '--- Time limits: per category and per item'
-- Van Keys category has its limit turned off; give Van Keys 02 its own 2h limit;
-- set Vacuum 02 to "no limit" even though Vacuums are 8h.
update equipment set time_limit_mode = 'hours', checkout_hours = 2 where nfc_uid = '04DE000602';
update equipment set time_limit_mode = 'none' where nfc_uid = '04DE000102';
set role anon;
select pg_temp.ok((station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000601')->>'due_at') is null,
                  'category set to no limit -> no due time');
select station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000602') as r \gset
select pg_temp.ok(abs(extract(epoch from ((:'r'::jsonb->>'due_at')::timestamptz - now())) - 7200) < 60,
                  'item with its own 2h -> due in 2h, even though its category has no limit');
select pg_temp.ok((station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000102')->>'due_at') is null,
                  'item set to no limit -> no due time, even though Vacuums are 8h');
select station_tap(:'key', gen_random_uuid(), '04BA00000002', '04DE000401') as r \gset
select pg_temp.ok(abs(extract(epoch from ((:'r'::jsonb->>'due_at')::timestamptz - now())) - 36000) < 60,
                  'item following its category -> PDA 10h');
reset role;
select pg_temp.ok((select effective_checkout_hours from equipment_overview where asset_tag = 'VAN-002') = 2,
                  'dashboard overview shows each item''s effective limit');
do $$ begin
  update equipment set time_limit_mode = 'hours', checkout_hours = null where asset_tag = 'VAC-001';
  raise exception 'FAIL: item hours without a number accepted';
exception when check_violation then null; end $$;
select pg_temp.ok(true, 'item set to hours requires a number of hours');
do $$ begin
  update equipment_categories set time_limit_type = 'hours', default_checkout_hours = null where name = 'Radio';
  raise exception 'FAIL: enabled category without hours accepted';
exception when check_violation then null; end $$;
select pg_temp.ok(true, 'category set to hours requires a number of hours');

\echo '--- Shifts module: end-of-shift reports'
-- Demo shifts (Phoenix time): AM 05:00-13:30 (Alex, Jordan), Overnight 21:00-05:30 (Sam), PM (nobody). Grace 15 min.
select ((now() at time zone 'America/Phoenix')::date - 1) as d \gset
create function pg_temp.at(p_day date, p_time text) returns timestamptz language sql as
  $$ select (p_day + p_time::time) at time zone 'America/Phoenix' $$;
create function pg_temp.ev(p_tag text, p_emp text, p_action txn_action, p_when timestamptz) returns void language sql as $$
  select private.record_event('00000000-0000-0000-0000-00000000d3e0',
    (select id from equipment where nfc_uid = p_tag), (select id from employees where employee_number = p_emp),
    p_action, p_when, 'dashboard') $$;
insert into equipment (org_id, category_id, name, asset_tag, nfc_uid)
select org_id, id, 'Radio 03', 'RAD-003', '04DE000503' from equipment_categories where name = 'Radio';

-- AM shift on day D
select pg_temp.ev('04DE000302', 'E1001', 'checkout', pg_temp.at(:'d', '06:00')),   -- Battery 02: Alex, returned in time
       pg_temp.ev('04DE000302', 'E1001', 'checkin',  pg_temp.at(:'d', '12:00')),
       pg_temp.ev('04DE000402', 'E1001', 'checkout', pg_temp.at(:'d', '07:00')),   -- PDA 02: Alex, never returned
       pg_temp.ev('04DE000502', 'E1002', 'checkout', pg_temp.at(:'d', '08:00')),   -- Radio 02: Jordan, back at 15:00 (late)
       pg_temp.ev('04DE000502', 'E1002', 'checkin',  pg_temp.at(:'d', '15:00')),
       pg_temp.ev('04DE000202', 'E1002', 'checkout', pg_temp.at(:'d', '09:00')),   -- Blower 02: Jordan, Sam took it at 14:00
       pg_temp.ev('04DE000202', 'E1003', 'checkout', pg_temp.at(:'d', '14:00')),
       pg_temp.ev('04DE000401', 'E1002', 'checkout', pg_temp.at(:'d', '10:00')),   -- PDA 01: back at 13:40, inside grace
       pg_temp.ev('04DE000401', 'E1002', 'checkin',  pg_temp.at(:'d', '13:40')) \g /dev/null
-- Overnight shift starting D-1, ending D 05:30
select pg_temp.ev('04DE000503', 'E1003', 'checkout', pg_temp.at(:'d'::date - 1, '23:00')),  -- Radio 03: Sam, never returned
       pg_temp.ev('04DE000501', 'E1003', 'checkout', pg_temp.at(:'d'::date - 1, '23:30'))   -- Radio 01: uploaded late by a station
  \g /dev/null

select shift_report((select id from shifts where name = 'AM'), :'d') as am \gset
select pg_temp.ok((:'am'::jsonb->>'outstanding_count')::int = 3, 'AM report: 3 items not back by end of shift + grace');
select pg_temp.ok((:'am'::jsonb->>'still_out_count')::int = 1, 'AM report: 1 of them is still out');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(:'am'::jsonb->'items') x
                  where x->>'equipment' = 'PDA 02' and x->>'outcome' = 'not_returned' and x->>'employee' = 'Alex Rivera'),
                  'PDA 02 -> not returned, Alex');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(:'am'::jsonb->'items') x
                  where x->>'equipment' = 'Radio 02' and x->>'outcome' = 'returned_late' and x->>'resolved_by' = 'Jordan Lee'),
                  'Radio 02 -> returned late (15:00), by Jordan');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(:'am'::jsonb->'items') x
                  where x->>'equipment' = 'Blower 02' and x->>'outcome' = 'taken_by_other' and x->>'resolved_by' = 'Sam Patel'),
                  'Blower 02 -> picked up by Sam after the shift');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(:'am'::jsonb->'items') x where x->>'equipment' in ('Battery 02', 'PDA 01')),
                  'items returned on time or within the grace period are not listed');
select shift_report((select id from shifts where name = 'Overnight'), :'d'::date - 1) as ov \gset
select pg_temp.ok((:'ov'::jsonb->>'outstanding_count')::int = 2
                  and exists (select 1 from jsonb_array_elements(:'ov'::jsonb->'items') x where x->>'equipment' = 'Radio 03' and x->>'outcome' = 'not_returned')
                  and exists (select 1 from jsonb_array_elements(:'ov'::jsonb->'items') x where x->>'equipment' = 'Radio 01'),
                  'overnight shift across midnight: Radio 03 + late-uploaded Radio 01');
select pg_temp.ok((shift_report((select id from shifts where name = 'PM'), :'d')->>'outstanding_count')::int = 0,
                  'shift with nobody assigned: empty report');

-- Automatic saved reports
update shifts set created_at = now() - interval '5 days';
select private.generate_shift_reports() > 0 as made \gset
select pg_temp.ok(:'made', 'scheduler saves reports for shifts that have ended');
select pg_temp.ok((select outstanding_count from shift_reports r join shifts s on s.id = r.shift_id
                   where s.name = 'AM' and r.shift_date = :'d') = 3, 'saved AM report matches');
select pg_temp.ok(private.generate_shift_reports() = 0, 'running the scheduler again creates no duplicates');

set role authenticated;
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
do $$ begin
  perform acknowledge_shift_report((select id from shift_reports limit 1));
  raise exception 'FAIL: viewer signed off';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'viewer cannot sign off a report');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select acknowledge_shift_report((select r.id from shift_reports r join shifts s on s.id = r.shift_id
                                 where s.name = 'AM' and r.shift_date = :'d'), 'PDA 02 found in van 4') \g /dev/null
select pg_temp.ok((select acknowledged_at is not null from shift_reports r join shifts s on s.id = r.shift_id
                   where s.name = 'AM' and r.shift_date = :'d'), 'supervisor/owner can sign off with a note');
do $$ begin
  update organizations set enabled_modules = array['shifts', 'everything'];
  raise exception 'FAIL: customer enabled modules';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'customers cannot switch on paid modules themselves');
update organizations set name = 'Demo Air Services' where slug = 'demo';
select pg_temp.ok(true, 'customers can still edit their own name/branding');
reset role;

-- Module off for company B
insert into shifts (org_id, name, start_time, end_time)
select id, 'Day', '06:00', '14:00' from organizations where slug = 'otherco';
set role authenticated;
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', false) \g /dev/null
select pg_temp.ok(shift_report((select id from shifts where name = 'Day'), :'d')->>'error' = 'module_not_enabled',
                  'company without the Shifts module gets no reports');
select pg_temp.ok((select count(*) from shifts) = 1 and (select count(*) from shift_reports) = 0,
                  'company B cannot see company A''s shifts or reports');
reset role;

\echo '--- Due at end of shift'
-- AM 05:00-13:30 (Alex, Jordan), Overnight 21:00-05:30 (Sam). Radios = end of shift, 10h fallback.
create function pg_temp.co(p_name text, p_emp text, p_when timestamptz) returns jsonb language sql as $$
  select private.record_event('00000000-0000-0000-0000-00000000d3e0',
    (select id from equipment where name = p_name), (select id from employees where employee_number = p_emp),
    'checkout', p_when, 'dashboard') $$;
insert into equipment (org_id, category_id, name, nfc_uid)
select org_id, id, n, null from equipment_categories, unnest(array['Radio 04','Radio 05','Radio 06','Radio 07','Radio 08']) n
where name = 'Radio';
insert into equipment (org_id, category_id, name, time_limit_mode)
select org_id, id, 'Vacuum 03', 'shift_end' from equipment_categories where name = 'Vacuum';
insert into equipment (org_id, category_id, name, time_limit_mode)
select org_id, id, 'Van Keys 03', 'shift_end' from equipment_categories where name = 'Van Keys';

select pg_temp.co('Radio 04', 'E1001', pg_temp.at(:'d', '09:00')) as r \gset
select pg_temp.ok((:'r'::jsonb->>'due_at')::timestamptz = pg_temp.at(:'d', '13:30') and :'r'::jsonb->>'due_rule' = 'shift_end',
                  'Alex (AM) takes a radio at 09:00 -> due 13:30, end of his shift');
select pg_temp.co('Radio 05', 'E1001', pg_temp.at(:'d', '04:30')) as r \gset
select pg_temp.ok((:'r'::jsonb->>'due_at')::timestamptz = pg_temp.at(:'d', '13:30'),
                  'grabbed at 04:30, before the 05:00 start -> still counts as the AM shift');
select pg_temp.co('Radio 06', 'E1003', pg_temp.at(:'d'::date - 1, '23:00')) as r \gset
select pg_temp.ok((:'r'::jsonb->>'due_at')::timestamptz = pg_temp.at(:'d', '05:30'),
                  'Sam (overnight) at 23:00 -> due 05:30 the next morning');
select pg_temp.co('Radio 07', 'E1001', pg_temp.at(:'d', '17:00')) as r \gset
select pg_temp.ok((:'r'::jsonb->>'due_at')::timestamptz = pg_temp.at(:'d', '17:00') + interval '10 hours'
                  and :'r'::jsonb->'flags' ? 'no_active_shift',
                  'Alex off shift at 17:00 -> falls back to 10h, flagged');
select pg_temp.co('Vacuum 03', 'E1002', pg_temp.at(:'d', '10:00')) as r \gset
select pg_temp.ok((:'r'::jsonb->>'due_at')::timestamptz = pg_temp.at(:'d', '13:30'),
                  'single item set to end of shift, even though Vacuums are 8h');
select pg_temp.co('Van Keys 03', 'E1001', pg_temp.at(:'d', '20:00')) as r \gset
select pg_temp.ok((:'r'::jsonb->>'due_at') is null and :'r'::jsonb->>'due_rule' = 'none',
                  'end of shift with no fallback hours + off shift -> no due time');
update organizations set enabled_modules = '{}' where slug = 'demo';
select pg_temp.co('Radio 08', 'E1001', pg_temp.at(:'d', '09:00')) as r \gset
select pg_temp.ok((:'r'::jsonb->>'due_at')::timestamptz = pg_temp.at(:'d', '09:00') + interval '10 hours',
                  'Shifts module off -> end-of-shift items use their fallback hours');
update organizations set enabled_modules = array['shifts'] where slug = 'demo';
select pg_temp.ok((select effective_time_limit from equipment_overview where name = 'Radio 04') = 'shift_end'
                  and (select effective_time_limit from equipment_overview where name = 'Vacuum 01') = 'hours',
                  'dashboard overview shows each item''s rule');

\echo '--- Out too long (extended checkout) alerts'
-- Company default 9h. Van Keys have no due time, so these test "extended" on its own.
insert into equipment (org_id, category_id, name)
select org_id, id, n from equipment_categories, unnest(array['Van Keys 04','Van Keys 05','Van Keys 06','Van Keys 07']) n
where name = 'Van Keys';
insert into equipment (org_id, category_id, name)
select org_id, id, 'Battery 03' from equipment_categories where name = 'Battery';
insert into equipment (org_id, category_id, name)
select org_id, id, 'Blower 03' from equipment_categories where name = 'Blower';
update equipment_categories set extended_alert_hours = 14 where name = 'Battery';   -- batteries: 14h
update equipment set extended_alert_hours = 2 where name = 'Van Keys 06';           -- this one item: 2h
select pg_temp.co('Van Keys 04', 'E1001', now() - interval '10 hours'),
       pg_temp.co('Van Keys 05', 'E1001', now() - interval '8 hours'),
       pg_temp.co('Van Keys 06', 'E1002', now() - interval '3 hours'),
       pg_temp.co('Battery 03',  'E1002', now() - interval '10 hours'),
       pg_temp.co('Blower 03',   'E1003', now() - interval '10 hours') \g /dev/null
select private.generate_equipment_alerts() \g /dev/null
create function pg_temp.has_alert(p_name text, p_kind text) returns boolean language sql as $$
  select exists (select 1 from equipment_alerts a join equipment e on e.id = a.equipment_id
                 where e.name = p_name and a.kind::text = p_kind and a.resolved_at is null) $$;
select pg_temp.ok(pg_temp.has_alert('Van Keys 04', 'extended_checkout'), 'out 10h (over the 9h default) -> extended alert');
select pg_temp.ok(not pg_temp.has_alert('Van Keys 05', 'extended_checkout'), 'out 8h -> no alert');
select pg_temp.ok(pg_temp.has_alert('Van Keys 06', 'extended_checkout'), 'item with its own 2h threshold, out 3h -> alert');
select pg_temp.ok(not pg_temp.has_alert('Battery 03', 'extended_checkout'), 'battery out 10h, category threshold 14h -> no alert');
select pg_temp.ok(pg_temp.has_alert('Blower 03', 'extended_checkout') and pg_temp.has_alert('Blower 03', 'overdue'),
                  'blower out 10h with an 8h due time -> extended AND overdue alerts');
select pg_temp.ok((select is_extended and hours_out between 9.9 and 10.1 from equipment_overview where name = 'Van Keys 04'),
                  'dashboard overview shows hours out + extended');
select pg_temp.ok(private.generate_equipment_alerts() = 0, 'running the check again creates no duplicates');

select private.record_event('00000000-0000-0000-0000-00000000d3e0', (select id from equipment where name = 'Van Keys 04'),
       (select id from employees where employee_number = 'E1001'), 'checkin', now(), 'dashboard') as r \gset
select pg_temp.ok(:'r'::jsonb->'flags' ? 'returned_after_extended', 'the return is marked "returned after extended"');
select pg_temp.ok(not pg_temp.has_alert('Van Keys 04', 'extended_checkout'), 'returning it closes the alert');

update organizations set extended_checkout_hours = null where slug = 'demo';
select pg_temp.co('Van Keys 07', 'E1001', now() - interval '20 hours') \g /dev/null
select private.generate_equipment_alerts() \g /dev/null
select pg_temp.ok(not pg_temp.has_alert('Van Keys 07', 'extended_checkout'), 'company turns extended alerts off -> none raised');
update organizations set extended_checkout_hours = 9 where slug = 'demo';

set role authenticated;
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok((select count(*) from equipment_alerts where resolved_at is null) > 0, 'viewer can see open alerts');
do $$ begin
  perform acknowledge_alert((select id from equipment_alerts limit 1));
  raise exception 'FAIL: viewer acknowledged';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'viewer cannot sign off an alert');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select acknowledge_alert((select a.id from equipment_alerts a join equipment e on e.id = a.equipment_id
                          where e.name = 'Van Keys 06'), 'Jordan has it on the ramp') \g /dev/null
select pg_temp.ok((select acknowledged_at is not null from equipment_alerts a join equipment e on e.id = a.equipment_id
                   where e.name = 'Van Keys 06'), 'supervisor/owner can sign off an alert with a note');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', false) \g /dev/null
select pg_temp.ok((select count(*) from equipment_alerts) = 0, 'company B cannot see company A''s alerts');
reset role;

\echo '--- Activity log: who checked out what, and returns made for someone else'
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(exists (select 1 from activity_log where equipment = 'Radio 01' and by_employee = 'Jordan Lee' and description = 'Checked out'),
                  'log: Jordan Lee checked out Radio 01');
select pg_temp.ok(exists (select 1 from activity_log where equipment = 'Radio 01' and by_employee = 'Sam Patel'
                          and previous_holder = 'Jordan Lee' and description = 'Returned for Jordan Lee'),
                  'log: Sam Patel returned Radio 01 for Jordan Lee');
select pg_temp.ok(exists (select 1 from activity_log where equipment = 'Radio 01' and by_employee = 'Alex Rivera'
                          and description = 'Checked out (was still with Sam Patel)'),
                  'log: offline checkout while Sam still had it is spelled out');
select pg_temp.ok(exists (select 1 from activity_log where equipment = 'Radio 09' and by_employee = 'Sam Patel' and description = 'Returned as found'),
                  'log: Radio 09 returned as found by Sam');
select pg_temp.ok(exists (select 1 from activity_log where equipment = 'Vacuum 01' and description = 'Returned' and place = 'Equipment Room 01'),
                  'log: own returns say Returned, with the station name');
select pg_temp.ok(exists (select 1 from activity_log where place = 'Dashboard' and recorded_by is not null),
                  'log: supervisor corrections show Dashboard + who made them');
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', false) \g /dev/null
select pg_temp.ok((select count(*) from activity_log) = 0, 'company B cannot see company A''s activity');
reset role;

\echo '--- Manager and admin fobs at the station'
set role anon;
-- DANA = manager 04BA0000000A PIN 2468, MORGAN = admin 04BA0000000B PIN 1357
select pg_temp.ok(station_staff_login(:'key', '04BA00000001')->>'error' = 'not_staff', 'regular badge can''t open the staff menu');
select pg_temp.ok(station_staff_login(:'key', '04BA0000000A')->>'error' = 'pin_required', 'manager fob asks for the PIN');
select pg_temp.ok(station_staff_login(:'key', '04BA0000000A', '0000')->>'error' = 'wrong_pin', 'wrong PIN refused');
select station_staff_login(:'key', '04BA0000000A', '2468') as r \gset
select pg_temp.ok((:'r'::jsonb->>'ok')::boolean and :'r'::jsonb->'staff'->>'role' = 'manager'
                  and jsonb_array_length(:'r'::jsonb->'categories') = 6, 'manager fob + PIN opens the menu (with categories to pick from)');
select pg_temp.ok(station_staff_login('bad-key', '04BA0000000A', '2468')->>'error' = 'station_not_authorized', 'needs a real station');
reset role;
insert into equipment (org_id, category_id, name) select org_id, id, 'Radio 99' from equipment_categories where name = 'Radio';
set role anon;
select (x->>'id') as r99 from jsonb_array_elements(station_staff_login(:'key', '04BA0000000A', '2468')->'untagged') x where x->>'name' = 'Radio 99' \gset
select pg_temp.ok(:'r99' is not null, 'admin menu lists equipment added on the dashboard without a tag');
select station_replace_uid(:'key', '04BA0000000A', '2468', 'equipment', :'r99', '04DE00009999') \g /dev/null
select pg_temp.ok(station_item_status(:'key', '04DE00009999')->'equipment'->>'name' = 'Radio 99', 'tagging it at the station makes it tappable');

select station_add_employee(:'key', '04BA0000000A', '2468', 'Chris', 'Diaz', 'E1004', '04:BA:00:00:00:C1') as r \gset
select pg_temp.ok((:'r'::jsonb->>'ok')::boolean, 'manager adds Chris Diaz with a new badge');
select pg_temp.ok(station_tap(:'key', gen_random_uuid(), '04BA000000C1', '04DE000509')->>'action' = 'checkout',
                  'Chris''s new badge works right away');
select pg_temp.ok(station_add_employee(:'key', '04BA0000000A', '2468', 'Pat', 'Kim', null, '04BA000000C1')->>'used_by' = 'Chris Diaz',
                  'badge already in use -> says whose it is');
select pg_temp.ok(station_add_employee(:'key', '04BA0000000A', '2468', 'Pat', 'Kim', 'E1004', '04BA000000C2')->>'error' = 'number_in_use',
                  'employee number already in use');
select pg_temp.ok(station_add_employee(:'key', '04BA0000000A', '2468', 'Pat', 'Kim', null, '04DE000101')->>'error' = 'tag_is_equipment',
                  'can''t use an equipment tag as a badge');
select pg_temp.ok(station_add_employee(:'key', '04BA0000000A', '2468', 'Pat', 'Kim', null, '04BA000000C2', 'manager', '1111')->>'error' = 'admin_only',
                  'managers can''t create managers');

select (station_staff_login(:'key', '04BA0000000A', '2468')->'categories'->4->>'id') as radio_cat \gset
select station_add_equipment(:'key', '04BA0000000A', '2468', 'Radio 10', :'radio_cat', '04:DE:00:05:10', 'RAD-010') as r \gset
select pg_temp.ok((:'r'::jsonb->>'ok')::boolean, 'manager adds Radio 10 and registers its tag');
select pg_temp.ok(station_tap(:'key', gen_random_uuid(), '04BA00000002', '04DE000510')->>'action' = 'checkout', 'Radio 10 can be checked out right away');
select pg_temp.ok(station_add_equipment(:'key', '04BA0000000A', '2468', 'Radio 11', :'radio_cat', '04DE000510')->>'used_by' = 'Radio 10',
                  'tag already on another item -> says which');
select pg_temp.ok(station_add_equipment(:'key', '04BA0000000A', '2468', 'Radio 11', :'radio_cat', '04BA00000001')->>'error' = 'tag_is_badge',
                  'can''t use someone''s badge as an equipment tag');
-- Barcodes at the station (migration 29): a tag, a barcode, or both
select station_add_equipment(:'key', '04BA0000000A', '2468', 'Radio 12', :'radio_cat', '04DE000512', null, 'rad-012')->>'ok' as a1 \gset
select station_add_equipment(:'key', '04BA0000000A', '2468', 'Radio 13', :'radio_cat', null, null, 'RAD-013')->>'ok' as a2 \gset
select pg_temp.ok(station_add_equipment(:'key', '04BA0000000A', '2468', 'Radio 14', :'radio_cat', '04DE000514', null, 'RAD-012')->>'error' = 'barcode_in_use', 'a barcode already on an item is refused');
select pg_temp.ok(station_add_equipment(:'key', '04BA0000000A', '2468', 'Radio 14', :'radio_cat', null, null, null)->>'error' = 'no_tag', 'neither a tag nor a barcode: refused');
select station_add_employee(:'key', '04BA0000000A', '2468', 'Bo', 'Lane', null, '04BA000000E1', 'employee', null, 'emp-551')->>'ok' as a3 \gset
select pg_temp.ok(station_add_employee(:'key', '04BA0000000A', '2468', 'Cy', 'Lane', null, null, 'employee', null, 'EMP-551')->>'error' = 'barcode_in_use', 'a badge barcode already in use is refused');
select station_add_employee(:'key', '04BA0000000A', '2468', 'Cy', 'Lane', null, 'B0C0DE454D502D353532')->>'ok' as a4 \gset
reset role;
select pg_temp.ok(:'a1' = 'true' and (select nfc_uid || '|' || barcode from equipment where name = 'Radio 12') = '04DE000512|RAD-012', 'add an item with its NFC tag and its barcode');
select pg_temp.ok(:'a2' = 'true' and (select barcode = 'RAD-013' and nfc_uid = private.barcode_uid('RAD-013') from equipment where name = 'Radio 13'), 'barcode only: the tag ID is made from it');
select pg_temp.ok(:'a3' = 'true' and (select badge_uid || '|' || barcode from employees where first_name = 'Bo') = '04BA000000E1|EMP-551', 'add someone with an NFC badge and a badge barcode');
select pg_temp.ok(:'a4' = 'true' and (select barcode from employees where first_name = 'Cy') = 'EMP-552', 'older stations: a scan sent as the tag ID still stores the barcode');
set role anon;

select pg_temp.ok(station_set_item_status(:'key', '04BA0000000A', '2468', '04DE000510', 'lost')->'equipment'->>'status' = 'lost',
                  'manager marks Radio 10 lost from the station');
reset role;
update employees set access_role = 'supervisor' where badge_uid = '04BA0000000A';   -- a Supervisor's fob (migration 43)
set role anon;
select pg_temp.ok(station_set_item_status(:'key', '04BA0000000A', '2468', '04DE000510', 'retired')->>'error' = 'admin_only',
                  'retiring equipment needs the equipment box: a Supervisor can''t');
reset role;
update employees set access_role = 'admin' where badge_uid = '04BA0000000A';        -- back to Manager (what a manager fob became)
set role anon;

select station_replace_uid(:'key', '04BA0000000A', '2468', 'employee',
       (select (x->>'id')::uuid from jsonb_array_elements(station_staff_login(:'key', '04BA0000000A', '2468')->'employees') x where x->>'name' = 'Chris Diaz'),
       '04BA000000C9') \g /dev/null
select pg_temp.ok(station_tap(:'key', gen_random_uuid(), '04BA000000C1', '04DE000101')->>'error' = 'unknown_badge'
                  and station_tap(:'key', gen_random_uuid(), '04BA000000C9', '04DE000101')->>'ok' = 'true',
                  'manager replaces Chris''s lost badge: old one stops working, new one works');
select pg_temp.ok(station_replace_uid(:'key', '04BA0000000A', '2468', 'employee',
       (select (x->>'id')::uuid from jsonb_array_elements(station_staff_login(:'key', '04BA0000000A', '2468')->'employees') x where x->>'name' = 'Morgan Reyes'),
       '04BA000000D1')->>'error' = 'admin_only', 'managers can''t re-badge an admin');

-- Badges for yourself and for people at your level (migration 48)
reset role;
update employees set access_role = 'supervisor' where badge_uid in ('04BA0000000A', '04BA000000C9');   -- two Supervisors
set role anon;
select station_staff_login(:'key', '04BA0000000A', '2468') as sup48 \gset
select (x->>'id') as chris48 from jsonb_array_elements(:'sup48'::jsonb->'employees') x where x->>'name' = 'Chris Diaz' \gset
select (x->>'id') as me48 from jsonb_array_elements(:'sup48'::jsonb->'employees') x where (x->>'id')::uuid = (:'sup48'::jsonb->'staff'->>'id')::uuid \gset
select (x->>'id') as morgan48 from jsonb_array_elements(:'sup48'::jsonb->'employees') x where x->>'name' = 'Morgan Reyes' \gset
select pg_temp.ok((select (x->>'can_badge')::boolean and not (x->>'can_manage')::boolean from jsonb_array_elements(:'sup48'::jsonb->'employees') x where x->>'id' = :'chris48'),
                  'the staff list says a Supervisor can badge another Supervisor (but not change their role)');
select pg_temp.ok(station_replace_uid(:'key', '04BA0000000A', '2468', 'employee', :'chris48', '04BA000000C8')->>'ok' = 'true'
                  and station_tap(:'key', gen_random_uuid(), '04BA000000C8', '04DE000101')->>'ok' = 'true',
                  'a Supervisor gives another Supervisor a new badge');
select pg_temp.ok(station_replace_uid(:'key', '04BA0000000A', '2468', 'employee', :'me48', '04BA000000A8')->>'ok' = 'true'
                  and station_staff_login(:'key', '04BA000000A8', '2468')->>'ok' = 'true',
                  'and gives themselves a new badge (it signs in with the same PIN)');
select pg_temp.ok(station_replace_uid(:'key', '04BA000000A8', '2468', 'employee', :'morgan48', '04BA000000D2')->>'error' = 'admin_only',
                  'but not someone above them');
reset role;
update employees set badge_uid = '04BA0000000A', access_role = 'admin' where badge_uid = '04BA000000A8';   -- back to the Manager fob
update employees set access_role = null, badge_uid = '04BA000000C9' where badge_uid = '04BA000000C8';
set role anon;

-- Lending to guests (migration 49)
reset role;
insert into equipment (org_id, category_id, name, nfc_uid)
select org_id, id, n, u from equipment_categories, (values ('Flashlight 01', '04DE000F01'), ('Mirror 01', '04DE000F02')) v(n, u)
where name = 'Radio' and org_id = (select org_id from stations where name is not null limit 1);
update equipment e set contract_id = (select s.contract_id from stations s where s.org_id = e.org_id order by s.created_at limit 1) where nfc_uid in ('04DE000F01', '04DE000F02');
insert into shifts (org_id, name, start_time, end_time, contract_id)
select org_id, 'Guest test shift', (now() at time zone o.timezone - interval '1 hour')::time, (now() at time zone o.timezone + interval '2 hours')::time,
       (select s.contract_id from stations s where s.org_id = o.id order by s.created_at limit 1)
from organizations o join equipment e on e.org_id = o.id and e.nfc_uid = '04DE000F01';
-- other test shifts may be running at this hour too: park them so the test doesn't depend on the time of day
create temp table parked_shifts as select id from shifts where active and name <> 'Guest test shift'
  and org_id = (select org_id from equipment where nfc_uid = '04DE000F01');
update shifts set active = false where id in (select id from parked_shifts);
set role anon;
select station_lend_guest(:'key', '04BA0000000A', '2468', null, 'Pat Inspector', 'FAA', '04DE000F01', gen_random_uuid()) as g1 \gset
select pg_temp.ok((:'g1'::jsonb->>'ok')::boolean and :'g1'::jsonb->'guest'->>'company' = 'FAA' and :'g1'::jsonb->>'shift' = 'Guest test shift'
                  and :'g1'::jsonb->'flags' ? 'guest',
                  'a manager lends a flashlight to a guest; it is due at the end of the shift running now');
select pg_temp.ok((station_lend_guest(:'key', '04BA0000000A', '2468', (:'g1'::jsonb->'guest'->>'id')::uuid, null, null, '04DE000F02', gen_random_uuid())->>'ok')::boolean,
                  'and a mirror to the same guest');
reset role;
update shifts set active = true where id in (select id from parked_shifts);
set role anon;
select pg_temp.ok(station_lend_guest(:'key', '04BA0000000A', '2468', null, 'Someone Else', 'Boeing', '04DE000F01', gen_random_uuid())->>'error' = 'already_out',
                  'an item a guest has can''t be lent again until it comes back');
select pg_temp.ok(station_lend_guest(:'key', '04BA0000000A', '2468', null, ' ', 'FAA', '04DE000F02', gen_random_uuid())->>'error' = 'name_required'
                  and station_lend_guest(:'key', '04BA0000000A', '2468', null, 'Pat', '', '04DE000F02', gen_random_uuid())->>'error' = 'company_required',
                  'a guest needs a name and a company');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(station_staff_login(:'key', '04BA0000000A', '2468')->'employees') x where x->>'name' = 'Pat Inspector'),
                  'guests don''t show on the station''s employee list');
select pg_temp.ok(station_tap(:'key', gen_random_uuid(), '04BA0000000A', '04DE000F01')->>'action' = 'checkin',
                  'anyone taps the flashlight back in');
reset role;
select pg_temp.ok((select flags from transactions where action = 'checkin' and equipment_id = (select id from equipment where nfc_uid = '04DE000F01') order by received_at desc limit 1) @> '{guest_return}'
                  and not (select flags from transactions where action = 'checkin' and equipment_id = (select id from equipment where nfc_uid = '04DE000F01') order by received_at desc limit 1) @> '{returned_by_other}',
                  'a guest''s item coming back isn''t flagged as returned by someone else');
delete from shifts where name = 'Guest test shift';

-- Master cards and tech cards (migration 50)
select pg_temp.ok((private.make_master_card((select org_id from employees where badge_uid = '04BA0000000B'), null, null, '04AC00000001', '7531')->>'ok')::boolean,
                  'Sonoran Point makes a master card for the company');
select pg_temp.ok(private.make_master_card((select org_id from employees where badge_uid = '04BA0000000B'), null, null, '04BA0000000A', '7531')->>'error' = 'badge_in_use',
                  'a tag that is already someone''s badge can''t be a master card');
set role anon;
select station_staff_login(:'key', '04AC00000001', '7531') as mc \gset
select pg_temp.ok((:'mc'::jsonb->>'ok')::boolean and (:'mc'::jsonb->'staff'->>'master')::boolean and :'mc'::jsonb->'staff'->>'role' = 'admin'
                  and not exists (select 1 from jsonb_array_elements(:'mc'::jsonb->'employees') x where x->>'name' like 'Master card%'),
                  'the master card + PIN opens the full Admin menu; it isn''t on the employee list');
select pg_temp.ok(station_staff_login(:'key', '04AC00000001', '0000')->>'error' = 'wrong_pin', 'a master card needs its PIN');
select pg_temp.ok(station_add_master_card(:'key', '04BA0000000A', '2468', '04AC00000002', '8642')->>'error' = 'admin_only',
                  'a Manager can''t make master cards');
select station_add_master_card(:'key', '04BA0000000B', '1357', '04AC00000002', '8642', 'Spare card') as mc2 \gset
select pg_temp.ok((:'mc2'::jsonb->>'ok')::boolean and jsonb_array_length(station_staff_login(:'key', '04BA0000000B', '1357')->'masters') = 2,
                  'an Admin adds a spare master card at the station and sees both');
select pg_temp.ok(station_sync_cache(:'key')->'employees' @> '[{"badge_uid": "04AC00000002", "master": true}]', 'the station''s saved lists mark master cards');
select pg_temp.ok((station_remove_master_card(:'key', '04BA0000000B', '1357', (:'mc2'::jsonb->'card'->>'id')::uuid)->>'ok')::boolean
                  and station_staff_login(:'key', '04AC00000002', '8642')->>'error' = 'not_staff', 'a removed master card stops working');
reset role;
insert into private.tech_cards (id, label, nfc_uid, pin_hash, offline_hash)
values ('7ec00000-0000-0000-0000-000000000001', 'Dez', '04EC00000001', private.sha256_hex('7ec00000-0000-0000-0000-000000000001:246810'),
        private.tech_offline_hash('7ec00000-0000-0000-0000-000000000001', '246810'));
select private.tech_offline_hash('7ec00000-0000-0000-0000-000000000001', '246810') as th \gset
set role anon;
select pg_temp.ok((station_tech_login(:'key', '04EC00000001', '246810')->>'ok')::boolean and station_tech_login(:'key', '04EC00000001', '111111')->>'error' = 'wrong_pin'
                  and station_tech_login(:'key', '04BA0000000B', '1357')->>'error' = 'not_tech', 'a tech card + PIN opens the station settings');
select pg_temp.ok(station_sync_cache(:'key')->'tech' @> '[{"uid": "04EC00000001"}]'
                  and (station_sync_cache(:'key')->'tech'->0->>'hash') = :'th',
                  'stations keep tech cards (slow hash only) for when they''re offline');
reset role;
update private.tech_cards set revoked_at = now() where nfc_uid = '04EC00000001';
select pg_temp.ok(station_tech_login(:'key', '04EC00000001', '246810')->>'error' = 'not_tech', 'a revoked tech card stops working');
set role anon;

select (x->>'id') as chris from jsonb_array_elements(station_staff_login(:'key', '04BA0000000B', '1357')->'employees') x where x->>'name' = 'Chris Diaz' \gset
select pg_temp.ok(station_update_employee(:'key', '04BA0000000B', '1357', :'chris', 'manager')->>'error' = 'pin_needed',
                  'promoting to manager needs a PIN');
select pg_temp.ok((station_update_employee(:'key', '04BA0000000B', '1357', :'chris', 'manager', null, '8642')->>'ok')::boolean
                  and station_staff_login(:'key', '04BA000000C9', '8642')->'staff'->>'role' = 'manager',
                  'admin makes Chris a manager with a PIN; his fob opens the menu');
select pg_temp.ok(station_update_employee(:'key', '04BA0000000A', '2468', :'chris', 'employee')->>'error' = 'admin_only',
                  'managers can''t change roles');
select (x->>'id') as morgan from jsonb_array_elements(station_staff_login(:'key', '04BA0000000B', '1357')->'employees') x where x->>'name' = 'Morgan Reyes' \gset
select pg_temp.ok(station_update_employee(:'key', '04BA0000000B', '1357', :'morgan', 'employee')->>'error' = 'cant_change_self',
                  'admin can''t demote themselves by accident');
select station_update_employee(:'key', '04BA0000000B', '1357', :'chris', null, false) \g /dev/null
select pg_temp.ok(station_tap(:'key', gen_random_uuid(), '04BA000000C9', '04DE000101')->>'error' = 'unknown_badge',
                  'admin deactivates Chris -> his badge stops working');

select station_staff_login(:'key', '04BA0000000A', '1') \g /dev/null
select station_staff_login(:'key', '04BA0000000A', '2') \g /dev/null
select station_staff_login(:'key', '04BA0000000A', '3') \g /dev/null
select station_staff_login(:'key', '04BA0000000A', '4') \g /dev/null
select pg_temp.ok(station_staff_login(:'key', '04BA0000000A', '5')->>'error' = 'pin_locked'
                  and station_staff_login(:'key', '04BA0000000A', '2468')->>'error' = 'pin_locked',
                  '5 wrong PINs lock the fob for 15 minutes, even with the right PIN');
reset role;
update private.staff_pins set failures = 0, locked_until = null;
select pg_temp.ok((select count(*) from audit_log a join employees e on e.id = a.actor_employee_id
                   where e.first_name = 'Dana' and a.table_name in ('employees', 'equipment')) >= 3,
                  'audit log shows Dana''s fob made the additions and changes');
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants
                              where table_schema = 'private' and table_name = 'staff_pins' and grantee in ('anon', 'authenticated')),
                  'PINs are out of reach of the public API');

\echo '--- First-time setup: the admin tag shipped in the box'
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select create_station('00000000-0000-0000-0000-00000000d3e0', 'Equipment Room 02')->>'activation_code' as code3 \gset
reset role;
set role anon;
select activate_station(:'code3') as act3 \gset
select :'act3'::jsonb->>'device_key' as key3 \gset
select pg_temp.ok((:'act3'::jsonb->>'has_admin_fob')::boolean
                  and :'act3'::jsonb->'organization'->>'name' = 'Demo Air Services',
                  'activation loads the company branding and says an admin fob already exists (setup may skip the tag)');
select pg_temp.ok(station_claim_admin_tag(:'key3', '04BA00000001')->>'used_by' = 'Alex Rivera', 'someone''s regular badge can''t become the admin tag');
select pg_temp.ok(station_claim_admin_tag(:'key3', '04DE000101')->>'error' = 'tag_is_equipment', 'an equipment tag can''t become the admin tag');
select pg_temp.ok(station_claim_admin_tag(:'key3', '04BA0000AD01')->>'needs' = 'name_and_pin', 'blank tag -> asks for a name and PIN');
select pg_temp.ok(station_claim_admin_tag(:'key3', '04BA0000AD01', 'Jamie', 'Ortiz', '12')->>'error' = 'pin_needed', 'PIN must be 4-8 digits');
select pg_temp.ok((station_claim_admin_tag(:'key3', '04BA0000AD01', 'Jamie', 'Ortiz', '5555')->>'ok')::boolean, 'shipped tag registered as Jamie Ortiz, admin');
select pg_temp.ok(station_staff_login(:'key3', '04BA0000AD01', '5555')->'staff'->>'role' = 'admin', 'the shipped tag opens the admin menu with its PIN');
select pg_temp.ok(station_claim_admin_tag(:'key3', '04BA0000AD02', 'Someone', 'Else', '1234')->>'error' = 'setup_window_closed',
                  'only one admin tag per setup');
reset role;
set role authenticated;
select reset_station_activation((select id from stations where name = 'Equipment Room 02'))->>'activation_code' as code4 \gset
reset role;
set role anon;
select activate_station(:'code4')->>'device_key' as key4 \gset
reset role;
update stations set activated_at = now() - interval '2 hours' where name = 'Equipment Room 02';
set role anon;
select pg_temp.ok(station_claim_admin_tag(:'key4', '04BA0000AD03', 'Late', 'Person', '1234')->>'error' = 'setup_window_closed',
                  'more than an hour after activation -> can''t register an admin tag this way');
reset role;
select pg_temp.ok((select actor_employee_id = (select id from employees where badge_uid = '04BA0000AD01') from audit_log
                   where table_name = 'employees' and new_data->>'badge_uid' = '04BA0000AD01' and operation = 'INSERT'),
                  'audit log credits the new admin for their own setup');

\echo '--- Team access: invite people to the dashboard'
insert into auth.users (id, email) values
  ('dddddddd-0000-0000-0000-000000000004', 'sup@example.com'),
  ('eeeeeeee-0000-0000-0000-000000000005', 'someone-else@example.com');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select invite_member('00000000-0000-0000-0000-00000000d3e0', '  Sup@Example.com ', 'supervisor') as inv \gset
select pg_temp.ok((:'inv'::jsonb->>'ok')::boolean, 'owner invites sup@example.com as supervisor (email cleaned up)');
select pg_temp.ok(invite_member('00000000-0000-0000-0000-00000000d3e0', 'viewer@example.com', 'viewer')->>'error' = 'already_member',
                  'inviting someone already on the team is caught');
select pg_temp.ok(invite_member('00000000-0000-0000-0000-00000000d3e0', 'not-an-email', 'viewer')->>'error' = 'bad_email', 'bad email caught');
select pg_temp.ok(jsonb_array_length(list_members('00000000-0000-0000-0000-00000000d3e0')->'invites') = 1
                  and jsonb_array_length(list_members('00000000-0000-0000-0000-00000000d3e0')->'members') = 2,
                  'team list: 2 members + 1 open invite, with emails');
select set_config('request.jwt.claim.sub', 'eeeeeeee-0000-0000-0000-000000000005', false) \g /dev/null
select pg_temp.ok(accept_invite(:'inv'::jsonb->>'token')->>'error' = 'wrong_account', 'the link only works for the invited email');
select set_config('request.jwt.claim.sub', 'dddddddd-0000-0000-0000-000000000004', false) \g /dev/null
select pg_temp.ok(accept_invite(:'inv'::jsonb->>'token')->>'role' = 'supervisor', 'invited person accepts and joins as supervisor');
select pg_temp.ok(accept_invite(:'inv'::jsonb->>'token')->>'error' = 'invalid_invite', 'an invite works once');
select pg_temp.ok((select count(*) from employees) > 0, 'new supervisor can see the company''s data');
do $$ begin
  perform list_members('00000000-0000-0000-0000-00000000d3e0');
  raise exception 'FAIL: supervisor listed members';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'only admins and owners see and manage the team list');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select set_member_role('00000000-0000-0000-0000-00000000d3e0', 'dddddddd-0000-0000-0000-000000000004', 'admin') \g /dev/null
select set_config('request.jwt.claim.sub', 'dddddddd-0000-0000-0000-000000000004', false) \g /dev/null
do $$ begin
  perform invite_member('00000000-0000-0000-0000-00000000d3e0', 'boss@example.com', 'owner');
  raise exception 'FAIL: admin invited an owner';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'admins can''t make owners');
do $$ begin
  perform remove_member('00000000-0000-0000-0000-00000000d3e0', 'aaaaaaaa-0000-0000-0000-000000000001');
  raise exception 'FAIL: admin removed the owner';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'admins can''t remove owners');
select pg_temp.ok((invite_member('00000000-0000-0000-0000-00000000d3e0', 'office@example.com', 'viewer')->>'ok')::boolean, 'admins can invite view-only staff');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
do $$ begin
  perform set_member_role('00000000-0000-0000-0000-00000000d3e0', 'aaaaaaaa-0000-0000-0000-000000000001', 'admin');
  raise exception 'FAIL: a customer changed an Admin';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'customers can''t change Admins, even themselves (only Sonoran Point, migration 42)');
select remove_member('00000000-0000-0000-0000-00000000d3e0', 'dddddddd-0000-0000-0000-000000000004') as rm \gset
select pg_temp.ok((:'rm'::jsonb->>'ok')::boolean and not exists (select 1 from org_members where user_id = 'dddddddd-0000-0000-0000-000000000004'),
                  'owner removes a member');
select set_config('request.jwt.claim.sub', 'dddddddd-0000-0000-0000-000000000004', false) \g /dev/null
select pg_temp.ok((select count(*) from employees) = 0, 'removed member can no longer see anything');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
insert into equipment_categories (org_id, name, time_limit_type) values ('00000000-0000-0000-0000-00000000d3e0', 'Headsets', 'none');
select pg_temp.ok((delete_category((select id from equipment_categories where name = 'Headsets'))->>'ok')::boolean, 'admin adds and deletes an empty category');
select pg_temp.ok(delete_category((select id from equipment_categories where name = 'Radio'))->>'error' = 'in_use', 'a category with equipment can''t be deleted');
reset role;

\echo '--- Station revoke + audit'
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select create_station('00000000-0000-0000-0000-00000000d3e0', 'Station 02') ->> 'activation_code' as code2 \gset
select pg_temp.ok(:'code2' ~ '^[A-Z2-9]{4}-[A-Z2-9]{4}$', 'new station gets a readable code like ' || :'code2');
select revoke_station('00000000-0000-0000-0000-0000000057a1') \g /dev/null
reset role;
set role anon;
select pg_temp.ok((station_tap(:'key', gen_random_uuid(), '04BA00000001', '04DE000101')->>'error') = 'station_not_authorized',
                  'revoked station is locked out immediately');
reset role;
select pg_temp.ok((select count(*) from audit_log where table_name = 'stations') >= 1, 'audit log records station changes');

\echo '--- Platform (vendor) console'
insert into auth.users (id, email) values ('99999999-0000-0000-0000-000000000009', 'dez@vendor.example'),
                                          ('88888888-0000-0000-0000-000000000008', 'newowner@desertground.example');
insert into private.platform_operators (user_id, name, role) values ('99999999-0000-0000-0000-000000000009', 'Dez', 'owner');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(not am_platform_operator(), 'a customer owner is not an operator');
do $$ begin perform platform_customers(); raise exception 'FAIL: customer could list all customers'; exception when insufficient_privilege then null; end $$;
select 'pass  customers can''t use the operator functions';
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(am_platform_operator(), 'operator recognized');
select pg_temp.ok((select count(*) from equipment) = 0, 'operator can''t read customers'' equipment directly');
select pg_temp.ok(jsonb_array_length(platform_customers()) = 2, 'operator sees every customer');
select pg_temp.ok((select (c->>'equipment')::int > 0 from jsonb_array_elements(platform_customers()) c where c->>'slug' = 'demo'), 'customer list includes usage counts');
select platform_create_customer('{"name":"Desert Ground Handling","slug":"desertground","owner_email":"NewOwner@DesertGround.example",
  "primary_color":"#7A2E0E","accent_color":"#F4B400","modules":["shifts"],"status":"trial","trial_days":30,"plan":"pilot",
  "station_limit":2,"terminology":{"equipment":"Gear"},"notes":"Met at the PHX ramp expo","stations":["Bag Room","Ramp Office"]}'::jsonb) as nc \gset
select pg_temp.ok((:'nc'::jsonb->>'ok')::boolean and jsonb_array_length(:'nc'::jsonb->'stations') = 2, 'create customer with 2 stations in one step');
select pg_temp.ok((:'nc'::jsonb->'stations'->0->>'activation_code') ~ '^[A-Z2-9]{4}-[A-Z2-9]{4}$', 'each station gets an activation code to ship');
select pg_temp.ok(:'nc'::jsonb->'owner_invite'->>'email' = 'newowner@desertground.example' and length(:'nc'::jsonb->'owner_invite'->>'token') = 48, 'owner invite made (email lower-cased)');
select :'nc'::jsonb->>'org_id' as dg \gset
select platform_customer(:'dg')->'organization' as dgo \gset
select pg_temp.ok(:'dgo'::jsonb->>'status' = 'trial' and (:'dgo'::jsonb->>'trial_ends_at')::timestamptz > now() + interval '29 days'
                  and :'dgo'::jsonb->'terminology'->>'equipment' = 'Gear' and :'dgo'::jsonb->'terminology'->>'checkin' = 'Return'
                  and :'dgo'::jsonb->'enabled_modules' ? 'shifts' and :'dgo'::jsonb->>'primary_color' = '#7A2E0E', 'trial, branding, terms and modules saved');
select pg_temp.ok(platform_create_customer('{"name":"Dup","slug":"desertground","owner_email":"a@b.co"}')->>'error' = 'slug_taken', 'duplicate web address refused');
select pg_temp.ok(platform_create_customer('{"name":"X","slug":"x-co","owner_email":"nope"}')->>'error' = 'bad_email', 'bad owner email refused');
select pg_temp.ok(platform_customer(:'dg')->'organization'->>'notes' = 'Met at the PHX ramp expo', 'your notes are kept privately');
reset role;
-- the owner accepts and sees their company, but not your notes
set role authenticated;
select set_config('request.jwt.claim.sub', '88888888-0000-0000-0000-000000000008', false) \g /dev/null
select pg_temp.ok((accept_invite(:'nc'::jsonb->'owner_invite'->>'token')->>'role') = 'owner', 'customer''s owner accepts the invite');
select pg_temp.ok((select count(*) from organizations) = 1 and (select name from organizations) = 'Desert Ground Handling', 'owner sees their company');
select pg_temp.ok((select count(*) from information_schema.columns where table_name = 'organizations' and column_name like '%notes%') = 0, 'notes aren''t a customer-visible column');
select pg_temp.ok(create_station(:'dg', 'Third')->>'error' = 'station_limit', 'customer can''t go past their station limit');
do $$ begin update organizations set status = 'active', station_limit = null; raise exception 'FAIL: customer changed own plan'; exception when insufficient_privilege then null; end $$;
select 'pass  customer can''t change their own status or limits';
reset role;
-- activate one of their stations, then pause the account
set role anon;
select activate_station(:'nc'::jsonb->'stations'->0->>'activation_code') ->> 'device_key' as dgkey \gset
select pg_temp.ok((station_config(:'dgkey')->>'ok')::boolean, 'their station activates');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((platform_update_customer(:'dg', '{"status":"paused"}')->>'ok')::boolean, 'operator pauses the customer');
reset role;
set role anon;
select pg_temp.ok(station_config(:'dgkey')->>'error' = 'account_paused', 'paused: station says the account is paused (doesn''t unpair)');
select pg_temp.ok(station_tap(:'dgkey', gen_random_uuid(), '04BA00000001', '04DE000101')->>'error' = 'account_paused', 'paused: taps aren''t recorded');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_update_customer(:'dg', '{"status":"active","station_limit":3,"name":"Desert Ground Handling LLC","notes":""}') \g /dev/null
reset role;
set role anon;
select pg_temp.ok((station_config(:'dgkey')->>'ok')::boolean, 'resumed: the same station works again');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(platform_customer(:'dg')->'organization'->>'notes' is null and platform_customer(:'dg')->'organization'->>'name' = 'Desert Ground Handling LLC', 'update: name changed, notes cleared');
select pg_temp.ok(jsonb_array_length(platform_fleet()) >= 3, 'fleet lists stations across customers');
select pg_temp.ok((select count(*) from jsonb_array_elements(platform_fleet()) f where f->>'customer' like 'Desert%' and f->>'activated_at' is null) = 1, 'fleet shows the station still waiting for setup');
select (select st->>'id' from jsonb_array_elements(platform_customer(:'dg')->'stations') st where st->>'activated_at' is not null) as dgst \gset
select platform_station_code(:'dgst') ->> 'activation_code' as newcode \gset
reset role;
set role anon;
select pg_temp.ok(station_config(:'dgkey')->>'error' = 'station_not_authorized', 'new code from the console disconnects the old Pi');
select pg_temp.ok((activate_station(:'newcode')->>'ok')::boolean, 'and the new code works');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(platform_invite_owner(:'dg', 'newowner@desertground.example')->>'error' = 'already_member', 'can''t re-invite someone already on the team');
select pg_temp.ok((platform_invite_owner(:'dg', 'second@desertground.example')->>'ok')::boolean, 'invite a second owner');
select pg_temp.ok(jsonb_array_length(platform_log()) >= 5 and platform_log()->0->>'by' = 'Dez', 'operator actions are logged with who did them');
reset role;

\echo '--- Live dashboard helpers'
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(jsonb_array_length(my_companies()) = 1 and my_companies()->0->>'role' = 'owner', 'my_companies lists the company and role');
select pg_temp.ok(cardinality(dashboard_pin_holders('00000000-0000-0000-0000-00000000d3e0')) >= 1, 'dashboard can tell which fobs have a PIN');
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', false) \g /dev/null
do $$ begin perform dashboard_pin_holders('00000000-0000-0000-0000-00000000d3e0'); raise exception 'FAIL: other company saw PIN holders'; exception when insufficient_privilege then null; end $$;
select 'pass  another company can''t see who has PINs';
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((select bool_and(f ? 'created_at') from jsonb_array_elements(platform_fleet()) f), 'fleet says when each station was created');
reset role;

\echo '--- Operator team'
insert into auth.users (id, email, raw_user_meta_data) values ('77777777-0000-0000-0000-000000000007', 'casey@sonoranpoint.example', '{"full_name":"Casey"}');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((select (l->'details') ?& array['status','station_limit','name','notes'] and not ((l->'details') ? 'slug')
   from jsonb_array_elements(platform_log()) l where l->>'action' = 'status: active' limit 1), 'customer edits log only the fields that changed');
select platform_update_customer(:'dg', '{"station_limit":3}') \g /dev/null
select pg_temp.ok((select count(*) from jsonb_array_elements(platform_log()) l where l->>'action' = 'updated customer' and l->'details' = '{}'::jsonb) = 0, 'saving with no changes logs nothing empty');
select pg_temp.ok(platform_me()->>'role' = 'owner' and platform_me()->>'name' = 'Dez', 'platform_me: name and role');
select pg_temp.ok((select bool_and(m ? 'name') from jsonb_array_elements(platform_customer('00000000-0000-0000-0000-00000000d3e0')->'members') m), 'customer page members carry their names');
select pg_temp.ok(platform_invite_operator('Casey@SonoranPoint.example', 'operator', 'Casey')->>'ok' = 'true', 'owner invites an operator');
select platform_invite_operator('casey@sonoranpoint.example', 'operator', 'Casey')->>'token' as optok \gset
select pg_temp.ok(jsonb_array_length(platform_team()->'invites') = 1, 're-inviting replaces the open invite');
select pg_temp.ok(platform_invite_operator('x@y.co', 'admin')->>'error' = 'bad_role', 'unknown role refused');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(platform_accept_invite(:'optok')->>'error' = 'wrong_account', 'someone else can''t use the invite');
select pg_temp.ok(not am_platform_operator(), 'still not an operator');
select set_config('request.jwt.claim.sub', '77777777-0000-0000-0000-000000000007', false) \g /dev/null
select pg_temp.ok(platform_accept_invite(:'optok')->>'ok' = 'true', 'invited person accepts');
select pg_temp.ok(am_platform_operator(), 'and is in');
select pg_temp.ok(platform_accept_invite(:'optok')->>'error' = 'invalid_invite', 'invite works once');
select pg_temp.ok(platform_me()->>'role' = 'operator' and platform_me()->>'name' = 'Casey', 'joins as operator with the name given');
do $$ begin perform platform_invite_operator('z@y.co', 'operator'); raise exception 'FAIL: operator invited people'; exception when insufficient_privilege then null; end $$;
select 'pass  operators can''t invite';
do $$ begin perform platform_remove_operator('99999999-0000-0000-0000-000000000009'); raise exception 'FAIL: operator removed owner'; exception when insufficient_privilege then null; end $$;
select 'pass  operators can''t remove anyone';
select pg_temp.ok(platform_set_my_name('  Casey   Nguyen ')->>'name' = 'Casey Nguyen', 'anyone can set their own name');
select pg_temp.ok(platform_set_my_name('')->>'error' = 'bad_name', 'blank name refused');
select pg_temp.ok(jsonb_array_length(platform_customers()) >= 2, 'operator can run customers');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(jsonb_array_length(platform_team()->'operators') = 2 and jsonb_array_length(platform_team()->'invites') = 0, 'team lists both, no open invites');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(platform_team()->'operators') o where o->>'name' = 'Casey Nguyen'), 'team shows the new name');
select pg_temp.ok(platform_set_operator_role('99999999-0000-0000-0000-000000000009', 'operator')->>'error' = 'last_owner', 'the last owner can''t step down');
select pg_temp.ok(platform_remove_operator('99999999-0000-0000-0000-000000000009')->>'error' = 'last_owner', 'the last owner can''t be removed');
select pg_temp.ok(platform_set_operator_role('77777777-0000-0000-0000-000000000007', 'owner')->>'ok' = 'true', 'promote to owner');
select pg_temp.ok(platform_set_operator_role('77777777-0000-0000-0000-000000000007', 'operator')->>'ok' = 'true', 'and back');
select pg_temp.ok(platform_remove_operator('77777777-0000-0000-0000-000000000007')->>'ok' = 'true', 'owner removes an operator');
select pg_temp.ok(jsonb_array_length(platform_team()->'operators') = 1, 'and they are gone');
select platform_invite_operator('pat@sonoranpoint.example', 'operator') ->> 'ok' \g /dev/null
select platform_cancel_operator_invite((platform_team()->'invites'->0->>'id')::uuid);
select pg_temp.ok(jsonb_array_length(platform_team()->'invites') = 0, 'owner cancels an invite');
select pg_temp.ok(platform_log()->0->>'by' = 'Dez', 'team changes are logged');
reset role;
select set_config('request.jwt.claim.sub', '77777777-0000-0000-0000-000000000007', false) \g /dev/null
set role authenticated;
select pg_temp.ok(not am_platform_operator(), 'removed operator is locked out');
reset role;

\echo '--- Hardware'
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
do $$ begin perform platform_hardware(); raise exception 'FAIL: customer saw hardware'; exception when insufficient_privilege then null; end $$;
select 'pass  customers can''t see your hardware';
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_save_hardware('{"kind":"station","pi_serial":"10000000abcd1234","parts":"Pi 5 2GB, Touch Display 2, PN532"}') as h1 \gset
select pg_temp.ok((:'h1'::jsonb->>'serial') = 'SP-0001', 'new unit gets the next serial');
select pg_temp.ok((select u->>'status' = 'building' and u->>'built_by_name' = 'Dez' and (u->>'built_at')::date = current_date
   from jsonb_array_elements(platform_hardware()) u where u->>'serial' = 'SP-0001'), 'starts as building, built by you today');
select pg_temp.ok(platform_save_hardware('{"serial":"SP-0001"}')->>'error' = 'serial_taken', 'serials are unique');
select platform_save_hardware('{"serial":"SP-0002"}') \g /dev/null
select pg_temp.ok(platform_save_hardware('{}')->>'serial' = 'SP-0003', 'automatic number skips one typed by hand');
select pg_temp.ok(platform_save_hardware('{"status":"lost"}')->>'error' = 'bad_status', 'unknown status refused');
select platform_add_station(:'dg', 'Hangar 2')->>'activation_code' as hcode \gset
reset role;
select (select id from stations where name = 'Hangar 2') as hst \gset
select (select id from organizations where slug = 'demo') as demoorg \gset
set role authenticated;
select pg_temp.ok(platform_save_hardware(jsonb_build_object('id', :'h1'::jsonb->>'id', 'org_id', :'demoorg', 'station_id', :'hst'))->>'error' = 'station_mismatch',
  'a station from another customer is refused');
select pg_temp.ok((platform_save_hardware(jsonb_build_object('id', :'h1'::jsonb->>'id', 'status', 'shipped', 'station_id', :'hst', 'carrier', 'UPS', 'tracking', '1Z999AA10123456784'))->>'ok')::boolean,
  'ship it to a station');
select pg_temp.ok((select u->>'customer' like 'Desert Ground%' and u->'station'->>'name' = 'Hangar 2' and (u->>'shipped_at')::date = current_date
   from jsonb_array_elements(platform_hardware()) u where u->>'serial' = 'SP-0001'), 'picking the station sets the customer and ship date');
select pg_temp.ok((select e->>'action' = 'status: shipped' and e->'details'->>'tracking' = '1Z999AA10123456784' and e->>'by' = 'Dez'
   from jsonb_array_elements(platform_hardware_unit((:'h1'::jsonb->>'id')::uuid)->'events') e limit 1), 'history records the shipment');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(platform_log()) l where l->>'action' = 'hardware shipped'), 'shipping shows in the activity log');
select platform_save_hardware(jsonb_build_object('id', :'h1'::jsonb->>'id', 'note', 'Customer asked for a wall mount')) \g /dev/null
select pg_temp.ok((platform_hardware_unit((:'h1'::jsonb->>'id')::uuid)->'events'->0->'details'->>'text') = 'Customer asked for a wall mount', 'add a note to its history');
reset role;
set role anon;
select pg_temp.ok((activate_station(:'hcode')->>'ok')::boolean, 'customer activates the station');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((select u->>'status' from jsonb_array_elements(platform_hardware()) u where u->>'serial' = 'SP-0001') = 'installed', 'activation marks the shipped unit installed');
select pg_temp.ok((platform_hardware_unit((:'h1'::jsonb->>'id')::uuid)->'events'->0->>'by') = 'Automatic', 'and says it happened automatically');
select platform_save_hardware(jsonb_build_object('id', :'h1'::jsonb->>'id', 'org_id', :'demoorg')) \g /dev/null
select pg_temp.ok((select u->'station' = 'null'::jsonb and u->>'customer' = 'Demo Air Services' from jsonb_array_elements(platform_hardware()) u where u->>'serial' = 'SP-0001'),
  'moving to another customer clears the station');
select pg_temp.ok(platform_delete_hardware((select (u->>'id')::uuid from jsonb_array_elements(platform_hardware()) u where u->>'serial' = 'SP-0003'))->>'ok' = 'true', 'owner deletes a mistake');
reset role;

\echo '--- Reporting a problem with equipment'
create function pg_temp.raises(q text) returns boolean language plpgsql as $f$
begin execute q; return false; exception when insufficient_privilege then return true; end $f$;
update equipment set current_employee_id = null, checked_out_at = null, due_at = null, status = 'available' where nfc_uid = '04DE000402';
update equipment_alerts set resolved_at = now() where equipment_id = (select id from equipment where nfc_uid = '04DE000402');
select pg_temp.ok((select string_agg(label || case when blocks_checkout then '*' else '' end, ',' order by sort_order) from problem_reasons
                   where org_id = '00000000-0000-0000-0000-00000000d3e0') = 'Damaged,Not charging,Missing part,Other', 'every company starts with four reasons; none stops checkout');
insert into problem_reasons (org_id, label, blocks_checkout, sort_order) values ('00000000-0000-0000-0000-00000000d3e0', 'Unsafe', true, 9);
select (select id from problem_reasons where label = 'Damaged' and org_id = '00000000-0000-0000-0000-00000000d3e0') as damaged,
       (select id from problem_reasons where label = 'Not charging' and org_id = '00000000-0000-0000-0000-00000000d3e0') as notcharging,
       (select id from problem_reasons where label = 'Unsafe' and org_id = '00000000-0000-0000-0000-00000000d3e0') as unsafe \gset
set role anon;
select pg_temp.ok(jsonb_array_length(station_config(:'key4')->'problem_reasons') = 5, 'the station gets the reasons');
select station_tap(:'key4', gen_random_uuid(), '04BA00000002', '04DE000402') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkout', 'Jordan checks out PDA 02');
select station_report_problem(:'key4', '22222222-0000-0000-0000-000000000001', '04BA00000002', '04DE000402', :'damaged', null, 'Cracked screen') as r \gset
select pg_temp.ok((:'r'::jsonb->>'ok')::boolean and not (:'r'::jsonb->>'blocks_checkout')::boolean and (:'r'::jsonb->>'held_by_reporter')::boolean,
                  'Jordan reports it damaged at the station (and still has it)');
select pg_temp.ok((station_report_problem(:'key4', '22222222-0000-0000-0000-000000000001', '04BA00000002', '04DE000402', :'damaged')->>'duplicate')::boolean,
                  'sending the same report again (offline upload) is harmless');
select pg_temp.ok((station_report_problem(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402', :'damaged', null, 'Also the strap')->>'already_reported')::boolean,
                  'a second person reporting the same thing adds to the first report');
select pg_temp.ok(station_report_problem(:'key4', gen_random_uuid(), '04BA0000FFFF', '04DE000402', :'damaged')->>'error' = 'unknown_badge', 'needs a real badge');
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000002', '04DE000402')->>'action' = 'checkin', 'a damaged item can be returned');
select station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkout' and :'r'::jsonb->'flags' ? 'reported_problem' and :'r'::jsonb->'problem'->>'reason' = 'Damaged',
                  'a damaged item can still be checked out, flagged, and the station is told what''s wrong');
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402')->>'action' = 'checkin', 'Alex brings it back');
select station_report_problem(:'key4', gen_random_uuid(), '04BA00000002', '04DE000402', :'unsafe') \g /dev/null
select station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402') as r \gset
select pg_temp.ok(:'r'::jsonb->>'error' = 'item_has_problem' and :'r'::jsonb->'problem'->>'reason' = 'Unsafe', 'a reason set to stop checkout does stop it, and the station is told why');
select pg_temp.ok((select x->'problem'->>'reason' from jsonb_array_elements(station_sync_cache(:'key4')->'equipment') x where x->>'nfc_uid' = '04DE000402') = 'Unsafe',
                  'the offline list carries the problem (a blocking one first), so the station handles it offline too');
select pg_temp.ok(station_item_status(:'key4', '04DE000402')->'problem'->>'reason' = 'Unsafe', 'tapping it without a badge shows the problem');
select station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402', null, 'checkout', true) as r \gset
select pg_temp.ok(:'r'::jsonb->'flags' ? 'reported_problem', 'a tap saved offline is still recorded, flagged for the supervisor');
select station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402') \g /dev/null
select pg_temp.ok(station_clear_problem(:'key4', '04BA00000001', null, '04DE000402')->>'error' = 'not_staff', 'a regular badge can''t clear it');
select pg_temp.ok((station_clear_problem(:'key4', '04BA0000000A', '2468', '04DE000402', 'Screen replaced')->>'cleared')::int = 2, 'a manager fob clears it at the station');
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402')->>'action' = 'checkout', 'cleared -> it can be checked out again');
select station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402') \g /dev/null
select pg_temp.ok((station_report_problem(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402', :'notcharging')->>'blocks_checkout')::boolean = false
                  and station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402')->>'action' = 'checkout', '"Not charging" is reported but doesn''t block checkout');
select station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000402') \g /dev/null
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok((select count(*) from equipment_problems) = 3, 'dashboard users see reported problems');
select pg_temp.ok(pg_temp.raises($$select report_problem((select id from equipment where nfc_uid = '04DE000402'), (select id from problem_reasons where label = 'Damaged' limit 1))$$),
                  'a viewer can''t report from the dashboard');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select report_problem((select id from equipment where nfc_uid = '04DE000402'), :'damaged', 'Dropped off the belt loader') as r \gset
select pg_temp.ok((:'r'::jsonb->>'ok')::boolean, 'owner reports it damaged from the dashboard');
select pg_temp.ok((clear_problem((:'r'::jsonb->>'id')::uuid, 'Checked, it''s fine')->>'ok')::boolean, 'supervisor clears it');
select pg_temp.ok((select cleared_by_user = 'aaaaaaaa-0000-0000-0000-000000000001' and clear_notes = 'Checked, it''s fine' from equipment_problems where id = (:'r'::jsonb->>'id')::uuid),
                  'and clears it with a note');
select pg_temp.ok((save_problem_reason('00000000-0000-0000-0000-00000000d3e0', '{"label":"Battery swollen","blocks_checkout":true}')->>'ok')::boolean, 'admin adds a reason that blocks checkout');
select pg_temp.ok(save_problem_reason('00000000-0000-0000-0000-00000000d3e0', '{"label":"battery SWOLLEN"}')->>'error' = 'duplicate_label', 'no two reasons with the same name');
select pg_temp.ok((save_problem_reason('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('id', :'notcharging', 'label', 'Won''t charge'))->>'ok')::boolean, 'admin renames one');
select remove_problem_reason(:'notcharging') \g /dev/null
select pg_temp.ok((select archived_at is not null from problem_reasons where id = :'notcharging') and (select reason from equipment_problems where reason_id = :'notcharging') = 'Not charging',
                  'admin removes one; earlier reports keep the words they were made with');
reset role;
set role anon;
select pg_temp.ok((select string_agg(x->>'label', ',') from jsonb_array_elements(station_config(:'key4')->'problem_reasons') x) = 'Damaged,Missing part,Other,Unsafe,Battery swollen',
                  'the station list follows');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select save_problem_reason('00000000-0000-0000-0000-00000000d3e0', '{"label":"Nope"}')$$), 'a viewer can''t change the list');
reset role;

\echo '--- Email alerts'
select pg_temp.ok((select kinds from notification_prefs where user_id = 'aaaaaaaa-0000-0000-0000-000000000001') = array['problem']
                  and (select kinds from notification_prefs where user_id = 'cccccccc-0000-0000-0000-000000000003') = '{}', 'owners start with problem emails on; others start with none');
select pg_temp.ok((select count(*) from private.email_queue where to_email = 'owner-a@example.com' and kind = 'problem') = 4
                  and (select count(*) from private.email_queue where to_email = 'viewer@example.com') = 0, 'each new problem queued an email for the owner only');
select pg_temp.ok((select title from private.email_queue where kind = 'problem' order by id limit 1) = 'PDA 02: Damaged'
                  and (select detail from private.email_queue where kind = 'problem' order by id limit 1) like 'Reported by Jordan Lee at Equipment Room 02. Note: "Cracked screen"%',
                  'the email says what, who and where');
set role authenticated;
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok((set_email_alerts('00000000-0000-0000-0000-00000000d3e0', 'cccccccc-0000-0000-0000-000000000003', array['overdue', 'problem'])->>'ok')::boolean, 'anyone can choose their own emails');
select pg_temp.ok(pg_temp.raises($$select set_email_alerts('00000000-0000-0000-0000-00000000d3e0', 'aaaaaaaa-0000-0000-0000-000000000001', '{}')$$), 'but not someone else''s');
select pg_temp.ok((select count(*) from notification_prefs) = 1, 'and only sees their own settings');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok((select count(*) from notification_prefs where org_id = '00000000-0000-0000-0000-00000000d3e0') = 2, 'an admin sees everyone''s');
select pg_temp.ok(set_email_alerts('00000000-0000-0000-0000-00000000d3e0', 'cccccccc-0000-0000-0000-000000000003', array['spam'])->>'error' = 'unknown_kind', 'only known alert types');
select pg_temp.ok((set_email_alerts('00000000-0000-0000-0000-00000000d3e0', 'aaaaaaaa-0000-0000-0000-000000000001', array['problem', 'shift_report'])->>'ok')::boolean, 'owner adds shift reports');
reset role;
insert into equipment_alerts (org_id, equipment_id, employee_id, kind, checked_out_at, threshold_at)
select org_id, id, (select id from employees where employee_number = 'E1001'), 'overdue', now() - interval '9 hours', now() - interval '1 hour'
from equipment where nfc_uid = '04DE000402';
select pg_temp.ok((select count(*) from private.email_queue where kind = 'overdue' and to_email = 'viewer@example.com' and title = 'PDA 02 is overdue' and detail like 'With Alex Rivera since%') = 1
                  and (select count(*) from private.email_queue where kind = 'overdue' and to_email = 'owner-a@example.com') = 0, 'overdue emails go only to people who asked for them');
select pg_temp.ok(private.send_emails() = 0, 'without a Resend key nothing is sent, and nothing breaks');
select pg_temp.ok((select count(*) from private.email_batches where to_email = 'owner-a@example.com') = 1
                  and (select subject from private.email_batches where to_email = 'owner-a@example.com') = '4 equipment alerts at Demo Air Services'
                  and (select subject from private.email_batches where to_email = 'viewer@example.com') = 'PDA 02 is overdue',
                  'waiting alerts are grouped into one email per person');
select pg_temp.ok((select html like '%Cracked screen%' and html like '%https://app.sonoranpoint.com/#equipment%' and body_text like '%Settings, Email alerts%'
                   from private.email_batches where to_email = 'owner-a@example.com'), 'the email has the details, a link and how to change settings');
select pg_temp.ok((select link from private.email_queue where kind = 'problem' order by id limit 1)
                   = '#equipment?open=equipment:' || (select id from equipment where nfc_uid = '04DE000402') || '&org=00000000-0000-0000-0000-00000000d3e0',
                  'the link opens that item, in the right company');
select pg_temp.ok((select html like '%/brand/logo.png%' and html like '%Open the item%' and html like '%Problem reported%' and html ~ '(Mon|Tue|Wed|Thu|Fri|Sat|Sun), [A-Z][a-z]{2} [0-9]{1,2} at [0-9]{1,2}:[0-9]{2} (AM|PM)'
                   from private.email_batches where to_email = 'viewer@example.com' and subject = 'PDA 02 is overdue') is not null,
                  'one alert: says what kind, when it happened, and has a button to the item');
select pg_temp.ok((select html like '%/brand/logo.png%' and html like '%Equipment overdue%' and html like '%Open the item%'
                   from private.email_batches where to_email = 'viewer@example.com' and subject = 'PDA 02 is overdue'),
                  'Sonoran Point''s logo on white');
select pg_temp.ok((select html like '%See all alerts%' and html like '%#alerts?org=%' and html like '%4 things need a look%' and html like '%on the dashboard%'
                   from private.email_batches where to_email = 'owner-a@example.com'), 'several alerts: one email, a button to all alerts, and where each came from');
update organizations set logo_url = 'https://example.test/l.png' where id = '00000000-0000-0000-0000-00000000d3e0';
select private.enqueue_email('00000000-0000-0000-0000-00000000d3e0', 'problem', 'Test item: Damaged', 'Reported.', '#equipment', now(), null) \g /dev/null
select private.build_email_batches() \g /dev/null
select pg_temp.ok((select html like '%/brand/logo.png%' and html not like '%example.test/l.png%' and html not like '%#1F4E79%' from private.email_batches order by id desc limit 1),
                  'even when the company has a logo: Sonoran Point''s logo on white, no company colors');
update organizations set logo_url = null where id = '00000000-0000-0000-0000-00000000d3e0';
select pg_temp.ok((select count(*) from private.email_queue where batch_id is null) = 0 and private.build_email_batches() = 0, 'nothing is sent twice');
delete from org_members where user_id = 'cccccccc-0000-0000-0000-000000000003';
select pg_temp.ok(not exists (select 1 from notification_prefs where user_id = 'cccccccc-0000-0000-0000-000000000003'), 'removing someone removes their email settings');
insert into org_members (org_id, user_id, role) values ('00000000-0000-0000-0000-00000000d3e0', 'cccccccc-0000-0000-0000-000000000003', 'viewer');

\echo '--- Contracts'
update equipment set current_employee_id = null, checked_out_at = null, due_at = null, status = 'available' where nfc_uid in ('04DE000201', '04DE000202', '04DE000601');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(save_contract('00000000-0000-0000-0000-00000000d3e0', '{"name":"BW"}')->>'error' = 'ask_us', 'a customer''s admin can''t add contracts (they ask us)');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select save_contract('00000000-0000-0000-0000-00000000d3e0', '{"name":"BW"}')->>'id' as bw \gset
select save_contract('00000000-0000-0000-0000-00000000d3e0', '{"name":"AW","share_children":true,"move_on_return":true}')->>'id' as aw \gset
select save_contract('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('name', 'Delta BW', 'parent_id', :'bw'))->>'id' as dbw \gset
select save_contract('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('name', 'United BW', 'parent_id', :'bw'))->>'id' as ubw \gset
select save_contract('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('name', 'Delta AW', 'parent_id', :'aw'))->>'id' as daw \gset
select save_contract('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('name', 'United AW', 'parent_id', :'aw'))->>'id' as uaw \gset
reset role;
select pg_temp.ok((select count(*) from contracts) = 6 and exists (select 1 from private.platform_log where action = 'added contract'), 'we build the contract tree from the console (logged)');
set role authenticated;
select pg_temp.ok(save_contract('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('name', 'delta bw', 'parent_id', :'bw'))->>'error' = 'duplicate_name', 'no two contracts with the same name in one group');
select pg_temp.ok(save_contract('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('id', :'bw', 'name', 'BW', 'parent_id', :'dbw'))->>'error' = 'parent_inside_itself', 'a contract can''t go inside its own branch');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
-- assign (dashboard edits: plain updates, allowed for admins)
update stations set contract_id = :'dbw' where name = 'Equipment Room 02';
update employees set contract_id = :'dbw' where employee_number = 'E1001';   -- Alex
update employees set contract_id = :'ubw' where employee_number = 'E1002';   -- Jordan
update employees set contract_id = :'daw' where employee_number = 'E1003';   -- Sam
update equipment set contract_id = :'ubw' where nfc_uid = '04DE000201';
update equipment set contract_id = :'dbw' where nfc_uid = '04DE000202';
update equipment set contract_id = :'daw' where nfc_uid = '04DE000601';
select pg_temp.ok((select contract_id from employees where employee_number = 'E1001') = :'dbw'::uuid, 'people, items and stations are assigned to contracts');
select create_station('00000000-0000-0000-0000-00000000d3e0', 'United AW room')->>'activation_code' as awcode \gset
update stations set contract_id = :'uaw' where name = 'United AW room';
reset role;
set role anon;
select activate_station(:'awcode')->>'device_key' as keyaw \gset
select pg_temp.ok(station_config(:'key4')->'station'->'contract'->>'name' = 'Delta BW', 'the station knows its contract');
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000202')->>'action' = 'checkout', 'Delta BW: Alex checks out a Delta BW item at a Delta BW station');
select station_tap(:'key4', gen_random_uuid(), '04BA00000002', '04DE000202') as r \gset
select pg_temp.ok(:'r'::jsonb->>'error' = 'other_contract' and :'r'::jsonb->>'station_contract' = 'Delta BW' and :'r'::jsonb->>'employee_contract' = 'United BW',
                  'below wing never crosses: a United BW badge is refused at a Delta BW station');
select station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000201') as r \gset
select pg_temp.ok(:'r'::jsonb->>'error' = 'other_contract_item' and :'r'::jsonb->>'item_contract' = 'United BW', '...and a United BW item can''t be checked out there');
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000002', '04DE000201', null, 'checkout', true)->>'action' = 'checkout', 'a tap saved offline is still recorded');
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA0000000A', '04DE000201')->>'action' = 'checkin', 'someone with no contract (the admin office) works everywhere');
select pg_temp.ok((select x->>'reach' from (select station_sync_cache(:'key4') x) y)::jsonb @> jsonb_build_array(:'dbw', :'bw')
                  and not ((select x->'reach' from (select station_sync_cache(:'key4') x) y) @> jsonb_build_array(:'ubw')),
                  'the offline list says which contracts this station serves');
select station_tap(:'keyaw', gen_random_uuid(), '04BA00000003', '04DE000601') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkout', 'above wing shares: Sam (Delta AW) checks out a Delta AW item at the United AW station');
select station_tap(:'keyaw', gen_random_uuid(), '04BA00000003', '04DE000601') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkin' and :'r'::jsonb->'flags' ? 'returned_other_contract' and :'r'::jsonb->>'moved_to' = 'United AW',
                  'returned at the United AW station: flagged, and it moves there because AW says so');
reset role;
select pg_temp.ok((select contract_id from equipment where nfc_uid = '04DE000601') = :'uaw'::uuid, 'the item now belongs to United AW');
select id as radiocat from equipment_categories where name = 'Radio' and org_id = '00000000-0000-0000-0000-00000000d3e0' \gset
set role anon;
select pg_temp.ok((station_add_equipment(:'key4', '04BA0000000A', '2468', 'Radio 77', :'radiocat', '04DE00007777')->>'ok')::boolean, 'a manager adds an item at the Delta BW station ');
reset role;
select pg_temp.ok((select contract_id from equipment where nfc_uid = '04DE00007777') = :'dbw'::uuid, 'items added at a station join its contract');
set role authenticated;
select pg_temp.ok(delete_contract(:'dbw')->>'error' = 'ask_us', 'customers can''t delete contracts either');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(delete_contract(:'dbw')->>'error' = 'in_use', 'a contract that''s in use can''t be deleted');
select save_contract('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('name', 'Spare', 'parent_id', :'aw'))->>'id' as spare \gset
select pg_temp.ok((delete_contract(:'spare')->>'ok')::boolean, 'an empty one can');
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select save_contract('00000000-0000-0000-0000-00000000d3e0', '{"name":"Nope"}')$$), 'a viewer can''t change contracts');
select pg_temp.ok((select count(*) from contracts) = 0 and (select count(*) from equipment) = 0, 'someone with no contracts picked (not an admin) sees none of them');
reset role;
\echo '--- Lending equipment between contracts'
select id as blower1 from equipment where nfc_uid = '04DE000201' \gset
update stations set contract_id = :'ubw' where name = 'United AW room';
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(lend_equipment(:'blower1', :'ubw')->>'error' = 'already_shared', 'lending to its own contract makes no sense');
select pg_temp.ok(lend_equipment((select id from equipment where nfc_uid = '04DE000101'), :'dbw')->>'error' = 'no_contract', 'an item with no contract already works everywhere');
select lend_equipment(:'blower1', :'dbw', 'For the 7am push') as r \gset
select pg_temp.ok((:'r'::jsonb->>'ok')::boolean and :'r'::jsonb->>'to' = 'Delta BW' and :'r'::jsonb->>'from' = 'United BW', 'United BW lends Blower 01 to Delta BW');
reset role;
set role anon;
select pg_temp.ok(station_item_status(:'key4', '04DE000201')->'contract'->>'name' = 'United BW' and station_item_status(:'key4', '04DE000201')->'loan'->>'to' = 'Delta BW',
                  'tapping it on its own says whose it is, and who has it on loan');
select pg_temp.ok((select x->>'loan_to' from jsonb_array_elements(station_sync_cache(:'key4')->'equipment') x where x->>'nfc_uid' = '04DE000201') = :'dbw'
                  and station_sync_cache(:'key4')->'contract_names'->>:'ubw' = 'United BW', 'the offline list knows about the loan and the contract names');
select station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000201') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'checkout' and :'r'::jsonb->'flags' ? 'on_loan' and :'r'::jsonb->>'loan_from' = 'United BW', 'Delta BW checks it out, marked as on loan');
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000201')->>'action' = 'checkin', 'returned at Delta: still on loan');
select station_tap(:'keyaw', gen_random_uuid(), '04BA00000002', '04DE000201') as r \gset
select pg_temp.ok(:'r'::jsonb->>'action' = 'loan_returned' and :'r'::jsonb->>'borrower' = 'Delta BW', 'tapped at a United BW station: back with United, loan over');
reset role;
select pg_temp.ok((select ended_how from equipment_loans where equipment_id = :'blower1' order by lent_at desc limit 1) = 'returned'
                  and (select current_employee_id is null from equipment where id = :'blower1'), 'the loan is closed and the item is in the room');
set role anon;
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000201')->>'error' = 'other_contract_item', 'Delta can''t take it any more');
select pg_temp.ok(station_lend_equipment(:'key4', '04BA0000000A', '2468', '04DE000201', :'dbw')->>'error' = 'not_yours_to_lend', 'lending at a station: only at the owner''s station');
select pg_temp.ok((station_lend_equipment(:'keyaw', '04BA0000000A', '2468', '04DE000201', :'dbw')->>'ok')::boolean, 'a manager lends it at a United BW station');
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000001', '04DE000201')->>'action' = 'checkout', 'Delta takes it again');
select pg_temp.ok(station_tap(:'keyaw', gen_random_uuid(), '04BA00000002', '04DE000201')->>'action' = 'checkin', 'brought straight back to United while checked out: returned');
reset role;
select pg_temp.ok((select count(*) from equipment_loans where equipment_id = :'blower1' and ended_at is null) = 0, '...and the loan is over');
set role anon;
select station_lend_equipment(:'keyaw', '04BA0000000A', '2468', '04DE000201', :'dbw') \g /dev/null
select pg_temp.ok((station_end_loan(:'keyaw', '04BA0000000A', '2468', '04DE000201')->>'ended')::boolean, 'a manager can end a loan at the station');
reset role;
set role authenticated;
select lend_equipment(:'blower1', :'dbw') \g /dev/null
select pg_temp.ok((end_equipment_loan(:'blower1')->>'ended')::boolean, 'or a supervisor from the dashboard');
select pg_temp.ok((select count(*) from equipment_loans where equipment_id = :'blower1') = 4, 'every loan is kept in the item''s history');
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select lend_equipment((select id from equipment where nfc_uid = '04DE000201'), (select id from contracts where name = 'Delta BW'))$$), 'a viewer can''t lend');
reset role;

\echo '--- Managers see only their contracts'
update org_members set role = 'supervisor' where user_id = 'cccccccc-0000-0000-0000-000000000003';
select id as erm02 from stations where name = 'Equipment Room 02' \gset
select id as uawroom from stations where name = 'United AW room' \gset
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(not exists (select 1 from member_contracts where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'an Admin with no contracts runs the whole company');
select pg_temp.ok((set_member_contracts('00000000-0000-0000-0000-00000000d3e0', 'cccccccc-0000-0000-0000-000000000003', array[:'dbw'::uuid])->>'ok')::boolean, 'admin makes Kelly a Delta BW supervisor');
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok((select count(*) from equipment where contract_id = :'ubw') = 0 and (select count(*) from equipment where contract_id = :'dbw') > 0
                  and (select count(*) from equipment where contract_id is null) = 0, 'she sees Delta BW gear only: not United''s, not company-wide');
select pg_temp.ok(not exists (select 1 from employees where employee_number = 'E1002') and exists (select 1 from employees where employee_number = 'E1001'), 'Delta BW crew only (no Jordan from United BW)');
select pg_temp.ok(exists (select 1 from stations where id = :'erm02') and not exists (select 1 from stations where id = :'uawroom'), 'Delta BW stations only');
select pg_temp.ok((select string_agg(name, ',' order by name) from contracts) = 'Delta BW', 'her contract only, not the group above it');
select pg_temp.ok((select count(*) from transactions where station_id = :'uawroom') = 0
                  and (select count(*) from transactions where station_id = :'erm02') > 0, 'history at United stations is hidden');
select pg_temp.ok((select count(*) from equipment_problems p where not exists (select 1 from equipment e where e.id = p.equipment_id)) = 0, 'problems on United gear are hidden');
select pg_temp.ok(pg_temp.raises($$select set_equipment_status((select id from equipment where nfc_uid = '04DE000201'), 'maintenance')$$), 'can''t change United gear, even by its id');
select pg_temp.ok(pg_temp.raises($$select report_problem((select id from equipment where nfc_uid = '04DE000201'), (select id from problem_reasons where label = 'Damaged' limit 1))$$),
                  'or report a problem on it');
update employees set last_name = 'X' where employee_number = 'E1002';
reset role;
select pg_temp.ok((select last_name from employees where employee_number = 'E1002') <> 'X', 'or edit United crew');
set role authenticated;
select pg_temp.ok(pg_temp.raises($$select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', 'cccccccc-0000-0000-0000-000000000003', '{}')$$), 'and can''t change who sees what');
reset role;
update notification_prefs set kinds = array['problem'] where user_id = 'cccccccc-0000-0000-0000-000000000003';
set role anon;
select station_report_problem(:'keyaw', gen_random_uuid(), '04BA00000002', '04DE000201', :'damaged') \g /dev/null
select station_report_problem(:'key4', gen_random_uuid(), '04BA00000001', '04DE000202', :'damaged') \g /dev/null
reset role;
select pg_temp.ok((select count(*) from private.email_queue where to_email = 'viewer@example.com' and title like 'Blower 01%') = 0
                  and (select count(*) from private.email_queue where to_email = 'viewer@example.com' and title like 'Blower 02%') = 1, 'alert emails only for her contracts');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(set_member_contracts('00000000-0000-0000-0000-00000000d3e0', 'cccccccc-0000-0000-0000-000000000003', '{}')->>'error' = 'pick_contract', 'someone who isn''t an admin needs at least one contract');
select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', 'cccccccc-0000-0000-0000-000000000003', array[:'bw'::uuid, :'aw'::uuid]) \g /dev/null
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok((select count(*) from equipment where contract_id = :'ubw') > 0, 'given both groups she sees everything under them');
reset role;
update org_members set role = 'viewer' where user_id = 'cccccccc-0000-0000-0000-000000000003';

update stations set contract_id = null where name = 'Equipment Room 02';
update employees set contract_id = null;

\echo '--- Trial ending reminder'
reset role;
update organizations set status = 'trial', trial_ends_at = now() + interval '2 days', contact_email = 'Ops@DemoAir.example' where slug = 'demo';
update organizations set status = 'trial', trial_ends_at = now() + interval '5 days' where slug <> 'demo';
delete from private.email_batches;
select pg_temp.ok(private.send_trial_reminders() = 1, 'one customer''s trial ends within 3 days');
select pg_temp.ok((select array_agg(to_email order by to_email) from private.email_batches where subject like 'Your Sonoran Point trial ends %')
                  = (select array_agg(distinct lower(x) order by lower(x)) from (select u.email x from org_members m join auth.users u on u.id = m.user_id
                       where m.org_id = '00000000-0000-0000-0000-00000000d3e0' and m.role in ('owner', 'admin') union select 'ops@demoair.example') t),
                  'owners, admins and the contact email are reminded (once each)');
select pg_temp.ok(not exists (select 1 from private.email_batches where to_email = 'viewer@example.com'), 'viewers aren''t');
select pg_temp.ok((select bool_and(reply_to like '%dez@vendor.example%' and html like '%reply to this email%' and html like '%/brand/logo.png%'
                     and html like '%#overview?org=00000000-0000-0000-0000-00000000d3e0%')
                   from private.email_batches where subject like 'Your Sonoran Point trial ends %'), 'replies come to us; the email has our logo and a dashboard link');
select pg_temp.ok((select count(*) from private.email_batches where to_email = 'dez@vendor.example' and subject like 'Trial ending: Demo Air Services on %'
                     and html like '%ops@demoair.example%' and html like '%/#customer/00000000-0000-0000-0000-00000000d3e0%') = 1, 'we get a copy saying who was emailed');
select pg_temp.ok((select action from private.platform_log where org_id = '00000000-0000-0000-0000-00000000d3e0' order by id desc limit 1) = 'emailed a trial ending reminder',
                  'the customer''s console page notes it');
select pg_temp.ok(private.send_trial_reminders() = 0, 'only once per trial end date');
update organizations set trial_ends_at = now() + interval '3 days' - interval '1 minute' where slug = 'demo';
select pg_temp.ok(private.send_trial_reminders() = 1, 'a new end date gets its own reminder');
update organizations set trial_ends_at = now() - interval '1 hour' where slug = 'demo';
select pg_temp.ok(private.send_trial_reminders() = 0, 'nothing for a trial that''s already over');
select pg_temp.ok(private.send_emails() = 0, 'send_emails runs the reminders without a Resend key');
update organizations set status = 'active', trial_ends_at = null, contact_email = null where slug = 'demo';

\echo '--- Removing and replacing stations'
reset role;
insert into stations (org_id, name, activated_at, last_seen_at) values ('00000000-0000-0000-0000-00000000d3e0', 'Old Room', now(), now()) returning id as oldst \gset
insert into private.hardware_units (serial, kind, status, org_id, station_id) values ('SP-T1', 'station', 'installed', '00000000-0000-0000-0000-00000000d3e0', :'oldst');
insert into private.hardware_units (serial, kind, status) values ('SP-T2', 'station', 'ready'), ('SP-T3', 'station', 'building');
select id as t1 from private.hardware_units where serial = 'SP-T1' \gset
select id as t2 from private.hardware_units where serial = 'SP-T2' \gset
select id as t3 from private.hardware_units where serial = 'SP-T3' \gset
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select platform_replace_station('$$ || :'oldst' || $$')$$), 'customers can''t swap hardware');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(platform_replace_station(:'oldst', :'t3')->>'error' = 'unit_not_in_stock', 'only a unit that''s ready (or returned) can go out');
select platform_replace_station(:'oldst', :'t2') as rep \gset
select pg_temp.ok((:'rep'::jsonb->>'ok')::boolean and length(:'rep'::jsonb->>'activation_code') = 9 and :'rep'::jsonb->>'unit' = 'SP-T2', 'replace: new code for the new box');
reset role;
select pg_temp.ok((select status = 'repair' and station_id is null from private.hardware_units where serial = 'SP-T1')
                  and (select status = 'ready' and station_id = :'oldst' from private.hardware_units where serial = 'SP-T2'), 'old box goes to repair, new one is assigned');
select pg_temp.ok((select name = 'Old Room' and replaced_at is not null and activated_at is null and revoked_at is null from stations where id = :'oldst'),
                  'same station, waiting for the new box');
select pg_temp.ok(exists (select 1 from private.hardware_events where unit_id = :'t1' and action = 'status: repair' and details->>'station' = 'Old Room'), 'the old box''s history says where it came from');
set role authenticated;
select pg_temp.ok(platform_replace_station(:'oldst', :'t1')->>'error' = 'unit_not_in_stock', 'a box in repair can''t be sent out');
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select remove_station('$$ || :'oldst' || $$')$$), 'viewers can''t remove a station');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok((remove_station(:'oldst')->>'ok')::boolean, 'an admin removes it');
select pg_temp.ok(pg_temp.raises($$select reset_station_activation('$$ || :'oldst' || $$')$$), 'a removed station can''t get a new code');
reset role;
select pg_temp.ok((select removed_at is not null and revoked_at is not null from stations where id = :'oldst'), 'removed (and disconnected), but kept for history');
select pg_temp.ok((select status = 'returned' and station_id is null and org_id is null from private.hardware_units where serial = 'SP-T2'), 'its box shows as returned');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(platform_fleet()) f where f->>'id' = :'oldst')
                  and not exists (select 1 from jsonb_array_elements(platform_customer('00000000-0000-0000-0000-00000000d3e0')->'stations') f where f->>'id' = :'oldst'),
                  'gone from the console lists');
select pg_temp.ok(platform_station_code(:'oldst')->>'error' = 'removed' and platform_replace_station(:'oldst', :'t2')->>'error' = 'removed', 'and from the console it stays removed');
select pg_temp.ok((platform_customer('00000000-0000-0000-0000-00000000d3e0')->'log'->0->>'action') = 'removed station', 'the customer''s console log notes it');
reset role;

\echo '--- Station history and moving stations'
select pg_temp.ok((select string_agg(kind, ',' order by id) from station_events where station_id = :'oldst') = 'added,replaced,removed'
                  and (select details->>'unit' = 'SP-T2' and by_name = 'Sonoran Point' from station_events where station_id = :'oldst' and kind = 'replaced')
                  and (select by_name from station_events where station_id = :'oldst' and kind = 'removed') = 'owner-a@example.com',
                  'a station''s history: added, replaced (with the new box), removed, and who did it');
insert into stations (org_id, name, contract_id) values ('00000000-0000-0000-0000-00000000d3e0', 'Gate Room', :'ubw') returning id as gate \gset
insert into transactions (org_id, equipment_id, employee_id, station_id, action, source, occurred_at)
select org_id, (select id from equipment where org_id = s.org_id limit 1), (select id from employees where org_id = s.org_id limit 1), s.id, 'checkout', 'dashboard', now()
from stations s where s.id = :'gate' returning id as gatetap \gset
select pg_temp.ok((select station_contract_id from transactions where id = :'gatetap') = :'ubw', 'a tap remembers the station''s contract');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(platform_update_station(:'gate', '{"name":"equipment room 02"}')->>'error' = 'duplicate_name', 'two working stations can''t share a name');
select pg_temp.ok(platform_update_station(:'gate', '{"contract_id":"00000000-0000-0000-0000-000000000000"}')->>'error' = 'unknown_contract', 'only their own contracts');
select pg_temp.ok((platform_update_station(:'gate', jsonb_build_object('name', '  Gate   Room B ', 'location', 'Terminal 4 North', 'contract_id', :'dbw'))->>'ok')::boolean, 'rename and move from the console');
reset role;
select pg_temp.ok((select name = 'Gate Room B' and contract_id = :'dbw' from stations where id = :'gate')
                  and (select l.name from stations s join locations l on l.id = s.location_id where s.id = :'gate') = 'Terminal 4 North', 'saved, with a new location made for it');
select pg_temp.ok((select string_agg(kind || ':' || coalesce(details->>'from', '-') || '>' || coalesce(details->>'to', '-'), ',' order by id) from station_events where station_id = :'gate' and kind like 'moved%' or (station_id = :'gate' and kind = 'renamed'))
                  = 'renamed:Gate Room>Gate Room B,moved_location:->Terminal 4 North,moved_contract:United BW>Delta BW', 'the moves are in its history: ' || (select string_agg(kind, ',') from station_events where station_id = :'gate'));
select pg_temp.ok((select station_contract_id from transactions where id = :'gatetap') = :'ubw', 'past taps stay with the contract it had');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_station_code(:'gate') \g /dev/null
reset role;
select pg_temp.ok((select kind = 'new_code' and by_name = 'Sonoran Point' from station_events where station_id = :'gate' order by id desc limit 1), 'new codes are in the history');
set role authenticated;
select pg_temp.ok(platform_customer('00000000-0000-0000-0000-00000000d3e0')->'locations' ? 'Terminal 4 North'
                  and exists (select 1 from jsonb_array_elements(platform_customer('00000000-0000-0000-0000-00000000d3e0')->'station_events') e where e->>'station_id' = :'gate'),
                  'the console gets their locations and station history');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok((select count(*) from station_events where station_id = :'gate') >= 5 and (select count(*) from station_overview where id = :'gate' and contract_id = :'dbw') = 1,
                  'the customer sees the history, and the station list now has its contract');
select pg_temp.ok(pg_temp.raises($$insert into station_events (org_id, station_id, kind) values ('00000000-0000-0000-0000-00000000d3e0', '$$ || :'gate' || $$', 'removed')$$), 'customers can''t write history');
update stations set name = 'Gate Room C' where id = :'gate';
reset role;
select pg_temp.ok((select by_name from station_events where station_id = :'gate' order by id desc limit 1) = 'owner-a@example.com', 'a dashboard rename is logged with who did it');
\echo '--- Light logo for dark backgrounds'
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
update organizations set logo_dark_url = 'https://example.test/light.png' where id = '00000000-0000-0000-0000-00000000d3e0';
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((platform_customer('00000000-0000-0000-0000-00000000d3e0')->'organization'->>'logo_dark_url') = 'https://example.test/light.png', 'an owner sets their light logo; the console sees it');
select platform_update_customer('00000000-0000-0000-0000-00000000d3e0', '{"logo_dark_url": ""}') \g /dev/null
select pg_temp.ok((platform_customer('00000000-0000-0000-0000-00000000d3e0')->'organization'->>'logo_dark_url') is null, 'and you can clear it from the console');
reset role;

\echo '--- Barcodes'
insert into equipment (org_id, category_id, name, barcode) select org_id, category_id, 'Scanned Radio', ' ab-123 ' from equipment where org_id = '00000000-0000-0000-0000-00000000d3e0' limit 1;
select pg_temp.ok((select barcode = 'AB-123' and nfc_uid = private.barcode_uid('AB-123') and nfc_uid = 'B0C0DE41422D313233' from equipment where name = 'Scanned Radio'),
                  'an item with only a barcode gets a tag ID made from it');
insert into employees (org_id, employee_number, first_name, last_name, barcode) values ('00000000-0000-0000-0000-00000000d3e0', 'E9001', 'Bar', 'Code', '000123');
select pg_temp.ok((select badge_uid from employees where employee_number = 'E9001') = private.barcode_uid('000123'), 'so does a badge with only a barcode');
select private.barcode_uid('000123') as bcb, private.barcode_uid('ab-123') as bci \gset
set role anon;
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), :'bcb', :'bci')->>'action' = 'checkout', 'scanning both checks the item out (the station sends the ID made from the barcode)');
reset role;
update equipment set barcode = 'AB-124' where name = 'Scanned Radio';
select pg_temp.ok((select nfc_uid from equipment where name = 'Scanned Radio') = private.barcode_uid('AB-124'), 'changing the barcode moves the made-up tag ID with it');
update equipment set nfc_uid = '04DE0000BEEF' where name = 'Scanned Radio';
update equipment set barcode = 'AB-125' where name = 'Scanned Radio';
select pg_temp.ok((select nfc_uid = '04DE0000BEEF' and barcode = 'AB-125' from equipment where name = 'Scanned Radio'), 'an item with a real NFC tag keeps it when its barcode changes');
do $$ begin insert into equipment (org_id, category_id, name, barcode) select org_id, category_id, 'Dup', 'ab-125' from equipment where org_id = '00000000-0000-0000-0000-00000000d3e0' limit 1;
  raise exception 'FAIL: two items shared a barcode'; exception when unique_violation then null; end $$;
select 'pass  two items can''t share a barcode';
insert into equipment (org_id, category_id, name, nfc_uid) select org_id, category_id, 'Registered by scan', private.barcode_uid('ZZ-9') from equipment where org_id = '00000000-0000-0000-0000-00000000d3e0' limit 1;
select pg_temp.ok((select barcode from equipment where name = 'Registered by scan') = 'ZZ-9', 'an item registered at a station by scanning shows its barcode');
select pg_temp.ok((select e->>'barcode' from jsonb_array_elements(station_sync_cache(:'key4')->'equipment') e where e->>'name' = 'Scanned Radio') = 'AB-125'
                  and exists (select 1 from jsonb_array_elements(station_sync_cache(:'key4')->'employees') e where e->>'barcode' = '000123'), 'stations get the barcodes to match scans offline');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
update equipment set barcode = 'AB-200' where name = 'Scanned Radio';
reset role;
select pg_temp.ok((select barcode from equipment where name = 'Scanned Radio') = 'AB-200', 'admins set barcodes from the dashboard');

\echo '--- Closing out a customer'
select id as dg from organizations where slug = 'desertground' \gset
insert into private.hardware_units (serial, kind, status, org_id, station_id) select 'SP-CLOSE', 'station', 'installed', :'dg', id from stations where org_id = :'dg' limit 1;
insert into private.hardware_units (serial, kind, status, org_id) values ('SP-SPARE', 'reader', 'shipped', :'dg');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select platform_close_customer('$$ || :'dg' || $$')$$), 'customers can''t close accounts');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_close_customer(:'dg') as closed \gset
reset role;
select pg_temp.ok((:'closed'::jsonb->>'ok')::boolean and (select status from organizations where id = :'dg') = 'cancelled', 'closing out cancels the account');
select pg_temp.ok(not exists (select 1 from stations where org_id = :'dg' and revoked_at is null) and (:'closed'::jsonb->>'stations')::int > 0
                  and not exists (select 1 from private.station_keys k join stations s on s.id = k.station_id where s.org_id = :'dg' and (k.device_key_hash is not null or k.activation_code_hash is not null)),
                  'every station is disconnected (codes and keys stop working)');
select pg_temp.ok((select count(*) from private.hardware_units where org_id = :'dg' and status = 'returning') = 2
                  and exists (select 1 from private.hardware_events e join private.hardware_units u on u.id = e.unit_id where u.serial = 'SP-CLOSE' and e.details->>'reason' = 'customer closed out'),
                  'their units are marked as coming back');
select pg_temp.ok(not exists (select 1 from org_invites where org_id = :'dg' and accepted_at is null), 'open invites are cancelled');
select pg_temp.ok(exists (select 1 from station_events e join stations s on s.id = e.station_id where s.org_id = :'dg' and e.kind = 'disconnected' and e.by_name = 'Sonoran Point')
                  and (select action from private.platform_log where org_id = :'dg' order by id desc limit 1) = 'closed out customer', 'it shows in their station history and your log');
select pg_temp.ok(exists (select 1 from org_members where org_id = :'dg'), 'their team stays (they can still sign in to see their history)');

\echo '--- Moving a unit to another customer (migration 31)'
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select (platform_add_station('00000000-0000-0000-0000-00000000d3e0', 'Move Test Room')->>'station_id') as mvst \gset
reset role;
insert into private.hardware_units (serial, kind, status, org_id, station_id) values ('SP-MOVE', 'station', 'installed', '00000000-0000-0000-0000-00000000d3e0', :'mvst');
select id as mvu from private.hardware_units where serial = 'SP-MOVE' \gset
update private.station_keys set device_key_hash = private.sha256_hex('mv-key'), activation_code_hash = null where station_id = :'mvst';
update stations set activated_at = now() where id = :'mvst';
set role authenticated;
select pg_temp.ok(platform_move_hardware(:'mvu', '00000000-0000-0000-0000-00000000d3e0')->>'error' = 'same_customer', 'moving to the customer it''s already at is refused');
select platform_move_hardware(:'mvu', :'dg', null, 'Ramp Office 2') as mv \gset
reset role;
select pg_temp.ok((:'mv'::jsonb->>'ok')::boolean and length(:'mv'::jsonb->>'activation_code') = 9, 'move it to Desert Ground on a new station: a fresh code comes back');
select pg_temp.ok((select status = 'ready' and org_id = :'dg' and station_id = (:'mv'::jsonb->>'station_id')::uuid and shipped_at is null from private.hardware_units where id = :'mvu'),
                  'the unit is theirs now, on the new station, ready to ship');
select pg_temp.ok((select revoked_at is not null and removed_at is null from stations where id = :'mvst')
                  and (select device_key_hash is null from private.station_keys where station_id = :'mvst'), 'the old customer''s station is disconnected (the box''s key stops working there)');
select pg_temp.ok(station_sync_cache('mv-key')->>'ok' = 'false', 'so the box can''t keep working for the old customer');
select pg_temp.ok((select details->>'from_station' = 'Move Test Room' and details->>'station' = 'Ramp Office 2' from private.hardware_events where unit_id = :'mvu' and action = 'moved'),
                  'the unit''s history says where it moved from and to');
select pg_temp.ok(exists (select 1 from private.platform_log where org_id = '00000000-0000-0000-0000-00000000d3e0' and action = 'hardware moved out')
                  and exists (select 1 from private.platform_log where org_id = :'dg' and action = 'hardware moved in'), 'both customers'' logs show it');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_move_hardware(:'mvu', '00000000-0000-0000-0000-00000000d3e0', null, 'Move Back Room', 'remove') as mv2 \gset
reset role;
select pg_temp.ok((select removed_at is not null from stations where id = (:'mv'::jsonb->>'station_id')::uuid), 'moving it back with "remove" removes the station it left');
select pg_temp.ok((select org_id = '00000000-0000-0000-0000-00000000d3e0' from private.hardware_units where id = :'mvu'), 'and it''s back at the first customer');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select platform_move_hardware('$$ || :'mvu' || $$', '$$ || :'dg' || $$')$$), 'customers can''t move hardware');
reset role;

\echo '--- Station uptime history'
select id as ups from stations where name = 'Equipment Room 02' and org_id = '00000000-0000-0000-0000-00000000d3e0' \gset
update stations set last_seen_at = now() - interval '2 hours' where id = :'ups';
set role anon;
select station_heartbeat(:'key4') \g /dev/null
reset role;
select pg_temp.ok((select count(*) from station_outages where station_id = :'ups' and started_at < now() - interval '119 minutes' and ended_at > now() - interval '1 minute') = 1,
                  'a station back after 2 hours of silence records an outage for the gap');
set role anon;
select station_heartbeat(:'key4') \g /dev/null
reset role;
update stations set last_seen_at = last_seen_at - interval '2 minutes' where id = :'ups';
set role anon;
select station_heartbeat(:'key4') \g /dev/null
reset role;
select pg_temp.ok((select count(*) from station_outages where station_id = :'ups') = 1, 'short gaps (under 5 minutes) aren''t outages');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(exists (select 1 from jsonb_array_elements(platform_outages()) o where o->>'station_id' = :'ups'), 'the console reads outages');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok((select count(*) from station_outages where station_id = :'ups') = 1, 'the customer sees their station''s outages');
reset role;

\echo '--- Contact form (sonoranpoint.com)'
select count(*) as mails0 from private.email_batches \gset
set role anon;
select pg_temp.ok((submit_contact('Pat Lee', 'Pat@Example.com ', 'We have 40 radios to track.', 'Acme Tools', null, 'Pricing'))->>'ok' = 'true', 'anyone can send the contact form');
select pg_temp.ok((submit_contact('Bot', 'bot@example.com', 'spam', p_website => 'http://spam'))->>'ok' = 'true', 'a bot that fills the hidden field is told ok');
select pg_temp.ok((submit_contact('Pat', 'not-an-email', 'hi'))->>'error' = 'bad_email', 'a bad email address is refused');
select pg_temp.ok((submit_contact('Pat', 'pat@example.com', '  '))->>'error' = 'bad_message', 'an empty message is refused');
select submit_contact('Pat Lee', 'pat@example.com', 'again') \g /dev/null
select submit_contact('Pat Lee', 'pat@example.com', 'and again') \g /dev/null
select pg_temp.ok((submit_contact('Pat Lee', 'pat@example.com', 'one more'))->>'error' = 'too_many', 'at most 3 an hour from one address');
select pg_temp.ok(pg_temp.raises($$select * from private.contact_requests$$), 'the messages themselves are private');
reset role;
select pg_temp.ok((select count(*) from private.contact_requests) = 3 and not exists (select 1 from private.contact_requests where name = 'Bot')
                  and (select email from private.contact_requests order by id limit 1) = 'pat@example.com', 'saved (trimmed, lower case), the bot''s wasn''t');
select pg_temp.ok((select count(*) from private.email_batches where id > :mails0 and subject like 'Website: Pricing from Pat Lee, Acme Tools' and reply_to = 'pat@example.com')
                  = (select count(*) from private.platform_operators), 'every operator is emailed; replies go to the sender');

\echo '--- Requests (leads and support) in the console'
set role anon;
select submit_contact('Avery Owner', 'Owner-A@example.com', 'The station says offline.', p_topic => 'Help with my account') \g /dev/null
reset role;
select id as sreq from private.contact_requests where email = 'owner-a@example.com' \gset
select pg_temp.ok((select kind = 'support' and org_id = '00000000-0000-0000-0000-00000000d3e0' and status = 'new' from private.contact_requests where id = :sreq),
                  '"Help with my account" from someone on a customer''s team is a support request linked to that customer');
select pg_temp.ok((select kind from private.contact_requests where email = 'pat@example.com' order by id limit 1) = 'lead', 'anything else is a lead');
select pg_temp.ok((select count(*) from private.email_batches where subject like 'Website:%' and html like '%#request/' || :sreq || '%') > 0, 'the email to us links to the request in the console');
set role authenticated;
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select platform_requests()$$), 'customers can''t see requests');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(jsonb_array_length(platform_requests()) = 4, 'operators see every request');
select pg_temp.ok((platform_update_request(:sreq, jsonb_build_object('status', 'open', 'assigned_to', '99999999-0000-0000-0000-000000000009')))->>'ok' = 'true', 'take it and mark it open');
select pg_temp.ok((platform_request_note(:sreq, 'Asked them to check the power.'))->>'ok' = 'true', 'add a note');
select pg_temp.ok((platform_request_reply(:sreq, 'Can you unplug it for ten seconds?'))->>'ok' = 'true', 'reply by email');
select pg_temp.ok((platform_update_request(:sreq, '{"assigned_to": "eeeeeeee-0000-0000-0000-000000000005"}'))->>'error' = 'not_operator', 'only your own team can be assigned');
select pg_temp.ok((platform_add_request('{"name": "Sam from the trade show", "company": "Big Rig Rentals", "phone": "602-555-0100", "message": "Wants 3 stations."}'))->>'ok' = 'true', 'add a lead by hand, no email needed');
reset role;
select id as samreq from private.contact_requests where name = 'Sam from the trade show' \gset
select id as patreq from private.contact_requests where name = 'Pat Lee' order by id limit 1 \gset
set role authenticated;
select pg_temp.ok((platform_request_reply(:samreq, 'hi'))->>'error' = 'no_email', 'can''t email someone with no email address');
select pg_temp.ok((platform_update_request(:patreq, '{"status": "won", "org_id": "00000000-0000-0000-0000-00000000d3e0"}'))->>'ok' = 'true', 'a lead becomes a customer');
reset role;
select pg_temp.ok((select status = 'waiting' and assigned_to = '99999999-0000-0000-0000-000000000009' from private.contact_requests where id = :sreq), 'after a reply it''s waiting on them');
select pg_temp.ok((select count(*) from private.email_batches where to_email = 'owner-a@example.com' and reply_to = 'dez@vendor.example' and body_text like '%unplug it%') = 1,
                  'the reply goes to them, and their answer comes to whoever wrote it');
select pg_temp.ok((select string_agg(kind, ',' order by id) from private.contact_events where request_id = :sreq) = 'created,status,assigned,note,reply', 'its history keeps every step');
select pg_temp.ok((select closed_at is not null from private.contact_requests where name = 'Pat Lee' order by id limit 1), 'won leads are closed');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((platform_request(:sreq))->'request'->>'assigned_name' = 'Dez' and jsonb_array_length((platform_request(:sreq))->'events') = 5, 'the console reads one request and its history');
reset role;

\echo '--- Two-step sign-in for the console (migration 30)'
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select set_config('request.jwt.claims', '{"sub":"99999999-0000-0000-0000-000000000009","aal":"aal1"}', false) \g /dev/null
select pg_temp.ok(am_platform_operator(), 'password only: the console still knows you''re on the team (so it can ask for the code)');
select pg_temp.ok(pg_temp.raises($$select platform_customers()$$), 'password only: console functions refuse');
select pg_temp.ok(pg_temp.raises($$select platform_team()$$), 'password only: owner-only functions refuse');
select set_config('request.jwt.claims', '{"sub":"99999999-0000-0000-0000-000000000009","aal":"aal2"}', false) \g /dev/null
select pg_temp.ok(jsonb_array_length(platform_customers()) > 0, 'with the authenticator code: the console works');
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001","aal":"aal1"}', false) \g /dev/null
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(not am_platform_operator() and list_members('00000000-0000-0000-0000-00000000d3e0') ? 'members', 'customers don''t need it for the dashboard');
select set_config('request.jwt.claims', '', false) \g /dev/null
reset role;

\echo '--- Pausing when a trial ends (migration 32)'
reset role;
select status as dgstatus from organizations where id = :'dg' \gset
update organizations set status = 'active', station_limit = null where id = :'dg';
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_add_station(:'dg', 'Trial Room')->>'activation_code' as tpcode \gset
set role anon;
select activate_station(:'tpcode') ->> 'device_key' as tpkey \gset
reset role;
update organizations set status = 'trial', trial_ends_at = now() - interval '23 hours', contact_email = 'boss@dg.example', pause_at_trial_end = true where id = :'dg';
delete from private.email_batches;
select pg_temp.ok(private.end_trials() = 0 and (select status from organizations where id = :'dg') = 'trial', 'within a day of the end date the trial keeps going');
update organizations set trial_ends_at = now() - interval '25 hours' where id = :'dg';
update organizations set pause_at_trial_end = false, trial_ends_at = now() - interval '3 days' where slug = 'demo' and status = 'trial';
select pg_temp.ok(private.send_trial_reminders() >= 0, 'the minute check runs');
select pg_temp.ok((select status = 'paused' and paused_reason = 'trial_ended' from organizations where id = :'dg'), 'a day after it ends the account pauses, marked as the trial ending');
set role anon;
select pg_temp.ok(station_config(:'tpkey')->>'error' = 'account_paused', 'its stations stop recording');
reset role;
select pg_temp.ok(exists (select 1 from private.email_batches where to_email = 'boss@dg.example' and subject = 'Your Sonoran Point trial has ended' and html like '%stations are paused%'),
                  'the customer is told');
select pg_temp.ok(exists (select 1 from private.email_batches where to_email = 'dez@vendor.example' and subject like 'Trial ended: % is paused' and html like '%boss@dg.example%'), 'we are told who was emailed');
select pg_temp.ok((select action from private.platform_log where org_id = :'dg' order by id desc limit 1) = 'trial ended: paused', 'the console log notes it');
select count(*) as nmail from private.email_batches \gset
select pg_temp.ok(private.end_trials() = 0 and (select count(*) from private.email_batches) = :nmail, 'only once');
select pg_temp.ok((select status <> 'paused' from organizations where slug = 'demo'), 'with pausing turned off, an ended trial keeps going');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((select (c->>'paused_reason') = 'trial_ended' and (c->>'pause_at_trial_end')::boolean from jsonb_array_elements(platform_customers()) c where c->>'id' = :'dg'),
                  'the console list shows why it paused');
select pg_temp.ok((platform_update_customer(:'dg', '{"status":"trial","trial_ends_at":"2099-01-01T00:00:00Z"}')->>'ok')::boolean, 'operator extends the trial');
reset role;
select pg_temp.ok((select status = 'trial' and paused_reason is null from organizations where id = :'dg'), 'extending clears the reason');
set role authenticated;
select pg_temp.ok((platform_update_customer(:'dg', '{"status":"paused","pause_at_trial_end":false}')->>'ok')::boolean, 'operator pauses by hand and turns auto-pause off');
reset role;
select pg_temp.ok((select status = 'paused' and paused_reason is null and not pause_at_trial_end from organizations where id = :'dg'), 'a pause by hand has no reason');
-- the reminder says when stations pause, unless pausing is off
update organizations set status = 'trial', trial_ends_at = now() + interval '2 days', pause_at_trial_end = true where id = :'dg';
delete from private.email_batches;
select private.send_trial_reminders() \g /dev/null
select pg_temp.ok(exists (select 1 from private.email_batches where to_email = 'boss@dg.example' and html like '%your stations pause on%'), 'the reminder says when stations pause');
update organizations set trial_ends_at = now() + interval '1 day', pause_at_trial_end = false where id = :'dg';
delete from private.email_batches;
select private.send_trial_reminders() \g /dev/null
select pg_temp.ok(exists (select 1 from private.email_batches where to_email = 'boss@dg.example') and not exists (select 1 from private.email_batches where html like '%stations pause on%'),
                  'with pausing off it doesn''t');
update organizations set status = :'dgstatus', trial_ends_at = null, pause_at_trial_end = true, contact_email = null where id = :'dg';
update organizations set pause_at_trial_end = true where slug = 'demo';

\echo '--- Leads locked to their contracts (migration 33)'
reset role;
select id as bw from contracts where name = 'BW' and parent_id is null \gset
select id as dbw from contracts where name = 'Delta BW' \gset
select id as ubw from contracts where name = 'United BW' \gset
insert into auth.users (id, email, raw_user_meta_data) values ('51e77a00-0000-0000-0000-000000000051', 'sierra@example.com', '{"full_name":"Sierra"}'),
  ('51e77a00-0000-0000-0000-000000000052', 'walter@example.com', '{"full_name":"Walter"}');
update equipment set contract_id = :'dbw' where nfc_uid = '04DE000101';
update equipment set contract_id = :'ubw' where nfc_uid = '04DE000201';
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok(invite_member('00000000-0000-0000-0000-00000000d3e0', 'sierra@example.com', 'admin')->>'error' = 'pick_contract', 'a manager in a company with contracts needs one');
select invite_member('00000000-0000-0000-0000-00000000d3e0', 'Sierra@Example.com', 'admin', array[:'dbw'::uuid]) as sinv \gset
select invite_member('00000000-0000-0000-0000-00000000d3e0', 'walter@example.com', 'admin', array[:'ubw'::uuid]) as winv \gset
select pg_temp.ok((:'sinv'::jsonb->>'ok')::boolean and (platform_customer('00000000-0000-0000-0000-00000000d3e0')->'invites') @> jsonb_build_array(jsonb_build_object('email', 'sierra@example.com', 'contracts', jsonb_build_array(:'dbw'))),
                  'we invite Sierra as the Delta BW manager from the console');
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000051', false) \g /dev/null
select pg_temp.ok((accept_invite(:'sinv'::jsonb->>'token')->>'ok')::boolean, 'she accepts');
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000052', false) \g /dev/null
select accept_invite(:'winv'::jsonb->>'token') \g /dev/null
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000051', false) \g /dev/null
select pg_temp.ok((select array_agg(contract_id) from member_contracts where user_id = '51e77a00-0000-0000-0000-000000000051') = array[:'dbw'::uuid], 'and covers Delta BW');
select pg_temp.ok(exists (select 1 from equipment where nfc_uid = '04DE000101') and not exists (select 1 from equipment where nfc_uid = '04DE000201')
                  and not exists (select 1 from equipment where contract_id is null), 'she sees Delta BW gear only');
select pg_temp.ok(save_contract('00000000-0000-0000-0000-00000000d3e0', '{"name":"Mine"}')->>'error' = 'ask_us', 'she can''t add contracts');
update organizations set name = 'Hacked' where id = '00000000-0000-0000-0000-00000000d3e0';
select pg_temp.ok((select name from organizations where id = '00000000-0000-0000-0000-00000000d3e0') <> 'Hacked', 'or change company settings');
update equipment_categories set name = 'Hacked' where org_id = '00000000-0000-0000-0000-00000000d3e0';
select pg_temp.ok(not exists (select 1 from equipment_categories where name = 'Hacked'), 'or rename the company''s categories');
with x as (insert into equipment_categories (org_id, name) values ('00000000-0000-0000-0000-00000000d3e0', 'Tow bars') returning 1) select pg_temp.ok((select count(*) from x) = 1, 'but can add one');
select pg_temp.ok(pg_temp.raises($$select invite_member('00000000-0000-0000-0000-00000000d3e0', 'x@example.com', 'owner')$$),
                  'she can''t invite admins');
select pg_temp.ok(invite_member('00000000-0000-0000-0000-00000000d3e0', 'crew@example.com', 'supervisor', array[:'ubw'::uuid])->>'error' = 'outside_scope', 'or anyone for another contract');
select invite_member('00000000-0000-0000-0000-00000000d3e0', 'crew@example.com', 'supervisor') as cinv \gset
reset role;
select pg_temp.ok((select contracts from org_invites where email = 'crew@example.com' and accepted_at is null) = array[:'dbw'::uuid], 'her invites cover her contract');
set role authenticated;
select list_members('00000000-0000-0000-0000-00000000d3e0') as lm \gset
select pg_temp.ok(not (:'lm'::jsonb::text like '%walter@example.com%') and :'lm'::jsonb::text like '%sierra@example.com%' and :'lm'::jsonb::text like '%crew@example.com%',
                  'her team list leaves out other contracts'' people');
select pg_temp.ok(pg_temp.raises($$select set_member_role('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000052', 'viewer')$$)
                  and pg_temp.raises($$select remove_member('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000052')$$)
                  and pg_temp.raises($$select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000052', array['$$ || :'dbw' || $$'::uuid])$$),
                  'she can''t change, remove or reassign Walter');
reset role; delete from private.email_batches; set role authenticated;
select pg_temp.ok(request_contract_change('00000000-0000-0000-0000-00000000d3e0', 'Please add Wheelchair under PHX')->>'ok' = 'true', 'she asks us for a new contract');
reset role;
select pg_temp.ok(exists (select 1 from private.contact_requests where source = 'dashboard' and kind = 'support' and topic = 'Contract change' and email = 'sierra@example.com'
                    and org_id = '00000000-0000-0000-0000-00000000d3e0' and message like '%Wheelchair%')
                  and exists (select 1 from private.email_batches where to_email = 'dez@vendor.example' and subject like 'Contract change:%' and reply_to = 'sierra@example.com'),
                  'it lands in the console''s requests and emails us');
-- The company's own Admin can't flip sharing; we can.
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
update organizations set settings = settings || '{"share_contracts": true, "x": 1}' where id = '00000000-0000-0000-0000-00000000d3e0';
select pg_temp.ok((select coalesce((settings->>'share_contracts')::boolean, false) = false and settings->>'x' = '1' from organizations where id = '00000000-0000-0000-0000-00000000d3e0'),
                  'a customer Admin''s settings save leaves contract sharing alone');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_contract_settings('00000000-0000-0000-0000-00000000d3e0', true, false) as pcs \gset
reset role;
select pg_temp.ok((:'pcs'::jsonb->>'ok')::boolean and (select (settings->>'share_contracts')::boolean from organizations where id = '00000000-0000-0000-0000-00000000d3e0'), 'we can');
set role authenticated;
select platform_contract_settings('00000000-0000-0000-0000-00000000d3e0', false, false) \g /dev/null
select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000051', array[:'dbw'::uuid, :'ubw'::uuid]) as smc \gset
select pg_temp.ok((:'smc'::jsonb->>'ok')::boolean
                  and (select (m->'contracts') @> jsonb_build_array(:'ubw') from jsonb_array_elements(platform_customer('00000000-0000-0000-0000-00000000d3e0')->'members') m where m->>'email' = 'sierra@example.com'),
                  'we can give a lead more than one contract');
reset role;
update equipment set contract_id = null where nfc_uid in ('04DE000101', '04DE000201');
delete from equipment_categories where name = 'Tow bars';

\echo '--- Admins per contract (migration 37)'
reset role;
select id as dbw from contracts where name = 'Delta BW' \gset
select id as ubw from contracts where name = 'United BW' \gset
select id as bw from contracts where name = 'BW' and parent_id is null \gset
update equipment set contract_id = :'dbw' where nfc_uid = '04DE000101';
update equipment set contract_id = :'ubw' where nfc_uid = '04DE000201';
-- Sierra becomes the Delta BW Admin
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000051', array[:'dbw'::uuid]) \g /dev/null
select pg_temp.ok((set_member_role('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000051', 'owner')->>'ok')::boolean, 'we make Sierra an Admin');
reset role;
select pg_temp.ok((select array_agg(contract_id) from member_contracts where user_id = '51e77a00-0000-0000-0000-000000000051') = array[:'dbw'::uuid], 'she stays on Delta BW (Admin of just that)');
set role authenticated;
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000051', false) \g /dev/null
select pg_temp.ok(exists (select 1 from equipment where nfc_uid = '04DE000101') and not exists (select 1 from equipment where nfc_uid = '04DE000201'), 'a Delta BW Admin sees Delta BW only');
select pg_temp.ok(pg_temp.raises($$select invite_member('00000000-0000-0000-0000-00000000d3e0', 'co-admin@example.com', 'owner')$$), 'she can''t make Admins (only Sonoran Point)');
select invite_member('00000000-0000-0000-0000-00000000d3e0', 'co-admin@example.com', 'admin') as ci \gset
reset role;
select pg_temp.ok((:'ci'::jsonb->>'ok')::boolean and (select contracts from org_invites where email = 'co-admin@example.com' and accepted_at is null) = array[:'dbw'::uuid],
                  'a Manager she invites is for Delta BW, not the whole company');
set role authenticated;
select pg_temp.ok(pg_temp.raises($$select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000051', '{}')$$), 'she can''t make herself whole-company');
update org_members set role = 'owner' where user_id = '51e77a00-0000-0000-0000-000000000052';
select pg_temp.ok(not exists (select 1 from org_members where user_id = '51e77a00-0000-0000-0000-000000000052' and role = 'owner'), 'or change the members table directly');
update organizations set name = 'Hacked' where id = '00000000-0000-0000-0000-00000000d3e0';
select pg_temp.ok((select name from organizations where id = '00000000-0000-0000-0000-00000000d3e0') <> 'Hacked', 'company-wide settings stay with whole-company Admins');
-- Things she adds without picking go into Delta BW (migration 38)
select create_station('00000000-0000-0000-0000-00000000d3e0', 'Sierra Room') as sst \gset
insert into equipment (org_id, category_id, name) select '00000000-0000-0000-0000-00000000d3e0', id, 'Sierra radio' from equipment_categories where org_id = '00000000-0000-0000-0000-00000000d3e0' limit 1;
reset role;
select pg_temp.ok((select contract_id from stations where id = (:'sst'::jsonb->>'station_id')::uuid) = :'dbw'::uuid
                  and (select contract_id from equipment where name = 'Sierra radio') = :'dbw'::uuid, 'what a Delta BW Admin adds goes into Delta BW');
delete from equipment where name = 'Sierra radio'; delete from private.station_keys where station_id = (:'sst'::jsonb->>'station_id')::uuid;
delete from station_events where station_id = (:'sst'::jsonb->>'station_id')::uuid; delete from stations where id = (:'sst'::jsonb->>'station_id')::uuid;
set role authenticated;
-- Given Delta AW too, she runs both
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000051', array[:'dbw'::uuid, :'ubw'::uuid]) \g /dev/null
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000051', false) \g /dev/null
select pg_temp.ok(exists (select 1 from equipment where nfc_uid = '04DE000101') and exists (select 1 from equipment where nfc_uid = '04DE000201'), 'given two contracts, she sees both');
reset role;
delete from org_invites where email = 'co-admin@example.com';
update equipment set contract_id = null where nfc_uid in ('04DE000101', '04DE000201');

\echo '--- Admin optional (migration 36)'
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_create_customer('{"name":"Per Contract Co","slug":"percontract","stations":["Room A"]}') as pc \gset
select pg_temp.ok((:'pc'::jsonb->>'ok')::boolean and :'pc'::jsonb->'owner_invite' = 'null'::jsonb, 'a customer can be made without an admin');
select pg_temp.ok(platform_create_customer('{"name":"Bad","slug":"badmail","owner_email":"nope","stations":["A"]}')->>'error' = 'bad_email', 'an admin email given must look right');
select invite_member((:'pc'::jsonb->>'org_id')::uuid, 'only-admin@example.com', 'owner') as oa \gset
reset role;
insert into auth.users (id, email) values ('0a0a0a0a-0000-0000-0000-000000000036', 'only-admin@example.com');
insert into org_members (org_id, user_id, role) values ((:'pc'::jsonb->>'org_id')::uuid, '0a0a0a0a-0000-0000-0000-000000000036', 'owner');
set role authenticated;
select set_config('request.jwt.claim.sub', '0a0a0a0a-0000-0000-0000-000000000036', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select remove_member('$$ || (:'pc'::jsonb->>'org_id') || $$', '0a0a0a0a-0000-0000-0000-000000000036')$$), 'a customer can''t remove their own last admin (Admins are ours to change)');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((remove_member((:'pc'::jsonb->>'org_id')::uuid, '0a0a0a0a-0000-0000-0000-000000000036')->>'ok')::boolean, 'but we can, from the console');
reset role;
delete from organizations where slug = 'percontract';

\echo '--- Locations in the tree (migration 35)'
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select save_contract('00000000-0000-0000-0000-00000000d3e0', '{"name":"PHX","kind":"location"}') as loc \gset
select pg_temp.ok((:'loc'::jsonb->>'ok')::boolean and (select c->>'kind' from jsonb_array_elements(platform_customer('00000000-0000-0000-0000-00000000d3e0')->'contracts') c where c->>'name' = 'PHX') = 'location',
                  'an entry can be a location');
select pg_temp.ok(save_contract('00000000-0000-0000-0000-00000000d3e0', '{"name":"X","kind":"planet"}')->>'error' = 'bad_kind', 'only locations and contracts');
select save_contract('00000000-0000-0000-0000-00000000d3e0', jsonb_build_object('id', :'loc'::jsonb->>'id', 'name', 'PHX Sky Harbor')) \g /dev/null
reset role;
select pg_temp.ok((select kind from contracts where name = 'PHX Sky Harbor') = 'location', 'renaming keeps it a location');
set role authenticated;
select delete_contract((:'loc'::jsonb->>'id')::uuid) as del \gset
reset role;
select pg_temp.ok((:'del'::jsonb->>'ok')::boolean and not exists (select 1 from contracts where name like 'PHX%'), 'and it can be removed');

\echo '--- Deleting a contract people are on (migration 39)'
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select save_contract('00000000-0000-0000-0000-00000000d3e0', '{"name":"Temp"}')->>'id' as tmp \gset
select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000052', array[:'tmp'::uuid]) \g /dev/null
select delete_contract(:'tmp'::uuid) as dt \gset
select pg_temp.ok(:'dt'::jsonb->>'error' = 'in_use' and (:'dt'::jsonb->'counts'->>'members')::int = 1, 'a contract someone is on can''t be deleted');
select invite_member('00000000-0000-0000-0000-00000000d3e0', 'tempadmin@example.com', 'owner', array[:'tmp'::uuid]) as ti \gset
select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000052', array[:'ubw'::uuid]) \g /dev/null
select pg_temp.ok(delete_contract(:'tmp'::uuid)->>'error' = 'in_use', 'nor one an open invite is for');
reset role;
delete from org_invites where email = 'tempadmin@example.com';
insert into auth.users (id, email) values ('7e3a0000-0000-0000-0000-000000000039', 'tempadmin@example.com');
set role authenticated;
select delete_contract(:'tmp'::uuid) as dt2 \gset
select pg_temp.ok((:'dt2'::jsonb->>'ok')::boolean, 'once nobody is on it, it goes');
select set_config('request.jwt.claim.sub', '7e3a0000-0000-0000-0000-000000000039', false) \g /dev/null
reset role;
insert into org_invites (org_id, email, role, token_hash, contracts) values ('00000000-0000-0000-0000-00000000d3e0', 'tempadmin@example.com', 'owner', private.sha256_hex('oldtoken39'), array[:'tmp'::uuid]);
set role authenticated;
select pg_temp.ok(accept_invite('oldtoken39')->>'error' = 'invite_outdated', 'an Admin invite whose contracts are gone is refused (it doesn''t become whole-company)');
reset role;
delete from org_invites where email = 'tempadmin@example.com';

\echo '--- Visitor passes (migration 34)'
reset role;
select id as dbw from contracts where name = 'Delta BW' \gset
select id as ubw from contracts where name = 'United BW' \gset
select id as erm02 from stations where name = 'Equipment Room 02' \gset
update stations set contract_id = :'dbw' where id = :'erm02';
update employees set contract_id = :'dbw' where badge_uid = '04BA0000000A';                  -- Dana, a Delta BW manager
update employees set contract_id = :'ubw' where badge_uid = '04BA00000002';                  -- a United BW crew member
select id as visitor from employees where badge_uid = '04BA00000002' \gset
select id as radiocat from equipment_categories where name = 'Radio' and org_id = '00000000-0000-0000-0000-00000000d3e0' \gset
insert into equipment (org_id, category_id, name, nfc_uid, contract_id) values ('00000000-0000-0000-0000-00000000d3e0', :'radiocat', 'Visitor radio', '04DE0000AA01', :'dbw');
set role anon;
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000002', '04DE0000AA01')->>'error' = 'other_contract', 'a United BW badge is refused at the Delta BW station');
select pg_temp.ok(station_visitor_pass(:'key4', '04BA0000000A', '0000', '04BA00000002')->>'error' = 'wrong_pin', 'letting them in needs the manager''s PIN');
select pg_temp.ok(station_visitor_pass(:'key4', '04BA00000001', null, '04BA00000002')->>'error' = 'not_staff', 'and a manager''s fob');
select station_visitor_pass(:'key4', '04BA0000000A', '2468', '04BA00000002') as vp \gset
reset role;
select pg_temp.ok((:'vp'::jsonb->>'ok')::boolean and :'vp'::jsonb->>'home_contract' = 'United BW' and (:'vp'::jsonb->>'ends_at')::timestamptz = private.end_of_today('00000000-0000-0000-0000-00000000d3e0'),
                  'the manager lets them in until midnight');
set role anon;
select pg_temp.ok((station_sync_cache(:'key4')->'visitors') ? :'visitor', 'the station''s offline list knows about the pass');
select station_tap(:'key4', gen_random_uuid(), '04BA00000002', '04DE0000AA01') as vt \gset
select pg_temp.ok(:'vt'::jsonb->>'action' = 'checkout' and (:'vt'::jsonb->'flags') ? 'visitor', 'now they can check out, marked as a visitor');
select station_tap(:'key4', gen_random_uuid(), '04BA00000002', '04DE0000AA01') \g /dev/null
select station_visitor_pass(:'key4', '04BA0000000A', '2468', '04BA00000002') as vp2 \gset
reset role;
select pg_temp.ok((:'vp2'::jsonb->>'ok')::boolean and (select count(*) from visitor_passes where employee_id = :'visitor' and ended_at is null) = 1, 'approving again doesn''t make a second pass');
update visitor_passes set ends_at = now() - interval '1 minute', starts_at = now() - interval '2 hours' where employee_id = :'visitor';
set role anon;
select pg_temp.ok(station_tap(:'key4', gen_random_uuid(), '04BA00000002', '04DE0000AA01')->>'error' = 'other_contract', 'once the pass runs out they''re refused again');
reset role;
-- Dashboard: Sierra (Delta BW) adds a pass ahead of time; Walter (United BW) sees his person is visiting.
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000051', array[:'dbw'::uuid]) \g /dev/null
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000051', false) \g /dev/null
select pg_temp.ok((find_visitors('00000000-0000-0000-0000-00000000d3e0', 'E1002')->0->>'contract') = 'United BW', 'Sierra finds the visitor by employee number');
select pg_temp.ok(create_visitor_pass('00000000-0000-0000-0000-00000000d3e0', :'visitor', :'ubw', now() + interval '3 days')->>'error' = 'outside_scope', 'she can''t give passes into someone else''s contract');
select pg_temp.ok(create_visitor_pass('00000000-0000-0000-0000-00000000d3e0', :'visitor', :'dbw', now() + interval '40 days')->>'error' = 'too_long', 'passes last a month at most');
select create_visitor_pass('00000000-0000-0000-0000-00000000d3e0', :'visitor', :'dbw', now() + interval '3 days', 'Covering the holiday rush') as cp \gset
select pg_temp.ok((:'cp'::jsonb->>'ok')::boolean and (list_visitor_passes('00000000-0000-0000-0000-00000000d3e0')->0->>'note') = 'Covering the holiday rush', 'she adds a 3-day pass');
select pg_temp.ok(exists (select 1 from employees where id = :'visitor') and not exists (select 1 from employees where badge_uid = '04BA00000001' and contract_id = :'ubw'),
                  'she sees her visitor''s name (for her history), not the rest of United BW');
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000052', false) \g /dev/null
select pg_temp.ok((list_visitor_passes('00000000-0000-0000-0000-00000000d3e0')->0->>'contract') = 'Delta BW'
                  and not (list_visitor_passes('00000000-0000-0000-0000-00000000d3e0')->0->>'here')::boolean, 'Walter sees his person is visiting Delta BW');
select pg_temp.ok((end_visitor_pass((:'cp'::jsonb->>'id')::uuid)->>'ok')::boolean, 'and either side can end it');
reset role;
update employees set contract_id = null where badge_uid in ('04BA0000000A', '04BA00000002');
update stations set contract_id = null where id = :'erm02';
delete from transactions where equipment_id in (select id from equipment where nfc_uid = '04DE0000AA01');
delete from equipment where nfc_uid = '04DE0000AA01';

\echo '--- Custom roles (migration 40)'
reset role;
select id as dbw from contracts where name = 'Delta BW' \gset
select id as ubw from contracts where name = 'United BW' \gset
-- Sierra is Admin of Delta BW (migration 37 tests); she makes a role for her crew leads
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select set_member_role('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000051', 'owner') \g /dev/null
select set_member_contracts('00000000-0000-0000-0000-00000000d3e0', '51e77a00-0000-0000-0000-000000000051', array[:'dbw'::uuid]) \g /dev/null
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000051', false) \g /dev/null
select pg_temp.ok(save_custom_role('00000000-0000-0000-0000-00000000d3e0', '{"name":"Manager","perms":[]}')->>'error' = 'built_in_name', 'a role can''t take a built-in name');
select save_custom_role('00000000-0000-0000-0000-00000000d3e0', '{"name":"Ramp lead","perms":["people","equipment","team"]}') as rl \gset
select save_custom_role('00000000-0000-0000-0000-00000000d3e0', '{"name":"Station tech","perms":["stations","fobs"]}') as st \gset
reset role;
select pg_temp.ok((:'rl'::jsonb->>'ok')::boolean and (select contract_id from custom_roles where name = 'Ramp lead') = :'dbw'::uuid, 'a Delta BW Admin''s role belongs to Delta BW');
insert into auth.users (id, email) values ('40400000-0000-0000-0000-000000000040', 'ramplead@example.com'), ('40400000-0000-0000-0000-000000000041', 'other@example.com');
set role authenticated;
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000051', false) \g /dev/null
select invite_member('00000000-0000-0000-0000-00000000d3e0', 'ramplead@example.com', 'supervisor', null, (:'rl'::jsonb->>'id')::uuid) as rinv \gset
reset role;
select pg_temp.ok((select role = 'viewer' and custom_role_id = (:'rl'::jsonb->>'id')::uuid and contracts = array[:'dbw'::uuid] from org_invites where email = 'ramplead@example.com' and accepted_at is null),
                  'she invites a ramp lead with that role (stored as View Only + the role), for Delta BW');
set role authenticated;
select set_config('request.jwt.claim.sub', '40400000-0000-0000-0000-000000000040', false) \g /dev/null
select accept_invite(:'rinv'::jsonb->>'token') \g /dev/null
select pg_temp.ok(private.perms_of('00000000-0000-0000-0000-00000000d3e0', auth.uid()) @> array['people','equipment','team'] and not private.has_perm('00000000-0000-0000-0000-00000000d3e0', 'stations'),
                  'the ramp lead has exactly the role''s permissions');
with x as (insert into equipment (org_id, category_id, name, contract_id) select '00000000-0000-0000-0000-00000000d3e0', id, 'Lead radio', :'dbw' from equipment_categories where org_id = '00000000-0000-0000-0000-00000000d3e0' limit 1 returning 1)
select pg_temp.ok((select count(*) from x) = 1, 'equipment permission: they can add equipment');
select pg_temp.ok(pg_temp.raises($$select create_station('00000000-0000-0000-0000-00000000d3e0', 'Nope')$$), 'no stations permission: they can''t add stations');
select pg_temp.ok(pg_temp.raises($$select save_custom_role('00000000-0000-0000-0000-00000000d3e0', '{"name":"Mine","perms":["people"]}')$$), 'only Admins make roles');
select pg_temp.ok(pg_temp.raises($$select invite_member('00000000-0000-0000-0000-00000000d3e0', 'sup@x.example', 'supervisor')$$), 'they can''t give Supervisor (it has boxes they don''t)');
select pg_temp.ok(pg_temp.raises($$select invite_member('00000000-0000-0000-0000-00000000d3e0', 'tech@x.example', 'viewer', null, '$$ || (:'st'::jsonb->>'id') || $$')$$), 'or a role with boxes they don''t have');
select pg_temp.ok((invite_member('00000000-0000-0000-0000-00000000d3e0', 'other@example.com', 'viewer', null, (:'rl'::jsonb->>'id')::uuid)->>'ok')::boolean, 'but they can give their own role (in their contract)');
select pg_temp.ok((invite_member('00000000-0000-0000-0000-00000000d3e0', 'viewer2@x.example', 'viewer')->>'ok')::boolean, 'and View Only');
-- Walter (United BW) doesn't see Delta BW's roles
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000052', false) \g /dev/null
select pg_temp.ok(not (list_custom_roles('00000000-0000-0000-0000-00000000d3e0')::text like '%Ramp lead%'), 'another contract doesn''t see Delta BW''s roles');
-- A whole-company Admin's role is everyone's
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select save_custom_role('00000000-0000-0000-0000-00000000d3e0', '{"name":"Auditor","perms":[]}') as au \gset
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000052', false) \g /dev/null
select pg_temp.ok(list_custom_roles('00000000-0000-0000-0000-00000000d3e0')::text like '%Auditor%', 'a company-wide role shows to everyone');
select set_config('request.jwt.claim.sub', '51e77a00-0000-0000-0000-000000000051', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select save_custom_role('00000000-0000-0000-0000-00000000d3e0', '{"id":"$$ || (:'au'::jsonb->>'id') || $$","name":"Auditor","perms":["team"]}')$$),
                  'a contract Admin can''t change a company-wide role');
select pg_temp.ok(delete_custom_role((:'rl'::jsonb->>'id')::uuid)->>'error' = 'in_use', 'a role someone has can''t be deleted');
-- Built-in roles keep working the same
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(private.has_perm('00000000-0000-0000-0000-00000000d3e0', 'team') and private.has_perm('00000000-0000-0000-0000-00000000d3e0', 'fobs'), 'Admins have every permission');
reset role;
select pg_temp.ok(private.role_perms('viewer') = '{}', 'View Only has no boxes');

\echo '--- Built-in roles as Dez set them (migration 41)'
select pg_temp.ok(private.role_perms('supervisor') = array['people','status','reports','visitors'], 'Supervisor: people (not deactivating), status, shift reports, visitors');
select pg_temp.ok(private.role_perms('admin') @> array['remove_people','equipment','alerts','shifts','team'] and not private.role_perms('admin') && array['stations','fobs'],
                  'Manager: that + deactivating, equipment, alerts, shifts, team; not stations or fobs');
insert into auth.users (id, email) values ('41410000-0000-0000-0000-000000000041', 'sup41@example.com'), ('41410000-0000-0000-0000-000000000042', 'mgr41@example.com');
insert into org_members (org_id, user_id, role) values ('00000000-0000-0000-0000-00000000d3e0', '41410000-0000-0000-0000-000000000041', 'supervisor'),
  ('00000000-0000-0000-0000-00000000d3e0', '41410000-0000-0000-0000-000000000042', 'admin');
insert into member_contracts (org_id, user_id, contract_id) select '00000000-0000-0000-0000-00000000d3e0', u, :'dbw' from unnest(array['41410000-0000-0000-0000-000000000041','41410000-0000-0000-0000-000000000042']::uuid[]) u;
insert into employees (org_id, first_name, last_name, employee_number, contract_id) values ('00000000-0000-0000-0000-00000000d3e0', 'Test', 'Fortyone', 'E4141', :'dbw');
set role authenticated;
select set_config('request.jwt.claim.sub', '41410000-0000-0000-0000-000000000041', false) \g /dev/null
update employees set last_name = 'Edited' where employee_number = 'E4141';
select pg_temp.ok(exists (select 1 from employees where employee_number = 'E4141' and last_name = 'Edited'), 'a Supervisor edits an employee');
select pg_temp.ok(pg_temp.raises($$update employees set active = false where employee_number = 'E4141'$$), 'but can''t deactivate them');
select pg_temp.ok(pg_temp.raises($$select create_station('00000000-0000-0000-0000-00000000d3e0', 'Nope')$$), 'or add stations');
select set_config('request.jwt.claim.sub', '41410000-0000-0000-0000-000000000042', false) \g /dev/null
update employees set active = false where employee_number = 'E4141';
select pg_temp.ok(exists (select 1 from employees where employee_number = 'E4141' and not active), 'a Manager can deactivate');
select pg_temp.ok(pg_temp.raises($$select create_station('00000000-0000-0000-0000-00000000d3e0', 'Nope')$$), 'a Manager can''t add stations (Admins do)');
select pg_temp.ok(pg_temp.raises($$select invite_member('00000000-0000-0000-0000-00000000d3e0', 'm2@x.example', 'admin', array['$$ || :'dbw' || $$'::uuid])$$), 'a Manager can''t make Managers');
select pg_temp.ok((invite_member('00000000-0000-0000-0000-00000000d3e0', 's2@x.example', 'supervisor', array[:'dbw'::uuid])->>'ok')::boolean, 'but can add Supervisors');
reset role;
delete from org_invites where email = 's2@x.example';
delete from employees where employee_number = 'E4141';
delete from org_members where user_id in ('41410000-0000-0000-0000-000000000041', '41410000-0000-0000-0000-000000000042');
delete from org_invites where custom_role_id is not null or email in ('viewer2@x.example');
delete from org_members where user_id = '40400000-0000-0000-0000-000000000040';
delete from equipment where name = 'Lead radio';

\echo '--- An employee''s role from their page (migration 42)'
insert into auth.users (id, email) values ('42420000-0000-0000-0000-000000000042', 'mgr42@example.com');
insert into org_members (org_id, user_id, role) values ('00000000-0000-0000-0000-00000000d3e0', '42420000-0000-0000-0000-000000000042', 'admin');
insert into member_contracts (org_id, user_id, contract_id) values ('00000000-0000-0000-0000-00000000d3e0', '42420000-0000-0000-0000-000000000042', :'dbw');
insert into employees (org_id, first_name, last_name, employee_number, contract_id) values
  ('00000000-0000-0000-0000-00000000d3e0', 'Agent', 'Fortytwo', 'E4242', :'dbw'), ('00000000-0000-0000-0000-00000000d3e0', 'Other', 'Fortytwo', 'E4243', :'dbw');
select id as e42 from employees where employee_number = 'E4242' \gset
select id as e43 from employees where employee_number = 'E4243' \gset
set role authenticated;
select set_config('request.jwt.claim.sub', '42420000-0000-0000-0000-000000000042', false) \g /dev/null
select pg_temp.ok((set_employee_access(:'e42', 'supervisor', null, '')->>'ok')::boolean, 'a role without an email: station only (migration 43)');
reset role;
select pg_temp.ok((select access_role::text || ' ' || station_role from employees where id = :'e42') = 'supervisor manager'
                  and not exists (select 1 from org_invites where employee_id = :'e42'), 'they''re a Supervisor at the station, no invite sent');
set role authenticated;
select set_employee_access(:'e42', 'supervisor', null, 'New42@X.example') as inv42 \gset
select pg_temp.ok((:'inv42'::jsonb->>'ok')::boolean, 'a Manager makes an employee a Supervisor (invite sent)');
select pg_temp.ok(pg_temp.raises($$select set_employee_access('$$ || :'e43' || $$', 'admin', null, 'm43@x.example')$$), 'a Manager can''t make Managers from the employee page either');
select pg_temp.ok(pg_temp.raises($$select set_employee_access('$$ || :'e43' || $$', 'owner', null, 'o43@x.example')$$), 'nobody makes Admins there');
reset role;
select pg_temp.ok((select employee_id from org_invites where email = 'new42@x.example') = :'e42' and
                  (select contracts from org_invites where email = 'new42@x.example') = array[:'dbw'::uuid], 'the invite remembers the employee and their contract');
insert into auth.users (id, email) values ('42420000-0000-0000-0000-000000000043', 'new42@x.example');
set role authenticated;
select set_config('request.jwt.claim.sub', '42420000-0000-0000-0000-000000000043', false) \g /dev/null
select pg_temp.ok((accept_invite(:'inv42'::jsonb->>'token')->>'ok')::boolean, 'they accept');
reset role;
select pg_temp.ok((select user_id from employees where id = :'e42') = '42420000-0000-0000-0000-000000000043', 'their employee record is linked to the account');
set role authenticated;
select set_config('request.jwt.claim.sub', '42420000-0000-0000-0000-000000000042', false) \g /dev/null
select pg_temp.ok((set_employee_access(:'e42', 'viewer')->>'ok')::boolean, 'changing the role later needs no email');
reset role;
select pg_temp.ok((select role from org_members where user_id = '42420000-0000-0000-0000-000000000043') = 'viewer', 'now View Only');
set role authenticated;
select set_config('request.jwt.claim.sub', '42420000-0000-0000-0000-000000000042', false) \g /dev/null
select pg_temp.ok((set_employee_access(:'e42')->>'ok')::boolean, 'back to Agent');
reset role;
select pg_temp.ok(not exists (select 1 from org_members where user_id = '42420000-0000-0000-0000-000000000043')
                  and (select user_id from employees where id = :'e42') is null, 'Agent = badge only: dashboard access removed');
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok((set_employee_access(:'e43', 'admin', null, 'MGR42@example.com')->>'linked')::boolean, 'an email already on the team links that account');
select set_config('t.e42', :'e42', false) \g /dev/null
do $$ begin perform set_employee_access(current_setting('t.e42')::uuid, 'supervisor', null, 'mgr42@example.com'); raise exception 'FAIL: linked twice';
exception when raise_exception then if sqlerrm <> 'email_linked' then raise; end if; end $$;
select pg_temp.ok(true, 'one account per employee');
select pg_temp.ok(pg_temp.raises($$select invite_member('00000000-0000-0000-0000-00000000d3e0', 'a42@x.example', 'owner')$$), 'a customer Admin can''t add Admins (only Sonoran Point)');
select pg_temp.ok((invite_member('00000000-0000-0000-0000-00000000d3e0', 'm42@x.example', 'admin', array[:'dbw'::uuid])->>'ok')::boolean, 'but can add Managers');
reset role;
delete from org_invites where email in ('m42@x.example', 'new42@x.example');
delete from employees where employee_number in ('E4242', 'E4243');
delete from org_members where user_id = '42420000-0000-0000-0000-000000000042';

\echo '--- One role per person: fobs follow the role; departments and positions (migration 43)'
reset role;
select pg_temp.ok((select access_role::text from employees where badge_uid = '04BA0000000A') = 'admin'
                  and (select access_role::text from employees where badge_uid = '04BA0000000B') = 'owner', 'a manager fob became a Manager, an admin fob an Admin');
insert into employees (org_id, first_name, last_name, employee_number, badge_uid, access_role, contract_id) values
  ('00000000-0000-0000-0000-00000000d3e0', 'Sup', 'Fortythree', 'E4301', '04BA00004301', 'supervisor', :'dbw'),
  ('00000000-0000-0000-0000-00000000d3e0', 'Agent', 'Fortythree', 'E4302', '04BA00004302', null, :'dbw');
select id as sup43 from employees where employee_number = 'E4301' \gset
select id as agt43 from employees where employee_number = 'E4302' \gset
select id as morgan43 from employees where badge_uid = '04BA0000000B' \gset
select pg_temp.ok((select station_role::text from employees where id = :'sup43') = 'manager' and (select station_role::text from employees where id = :'agt43') = 'employee',
                  'a Supervisor''s fob opens the Admin menu; an Agent''s doesn''t');
set role anon;
select station_staff_login(:'key4', '04BA00004301', '1111') as np \gset
select pg_temp.ok(:'np'::jsonb->>'error' = 'no_pin', 'a fob with powers but no PIN is refused');
reset role;
select private.set_pin(:'sup43', '4343') \g /dev/null
set role anon;
select station_staff_login(:'key4', '04BA00004301', '4343') as sl \gset
select pg_temp.ok((:'sl'::jsonb->>'ok')::boolean and :'sl'::jsonb->'staff'->>'role_label' = 'Supervisor' and :'sl'::jsonb->'roles' = '[]'::jsonb,
                  'a Supervisor opens the Admin menu, and can''t give roles (no Team box)');
select pg_temp.ok(station_add_equipment(:'key4', '04BA00004301', '4343', 'Nope 43', (select id from equipment_categories where org_id = '00000000-0000-0000-0000-00000000d3e0' limit 1), '04DE00004399')->>'error' = 'admin_only',
                  'a Supervisor can''t add equipment at the station');
select pg_temp.ok((station_add_employee(:'key4', '04BA00004301', '4343', 'New', 'Agent', null, '04BA00004303', p_access => '')->>'ok')::boolean, 'but adds an Agent');
select pg_temp.ok(station_add_employee(:'key4', '04BA00004301', '4343', 'New', 'Sup', null, '04BA00004304', p_new_pin => '1234', p_access => 'supervisor')->>'error' = 'admin_only',
                  'not a Supervisor');
select pg_temp.ok(station_update_employee(:'key4', '04BA00004301', '4343', :'agt43', p_active => false)->>'error' = 'admin_only', 'and can''t deactivate (Managers do)');
select pg_temp.ok((station_update_employee(:'key4', '04BA00004301', '4343', :'sup43', p_new_pin => '4444')->>'ok')::boolean, 'changes their own PIN');
-- A Manager's fob (Dana)
select station_staff_login(:'key4', '04BA0000000A', '2468') as ml \gset
select pg_temp.ok((select string_agg(x->>'label', ',' order by x->>'sort') from jsonb_array_elements(:'ml'::jsonb->'roles') x where x->>'value' not like 'role:%') = 'View Only,Supervisor',
                  'a Manager gives View Only and Supervisor, not Manager or Admin');
select pg_temp.ok(station_add_employee(:'key4', '04BA0000000A', '2468', 'New', 'Sup', null, '04BA00004304', p_access => 'supervisor')->>'error' = 'pin_needed', 'a role with station powers needs a PIN');
select station_add_employee(:'key4', '04BA0000000A', '2468', 'New', 'Sup', null, '04BA00004304', p_new_pin => '1234', p_access => 'supervisor') as ns \gset
select pg_temp.ok(:'ns'::jsonb->'employee'->>'role_label' = 'Supervisor', 'a Manager adds a Supervisor at the station');
select pg_temp.ok(station_add_employee(:'key4', '04BA0000000A', '2468', 'New', 'Mgr', null, '04BA00004305', p_new_pin => '1234', p_access => 'admin')->>'error' = 'admin_only', 'but not a Manager');
select pg_temp.ok((station_update_employee(:'key4', '04BA0000000A', '2468', :'agt43', p_active => false)->>'ok')::boolean, 'a Manager deactivates an Agent');
select pg_temp.ok(station_update_employee(:'key4', '04BA0000000A', '2468', :'morgan43', p_access => 'viewer')->>'error' = 'admin_only',
                  'but can''t change an Admin');
select pg_temp.ok(station_update_employee(:'key4', '04BA0000000A', '2468', :'sup43', p_access => '')->>'ok' = 'true', 'and can make a Supervisor an Agent again');
reset role;
select pg_temp.ok((select station_role::text from employees where id = :'sup43') = 'employee' and not exists (select 1 from private.staff_pins where employee_id = :'sup43'),
                  'an Agent''s fob loses the menu and its PIN');
-- Custom role boxes change what the fob does.
insert into custom_roles (org_id, name, perms) values ('00000000-0000-0000-0000-00000000d3e0', 'Ramp 43', '{reports}') returning id as cr43 \gset
update employees set custom_role_id = :'cr43' where id = :'sup43';
select pg_temp.ok((select station_role::text from employees where id = :'sup43') = 'employee', 'a role with no station boxes: badge only');
update custom_roles set perms = '{status}' where id = :'cr43';
select pg_temp.ok((select station_role::text from employees where id = :'sup43') = 'manager', 'give the role a station box: the fob opens the menu');
-- The dashboard can't change roles by writing the table.
insert into auth.users (id, email) values ('43430000-0000-0000-0000-000000000043', 'mgr43@example.com');
insert into org_members (org_id, user_id, role) values ('00000000-0000-0000-0000-00000000d3e0', '43430000-0000-0000-0000-000000000043', 'admin');
insert into member_contracts (org_id, user_id, contract_id) values ('00000000-0000-0000-0000-00000000d3e0', '43430000-0000-0000-0000-000000000043', :'dbw');
set role authenticated;
select set_config('request.jwt.claim.sub', '43430000-0000-0000-0000-000000000043', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$update employees set access_role = 'owner' where employee_number = 'E4301'$$), 'writing a role into the table is refused');
select pg_temp.ok(pg_temp.raises($$update employees set station_role = 'admin' where employee_number = 'E4301'$$), 'so is writing a fob level');
select pg_temp.ok(pg_temp.raises($$insert into employees (org_id, first_name, access_role, contract_id) values ('00000000-0000-0000-0000-00000000d3e0', 'X', 'owner', '$$ || :'dbw' || $$')$$),
                  'or adding someone with a role');
update employees set last_name = 'Edited43' where employee_number = 'E4301';
select pg_temp.ok(exists (select 1 from employees where employee_number = 'E4301' and last_name = 'Edited43'), 'other edits still work');
select pg_temp.ok(set_employee_access(:'agt43', 'supervisor')->>'error' = 'pin_needed', 'from the dashboard too: a fob with powers needs a PIN');
select pg_temp.ok((set_employee_access(:'agt43', 'supervisor', null, null, '5555')->>'ok')::boolean, 'Supervisor with a PIN, no email');
-- Departments and positions
insert into departments (org_id, contract_id, name) values ('00000000-0000-0000-0000-00000000d3e0', :'dbw', 'Cabin'), ('00000000-0000-0000-0000-00000000d3e0', :'dbw', 'Janitorial');
select pg_temp.ok(pg_temp.raises($$insert into departments (org_id, contract_id, name) values ('00000000-0000-0000-0000-00000000d3e0', '$$ || :'ubw' || $$', 'Lav')$$),
                  'a Delta BW Manager can''t add departments to United BW');
insert into employee_positions (org_id, employee_id, title, department_id)
  select '00000000-0000-0000-0000-00000000d3e0', :'agt43', 'Supervisor', id from departments where name in ('Cabin', 'Janitorial');
select pg_temp.ok((select string_agg(p.title || ' - ' || d.name, ', ' order by d.name) from employee_positions p join departments d on d.id = p.department_id
                   where p.employee_id = :'agt43') = 'Supervisor - Cabin, Supervisor - Janitorial', 'two positions: Supervisor for Cabin and for Janitorial');
reset role;
update member_contracts set contract_id = :'ubw' where user_id = '43430000-0000-0000-0000-000000000043';
set role authenticated;
select pg_temp.ok((select count(*) from departments where name = 'Cabin') = 0 and (select count(*) from employee_positions where employee_id = :'agt43') = 0,
                  'United BW doesn''t see Delta BW''s departments or positions');
-- A linked account: the station changes the dashboard role too.
reset role;
update employees set user_id = '43430000-0000-0000-0000-000000000043' where id = :'agt43';
set role anon;
select station_update_employee(:'key4', '04BA0000000B', '1357', :'agt43', p_access => 'viewer') \g /dev/null
reset role;
select pg_temp.ok((select role::text from org_members where user_id = '43430000-0000-0000-0000-000000000043') = 'viewer', 'changing a linked person''s role at the station changes their dashboard role');
update org_members set role = 'supervisor' where user_id = '43430000-0000-0000-0000-000000000043';
select pg_temp.ok((select access_role::text from employees where id = :'agt43') = 'supervisor', 'and the other way round');
delete from employee_positions where employee_id = :'agt43';
delete from departments where org_id = '00000000-0000-0000-0000-00000000d3e0';
delete from employees where employee_number in ('E4301', 'E4302') or badge_uid in ('04BA00004303', '04BA00004304');
delete from custom_roles where id = :'cr43';
delete from org_members where user_id = '43430000-0000-0000-0000-000000000043';

\echo '--- Customers agree to the terms (migration 45)'
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(not (terms_status('00000000-0000-0000-0000-00000000d3e0')->>'needs')::boolean, 'nothing to agree to before we publish terms');
select pg_temp.ok(pg_temp.raises($$select platform_publish_terms('1.0')$$), 'customers can''t publish terms');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((platform_publish_terms('1.0', false, 'First version')->>'ok')::boolean, 'we publish version 1.0');
select pg_temp.ok(platform_publish_terms('1.0')->>'error' = 'version_exists', 'a version number is used once');
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', false) \g /dev/null
select terms_status('00000000-0000-0000-0000-00000000d3e0') as ts \gset
select pg_temp.ok((:'ts'::jsonb->>'needs')::boolean and :'ts'::jsonb->>'required' = '1.0', 'the first version must be agreed to');
reset role;
update org_members set role = 'supervisor' where user_id = 'cccccccc-0000-0000-0000-000000000003';
set role authenticated;
select pg_temp.ok(not (terms_status('00000000-0000-0000-0000-00000000d3e0')->>'can_accept')::boolean, 'a Supervisor can''t agree for the company');
select pg_temp.ok(pg_temp.raises($$select accept_terms('00000000-0000-0000-0000-00000000d3e0', '1.0')$$), '...even by calling it directly');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select set_config('request.headers', '{"x-forwarded-for": "203.0.113.7, 10.0.0.1", "user-agent": "Test browser"}', false) \g /dev/null
select pg_temp.ok((accept_terms('00000000-0000-0000-0000-00000000d3e0', '1.0')->>'ok')::boolean, 'the Admin agrees on behalf of the company');
select pg_temp.ok(not (terms_status('00000000-0000-0000-0000-00000000d3e0')->>'needs')::boolean, 'then nobody is asked again');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_customer_terms('00000000-0000-0000-0000-00000000d3e0') as pt \gset
select pg_temp.ok(:'pt'::jsonb->'history'->0->>'ip' = '203.0.113.7' and :'pt'::jsonb->'accepted'->>'version' = '1.0', 'we see who agreed, to which version, and from where');
select platform_publish_terms('1.1', false, 'Typo fixes') \g /dev/null
select pg_temp.ok(not (platform_customer_terms('00000000-0000-0000-0000-00000000d3e0')->>'needs')::boolean, 'a small change (1.1) doesn''t ask again');
select platform_publish_terms('2.0', true, 'New hardware deposit terms') \g /dev/null
select pg_temp.ok((platform_customer_terms('00000000-0000-0000-0000-00000000d3e0')->>'needs')::boolean, 'a must-agree change (2.0) asks again');
select pg_temp.ok((platform_terms()->>'waiting')::int >= 1 and platform_terms()->'versions'->0->>'version' = '2.0', 'the console lists versions and who''s still to agree');
reset role;
select set_config('request.headers', '', false) \g /dev/null
delete from private.terms_acceptances; delete from private.terms_versions;

\echo '--- Vehicle inspections on phones (migration 46)'
reset role;
insert into checklists (org_id, contract_id, name, items) values ('00000000-0000-0000-0000-00000000d3e0', :'dbw', 'Lav truck 46',
  '[{"id":"tires","text":"Tires"},{"id":"lights","text":"Lights"},{"id":"hose","text":"Hose and valves"}]') returning id as ck46 \gset
insert into equipment (org_id, name, contract_id, checklist_id, barcode, asset_tag) values ('00000000-0000-0000-0000-00000000d3e0', 'Lav truck 46', :'dbw', :'ck46', 'LAV46', '48746')
  returning id as lav46 \gset
insert into employees (org_id, first_name, last_name, employee_number, contract_id) values
  ('00000000-0000-0000-0000-00000000d3e0', 'Phone', 'Fortysix', 'E4601', :'dbw'), ('00000000-0000-0000-0000-00000000d3e0', 'Other', 'Fortysix', 'E4602', :'ubw');
select id as m46 from employees where employee_number = 'E4601' \gset
select id as o46 from employees where employee_number = 'E4602' \gset
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok((set_mobile_pin(:'m46', '4646')->>'ok')::boolean and (set_mobile_pin(:'o46', '1212')->>'ok')::boolean, 'a supervisor sets phone PINs');
select pg_temp.ok(set_mobile_pin(:'m46', '12')->>'error' = 'pin_needed', 'PINs are 4 to 8 digits');
set role anon;
select pg_temp.ok(mobile_sign_in('demo', 'E4601', '0000')->>'error' = 'wrong_pin' and mobile_sign_in('demo', 'NOPE', '4646')->>'error' = 'wrong_pin',
                  'a wrong PIN and an unknown number get the same answer');
select mobile_sign_in('Demo', 'E4601', '4646') as si \gset
select pg_temp.ok((:'si'::jsonb->>'ok')::boolean and length(:'si'::jsonb->>'token') = 64, 'employee # + PIN signs in to the phone app');
select :'si'::jsonb->>'token' as tok \gset
select mobile_home(:'tok') as home \gset
select pg_temp.ok((select count(*) from jsonb_array_elements(:'home'::jsonb->'vehicles') v where v->>'name' = 'Lav truck 46' and jsonb_array_length(v->'checklist'->'items') = 3) = 1,
                  'their vehicles come with the checklist');
select pg_temp.ok((select v->>'asset' from jsonb_array_elements(:'home'::jsonb->'vehicles') v where v->>'name' = 'Lav truck 46') = '48746',
                  'and their asset number, so two with the same name can be told apart (migration 47)');
select pg_temp.ok(mobile_home('nope')->>'error' = 'signed_out', 'a made-up token gets nothing');
select mobile_upload_photo(:'tok', encode('fake jpeg bytes'::bytea, 'base64'), 'image/jpeg') as ph \gset
select :'ph'::jsonb->>'id' as ph46 \gset
select pg_temp.ok((:'ph'::jsonb->>'ok')::boolean, 'a photo uploads from the phone');
select pg_temp.ok(mobile_upload_photo(:'tok', 'aGk=', 'application/pdf')->>'error' = 'not_a_photo', 'only photos');
select pg_temp.ok(mobile_submit_inspection(:'tok', :'lav46', 'pre', '[{"item":"tires","ok":true}]')->>'error' = 'unanswered', 'every item needs an answer');
select pg_temp.ok(mobile_submit_inspection(:'tok', :'lav46', 'pre', '[{"item":"tires","ok":true},{"item":"lights","ok":true},{"item":"hose","ok":false,"note":"Drips"}]')->>'error' = 'photo_needed',
                  'a problem needs a photo');
select pg_temp.ok(mobile_submit_inspection(:'tok', :'lav46', 'pre', ('[{"item":"tires","ok":true},{"item":"lights","ok":true},{"item":"hose","ok":false,"photos":["' || :'ph46' || '"]}]')::jsonb)->>'error' = 'note_needed',
                  'and a note');
select mobile_submit_inspection(:'tok', :'lav46', 'pre',
  ('[{"item":"tires","ok":true},{"item":"lights","ok":true},{"item":"hose","ok":false,"note":"Valve drips","photos":["' || :'ph46' || '"]}]')::jsonb, true, :'ph46', 'Tagged OOS') as ins \gset
select pg_temp.ok((:'ins'::jsonb->>'problems')::int = 1, 'pre-shift saved with one problem');
reset role;
select pg_temp.ok((select status::text from equipment where id = :'lav46') = 'maintenance'
                  and exists (select 1 from equipment_problems where equipment_id = :'lav46' and reason = 'Pre-shift: Hose and valves' and notes = 'Valve drips'
                              and photos = array[:'ph46'::uuid] and cleared_at is null), 'the problem is open with its photo, and the truck is out of service');
-- Someone else's photo can't be attached.
set role anon;
select mobile_sign_in('demo', 'E4602', '1212') as si2 \gset
select pg_temp.ok(mobile_report_problem(:'si2'::jsonb->>'token', :'lav46', null, 'Flat', null, array[:'ph46'::uuid])->>'error' in ('bad_photo', 'unknown_vehicle'),
                  'nobody attaches a photo that isn''t theirs (or reaches a vehicle outside their contract)');
select pg_temp.ok((mobile_report_problem(:'tok', :'lav46', null, 'Mirror cracked', 'Hit by a cart', '{}', false)->>'ok')::boolean, 'report a problem any time');
select pg_temp.ok((select (v->'flags') ? 'out_of_service' and (v->'flags') ? 'open_problems' and (v->>'pre_today')::boolean
                   from jsonb_array_elements(mobile_home(:'tok')->'vehicles') v where v->>'name' = 'Lav truck 46'), 'the phone shows it flagged, with today''s pre-shift');
select pg_temp.ok((mobile_change_pin(:'tok', '4646', '5757')->>'ok')::boolean and mobile_change_pin(:'tok', '0000', '1111')->>'error' = 'wrong_pin', 'change your own PIN');
select pg_temp.ok((mobile_sign_out(:'tok')->>'ok')::boolean and mobile_home(:'tok')->>'error' = 'signed_out', 'sign out ends the session');
select mobile_sign_in('demo', 'E4601', '1') \g /dev/null
select mobile_sign_in('demo', 'E4601', '2') \g /dev/null
select mobile_sign_in('demo', 'E4601', '3') \g /dev/null
select mobile_sign_in('demo', 'E4601', '4') \g /dev/null
select pg_temp.ok(mobile_sign_in('demo', 'E4601', '5')->>'error' = 'pin_locked' and mobile_sign_in('demo', 'E4601', '5757')->>'error' = 'pin_locked', 'five wrong PINs lock it for 15 minutes');
-- Dashboard side
set role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok((get_photo(:'ph46')->>'ok')::boolean and decode(get_photo(:'ph46')->>'data', 'base64') = 'fake jpeg bytes'::bytea, 'the dashboard shows the photo');
select pg_temp.ok((select count(*) from inspections where equipment_id = :'lav46') = 1 and (vehicle_states('00000000-0000-0000-0000-00000000d3e0')->:'lav46'->'flags') ? 'out_of_service',
                  'inspections and vehicle flags on the dashboard');
select pg_temp.ok(:'m46'::uuid in (select mobile_pin_holders('00000000-0000-0000-0000-00000000d3e0')), 'it knows who has a phone PIN');
reset role;
insert into auth.users (id, email) values ('46460000-0000-0000-0000-000000000046', 'ubw46@example.com');
insert into org_members (org_id, user_id, role) values ('00000000-0000-0000-0000-00000000d3e0', '46460000-0000-0000-0000-000000000046', 'admin');
insert into member_contracts (org_id, user_id, contract_id) values ('00000000-0000-0000-0000-00000000d3e0', '46460000-0000-0000-0000-000000000046', :'ubw');
set role authenticated;
select set_config('request.jwt.claim.sub', '46460000-0000-0000-0000-000000000046', false) \g /dev/null
select pg_temp.ok(pg_temp.raises($$select get_photo('$$ || :'ph46' || $$')$$) and (select count(*) from inspections where equipment_id = :'lav46') = 0,
                  'United BW doesn''t see Delta BW''s inspections or photos');
reset role;
update private.photos set created_at = now() - interval '91 days' where id = :'ph46';
select private.purge_photos() as purged \gset
select pg_temp.ok(:purged >= 1 and not exists (select 1 from private.photos where id = :'ph46') and exists (select 1 from inspections where equipment_id = :'lav46'),
                  'photos go after 90 days; the inspection stays');
delete from org_members where user_id = '46460000-0000-0000-0000-000000000046';
delete from equipment where id = :'lav46';
delete from checklists where id = :'ck46';
delete from employees where employee_number in ('E4601', 'E4602');

\echo '--- Accounts under a company (migration 51)'
reset role;
update stations set contract_id = :'dbw' where name = 'Equipment Room 02';
select pg_temp.ok((station_config(:'key4')->>'ok')::boolean, 'the Delta BW station works before it has an account');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select platform_save_account(:'dbw', '{"status": "trial", "trial_days": 14, "contact_email": "Lead@DeltaBW.example", "plan": "pilot"}') as acc \gset
select pg_temp.ok((:'acc'::jsonb->>'ok')::boolean and :'acc'::jsonb->'account'->>'contact_email' = 'lead@deltabw.example'
                  and (:'acc'::jsonb->'account'->>'trial_ends_at')::timestamptz > now() + interval '13 days', 'Delta BW becomes its own account on a 14-day trial');
select pg_temp.ok(jsonb_array_length(platform_accounts('00000000-0000-0000-0000-00000000d3e0')) = 1
                  and platform_accounts(null)->0->>'name' = 'Delta BW' and (platform_accounts(null)->0->>'stations')::int >= 1, 'the console lists the account with its stations');
select pg_temp.ok((platform_save_account(:'dbw', '{"status": "paused"}')->>'ok')::boolean, 'pause just Delta BW');
reset role;
select pg_temp.ok(station_config(:'key4')->>'error' = 'account_paused', 'Delta BW''s station stops (and says the account is paused)');
select pg_temp.ok(private.account_open(:'ubw') and private.account_open(null), 'stations outside Delta BW keep working');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((platform_save_account(:'dbw', '{"status": "trial", "trial_ends_at": "2020-01-01T00:00:00Z"}')->>'ok')::boolean, 'back on trial, but the trial ended long ago');
reset role;
select private.account_trials() as at1 \gset
select pg_temp.ok(:at1 >= 1 and (select status from private.contract_accounts where contract_id = :'dbw') = 'paused'
                  and (select paused_reason from private.contract_accounts where contract_id = :'dbw') = 'trial_ended'
                  and exists (select 1 from private.email_batches where to_email = 'lead@deltabw.example' and subject = 'Your Sonoran Point trial has ended'),
                  'an ended trial pauses the account and emails its contact');
update private.contract_accounts set status = 'trial', trial_ends_at = now() + interval '2 days' where contract_id = :'dbw';
select private.account_trials() as at2 \gset
select private.account_trials() as at3 \gset
select pg_temp.ok(:at2 >= 1 and :at3 = 0 and exists (select 1 from private.email_batches where to_email = 'lead@deltabw.example' and subject like 'Your Sonoran Point trial ends%'),
                  'a trial ending soon sends one reminder');
select pg_temp.ok((station_config(:'key4')->>'ok')::boolean, 'on trial again, the station works');
insert into auth.users (id, email) values ('51510000-0000-0000-0000-000000000051', 'ubw51@example.com');
insert into org_members (org_id, user_id, role) values ('00000000-0000-0000-0000-00000000d3e0', '51510000-0000-0000-0000-000000000051', 'admin');
insert into member_contracts (org_id, user_id, contract_id) values ('00000000-0000-0000-0000-00000000d3e0', '51510000-0000-0000-0000-000000000051', :'ubw');
set role authenticated;
select set_config('request.jwt.claim.sub', '51510000-0000-0000-0000-000000000051', false) \g /dev/null
select pg_temp.ok(jsonb_array_length(my_accounts('00000000-0000-0000-0000-00000000d3e0')) = 0, 'United BW''s lead doesn''t see Delta BW''s account');
select pg_temp.ok(pg_temp.raises($$select platform_accounts(null)$$), 'customers can''t read the console list');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', false) \g /dev/null
select pg_temp.ok(my_accounts('00000000-0000-0000-0000-00000000d3e0')->0->>'status' = 'trial', 'a whole-company admin sees the account''s trial');
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
reset role;
select station_add_master_card(:'key4', '04BA0000000B', '1357', '04AD00000051', '5151') as m51 \gset
select pg_temp.ok((:'m51'::jsonb->'card'->>'contract_id')::uuid = :'dbw' and :'m51'::jsonb->'card'->>'label' like 'Delta BW master card%',
                  'a spare master card made at a Delta BW station belongs to Delta BW');
select private.make_master_card('00000000-0000-0000-0000-00000000d3e0', :'dbw', null, '04AD00000052', '5252')->'card'->>'id' as m52 \gset
select pg_temp.ok((select contract_id from employees where id = :'m52') = :'dbw',
                  'master cards can be made for one account');
set role authenticated;
select set_config('request.jwt.claim.sub', '99999999-0000-0000-0000-000000000009', false) \g /dev/null
select pg_temp.ok((platform_remove_account(:'dbw')->>'ok')::boolean, 'the account can go back under the company');
reset role;
delete from org_members where user_id = '51510000-0000-0000-0000-000000000051';
update stations set contract_id = null where name = 'Equipment Room 02';

\echo '--- Deleting a company removes all its data'
delete from organizations where slug = 'demo';
select pg_temp.ok((select count(*) from equipment) = 0 and (select count(*) from transactions) = 0, 'company delete cascades cleanly');
\echo 'ALL TESTS PASSED'
