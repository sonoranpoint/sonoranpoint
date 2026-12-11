// Badges (migration 48): you can replace your own, and a Supervisor can badge another Supervisor, but not someone above them.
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
const PRIYA = "04BA0000000C";
(async () => {
  await sleep(300);
  E("demoDevice.skip(); wizStart(); S.wiz.code='DEMO0001'"); await E("activate()"); await sleep(300); E("finishSetup()"); await sleep(300);
  // A second Supervisor to badge.
  E("const j = demo.db.employees.find(e => e.name === 'Jordan Lee') || demo.db.employees[1]; demo.setAccess(j, 'supervisor'); j.pin = '9999'; demo.save()");
  const jordan = E("demo.db.employees.find(e => e.access === 'supervisor' && e.name !== 'Priya Shah')"), morgan = E("demo.db.employees.find(e => e.access === 'owner')");
  const priyaId = E("demo.db.employees.find(e => e.name === 'Priya Shah').id");
  await tap(PRIYA, 100); doc.querySelector("#staffBtn").click(); await sleep(100); await pin("1470");
  const open = async (id) => { await click('[data-act="people"]', 60); await click(`[data-pick="person:${id}"]`, 60); };
  await open(jordan.id);
  check(!doc.querySelector('#screen [data-act="replaceBadge"]').disabled && !doc.querySelector('#screen [data-pick^="setrole:"]') && /You can give them a badge/.test(text()),
    "a Supervisor can badge another Supervisor (but not change their role)");
  await click('[data-act="replaceBadge"]'); await tap("04BA0000C0DE", 600);
  check(E(`demo.db.employees.find(e => e.id === '${jordan.id}').badge_uid`) === "04BA0000C0DE" && /New badge for/.test(text()), "and the new badge is saved");
  await click('[data-act="menu"]', 60); await open(morgan.id);
  check(doc.querySelector('#screen [data-act="replaceBadge"]').disabled, "but not an Admin above them");
  await click('[data-act="menu"]', 60); await open(priyaId);
  check(!doc.querySelector('#screen [data-act="replaceBadge"]').disabled, "and can replace their own badge");
  await click('[data-act="replaceBadge"]'); await tap("04BA0000BEEF", 600);
  check(E(`demo.db.employees.find(e => e.id === '${priyaId}').badge_uid`) === "04BA0000BEEF" && E("S.staff.emp.badge_uid") === "04BA0000BEEF", "their own new badge is saved and they stay signed in");
  await click('[data-act="menu"]', 60); await open(jordan.id);
  check(/Jordan|Supervisor/.test(text()) && !/wrong|not allowed/i.test(text()), "and can keep working after the swap");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
