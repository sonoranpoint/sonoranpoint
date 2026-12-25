# Sonoran Point — notes for Claude

White-label NFC equipment checkout. Owner: Dez (Sonoran Point Technologies). Pilot: PHX Terminal 3.
See README.md for the full product description.

## Layout
- `dashboard/dashboard.html` — customer dashboard, app.sonoranpoint.com (single file, demo + live modes)
- `platform/console.html` — operator console, console.sonoranpoint.com (customers, stations, hardware, team, activity)
- `station/station.html` — the kiosk screen on each Pi; `station/pi/` — PN532 reader service, Wi-Fi helper
- `supabase/migrations/` — database, applied in filename order; `supabase/tests/smoke_test.sql` — DB tests
- `brand/` — logos (`source-logo.png` is the official logo; `logo.png`/`logo@2x.png` are made from it; `logo-light*.png` are the same with the navy SONORAN/TECHNOLOGIES lettering made white, for dark backgrounds — no SVG), icons, `sp-theme.css` (injected between `SP-THEME:start/end` in dashboard + console)
- `site/` — sonoranpoint.com (home, help, try): pitched broadly as asset checkout/tracking, not airport-only. The build adds demo
  copies of the station and dashboard under `try/` (no console: customers never see it). `window.SP_DEMO` forces demo data and
  swaps in a neutral company (Northwind Logistics, departments); `window.SP_TRY` starts the station set up. No real names or emails there.
  The home page's company tree mirrors the demo's departments and stations. Light/dark switch: `site/theme.js` (data-theme, saved as
  `sp.theme`, the dashboard's key; nothing saved = follow the device).
  Contact form: `site/contact/` posts to `public.submit_contact` (migration 27; anon, honeypot + hourly limits), saved in
  `private.contact_requests` and emailed to every operator with reply-to = sender. The try station clears its own storage on every visit.
  `site/security/` explains how data is protected (keep it true when security changes); `/.well-known/security.txt` (expires 2027-11-11).
- `deploy/build.py` — builds `deploy/dist/{app,console,station,site}`; `deploy/email-templates/` — Supabase auth emails
- `mobile/mobile.html` — the phone app, called POI in all copy (vehicle inspections); company code = the org's short ID (slug), app.sonoranpoint.com/m/ (demo built in; `?demo`, file://, `SP_DEMO`)
- `tests/run.sh` — runs everything; `tests/ui/` — jsdom screen tests
- `ROADMAP.md` — the to-do list (planned modules and open questions)

## How changes ship
- Push to `main` → GitHub Actions runs `tests/run.sh db`, `ui` and `live` (PostgREST downloaded in CI), then deploys app + console to Cloudflare Pages
  (projects `sonoranpoint-app`, `sonoranpoint-console`, `sonoranpoint-site`).
- Database changes are NOT automatic. Add a new migration file (never edit one already run on the live
  project), then tell Dez to run it in the Supabase SQL editor. Migrations 1–50 have been run (49 and 50 confirmed 2026-12-16; 
  ask if unsure). Alert emails are live (Resend key in Vault, first send
  confirmed 2026-10-20).
- Station changes reach the Pis by themselves: every deploy publishes `app.sonoranpoint.com/station-release/latest.json` + a zip
  (version = `VERSION` in station.html + a content hash, so only station changes count). `station/pi/station_updater.py` on each
  Pi serves the app at http://localhost/, downloads/verifies/stages new versions, and the page switches when idle
  (`updater` in station.html; rollback if the page doesn't POST /update/ok within 5 min). Pis set up before the updater was
  installed still need the folder copied by hand once.
- Signed releases: `deploy/build.py` signs latest.json (Ed25519 over `release_message`, field `sig`) with the `STATION_SIGNING_KEY`
  GitHub secret (PEM, via openssl). The public half is `station/pi/release_key.pub` (installed on Pis at /opt/sp-station/release_key.pub);
  with it present the updater refuses unsigned/badly signed releases, and CI fails if the secret is missing or doesn't match.
- First real station built and working (2026-12-11: Pi + PN532 over I2C + I2S amp; installer ran on current Pi OS, which needed gpiod and
  quiet raspi-config calls). Pin map in `station/pi/README.md`. 10" Touch Display 2 fitted and working (2026-12-24: landscape, boot logo, no-desktop session confirmed by Dez). New Pis: `station/pi/install.sh`, published by
  the build as `app.sonoranpoint.com/station-release/install.zip` (app + updater + key, Wi-Fi helper, NFC service, kiosk autostart via
  labwc `station-kiosk` with `--autoplay-policy=no-user-gesture-required`, no screen blanking, unattended-upgrades). Rerun it to update the Pi programs.
- Sounds (`beep`): on unless `S.saved.sound === false`; Admin menu › Station "Sounds" row (Test plays ok/ret/bad even when off, Turn off/on).
  The test bench `#sound` switch mirrors it.
- Screen saver (station): after `SAVER_MS` (10 min; `S.saverAfter` overrides in tests) on the waiting screen, `#saver` covers it with a
  dark screen: logo/name + time, moved every 30 s (`saverTick`, `renderSaver`). Any touch wakes it (`wake`); `handleTag` wakes and carries on.
- `catLabel(category, name)` leaves out the category line on item screens when the name already starts with it (Battery / Battery 01).
- Station 2.0 (VERSION station-2.0.0; mockups in the Design canvas "Station 2.0"): dark screen (`--screen` #0e1622, `SCREEN` in JS; text on tints
  uses `--ok-ink`/`--ret-ink`/`--warn-ink`/`--bad-ink`). `uiColor` now LIGHTENS the main color to 3:1 on the dark screen; `darkBar` keeps the old
  darkening for the top bar that carries only a light logo (console mirrors: `stUi`, `stDarkBar`, `ST_SCREEN`, preview `.pv-reader`).
  Waiting screen `.idle2`: centered "Tap your badge" + an arrow at the reader (`readerAt()`, `S.saved.readerAt` below/left/right/above/off,
  Admin menu › Station › Reader "Move it" = act `readerNext`). After each tap in a session `flash(res)` (from `replaceResult`) shows `#flash` over
  the screen: ok green / warn amber / bad red, `FLASH_MS` 1.8 s, bad 4 s, a touch closes it (`endFlash`; cleared on start/end of a visit).
  Returns (kind "in") never flash (Dez, 2026-12-25): they only join the list; Done or the timer -> (problems question if the company has
  reasons) -> green summary (`good: true` always) listing what was brought back.
  Admin menu tiles via `tilesHtml([...])` (up to 6 in 3 columns, 7+ in 4, the last tile spans any gap so it always fits one screen) of
  `tileHtml(act, title, sub, icon, tint, primary)` + `TILE_ICO`. Tests: station17.
  Touch scrolling: lists (`.fit`, `touch-action: pan-y`) scroll with a finger; `install.sh` ties touch to the DSI screen with
  `mouseEmulation="no"` so the browser gets real touches. Fallback in the page for touches that arrive as mouse presses: drag to scroll
  (`scrollerOf`, `DRAG_PX` 10; the click ending a drag is swallowed). Scrolling keeps a visit / the Admin menu open (session.last, staff.at).
- Problem reasons at the station: every reason opens a text box with the on-screen keyboard (`noteKbHtml(v, label, required)`); words are
  optional, but required for "Other" (any reason whose label starts with Other, `isOther`). Keyboard: (`noteKbHtml`,
  `noteType` = sentence case, 200 chars, keys `data-nk`) in both Report a problem (`s.report.step = "note"`, full width, session bar hidden) and
  the after-returns question (`S.check.step = "note"`, `c.notes`). Sent as `p_notes` to `station_report_problem` (no migration); 60 s timeout
  while typing (`NOTE_MS`, `sessMs()`/`checkMs()`). Tests: station18.
- Boot screen: `station/pi/splash/` (Plymouth script theme `sonoranpoint` + logo turned 0/90/180/270), shipped in install.zip only
  (`deploy/build.py` `splash`), installed by install.sh step "Boot screen" (config.txt `disable_splash=1`, quiet cmdline, console on tty3,
  `plymouth-set-default-theme -R`). Logo turn follows the Screen step's ROT (PIL rotate(90) = counter-clockwise for transform 90; checked
  on the first unit 2026-12-24). SP_SPLASH=off skips it.
  The Pi boots into its own session `sp-station` (lightdm autologin-session; `labwc -C /etc/sp-station/labwc`, autostart = rotate +
  `swaybg` boot logo + station-kiosk), so the Pi desktop never shows. `SP_DESKTOP=on` restores the normal desktop session.

## Contracts
- A company's work is split into contracts (customer's own word: `terminology.contract`), a tree in `public.contracts`.
  Stations, employees, equipment and shifts have `contract_id` (null = whole company). Two contracts share when one
  is inside the other or the group they meet in has `share_children` (top level: `settings.share_contracts`).
  `station_tap` enforces it; the sync cache carries `reach` so stations enforce it offline too.
