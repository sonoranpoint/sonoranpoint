const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const dom = new JSDOM("<!doctype html><html><body>" + src + "</body></html>", { runScripts: "dangerously", pretendToBeVisual: true, url: "https://example.test/",
  beforeParse(w) { w.matchMedia = () => ({ matches: false, addEventListener() {} }); w.scrollTo = () => {}; } });
dom.window.addEventListener("error", (e) => errors.push(e.message + " @" + e.lineno));
const E = (s) => dom.window.eval(s), doc = dom.window.document;
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + (t || ""))); if (!c) process.exitCode = 1; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const go = async (r) => { dom.window.location.hash = r; await sleep(30); };
const click = async (sel) => { const el = doc.querySelector(sel); if (!el) throw new Error("missing " + sel); el.click(); await sleep(15); };
const submit = async (sel, vals) => { const f = doc.querySelector(sel); for (const [k, v] of Object.entries(vals)) f.elements[k].value = v; f.dispatchEvent(new dom.window.Event("submit", { bubbles: true, cancelable: true })); await sleep(20); };
const drawer = () => doc.querySelector(".drawer")?.textContent.replace(/\s+/g, " ") || "";
const page = () => doc.querySelector(".main").textContent.replace(/\s+/g, " ");
const setChecks = (name, vals) => doc.querySelectorAll(`.drawer input[name="${name}"]`).forEach((cb) => { cb.checked = vals.includes(cb.value); });
const change = async (el, v) => { if (typeof v === "boolean") el.checked = v; else el.value = v; el.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(15); };
(async () => {
  await sleep(100);
  await go("settings");
  const rows = () => [...doc.querySelectorAll(".ctree .crow:not(.top) > span:first-child > b")].map((b) => b.textContent);
  check(JSON.stringify(rows()) === JSON.stringify(["BW", "Delta BW", "United BW", "AW", "Delta AW", "United AW"]), "settings shows the contract tree, groups first then what's under them");
  check(/Whole company/.test(page()) && /Badges and equipment work across everything under it/.test(page()) && /The contracts under it don't share/.test(page()),
        "it says how each group shares (AW on, BW off)");
  check(!doc.querySelector('[data-act="addContract"], [data-act="askDelContract"], input.cname, #contracts input[type=checkbox]'), "contracts can't be added, renamed, deleted or reshared here (Sonoran Point does that)");
  E("contractOf('bw').kind = 'location'; render()"); await sleep(20);
  check(/Locations and contracts/.test(page()) && /BWLocation/.test(page().replace(/\s+/g, "")) && /What's here doesn't share/.test(page()), "a location is labelled as one");
  E("contractOf('bw').kind = 'contract'; render()"); await sleep(20);
  await submit('[data-form="contractRequest"]', { message: "  " });
  check(/Say what you'd like changed/.test(doc.querySelector("#ctReqErr").textContent), "an empty request is caught");
  await submit('[data-form="contractRequest"]', { message: "Add Wheelchair under AW with Walter as its lead" });
  check(E("DB.sentRequests.length") === 1 && /Request sent/.test(page()), "admins ask us for a change from Settings");
  await click('[data-act="ctMore"]');
  check(!!doc.querySelector('[data-form="contractRequest"]'), "and can ask for something else");
  E("contractOf('bw').share = true; DB.org.settings.move_on_return = true");
  await submit('[data-form="contractWord"]', { word: "Accounts" });
  check(E("CTERM().one") === "Account" && /Accounts/.test(page()), "rename what they're called (Accounts)");
  await submit('[data-form="contractWord"]', { word: "Contract" });

  await go("equipment");
  const sel = doc.querySelector("#eqContract"); sel.value = "bw"; sel.dispatchEvent(new dom.window.Event("input", { bubbles: true })); await sleep(20);
  check([...doc.querySelectorAll(".eqgroup")].length > 0 && E("S.eqRows.length > 0 && S.eqRows.every(x => ['dbw','ubw'].includes(x.contract))"), "filter equipment by a group (includes everything under it)");
  E("eqKeepOpen(new Set(DB.categories.map(c => c.id))); render()");
  check(/Delta BW/.test(doc.querySelector(".eqrows").textContent), "each item shows its contract");
  E("S.f.eqContract = ''; render()");
  const vac = E("DB.equipment.find(q => q.name === 'Vacuum 01').id");
  E(`openDrawer('eqForm', '${vac}')`); await sleep(20);
  await submit('[data-form^="eq:"]', { contract: "uaw" });
  check(E(`eqOf('${vac}').contract`) === "uaw", "move an item to another contract from its form");
  await go("employees");
  E(`openDrawer('empForm', '${E("DB.employees[0].id")}')`); await sleep(20);
  await submit('[data-form^="emp:"]', { contract: "" });
  check(E("DB.employees[0].contract") === null, "a person can be in no contract (works everywhere)");
  await go("stations");
  E("openDrawer('station', 'st2')"); await sleep(20);
  await submit('[data-form="stationEdit:st2"]', { contract: "daw" });
  check(E("DB.stations.find(s => s.id === 'st2').contract") === "daw" && /Delta AW/.test(page()), "set a station's contract from its panel");
  // Loans (BW back to not sharing)
  E("contractOf('bw').share = false");
  await go("equipment");
  await click('[data-seg="eqStatus:loan"]');
  check(doc.querySelectorAll(".eqrow").length === 1 && /On loan · Delta BW/.test(page()), "filter to items on loan; it shows who has it");
  E("S.f.eqStatus = 'all'; render()");
  const b6 = E("DB.equipment.find(q => q.name === 'Battery 06').id");
  E(`openDrawer('equipment', '${b6}')`); await sleep(20);
  check(/On loan to Delta BW/.test(drawer()) && /Delta.s chargers are down/.test(drawer()) && /Belongs toUnited BW/.test(drawer()), "its panel says whose it is and who has it", drawer().slice(0, 600));
  await click(".drawer [data-act=endLoan]");
  check(!E(`loanOf('${b6}')`) && /Earlier loans \(1\)/.test(drawer()), "end the loan; it stays in the item's history");
  const opts = [...doc.querySelectorAll('.drawer [data-form^="lend:"] option')].map((o) => o.textContent.trim());
  check(opts.includes("Delta BW") && !opts.includes("United BW") && !opts.includes("BW"), "lend to: only contracts that can't already use it");
  const f = doc.querySelector('.drawer [data-form^="lend:"]'); f.elements.to.value = "daw";
  await submit('.drawer [data-form^="lend:"]', { notes: "Swap for a radio" });
  check(E(`loanOf('${b6}').to`) === "daw" && /Lent to Delta AW/.test(doc.body.textContent), "lend it again from the panel");
  // Part 2: the Show switcher
  E("DB.contracts.find(c => c.id === 'uaw') || DB.contracts.push({ id: 'uaw', parent: 'aw', name: 'United AW', sort: 9 }); render()");
  await go("equipment");
  const vs = doc.querySelector("#viewSel");
  check(vs && [...vs.options].map((o) => o.textContent.trim()).includes("Delta BW"), "the top bar has a Show switcher with the contracts");
  vs.value = "dbw"; vs.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(20);
  check(E("api.equipment().every(q => !q.contract || ['dbw','bw'].includes(q.contract))") && E("api.equipment().length") > 0, "Show Delta BW: only Delta BW (and company-wide) equipment");
  check(E("api.employees().every(e => !e.contract || ['dbw','bw'].includes(e.contract))"), "...people");
  check(E("api.stations().every(x => !x.contract || ['dbw','bw'].includes(x.contract))") && E("api.stations().length") === 1, "...stations");
  check(E("api.shiftReports().every(r => !r.shift.contract || r.shift.contract === 'dbw')"), "...and shift reports");
  await go("shifts");
  const names = () => [...doc.querySelectorAll(".main table tbody td:first-child b")].map((b) => b.textContent);
  check(!names().includes("PM") && names().includes("AM"), "...and shifts (United's PM shift is hidden)");
  const vs2 = doc.querySelector("#viewSel"); vs2.value = ""; vs2.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(20);
  check(names().includes("PM"), "All contracts brings everything back");

  // Who sees what (Team access)
  await go("team");
  check(/Sees/.test(page()) && /Delta BW/.test(doc.querySelector(".main table").textContent), "Team access shows what each person covers (Kelly: Delta BW)");
  E("openDrawer('memberScope', 'u4')"); await sleep(20);
  check(/What Ops sees/.test(drawer()) && doc.querySelectorAll('.drawer input[name=c]').length >= 6, "pick contracts for someone");
  doc.querySelector('.drawer input[name=c][value="ubw"]').checked = true;
  doc.querySelector('.drawer form').dispatchEvent(new dom.window.Event("submit", { bubbles: true, cancelable: true })); await sleep(20);
  check(JSON.stringify(E("DB.members.find(m => m.id === 'u4').contracts")) === '["ubw"]', "saved: Ops Office now covers United BW");
  check(!E("api.setMemberContracts('u4', []).ok"), "someone who isn't an Admin needs at least one");
  // Shift belongs to a contract
  E(`openDrawer('shiftForm', DB.shifts.find(x => x.name === 'Overnight').id)`); await sleep(20);
  await submit('[data-form^="shift:"]', { contract: "daw" });
  check(E("DB.shifts.find(x => x.name === 'Overnight').contract") === "daw", "a shift belongs to a contract");
  // Remove a station for good; replaced stations say so
  const vs3 = doc.querySelector("#viewSel"); if (vs3) { vs3.value = ""; vs3.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(20); }
  const st2 = E("DB.stations[1].id"), st2n = E("DB.stations[1].name");
  E(`openDrawer('station', '${st2}')`); await sleep(20);
  check(!doc.querySelector('[data-act="askRemoveStation"]'), "a working station can't be removed (disconnect it first)");
  E(`api.revokeStation('${st2}'); render()`); E(`openDrawer('station', '${st2}')`); await sleep(20);
  await click('[data-act="askRemoveStation"]'); check(/Remove .* for good\? It leaves your station list\. Its taps stay in Activity/.test(drawer()), "removing a disconnected station asks first");
  await click('[data-act="doRemoveStation"]'); await go("stations");
  check(!E(`api.stations().some(x => x.id === '${st2}')`) && E(`DB.stations.find(x => x.id === '${st2}').removed`) && !page().includes(st2n) && !doc.querySelector("details.gone-st"),
        "removed: gone from Stations (and the Disconnected group), kept for history");
  check(E(`api.activity().some(a => a.station === '${st2}')`) === E(`DB.txns.some(t => t.station === '${st2}')`), "its taps stay in Activity");
  E("DB.stations[0].replaced = Date.now() - 86400000"); E(`openDrawer('station', DB.stations[0].id)`); await sleep(20);
  check(/Replaced.*New hardware, same station and history/.test(drawer()), "a replaced station says when", drawer().slice(0, 300));
  // Station history in its details
  const st1 = E("DB.stations[0].id"); E(`openDrawer('station', '${st1}')`); await sleep(20);
  check(/History/.test(drawer()) && /Set up at the station/.test(drawer()) && /Added/.test(drawer()), "a station's details show its history");
  await submit(`[data-form="stationEdit:${st1}"]`, { name: "Equipment Room 1A", location: "Terminal 3 South" });
  check(/Renamed from Equipment Room 01 to Equipment Room 1A/.test(drawer()) && /Moved from Terminal 3 to Terminal 3 South/.test(drawer()) && /Morgan Reyes/.test(drawer()), "renames and moves show up there, with who did it");
  // A tap keeps the station's contract from when it happened
  E("S.view = 'ubw'");
  const t0 = E(`DB.txns.find(t => t.station === '${st1}' && !['ubw'].includes(eqOf(t.eq)?.contract) && !['ubw'].includes(empOf(t.emp)?.contract))?.id`);
  if (t0) { E(`DB.txns.find(t => t.id === '${t0}').stc = 'ubw'`); check(E(`txnInView(DB.txns.find(t => t.id === '${t0}'))`) === true, "a tap counts for the contract its station had then"); }
  E("S.view = null");
  // Sidebar: white with the normal logo (or name), dark blue once there's a light logo
  E("DB.org.logo_url = ''; DB.org.logo_dark_url = null; render()"); await sleep(20);
  check(doc.querySelector("aside.side").classList.contains("light") && /Demo Air Services/.test(doc.querySelector(".company").textContent), "no light logo: white menu with the company name");
  E("DB.org.logo_url = 'data:image/png;base64,AAA'; render()"); await sleep(20);
  check(doc.querySelector(".company img")?.getAttribute("src") === "data:image/png;base64,AAA" && doc.querySelector("aside.side").classList.contains("light"), "their normal logo on the white menu");
  await go("settings");
  check(/Light logo/.test(page()) && !!doc.querySelector("#logoDarkFile"), "Settings offers a light logo");
  E("api.saveSettings({ logo_dark_url: 'data:image/png;base64,BBB' }); render()"); await sleep(20);
  check(!doc.querySelector("aside.side").classList.contains("light") && doc.querySelector(".company img").getAttribute("src") === "data:image/png;base64,BBB", "with a light logo the menu is dark blue, with it on top");
  await click('[data-act="rmLogoDark"]');
  check(doc.querySelector("aside.side").classList.contains("light") && E("DB.org.logo_dark_url") === null, "removing it turns the menu white again");
  check(!!doc.querySelector('.sp-foot img.on-dark[src="brand/logo-light.png"]') && !!doc.querySelector('.sp-foot img.on-light[src="brand/logo.png"]'), "our logo has a light version for the dark menu");
  // Barcodes on items and badges
  const q0 = E("DB.equipment[0].id"); E(`openDrawer('equipment', '${q0}')`); await sleep(20);
  check(/Barcode\s*PAS-10021/.test(drawer()), "an item's panel shows its barcode");
  E(`openDrawer('eqForm', '${q0}')`); await sleep(20);
  check(!!doc.querySelector('.drawer [name=barcode]') && /scan it/.test(drawer()), "the item form has a barcode field (scan or type)");
  await submit('[data-form^="eq:"]', { name: "Scan-only radio", tag: "", barcode: " rad-777 " });
  const nid = E("S.drawer.id");
  E(`openEqNew = DB.equipment.find(q => q.id === '${nid}')`);
  check(E("openEqNew.barcode") === "RAD-777" && E("openEqNew.tag") === E("barcodeUid('RAD-777')") && E("realTag(openEqNew.tag)") === null, "saved; it keeps its NFC tag (none was cleared) or gets one made from the barcode");
  E("openDrawer('eqForm', null)"); await sleep(20);
  await submit('[data-form="eq:"]', { name: "Barcode only", tag: "", barcode: "NEW-1" });
  const x2 = E("DB.equipment.find(q => q.name === 'Barcode only')");
  check(E("DB.equipment.find(q => q.name === 'Barcode only').tag") === E("barcodeUid('NEW-1')") && /No NFC tag \(uses its barcode\)/.test(drawer()), "a new item with only a barcode works at stations (tag made from it)");
  E("openDrawer('eqForm', null)"); await sleep(20);
  await submit('[data-form="eq:"]', { name: "Dup", tag: "", barcode: "new-1" });
  check(/already on Barcode only/.test(drawer()), "two items can't share a barcode");
  const e1 = E("DB.employees[1].id"); E(`openDrawer('employee', '${e1}')`); await sleep(20);
  check(/Badge barcode\s*000102/.test(drawer()), "a person's panel shows their badge barcode");
  await go("equipment"); const sq = doc.querySelector('[data-f="eqSearch"]');
  if (sq) { sq.value = "rad-77"; sq.dispatchEvent(new dom.window.Event("input", { bubbles: true })); await sleep(30); check(/Scan-only radio/.test(page()), "search finds items by barcode"); }
  // A closed or paused account says so
  E("DB.org.status = 'cancelled'; render()"); await sleep(20);
  check(/This account is closed/.test(page()), "a closed account shows a note on every page");
  E("DB.org.status = 'paused'; render()"); await sleep(20);
  check(/This account is paused/.test(page()), "so does a paused one");
  E("DB.org.paused_reason = 'trial_ended'; render()"); await sleep(20);
  check(/Your trial has ended, so your stations are paused/.test(page()), "paused because the trial ended says so");
  E("DB.org.status = 'trial'; DB.org.paused_reason = null; DB.org.trial_ends = Date.now() + 2 * 864e5; render()"); await sleep(20);
  check(/Your trial ends/.test(page()) && /your stations pause on/.test(page()), "a trial ending this week says when stations pause");
  E("DB.org.pause_trial = false; render()"); await sleep(20);
  check(/Your trial ends/.test(page()) && !/stations pause/.test(page()), "not when pausing is off for them");
  E("DB.org.status = 'active'; DB.org.trial_ends = null; DB.org.pause_trial = true; render()"); await sleep(20);
  check(!/This account is|Your trial/.test(page()), "and nothing when it's active");
  // Connection history in a station's details
  E("render()"); const s1 = E("DB.stations.find(x => !x.revoked && !x.removed).id"); E(`openDrawer('station', '${s1}')`); await sleep(20);
  check(/Connection, last 7 days/.test(drawer()) && /Online 9\d\.\d% of the time/.test(drawer()) && /Offline for 18 min/.test(drawer()), "a station's details show its uptime and outages", drawer().slice(0, 400));
  // Visitors (migration 34): someone from United BW works Delta BW for a few days.
  {
    const ub = E("DB.employees.find(e => e.active && e.contract === 'ubw')"); E("DB.passes = []");
    await go("employees");
    check(/Visitors/.test(page()) && /Nobody visiting right now/.test(page()), "employees page has a visitors panel");
    await submit('[data-form="visitorFind"]', { q: ub.name.split(" ")[0] }); await sleep(20);
    const idx = E(`S.visitor.results.findIndex(r => r.id === '${ub.id}')`);
    check(idx >= 0 && /United BW/.test(page()), "find them by name, with their team");
    await click(`[data-act="visitorPick"][data-i="${idx}"]`);
    doc.querySelector('[data-form="visitorPass"] [name=contract]').value = "ubw";
    await submit('[data-form="visitorPass"]', {}); await sleep(20);
    check(/can already use those stations/.test(doc.querySelector("#vpErr").textContent), "no pass needed into their own contract");
    const d = new Date(Date.now() + 2 * 86400000), day = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
    doc.querySelector('[data-form="visitorPass"] [name=contract]').value = "dbw";
    await submit('[data-form="visitorPass"]', { until: day, note: "Holiday rush" }); await sleep(20);
    check(E("DB.passes.length") === 1 && new RegExp(ub.name + ".*Visiting Delta BW · through").test(page()) && /Holiday rush/.test(page()), "let them visit Delta BW for three days");
    await click(`[data-act="endPass"][data-id="${E("DB.passes[0].id")}"]`); await sleep(20);
    check(/Nobody visiting right now/.test(page()) && /Recent \(1\)/.test(page()), "end it early; it moves to recent");
  }
  // A manager limited to Delta BW (migration 33): company settings are read-only, everything she adds goes in her contracts.
  E("DB.me.role = 'admin'; DB.me.contracts = ['dbw']; S.view = null; render()"); await go("settings");
  check(/You look after Delta BW/.test(page()) && doc.querySelector("main fieldset").disabled && !!doc.querySelector('[data-form="contractRequest"]') && !doc.querySelector('[data-form="contractWord"]'),
        "a manager with contracts sees company settings read-only, but can still ask for a contract change");
  await go("team");
  check([...doc.querySelectorAll('.inv-scopes input:checked')].map((i) => i.value).join() === "dbw", "her invites start with her contract ticked");
  await submit('[data-form="invite"]', { email: "crew1@demoair.example", role: "supervisor" });
  check(E("DB.invites[0].email") === "crew1@demoair.example" && E("DB.invites[0].contracts.join()") === "dbw", "invite a supervisor for Delta BW");
  doc.querySelectorAll('.inv-scopes input').forEach((i) => { i.checked = false; });
  await submit('[data-form="invite"]', { email: "crew2@demoair.example", role: "viewer" });
  check(/Pick at least one contract/.test(doc.querySelector("#invErr").textContent), "someone who isn't an admin needs a contract");
  E("openDrawer('eqForm')"); await sleep(20);
  check(![...doc.querySelectorAll('.drawer select[name=contract] option')].some((o) => o.value === ""), "she can't add equipment to the whole company");
  // Admin of just Delta BW (migration 37): same limits, and the Admins she adds are for Delta BW too.
  E("S.drawer = null; DB.me.role = 'owner'; DB.me.contracts = ['dbw']; render()"); await go("settings");
  check(E("JSON.stringify(myScopeIds())") === '["dbw"]' && doc.querySelector("main fieldset").disabled, "an Admin of one contract sees only it, and not company settings");
  await go("team");
  check(![...doc.querySelectorAll('[data-form="invite"] select[name=role] option')].some((o) => o.value === "owner") && /Admins are added and changed by Sonoran Point/.test(page()),
        "Admins aren't offered: Sonoran Point adds them (migration 42)");
  check(/Sonoran Point/.test(E("api.invite('admin2@demoair.example', 'owner', '', ['dbw']).error")), "and the api refuses an Admin invite");
  doc.querySelector('.inv-scopes input[value="dbw"]').checked = true;
  await submit('[data-form="invite"]', { email: "mgr2@demoair.example", role: "admin" });
  check(E("DB.invites[0].email") === "mgr2@demoair.example" && E("DB.invites[0].contracts.join()") === "dbw", "she adds a Delta BW Manager");
  E("DB.me.contracts = ['ubw', 'dbw']; DB.contracts.find(c => c.id === 'dbw').sort = -1; S.f.eqContract = ''; openDrawer('eqForm')"); await sleep(20);
  check(doc.querySelector('.drawer select[name=contract]').value === "ubw", "adding equipment starts on her own contract");
  E("S.drawer = null; S.view = 'dbw'; openDrawer('empForm')"); await sleep(20);
  check(doc.querySelector('.drawer select[name=contract]').value === "dbw", "or the one she's showing");
  E("S.drawer = null; S.view = null; DB.me.contracts = ['dbw']; render()"); await go("equipment");
  check([...doc.querySelectorAll('#eqContract option')].some((o) => o.value === ""), "the equipment filter still has All contracts");
  // Live, someone limited to Delta BW only gets Delta BW (not BW above it): it's their top, and forms still offer it.
  E("window.__allC = DB.contracts; DB.contracts = DB.contracts.filter(c => c.id === 'dbw'); S.f.eqContract = ''; openDrawer('eqForm')"); await sleep(20);
  check([...doc.querySelectorAll('.drawer select[name=contract] option')].map((o) => o.value).join() === "dbw" && doc.querySelector('.drawer select[name=contract]').value === "dbw",
        "a contract whose parent you can't see still shows (and is picked)");
  E("S.drawer = null; DB.contracts = window.__allC; render()"); await sleep(20);
  E("S.drawer = null; DB.me.role = 'owner'; DB.me.contracts = []; render()"); await sleep(20);
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})();
