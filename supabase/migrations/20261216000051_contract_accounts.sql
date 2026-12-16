-- Migration 51: accounts under a company.
-- A big company (Prospect Airport Services) stays the customer at the top, but each of its contracts can be its own account
-- (Delta BW first): its own status, plan, trial, billing contact and notes. Pausing an account, or its trial running out,
-- stops only the stations in that contract and everything under it. The company's own status still covers everything.
-- Kept in private (customers see their account's status and trial through my_accounts, never the plan or notes).
-- Sharing, visitor passes and loans between the company's contracts keep working: it's still one company.

create table if not exists private.contract_accounts (
  contract_id        uuid primary key references public.contracts(id) on delete cascade,
  org_id             uuid not null references public.organizations(id) on delete cascade,
  status             public.account_status not null default 'trial',
  plan               text not null default 'standard' check (length(plan) between 1 and 40),
  trial_ends_at      timestamptz,
  pause_at_trial_end boolean not null default true,
  paused_reason      text,
  contact_name       text check (char_length(contact_name) <= 80),
  contact_email      text check (char_length(contact_email) <= 200),
  contact_phone      text check (char_length(contact_phone) <= 40),
  notes              text check (char_length(notes) <= 4000),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create index if not exists contract_accounts_org on private.contract_accounts (org_id);
create table if not exists private.account_trial_reminders (
  contract_id   uuid not null references public.contracts(id) on delete cascade,
  trial_ends_at timestamptz not null,
  sent_at       timestamptz not null default now(),
  primary key (contract_id, trial_ends_at)
);
revoke all on private.contract_accounts, private.account_trial_reminders from public, anon, authenticated;

-- Leaving 'paused' forgets why (same as organizations, migration 32).
create or replace function private.account_pause_reason()
returns trigger language plpgsql as $$
begin
  if new.status <> 'paused' then new.paused_reason := null;
  elsif tg_op = 'UPDATE' and old.status <> 'paused' and new.paused_reason is not distinct from old.paused_reason then new.paused_reason := null;
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists account_pause_reason on private.contract_accounts;
create trigger account_pause_reason before insert or update on private.contract_accounts
  for each row execute function private.account_pause_reason();

-- The account a contract belongs to: itself or the nearest group above it that is an account. Null = billed with the company.
create or replace function private.account_for(p_contract uuid)
returns private.contract_accounts language sql stable security definer set search_path = public as $$
  select a.* from unnest(private.contract_path(p_contract)) with ordinality p(id, n)
  join private.contract_accounts a on a.contract_id = p.id
  order by p.n desc limit 1
$$;

create or replace function private.account_open(p_contract uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_contract is null or coalesce((private.account_for(p_contract)).status in ('trial', 'active'), true)
$$;

-- Stations: the company must be open (migration 5) and so must the station's account.
create or replace function private.station_from_key(p_device_key text)
returns public.stations
language sql stable security definer set search_path = public as $$
  select s.* from public.stations s
  join private.station_keys k on k.station_id = s.id
  join public.organizations o on o.id = s.org_id
  where k.device_key_hash = private.sha256_hex(p_device_key)
    and s.activated_at is not null
    and s.revoked_at is null
    and o.status in ('trial', 'active')
    and private.account_open(s.contract_id)
$$;

create or replace function private.station_denied(p_device_key text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_status public.account_status; v_contract uuid;
begin
  select o.status, s.contract_id into v_status, v_contract from public.stations s
  join private.station_keys k on k.station_id = s.id
  join public.organizations o on o.id = s.org_id
  where k.device_key_hash = private.sha256_hex(p_device_key) and s.activated_at is not null and s.revoked_at is null;
  if v_status in ('paused', 'cancelled') or (v_status is not null and not private.account_open(v_contract)) then
    return jsonb_build_object('ok', false, 'error', 'account_paused');
  end if;
  return jsonb_build_object('ok', false, 'error', 'station_not_authorized');
end $$;

-- Who can see an account on the dashboard: everyone whose scope covers it (whole-company people included).
create or replace function private.account_people(p_org uuid, p_contract uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('email', u.email, 'role', m.role, 'whole_company', private.scope_of(p_org, m.user_id) is null)
           order by (private.scope_of(p_org, m.user_id) is null) desc, u.email), '[]'::jsonb)
  from public.org_members m join auth.users u on u.id = m.user_id
  where m.org_id = p_org and (private.scope_of(p_org, m.user_id) is null or p_contract = any (private.scope_of(p_org, m.user_id)))
$$;

-- Who hears about an account's trial: its contact email, plus Admins and Managers whose scope covers it.
create or replace function private.account_recipients(p_contract uuid)
returns text[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct lower(x)), '{}') from (
    select u.email x from public.contracts c join public.org_members m on m.org_id = c.org_id join auth.users u on u.id = m.user_id
     where c.id = p_contract and m.role in ('owner', 'admin')
       and (private.scope_of(c.org_id, m.user_id) is null or c.id = any (private.scope_of(c.org_id, m.user_id)))
    union select a.contact_email from private.contract_accounts a where a.contract_id = p_contract) t
  where coalesce(x, '') like '%@%'
$$;

-- Console -------------------------------------------------------------------------------------------------------------
create or replace function public.platform_accounts(p_org uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform private.require_operator();
  return coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x.org_name, x.name) from (
    select a.contract_id as id, a.org_id, o.name as org_name, c.name, c.parent_id,
           (select string_agg(c2.name, ' › ' order by p.n) from unnest(private.contract_path(a.contract_id)) with ordinality p(id, n)
              join public.contracts c2 on c2.id = p.id) as path, a.status, a.plan, a.trial_ends_at, a.pause_at_trial_end,
           a.paused_reason, a.contact_name, a.contact_email, a.contact_phone, a.notes, a.created_at,
           (select count(*) from public.stations s where s.org_id = a.org_id and s.revoked_at is null and s.contract_id = any (private.contract_subtree(a.contract_id))) as stations,
           (select count(*) from public.stations s where s.org_id = a.org_id and s.revoked_at is null and s.activated_at is not null
              and s.last_seen_at > now() - interval '5 minutes' and s.contract_id = any (private.contract_subtree(a.contract_id))) as stations_online,
           (select count(*) from public.employees e where e.org_id = a.org_id and e.active and not e.is_guest and not e.is_master_card
              and e.contract_id = any (private.contract_subtree(a.contract_id))) as employees,
           (select count(*) from public.equipment q where q.org_id = a.org_id and q.status <> 'retired' and q.contract_id = any (private.contract_subtree(a.contract_id))) as equipment,
           (select count(*) from public.transactions t where t.org_id = a.org_id and t.occurred_at > now() - interval '7 days'
              and t.station_contract_id = any (private.contract_subtree(a.contract_id))) as taps_7d,
           (select max(t.occurred_at) from public.transactions t where t.org_id = a.org_id and t.station_contract_id = any (private.contract_subtree(a.contract_id))) as last_tap_at,
           (select count(*) from public.employees e where e.org_id = a.org_id and e.active and e.is_master_card
              and (e.contract_id is null or e.contract_id = any (private.contract_subtree(a.contract_id)))) as master_cards,
           private.account_people(a.org_id, a.contract_id) as people
    from private.contract_accounts a join public.contracts c on c.id = a.contract_id join public.organizations o on o.id = a.org_id
    where p_org is null or a.org_id = p_org) x), '[]'::jsonb);