- Loans (`equipment_loans`, migration 16): an item lent to another contract is usable there until tapped back at an owner station.
- Who sees what (migration 33, replacing 17's rules): in a company with contracts, everyone but its whole-company Admins (role owner, no contracts) sees only
  their `member_contracts` and everything under them — not the groups above, not things with no contract; no contracts = nothing.
  Companies without contracts: everyone sees all. Enforced in RLS (`private.scope_of`/`sees`/`can_see`, `can_see_txn`, `can_see_tap`) and
  in every dashboard function; alert emails follow it. The dashboard's "Show" switcher (`S.view`, `wrapViews`) filters further on screen only.
- Setup is Sonoran Point's (migration 33): `save_contract`/`delete_contract` and the sharing switches (`platform_contract_settings`;
  a trigger keeps customers from changing `settings.share_contracts`/`move_on_return`) are operator-only; customers get `ask_us` and
  send `request_contract_change` (a support request, source 'dashboard', in console Requests). Console: "Contracts and leads" panel
  (`contractsPanel(c, true)`, `ctForm`) and "Their team" (`teamPanel`: invite any role with contracts, change role/contracts, remove).
  A lead = a Manager limited to contracts (can be several). Leads (`private.my_scope` not null) only invite/change/remove people inside
  their branch (`private.in_my_branch`, `contracts_problem`), invites carry `org_invites.contracts`, and they can't change company-wide
  things (`private.unscoped`: org row, logo, renaming/deleting categories and locations). Dashboard: `myScopeIds()`, `canCompany()`.
