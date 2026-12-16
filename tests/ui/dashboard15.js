// Guests (migration 49): people without a badge who borrowed something at a station.
const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const dom = new JSDOM(src, { runScripts: "dangerously", pretendToBeVisual: true, url: "https://app.example.test/?demo#employees" });
dom.window.addEventListener("error", (e) => errors.push(e.message));
const E = (s) => dom.window.eval(s), doc = dom.window.document, sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + String(t ?? "").slice(0, 400))); if (!c) process.exitCode = 1; };
const wrap = () => doc.querySelector(".wrap");
(async () => {
  await sleep(400);
  check(!/Pat Kim/.test(wrap().textContent) && doc.querySelector('[data-seg="empShow:guests"]'), "guests aren't on the Everyone list; there's a Guests filter");
  doc.querySelector('[data-seg="empShow:guests"]').click(); await sleep(20);
  check(/Pat Kim/.test(wrap().textContent) && /Guest · FAA · lent by Priya Shah/.test(wrap().textContent) && /Everything back/.test(wrap().textContent), "Guests lists the guest, their company and who lent to them", wrap().textContent);
  wrap().querySelector('[data-open="employee:g1"]').click(); await sleep(20);
  const d = doc.querySelector(".drawer")?.textContent || "";
  check(/Pat Kim/.test(d) && /Company or agency\s*FAA/.test(d) && /Borrowed Radio 05/.test(d) && /tapped Radio 05 back in/.test(d), "the guest's panel shows their details and history", d);
  E("S.drawer = null"); dom.window.location.hash = "#activity"; await sleep(30);
  check(/Pat Kim \(guest, FAA\)/.test(wrap().textContent), "activity names them as a guest");
  // Holding something: shown as a guest wherever the holder is named.
  E("const q = DB.equipment.find(x => !x.holder && x.status === 'available'); q.holder = 'g1'; q.out_at = Date.now(); window.__q = q.id; render()");
  check(E("api.equipment().find(x => x.id === window.__q).holderName") === "Pat Kim (guest, FAA)", "an item a guest has says who has it");
  check(!E("api.employees().some(e => e.id === 'g1')"), "guests stay out of the people lists");
  // Master cards (migration 50): never a person; Admins see them under Settings and can turn one off.
  check(!E("api.employees().some(e => e.master)"), "master cards aren't people");
  E("S.drawer = null"); dom.window.location.hash = "#settings"; await sleep(30);
  check(/Master cards/.test(wrap().textContent) && /Master card 1/.test(wrap().textContent), "Settings lists the master cards");
  wrap().querySelector('[data-act="dropMaster"]').click(); await sleep(20);
  check(!E("DB.employees.find(e => e.id === 'mc1').active") && /No master cards/.test(wrap().textContent), "a lost card is turned off from the dashboard");
  // Accounts (migration 51): a paused account the person can see shows a note on every page.
  E("DB.accounts = [{ contract_id: 'x', name: 'Delta BW', status: 'paused', paused_reason: 'trial_ended' }]; render()"); await sleep(20);
  check(/Delta BW is paused because its trial ended/.test(doc.body.textContent), "a paused account shows a note");
  E("DB.accounts = [{ contract_id: 'x', name: 'Delta BW', status: 'trial', trial_ends_at: Date.now() + 2 * 864e5, pause_at_trial_end: true }]; render()"); await sleep(20);
  check(/Delta BW's trial ends/.test(doc.body.textContent), "and an account's trial ending this week");
  E("DB.accounts = []; render()");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