end $$;

-- A contract and everything under it.
create or replace function private.contract_subtree(p_contract uuid)
returns uuid[] language sql stable security definer set search_path = public as $$
  with recursive down(id, depth) as (
    select p_contract, 0
    union all
    select c.id, d.depth + 1 from public.contracts c join down d on c.parent_id = d.id where d.depth < 50)
  select coalesce(array_agg(id), '{}') from down
$$;

-- Make a contract an account, or change one. p: status, plan, trial_days | trial_ends_at, pause_at_trial_end, contact_*, notes.
create or replace function public.platform_save_account(p_contract uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.contracts; a private.contract_accounts; v_new boolean; v_status public.account_status;
begin
  perform private.require_operator();
  select * into c from public.contracts where id = p_contract;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if p ? 'contact_email' and coalesce(p->>'contact_email', '') <> '' and p->>'contact_email' !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    return jsonb_build_object('ok', false, 'error', 'bad_email'); end if;
  select * into a from private.contract_accounts where contract_id = p_contract for update;
  v_new := not found;
  v_status := coalesce((p->>'status')::public.account_status, a.status, 'trial');
  if v_new then
    insert into private.contract_accounts (contract_id, org_id, status, plan, trial_ends_at, pause_at_trial_end, contact_name, contact_email, contact_phone, notes)
    values (c.id, c.org_id, v_status, coalesce(nullif(p->>'plan', ''), 'standard'),
      case when p ? 'trial_ends_at' then nullif(p->>'trial_ends_at', '')::timestamptz
           when v_status = 'trial' then now() + make_interval(days => coalesce((p->>'trial_days')::int, 30)) end,
      coalesce((p->>'pause_at_trial_end')::boolean, true), nullif(btrim(p->>'contact_name'), ''), nullif(lower(btrim(p->>'contact_email')), ''),
      nullif(btrim(p->>'contact_phone'), ''), nullif(p->>'notes', ''))
    returning * into a;
    perform private.plog(c.org_id, 'account added', jsonb_build_object('text', c.name || ' (' || a.status || ')'));
  else
    update private.contract_accounts set
      status = v_status,
      plan = case when p ? 'plan' then coalesce(nullif(p->>'plan', ''), plan) else plan end,
      trial_ends_at = case when p ? 'trial_ends_at' then nullif(p->>'trial_ends_at', '')::timestamptz
                           when p ? 'trial_days' then now() + make_interval(days => (p->>'trial_days')::int) else trial_ends_at end,
      pause_at_trial_end = coalesce((p->>'pause_at_trial_end')::boolean, pause_at_trial_end),
      contact_name = case when p ? 'contact_name' then nullif(btrim(p->>'contact_name'), '') else contact_name end,
      contact_email = case when p ? 'contact_email' then nullif(lower(btrim(p->>'contact_email')), '') else contact_email end,
      contact_phone = case when p ? 'contact_phone' then nullif(btrim(p->>'contact_phone'), '') else contact_phone end,
      notes = case when p ? 'notes' then nullif(p->>'notes', '') else notes end
    where contract_id = p_contract returning * into a;
    perform private.plog(c.org_id, 'account updated', jsonb_build_object('text', c.name || ' (' || a.status || ')'));
  end if;
  return jsonb_build_object('ok', true, 'account', row_to_json(a)::jsonb);
end $$;

-- Stop billing a contract on its own: it goes back under the company (or the account above it).
create or replace function public.platform_remove_account(p_contract uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a private.contract_accounts;
begin
  perform private.require_operator();
  delete from private.contract_accounts where contract_id = p_contract returning * into a;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  perform private.plog(a.org_id, 'account removed', jsonb_build_object('text', (select name from public.contracts where id = p_contract)));
  return jsonb_build_object('ok', true);
end $$;

-- Dashboard: the accounts a signed-in person can see, for the "trial ends soon" / "paused" note.
create or replace function public.my_accounts(p_org uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('contract_id', a.contract_id, 'name', c.name, 'status', a.status, 'trial_ends_at', a.trial_ends_at,
           'pause_at_trial_end', a.pause_at_trial_end, 'paused_reason', a.paused_reason) order by c.name), '[]'::jsonb)
  from private.contract_accounts a join public.contracts c on c.id = a.contract_id
  where a.org_id = p_org and private.has_org_role(p_org) and private.sees(p_org, auth.uid(), a.contract_id)
$$;

-- Trials per account: a reminder 3 days before (once per end date) and a pause 1 day after, like the company ones.
create or replace function private.account_trials()
returns int language plpgsql security definer set search_path = public as $$
declare a record; v_to text[]; v_reply text; v_ops text[]; v_app text; v_console text; v_day text; v_left int; v_when text; e text; n int := 0;
begin
  select value into v_app from private.app_settings where key = 'app_url';
  select value into v_console from private.app_settings where key = 'console_url';
  select string_agg(u.email, ', ' order by po.created_at) into v_reply
  from private.platform_operators po join auth.users u on u.id = po.user_id where coalesce(u.email, '') like '%@%' and po.role = 'owner';
  select array_agg(u.email order by po.created_at) into v_ops
  from private.platform_operators po join auth.users u on u.id = po.user_id where coalesce(u.email, '') like '%@%';

  -- Ended: pause.
  for a in
    update private.contract_accounts g set status = 'paused', paused_reason = 'trial_ended'
    where g.status = 'trial' and g.pause_at_trial_end and g.trial_ends_at is not null and g.trial_ends_at + interval '1 day' <= now()
    returning g.*, (select name from public.contracts where id = g.contract_id) as cname, (select timezone from public.organizations where id = g.org_id) as tz
  loop
    v_to := private.account_recipients(a.contract_id);
    v_day := to_char(a.trial_ends_at at time zone a.tz, 'FMDay, FMMonth FMDD');
    foreach e in array v_to loop
      insert into private.email_batches (org_id, to_email, reply_to, subject, html, body_text)
      values (a.org_id, e, v_reply, 'Your Sonoran Point trial has ended',
        private.email_html(a.cname, 'Your trial has ended',
          format('<p style="margin:0 0 12px">The Sonoran Point trial for %s ended on <b>%s</b>, so its stations are paused and aren''t recording taps.</p>'
              || '<p style="margin:0 0 12px">Everything recorded so far is still in your dashboard.</p>'
              || '<p style="margin:0">To keep going, just reply to this email and we''ll turn your stations back on.</p>', private.html_esc(a.cname), private.html_esc(v_day)),
          v_app || '/' || private.dash_link(a.org_id, 'overview'), 'Open the dashboard',
          'You get this email because you look after ' || a.cname || ' on Sonoran Point.'),
        a.cname || E'\nYour trial has ended\n\nThe Sonoran Point trial for ' || a.cname || ' ended on ' || v_day
          || E', so its stations are paused.\nEverything recorded so far is still in your dashboard.\nTo keep going, just reply to this email.\n\n'
          || v_app || '/' || private.dash_link(a.org_id, 'overview'));
    end loop;
    foreach e in array coalesce(v_ops, '{}') loop
      insert into private.email_batches (org_id, to_email, subject, html, body_text)
      values (a.org_id, e, 'Trial ended: ' || a.cname || ' is paused',
        private.email_html(a.cname, 'Trial ended, stations paused',
          format('<p style="margin:0 0 12px">%s''s trial ended on <b>%s</b>, so its stations stopped recording. Other accounts in the company carry on.</p><p style="margin:0">%s</p>',
            private.html_esc(a.cname), private.html_esc(v_day),
            case when cardinality(v_to) = 0 then 'Nobody there has an email address, so they weren''t told. Reach out yourself.'
                 else 'We emailed ' || private.html_esc(array_to_string(v_to, ', ')) || '. Their replies come to you.' end),
          v_console || '/#account/' || a.contract_id, 'Open the account', 'Set it to active, or extend the trial, to turn its stations back on.'),
        a.cname || '''s trial ended on ' || v_day || E', so its stations are paused.\n\n' || v_console || '/#account/' || a.contract_id);
    end loop;
    insert into private.platform_log (operator, org_id, action, details)
    values (null, a.org_id, 'account trial ended: paused', jsonb_build_object('text', a.cname || case when cardinality(v_to) = 0 then '. No one to email' else '. Emailed ' || array_to_string(v_to, ', ') end));
    n := n + 1;
  end loop;

  -- Ending within 3 days: remind once per end date.
  for a in
    select g.*, c.name as cname, o.timezone as tz from private.contract_accounts g
    join public.contracts c on c.id = g.contract_id join public.organizations o on o.id = g.org_id
    where g.status = 'trial' and g.trial_ends_at > now() and g.trial_ends_at <= now() + interval '3 days'
      and not exists (select 1 from private.account_trial_reminders r where r.contract_id = g.contract_id and r.trial_ends_at = g.trial_ends_at)
  loop
    v_to := private.account_recipients(a.contract_id);
    v_day := to_char(a.trial_ends_at at time zone a.tz, 'FMDay, FMMonth FMDD');
    v_left := (a.trial_ends_at at time zone a.tz)::date - (now() at time zone a.tz)::date;
    v_when := case when v_left <= 0 then 'today' when v_left = 1 then 'tomorrow' else 'in ' || v_left || ' days' end;
    foreach e in array v_to loop
      insert into private.email_batches (org_id, to_email, reply_to, subject, html, body_text)
      values (a.org_id, e, v_reply, 'Your Sonoran Point trial ends ' || v_when,
        private.email_html(a.cname, 'Your trial ends ' || v_when,
          format('<p style="margin:0 0 12px">The Sonoran Point trial for %s ends on <b>%s</b>.</p>%s<p style="margin:0">To keep using it after that, just reply to this email.</p>',
            private.html_esc(a.cname), private.html_esc(v_day),
            case when a.pause_at_trial_end then '<p style="margin:0 0 12px">If it isn''t extended, its stations pause the day after and stop recording taps.</p>' else '' end),
          v_app || '/' || private.dash_link(a.org_id, 'overview'), 'Open the dashboard',
          'You get this email because you look after ' || a.cname || ' on Sonoran Point.'),
        a.cname || E'\nYour trial ends ' || v_when || E'\n\nThe Sonoran Point trial for ' || a.cname || ' ends on ' || v_day || E'.\nTo keep using it after that, just reply to this email.\n\n'
          || v_app || '/' || private.dash_link(a.org_id, 'overview'));
    end loop;
    foreach e in array coalesce(v_ops, '{}') loop
      insert into private.email_batches (org_id, to_email, subject, html, body_text)
      values (a.org_id, e, 'Trial ends ' || v_when || ': ' || a.cname,
        private.email_html(a.cname, 'Trial ends ' || v_when, format('<p style="margin:0">%s''s trial ends on <b>%s</b>.</p>', private.html_esc(a.cname), private.html_esc(v_day)),
          v_console || '/#account/' || a.contract_id, 'Open the account', 'A copy of the reminder we sent them.'),
        a.cname || '''s trial ends on ' || v_day || E'.\n\n' || v_console || '/#account/' || a.contract_id);
    end loop;
    insert into private.account_trial_reminders (contract_id, trial_ends_at) values (a.contract_id, a.trial_ends_at);
    n := n + 1;
  end loop;
  return n;
end $$;

revoke execute on function private.account_for(uuid), private.account_open(uuid), private.account_people(uuid, uuid), private.account_recipients(uuid),
  private.contract_subtree(uuid), private.account_trials() from public, anon, authenticated;
revoke execute on function public.platform_accounts(uuid), public.platform_save_account(uuid, jsonb), public.platform_remove_account(uuid), public.my_accounts(uuid) from public, anon;
grant execute on function public.platform_accounts(uuid), public.platform_save_account(uuid, jsonb), public.platform_remove_account(uuid), public.my_accounts(uuid) to authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $q$select cron.schedule('account-trials', '* * * * *', 'select private.account_trials()')$q$;
  else
    raise notice 'pg_cron not available: call private.account_trials() every minute another way';
  end if;
end $$;

-- Master cards belong to an account: a spare made at a station gets the station's contract (its account), not the whole company.
-- (Same as migration 50 otherwise; a station with no contract still uses the Admin's own contract.)
create or replace function public.station_add_master_card(p_device_key text, p_badge_uid text, p_pin text, p_new_uid text, p_new_pin text, p_label text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare ss jsonb; m public.employees; s public.stations; acc private.contract_accounts; v_label text := nullif(btrim(coalesce(p_label, '')), ''); v_n int;
begin
  ss := private.staff_with(p_device_key, p_badge_uid, p_pin, 'stations');
  if not (ss->>'ok')::boolean then return ss; end if;
  select * into m from public.employees where id = (ss->'staff'->>'id')::uuid;
  s := private.station_from_key(p_device_key);
  if v_label is null and s.contract_id is not null then
    acc := private.account_for(s.contract_id);
    if acc.contract_id is not null then
      select count(*) + 1 into v_n from public.employees e where e.org_id = m.org_id and e.is_master_card
        and e.contract_id = any (private.contract_subtree(acc.contract_id));
      v_label := (select name from public.contracts where id = acc.contract_id) || ' master card ' || v_n;
    end if;
  end if;
  return private.make_master_card(m.org_id, coalesce(s.contract_id, m.contract_id), v_label, p_new_uid, p_new_pin);
end $$;
