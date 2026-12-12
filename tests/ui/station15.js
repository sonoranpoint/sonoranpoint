// Lending to guests (migration 49): a supervisor lends items to a visitor with no badge; anyone taps them back in.
const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const dom = new JSDOM("<!doctype html><html><body>" + src + "</body></html>", { runScripts: "dangerously", pretendToBeVisual: true, url: "https://example.test/",
  beforeParse(w) { w.crypto.randomUUID ??= () => require("crypto").randomUUID(); } });
dom.window.addEventListener("error", (e) => errors.push(e.message));
const E = (s) => dom.window.eval(s), doc = dom.window.document, sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const text = () => doc.querySelector("#screen").textContent.replace(/\s+/g, " ");
const check = (c, m) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + text().slice(0, 300))); if (!c) process.exitCode = 1; };
const click = async (sel, ms = 60) => { const el = doc.querySelector("#screen " + sel); if (!el) throw new Error("no " + sel + " :: " + text().slice(0, 200)); el.click(); await sleep(ms); };
const tap = async (uid, ms = 450) => { E(`handleTag('${uid}')`); await sleep(ms); };
const pin = async (digits) => { for (const d of digits) await click(`[data-pin="${d}"]`, 5); await click(`[data-pin="OK"]`, 450); };
const type = (s) => { for (const ch of s) E(`kbPress(${JSON.stringify(ch === " " ? "SPACE" : ch)})`); };
const PRIYA = "04BA0000000C";
(async () => {
  await sleep(300);
  E("demoDevice.skip(); wizStart(); S.wiz.code='DEMO0001'"); await E("activate()"); await sleep(300); E("finishSetup()"); await sleep(300);
  const free = E("demo.db.equipment.filter(q => q.status === 'available' && !q.current_employee_id && q.nfc_uid).slice(0, 3).map(q => ({ uid: q.nfc_uid, id: q.id, name: q.name }))");
  await tap(PRIYA, 100); doc.querySelector("#staffBtn").click(); await sleep(100); await pin("1470");
  check(doc.querySelector('#screen [data-act="guest"]') && /Lend to a guest/.test(text()), "a Supervisor sees Lend to a guest in the admin menu");
  await click('[data-act="guest"]');
  await click('[data-act="primary"]');
  check(/Enter the guest's name/.test(text()), "it asks for the guest's name first");
  type("PAT KIM"); E('kbPress("NEXT")'); await sleep(20); type("FAA"); await sleep(20);
  check(E("S.staff.form.name") === "Pat Kim" && E("S.staff.form.company") === "FAA", "name and company typed on the screen keyboard (company stays in capitals)");
  await click('[data-act="primary"]');
  check(/Tap the items to lend/.test(text()) && /Pat Kim/.test(text()) && /FAA/.test(text()), "then it asks for the items");
  await tap(PRIYA, 300);
  check(E("S.staff") && /That's your own fob/.test(text()), "a badge isn't taken as an item");
  await tap(free[0].uid, 500); await tap(free[1].uid, 500);
  const g = E("demo.db.employees.find(e => e.is_guest)");
  check(g && g.name === "Pat Kim" && g.guest_company === "FAA" && E(`demo.db.equipment.find(q => q.id === '${free[0].id}').current_employee_id`) === g.id
        && E(`demo.db.equipment.find(q => q.id === '${free[1].id}').current_employee_id`) === g.id, "both items are checked out to the guest");
  check(E(`!!demo.db.equipment.find(q => q.id === '${free[0].id}').due_at`) && /Due back by/.test(text()), "with a due time");
  check(E("demo.db.employees.filter(e => e.is_guest).length") === 1, "the second item goes to the same guest, not a new one");
  await tap(free[0].uid, 500);
  check(/checked out to Pat Kim/.test(text()), "tapping an item they already have says who has it");
  await click('[data-act="guestDone"]');
  check(/Lent to Pat Kim/.test(text()) && /2 items/.test(text()), "Done shows a summary");
  await click('[data-act="menu"]'); await click('[data-act="people"]');
  check(!/Pat Kim/.test(text()), "guests aren't on the station's employee list");
  await click('[data-act="exit"]', 200);
  // Anyone taps it back in.
  const worker = E("demo.db.employees.find(e => !e.is_guest && e.active && e.badge_uid && !e.access)");
  await tap(worker.badge_uid, 300); await tap(free[0].uid, 600);
  const last = E("demo.db.txns[demo.db.txns.length - 1]");
  check(E(`demo.db.equipment.find(q => q.id === '${free[0].id}').current_employee_id`) == null && last.action === "checkin" && last.flags.includes("guest_return") && !last.flags.includes("returned_by_other"),
    "an employee taps the flashlight back in; it's not flagged as returned by someone else");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