- Locations (migration 35): each tree entry has `contracts.kind` 'location' (a site or terminal, like PHX or T3) or 'contract'
  (like Delta BW). Labels only; scope and sharing work the same. Set in the console form (`isLoc`).
- Admin optional (migration 36): some companies are run and billed contract by contract with only leads. `platform_create_customer`
  takes no `owner_email` (console New customer: optional); operators may change/remove a company's last Admin (customers can't).
  Console says "Nobody has signed in yet" (`nobodyIn`, from `member_count`) instead of chasing an admin.
- Admins per contract (migration 37): an Admin (role owner) given contracts runs only those (scope like anyone else's) with full
  admin powers there, including other Admins in their branch; given several, all of them. An Admin with no contracts = whole company.
  Only a whole-company person or an operator can make a whole-company Admin (`contracts_problem`). Promoting keeps contracts.
  `members_write` RLS now needs a whole-company Admin. Dashboard `myScopeIds()` treats an Admin with contracts as limited.
- Defaults for leads (migration 38): a trigger puts stations, equipment, employees and shifts that a contract-limited user adds
  without a contract into their first contract. Dashboard forms start on `myDefaultContract()` (the Show switcher's contract, else
  your own); `contractOptions(..., filter=true)` keeps "All" in list filters.
- Guard (migration 39): a contract with people (`member_contracts`) or open invites on it can't be deleted, and an invite whose
  contracts are all gone is refused (`invite_outdated`): otherwise an Admin could be left with none = whole company.
- Visitors (migration 34): `public.visitor_passes` (functions only, no RLS policies) let someone into another contract's stations.
  Station: their badge is refused -> `S.visit` screen ("Manager: tap your fob") -> a manager from that station (+PIN) ->
  `station_visitor_pass` (until midnight, `private.end_of_today`); sync cache `visitors` {employee id: ends_at} so it works offline
  (`visitingUntil`/`servesEmp`). `station_tap` checks `private.on_pass` and flags checkouts 'visitor'. Dashboard Employees ->
  "Visitors" (supervisors+): `find_visitors` (whole company), `create_visitor_pass` (into your contracts, up to 31 days),
  `end_visitor_pass`, `list_visitor_passes` (in and out of your contracts). Hosts can read the visitor's employee row
  (`private.visited_me`, 60 days) for names in history; the dashboard marks those `e.visitor` and leaves them off the Employees list.

## Custom roles (migration 40)
- Nine permissions (`private.all_perms()`): people, status, alerts, visitors, equipment, stations, fobs, shifts, team. Checks use
  `private.has_perm(org, perm)` (from `perms_of`: Admin = all, built-in Manager = all, Supervisor = people/status/alerts/visitors,
  View Only = none, custom role = its `perms`). Company-wide settings still need a whole-company Admin or built-in Manager (`has_org_role` admin + unscoped).
- `public.custom_roles` (functions only): `save_custom_role` / `delete_custom_role` (Admins; a contract Admin's roles get their
  contract and are only seen in it), `list_custom_roles`. A member with a custom role is stored as `role = 'viewer'` +
  `org_members.custom_role_id`; invites carry `custom_role_id`. `set_member_role(..., p_custom_role)`, `invite_member(..., p_custom_role)`.
  No escalation: `can_give_custom` / `can_manage_role` / `can_manage_member` only allow roles whose boxes you have.
- Migration 41 (Dez's split): eleven boxes — people, remove_people (deactivate/reactivate; trigger `guard_employee_active` on dashboard
  requests), status, reports (sign off shift reports), alerts (mark seen), visitors, equipment, stations, fobs, shifts, team.
  Supervisor = people, status, reports, visitors. Manager = that + remove_people, equipment, alerts, shifts, team (limited: only roles
  below Manager whose boxes they have). Admin = everything (stations and fobs are Admin-only among built-ins).
- Migration 42: Admins (role owner) are made, changed and removed only by operators (`can_manage_role` never lets a customer give
  owner; dashboard `canManageRole`, `ADMIN_NOTE`). Employee <-> dashboard account: `employees.user_id`, `org_invites.employee_id`;
  `set_employee_access(employee, role?, custom_role?, email?)`: both null = Agent (badge only: invites cancelled, member removed),
  linked = change role, else links an existing member with that email or invites them (employee's contract). `accept_invite` links.
  Dashboard employee form "Dashboard role" (`empAccess`, `S.formAccess`, `api.setEmployeeAccess`), Team-box holders only.
- Migration 43 (one role per person): `employees.access_role` + `custom_role_id` (null = Agent, badge only) decide the fob AND, with a
  linked account, the dashboard. `station_role` is derived by trigger `employee_station_role` (stations box = admin, any of
  `private.station_powers` = manager, else employee; writes of only station_role are read the old way: manager -> Manager, admin -> Admin).
  Linked account <-> employee kept equal (`member_role_to_employee` on org_members; station role changes update org_members). Trigger
  `a_guard_employee_access` refuses dashboard writes of access_role/custom_role_id/user_id/station_role except inside functions that
  set `app.access_ok` (save/restore it in nested triggers). `set_employee_access(employee, role, custom, email, pin)`: email optional,
  PIN required for station powers when they have a badge. Station: `private.staff_with(..., box)` per action (people, equipment,
  status, visitors; retire = equipment; deactivate = remove_people; roles via `emp_can_give`/`emp_can_manage`), `staff_session`
  refuses a fob with powers and no PIN (`no_pin`), staff login returns `perms`, `roles` it can give, per-employee `access`/`role_label`/`can_manage`;
  `station_add_employee`/`station_update_employee` take `p_access` ("" / built-in / "role:<id>"). The "fobs" box is unused (hidden).
  Departments (`public.departments`, per contract or company-wide; RLS: Team box in scope) and `public.employee_positions`
  (title + optional department, several per person; People box). Dashboard: employee form "Role" (+PIN, optional email), positions
  rows (`S.formPos`, `posAdd`/`posDel`), Employees -> "Departments" (`vDepartments`), `accessOf`/`accessLabel`/`stationPowers`/`fobOf`.
  Station: `sCan(box)`, `boxesOf`, `roleInfo`, `roleText`; demo server mirrors it (`demo.boxes/canGive/canManage`).
- Terms of Service (migration 45): `private.terms_versions` (version, must_accept, notes) published from the console Team page
  (`platform_publish_terms`, owners; the first version is always must_accept) and `private.terms_acceptances` (org, version, who,
  when, IP from request.headers, user agent). `terms_status(org)` -> needs (no acceptance at or after the newest must_accept
  version) + can_accept (Admins and Managers). Dashboard: `termsGate()`/`renderTerms()` blocks the dashboard for them until they
  tick and agree (`api.acceptTerms`); others carry on. Console: `termsPanel` (Team), `custTerms(c)` on the customer page (`c.legal`;
  `c.terms` is terminology). Pages: `site/terms/`, `site/privacy/` are DRAFTS (noindex, yellow [placeholders], draft note, not in
  footer/sitemap) until Dez has them reviewed; then remove the note and placeholders, link them in footers + sitemap, publish 1.0.
- Vehicle inspections (migration 46): a vehicle = equipment with `checklist_id` (`public.checklists`, items jsonb [{id, text}], RLS
  equipment box; `grant update (checklist_id)`). Phone app `mobile/mobile.html` signs in with employee # + phone PIN
  (`private.mobile_pins`, set by `set_mobile_pin` on the dashboard employee form, People box; `mobile_sign_in(slug, number, pin)` ->
  token in `private.mobile_sessions`, 14 h; 5 wrong = 15 min lock; wrong/unknown/no PIN all answer `wrong_pin`). anon RPCs check the token:
  `mobile_home`, `mobile_upload_photo` (base64, 3 MB, 120/h, `private.photos` bytea), `mobile_submit_inspection` (every item answered;
  not OK needs note + photo; each not-OK item becomes an `equipment_problems` row "Pre-shift: <item>" with `photos`; optional out of service =
  status maintenance + `oos_tag_photo`), `mobile_report_problem`, `mobile_change_pin`, `mobile_sign_out`. Only your own photo ids attach
  (`private.own_photos`). Dashboard: `get_photo` (only if attached to something you can see), `vehicle_states(org)`, `mobile_pin_holders`.
  Flags (`private.vehicle_state`, mirrored by dashboard `vehicleState`): out_of_service, open_problems, out_without_pre (checked out, no
  pre-shift since 2 h before checkout), returned_without_post, post_overdue (pre > 12 h old, no post). Photos deleted after 90 days
  (`private.purge_photos`, pg_cron daily 03:17). Dashboard: Vehicles page (`vVehicles`, `dInspection`, `dChecklistForm`, `dPhoto`,
  `printVehicleQr` with `phoneLink(v)` = /m/?c=slug&v=id), overview attention items, `photoThumbs`/`hydratePhotos`, employee "Phone PIN".
  Station: sync cache `vehicle`; summary `vehicleNote` reminds pre/post-shift. Build copies it to dist/app/m (+ manifest).
  Checklist items may carry `hint` ("what to look for", no migration: items jsonb). Dashboard checklist form = step rows (`ck_id/ck_text/ck_hint`,
  `S.ckRows`, `ckRowsOf`, `ckFromLines` splits "Tires: no cuts", actions ckAdd/ckDel/ckMove/ckPaste). Phone: one step per screen
  (`S.form.step`, Looks good auto-advances, `stepProblem`, `vReview` at step = n with goStep).
  Migration 47: `mobile_home` also sends `asset` (asset_tag); phone shows it after the name (`unitOf`/`vName`/`vNameHtml`;
  barcode instead when names clash and there's no asset number).
- Migration 48 (badges at the station): `private.emp_can_badge(actor, target)` = People box and (yourself, or `emp_can_manage`, or the
  target's boxes are all yours and they're not an Admin, or you're an Admin). Used by `station_replace_uid`; staff login sends
  per-employee `can_badge`. Station `personHtml` uses `p.can_badge ?? manage`; replacing your own badge updates `S.staff.emp.badge_uid`.
  Demo mirrors it (`demo.canBadge`). Roles, PINs and deactivating still need `emp_can_manage`. Dashboard shifts page hides
  not-in-use shifts behind "Show not in use" (`S.f.shiftsUnused`).
- Guests (migration 49): visitors with no badge (FAA, auditors) borrow flashlights, mirrors etc. Station Admin menu "Lend to a guest"
  (Visitors box; `T.view = "guest"`: name + company (type "upper" keeps capitals) -> capture kind `guestItem` -> `station_lend_guest(..., p_guest,
  p_name, p_company, p_equipment_uid, p_client_txn_id)` per item; the first call makes the guest, later ones pass `p_guest`). Online only. A guest is
  an employees row (`is_guest`, `guest_company`, `guest_added_by`, contract = the station's, no badge) so holders, reports and alerts just work;
  staff login and the dashboard People lists leave them out. Due = end of the shift running at the station (`private.station_shift_now`, the
  station's contract first), else the item's limit, else midnight. Returns: anyone taps them in; trigger `guest_return_flag` swaps
  returned_by_other for guest_return. Txn flag 'guest', notes "Lent by <name>". Dashboard: `api.guests()`, People › Guests pill (`guestRows`),
  `dGuest` (dEmployee hands off), `guestName(e)` = "Pat Kim (guest, FAA)" in holders/activity. Demo: guest g1. Tests: station15, dashboard15.
- Master cards and tech cards (migration 50). Company master card = an employees row (`is_master_card`, access_role owner,
  no number, label in first_name) so staff_session/staff_with work unchanged; full Admin menu with its own PIN, no Check out, hidden from
  every people list (station login list, dashboard `api.employees`, search, counts). Made by `private.make_master_card` from the console
  (`platform_add_master_card`, customer page "Master cards", `custMasters`; one ships with each unit) or at a station by an Admin
  (`station_add_master_card`, Admin menu › Master cards, `mastersHtml`, capture kind `masterCard` -> view `masterPin`); turned off by
  `station_remove_master_card` / dashboard Settings (`masterCardsPanel`, `remove_master_card`) / console. Staff login sends `masters` + `staff.master`.
  Tech cards = `private.tech_cards` (Sonoran Point's, console Team › "Tech cards", `techPanel`, PIN 6-8 digits): `station_tech_login` opens
  station settings only (S.staff.tech, menu = Station settings + About). Sync cache `tech` [{id, uid, label, hash}] where hash =
  `private.tech_offline_hash` (4000 rounds sha256, mirrored by station `techHash`), so offline the station checks the PIN itself and offers
  only Wi-Fi + sync (`techOffline`: no server/unpair). Station taps: tech card or `cache.employees[].master` go straight to the PIN screen.
  Unknown tags show their tag ID (for typing into the console). Tests: station16, console_cards, dashboard15.
- Accounts (migration 51, not run yet): Prospect (company) › PHX (location) › Delta BW (account). `private.contract_accounts` (one per
  contract that's billed on its own: status, plan, trial_ends_at, pause_at_trial_end, paused_reason, contact_*, notes). `private.account_for(contract)`
  = itself or the nearest account above; `account_open` gates `station_from_key` (company AND account must be trial/active; `station_denied`
  says account_paused). `private.account_trials()` (pg_cron 'account-trials', every minute): 3-day reminder (once per end date,
  `account_trial_reminders`) and pause 1 day after (reason trial_ended), emailing the account contact + Admins/Managers whose scope covers it
  (`account_recipients`) and operators. Console: `platform_accounts(org?)` (counts by `contract_subtree`, `path`, `people` = who sees it),
  `platform_save_account(contract, p)`, `platform_remove_account`. Console UI: customer list sub-rows (`accountRows`, `accPath`), company page
  "Accounts" (`accountsPanel`) + "Make it an account" on contract rows, account page `#account/<id>` (`vAccount`: stations, who can see it
  with a whole-company warning, master cards, Account form `account2`, stop billing separately), account trials in `attention()`.
  Dashboard: `my_accounts(org)` -> `DB.accounts`; `accountNote()` shows a paused account / trial ending this week. Tests: console_accounts, dashboard15.
  Master cards belong to accounts: account page "Master cards" (`acctMasters`, form `acctmaster`, contract = the account, label "<account> master card N";
  whole-company cards flagged there); company page says which account each card is for. Migration 51 also redefines `station_add_master_card`:
  a spare made at a station gets the station's contract (label from its account), else the Admin's contract.
- Migration 44: shift names are unique per contract (`shifts_name` index on org, coalesce(contract), name), not per company.
- Dashboard: `PERMS`, `ROLE_PERMS`, `has(perm)`, `roleLabel`, `roleOptions` ("role:<id>" values), Team page "Your roles" (`vRoles`).
  Console team panel lists the customer's roles in its role picker (`roleName`, `splitRole`).

## Stations
- Removing a station (`remove_station` / `platform_remove_station`, migration 20) sets `removed_at` (and `revoked_at`); the row stays so
  history keeps its name. Lists leave removed stations out (`api.stations()`, `platform_fleet`, `platform_customer`); its hardware goes to "returned".
- Replacing (`platform_replace_station(station, unit)`) keeps the station, gives a new code, sets `replaced_at`; old unit -> "repair",
  new unit (must be a ready/returned station unit) -> assigned and "ready".
- History (migration 21): `public.station_events`, written by triggers on `stations` (added, set up, disconnected, replaced,
  removed, renamed, moved location/contract) plus `private.station_event()` for new codes; `by_name` is "Sonoran Point" for operators.
  Console edits go through `platform_update_station`. Taps store `station_contract_id` at insert, so moving a station
  doesn't move its past taps (RLS: `private.can_see_tap`). `station_overview` must be recreated when `stations` gets columns.

## Import (no migration)
- Dashboard `#import-equipment` (managers+) / `#import-employees` (supervisors+): paste rows or pick .csv/.xlsx (SheetJS loaded from
  jsdelivr only when an Excel file is picked). `parseTable` -> `impGuess` (columns by heading aliases in `IMP_FIELDS`) -> `impCheck`
  (same checks as the Add forms plus duplicates within the file; bad rows left out with the reason) -> `api.importEquipment/importEmployees`
  (REMOTE: bulk inserts in chunks of 200; unknown categories are created with no time limit; employees' shifts via shift_assignments).

## Labels (no migration)
- Dashboard `#labels` (`vLabels`, `S.lab`; from "Print labels" on Equipment/Employees, supervisors+): Code 128 set B (`code128Bits`,
  checked against python-barcode) or QR (qrcode-generator@1.4.4 from jsdelivr, loaded on first use; tests inject it from tests/ui/node_modules).
  Sheets in `SHEETS` (Avery 5160, 5163, 2.25x1.25 label printer), start-at position. `labelCodes` gives things without a barcode their
  asset tag / employee # if usable and free, else EQ-/EMP- + 6 chars; `printLabels` saves them first (`api.setBarcodes`; equipment needs
  managers+) then prints `#printRoot` with an @page size.
  Labels can carry the company logo (`L.showLogo`, `organizations.logo_url`, `.lg`) and "If found, please call <phone>" (`labPhone(L)`, `.found`):
  the number is typed on the labels page (`#labPhone`, `L.phone`) and saved as `organizations.settings.found_phone` when a whole-company
  Admin/Manager prints (`canCompany()`); others use it for that print only. No migration (settings jsonb).

## Requests (migration 28)
- Console "Requests" (`vRequests`/`vRequest`): every contact form message (`private.contact_requests`) plus ones added by hand
  (`platform_add_request`, email optional). kind lead/support ("Help with my account" = support; sender matched to a customer -> `org_id`).
  Status new/open/waiting/won/lost/closed/spam; `assigned_to` = an operator. History in `private.contact_events`
  (created, note, reply, status, kind, assigned, customer, details). `platform_request_reply` emails from no-reply@ with reply-to = the
  operator. "Make them a customer" prefills New customer (`S.fromRequest`); creating it marks the lead won and links it.
- Console live loads use `loadSeq`/`detailSeq` so an older refresh finishing late can't put old data back.
- Live tests: `tests/ui/backend.js` kills any leftover PostgREST first (a stale one on port 54322 serves an old schema and makes tests flaky).

## Two-step sign-in for the console (migration 30)
- Console: after password sign-in, `mfaGate()` uses Supabase Auth MFA (TOTP): no verified factor -> `mfa-setup` (QR + key), else `mfa-code`;
  `mfaVerify` -> `challengeAndVerify` -> `finishSignIn()`. Server: `private.mfa_ok()` (JWT `aal` = aal2, or no JWT at all = SQL editor/tests);
  `is_platform_operator()` and `require_platform_owner()` need it; `am_platform_operator()` uses `is_platform_member()` so the console
  can ask for the code. Lost phone: remove the person's MFA factor in the Supabase dashboard (Authentication -> Users).
- Test auth mock (`tests/ui/backend.js`) does /factors enroll/challenge/verify/unenroll with real TOTP (`b.totp(secret)`).

## Moving hardware between customers (migration 31)
- `platform_move_hardware(unit, org, station?, new_station?, old 'disconnect'|'remove')`: the station it leaves is disconnected (key gone,
  so the box stops working there; it shows the setup screen on its next contact) or removed; the unit goes to the new customer as 'ready'
  (shipping fields cleared) on one of their free stations or a new one; that station gets a fresh code (returned once). Hardware event
  'moved', logs 'hardware moved out' / 'moved in'. Console: "Move to another customer" on the unit page (`moveForm`, `S.moved`).

## Closing out a customer (migration 25)
- `platform_close_customer(org)`: status cancelled, stations revoked (not removed), invites deleted, units ready/shipped/installed ->
  hardware status `returning` ("Coming back"). Members and history stay; the dashboard shows `accountNote()`. Reopen = status active + new codes.

## Uptime (migration 26)
- `public.station_outages`: a trigger on `stations.last_seen_at` saves a gap of more than 5 minutes between heartbeats (not while
  disconnected or at activation). A station offline now = open stretch since `last_seen_at`, worked out on read
  (console `uptimeOf`/`fleetHours`, dashboard `api.uptime`). Console reads `platform_outages()`.

## Barcodes (migration 24)
- `employees.barcode`, `equipment.barcode` (trimmed, upper case, unique per company). Something with only a barcode gets a tag ID
  made from it (`private.barcode_uid`: "B0C0DE" + hex of the code), so station functions take scans unchanged. Station: a
  scanner types like a keyboard; `scanToUid` maps the code to the record's NFC uid via the cache (offline too), else
  `barcodeUid`. Dashboard hides made-up IDs (`realTag`) and shows the barcode; `DB.hasBarcode` hides the fields before 24 runs.
- Adding at the station (migration 29): the capture screen takes an NFC tap, a barcode scan, or both (`saveCapture`; saves on its own once
  it has both, else the Save button). Barcode only is sent as the made-up tag ID (works on any server version); both sends
  `p_new_barcode` / `p_barcode` to `station_add_employee` / `station_add_equipment` (`private.barcode_owner` checks clashes).

## Dashboard roles
- Stored as viewer/supervisor/admin/owner (`org_members.role`, RLS, functions) but shown as View Only / Supervisor / Manager / Admin
  (`ROLE_NAME` in the dashboard; the console's customer pages say "admin" for the customer's top role). Copy follows the shown names.
  Since migration 43 the station fob level (employee/manager/admin) is worked out from the person's role. The trial-reminder email says "admin or manager" since migration 27.

## Dashboard redesign (2026-12, in stages; mockups in the Design canvas "Dashboard redesign")
- Stage 1 (done): menu = Home, Equipment, People, Stations, Reports + Settings. Old pages are tabs inside a place: `SECTIONS` /
  `SECTION_OF` / `sectionTabs()` (People: employees, shifts, team = "Dashboard access"; Reports: activity, alerts = "Alerts and
  problems", vehicles = "Vehicle checks"); `navKey()` maps routes to their place. Routes unchanged. Top bar: one Add button
  (`addMenu()`, `S.pop === "add"`, acts newEq/newEmp/addStationGo/shiftForm/import) replaces the bell. Home (`vOverview`):
  "Needs attention" (`attentionItems()`, also the Home menu badge = not marked seen) with a label chip + Open, "Checked out" by
  person, "Today" (checkouts/returns/vehicle checks + recent taps + last shift). Tests wait for `.wrap [data-act=…]` since the
  Add menu has the same buttons.
- Stage 2 (done): Equipment (`vEquipment`) grouped by category (`.eqgroup`, folded unless filtering/searching or ≤2 groups; open ones
  remembered in localStorage `sp.eqOpen` via `eqOpenSet`/`eqKeepOpen`, act `eqGroup`), filters Everything / Checked out / Needs attention
  (`EQ_ATTN`) / On loan; old single-status values (lost, problem…) still work as a clearable chip (`EQ_ONE`). Rows `.eqrow` say where it is
  (`eqWhere`) + only extra chips (`eqChips`). CSV/labels/import under "More" (`eqMore`). Item panel (`dEquipment`): `eqStateCard`, problems,
  Edit details, Details, then "More actions" (`eqMoreActs`, `S.eqMoreActs`: loan, status, limits; kept in the DOM, hidden) above History.
  Maintenance is shown as "Out of service".
- Stage 3 (done): People (`vEmployees`): one `.prow` per person (role · positions · shift · contract · #number, and what they have out /
  overdue), filters Everyone / On shift now (`onShiftNow(e)`, worked out from shift times in the company's zone) / Has items out / Inactive
  (`S.f.empShow`; the old `#empInactive` switch is gone). Labels + import under "More" (`empMore`). Person panel (`dEmployee`): status card,
  their items, Edit details, Details, "More actions" (`empMoreActs`: deactivate/reactivate), History. Visitors + Departments stay below the list.
- Stage 4 (done): search (`searchResults`): groups Exact match / Equipment / People / Stations / Actions (`searchActions`), plain status
  words (`eqStatusWord`). `exactMatch(q)` matches barcode, asset tag, NFC tag, employee # in full (`scanKey` strips punctuation); Enter opens
  it. `/` focuses search; arrow keys move through results. A USB scanner outside any text box (keys < 60 ms apart + Enter, `scanBuf`) opens
  the match or toasts "Nothing has the code …". Tests: `dashboard10.js`.
- Stage 5 (done): Equipment rows are `.eqline` = tick box (`data-sel`, `S.sel`, when `canBulk()`) + `.eqrow`; `bulkBar()` (sticky
  bottom): Print labels, Change category (`#bulkCat`), Move to contract (`#bulkContract`), Take out of service / Back in service / Retire
  (`bulkStatus`). `eqPatch` saves through `api.saveEquipment`. `toast(text, undo)` keeps `S.undo` for 9 s and shows Undo (act `undo`);
  status changes, bulk changes and deactivating offer it. Tests: `dashboard11.js`.
- Stage 6 (done): Reports › "Shift handoff" (`#handoff`, `vHandoff`; tab only when there are shifts). Pick a shift (`#handPick`, `S.f.handoff`,
  default = newest incl. in progress). `handoffData(r)`: everything still out in the shift's contract (now, not as of the shift), the report's
  not-back items once saved, open problems, vehicles today. Notes (`#handNote`, kept in `S.f.handNote` per report) go on the printout
  (`printHandoff` via #printRoot) and the email (`handoffText` in a mailto: link, the user's own mail app; no server send). "Sign off"
  saves them as the report's sign-off note (`api.ackReport`; saved reports only, Reports box). Report drawer links to it (`openHandoff`). Tests: `dashboard12.js`.
- Stage 7 (done): `emptyBox(icon, title, text, actions)` on empty pages (Equipment, People, Stations, Shifts, Vehicles, Handoff, open
  alerts = "All clear"); no-match searches offer Clear filters (`clearEqFilters`/`clearEmpFilters`). `tip(text)` = a "?" (`.tipw`/`.tipq`/`.tipt`,
  hover/focus, tap toggles via act `tip`, a click elsewhere closes) on Show, Needs attention, Shifts Grace, Settings time limit/out-too-long.
  Home `gettingStarted()` steps carry buttons (newEq/newEmp/addStationGo + "Use a spreadsheet"); logo step (whole-company only) is done
  with a logo or a main color other than the default #0B2350. Tests: `dashboard13.js`.
- Stage 8 (done): four statuses everywhere: Available (green), Checked out (blue), Overdue (red, the only red), Out of service (grey; lost and
  retired are Out of service + the reason: "Out of service · lost"). Out too long, problems (warn even when they block) and loans are notes
  beside the status. Dashboard `statusChip0`/`statusText0`/`eqStateCard`/`eqWhere`/`eqStatusWord`; station lookup + staff item pills
  (`.pill.late` red, `.pill.out` blue) and "Take out of service" (was "Send to maintenance"); phone `statusChip` (Available, Checked out · who).
- Stage 9 (done): phones (≤720px): `tabBar()` fixed at the bottom (Home with the needs-attention count, Equipment, People, More = navOpen;
  More is lit for Stations/Reports/Settings). The top bar drops the menu button and Show switcher; the side menu carries its own Show
  (`viewSwitch("viewSelM")`, same handler). Bigger targets (buttons 44px, fields 46px/16px text), filters stack, pills scroll in one line
  (width 100vw so the page never gets wider than the phone), Needs attention rows open with a tap anywhere, drawer full width, bulk bar
  and toasts sit above the tab bar. The dashboard file has no viewport tag: `deploy/build.py` adds it (screenshots must add it too). Tests: `dashboard14.js`.
- Redesign stages done. Dez decided (2026-12-12): checkouts and returns only ever happen at a station, never from the dashboard. Don't add a dashboard check-in/out.

## Dashboard sidebar
- Dark blue with the company's light logo (`organizations.logo_dark_url`, migration 22) when they have one; otherwise `.side.light`
  (white, their normal logo or name). Dark appearance keeps it dark either way. Sonoran Point's logo sits at the bottom (`.sp-foot`).
- Station colors (`applyBrand` in station.html, mirrored by `stationPreview` in the console): top bar uses the logo that fits the main color
  (dark main + light logo -> light logo on it; light main -> normal logo on it; dark main with only a normal logo -> white bar; no logo = main + name). Rings/buttons use the main
  color darkened to 3:1 against the screen (`uiColor`). The accent color is no longer offered (kept in the DB; manager tag is fixed).

## Email
- Sign-in and invite emails: Supabase Auth sends through Resend SMTP (smtp.resend.com, from no-reply@sonoranpoint.com,
  set up 2026-10-20); templates in `deploy/email-templates/` are pasted into Supabase by hand.
- Alert emails go out from the database: `private.send_emails()` runs every minute (pg_cron) and posts to Resend
  with pg_net. The Resend key lives in Supabase Vault as `resend_api_key` (never in code). Check sends with
  `select status, error, to_email, subject from private.email_batches order by id desc limit 20;`
- Trial reminder (migration 19): 3 days before `trial_ends_at`, `private.send_trial_reminders()` (run from
  `send_emails()`) emails the customer's owners, admins and contact email (reply-to: operator owners) and copies
  every operator; once per end date (`private.trial_reminders`).
- Trial pause (migration 32): `private.end_trials()` (run first by `send_trial_reminders()`, so every minute) sets a trial to
  `paused` with `paused_reason = 'trial_ended'` one day after `trial_ends_at`, emails the same people + operators, logs
  'trial ended: paused'. Per customer `organizations.pause_at_trial_end` (default on; console Account checkbox). A trigger clears
  `paused_reason` when the status changes (a pause by hand has none). Console: `pauseAt(c)` / `trialPaused(c)`; dashboard
  `accountNote()` says so (and warns managers+ in the trial's last week).

## Rules
- Run `tests/run.sh db` and `tests/run.sh ui` before pushing; add tests for new behaviour.
- Every screen works in demo mode (built-in data) and live mode (Supabase). Keep both paths in sync:
  the demo `api` object and `liveApi` / `live` in each HTML file.
- Only the Supabase publishable key may appear in code. Never commit the secret/service_role key, DB password,
  or Cloudflare token.
- Private tables live in schema `private`; customers reach data only through RLS and SECURITY DEFINER functions.
  Operator functions start with `perform private.require_operator()` (owner-only: `require_platform_owner()`).
- Plain, user-facing copy (Dez's customers are ramp/ground-handling crews). Sentence case, no jargon.
