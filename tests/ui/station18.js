// "Other" problem reason: a text box with the on-screen keyboard, at the station's Report a problem and after returns.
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
const click = async (sel, ms = 40) => { const el = doc.querySelector("#screen " + sel); if (!el) throw new Error("no " + sel + " :: " + text().slice(0, 200)); el.click(); await sleep(ms); };
const tap = async (uid, ms = 450) => { E(`handleTag('${uid}')`); await sleep(ms); };
const type = async (s) => { for (const c of s) await click(`[data-nk="${c === " " ? "SPACE" : c}"]`, 5); };
const ALEX = "04BA00000001";
(async () => {
  await sleep(300);
  E("demoDevice.skip(); wizStart(); S.wiz.code='DEMO0001'"); await E("activate()"); await sleep(300); E("finishSetup()"); await sleep(300);
  E("S.flashOff = true");
  const other = E("reasons().find(r => r.label === 'Other').id"), dmg = E("reasons().find(r => r.label === 'Damaged').id");
  const items = E("demo.db.equipment.filter(q => q.status === 'available' && !q.current_employee_id && q.nfc_uid && !q.problem).slice(0, 3).map(q => ({ uid: q.nfc_uid, id: q.id, name: q.name }))");

  // Report a problem during a visit
  await tap(ALEX, 200);
  await click("#reportBtn"); await tap(items[0].uid, 200);
  await click(`[data-reason="${dmg}"]`);
  check(!!doc.querySelector("#screen .note-box") && /optional/.test(text()) && !doc.querySelector('#screen [data-nk="SEND"]').disabled, "other reasons open the text box too, but words are optional");
  await click('[data-nk="SEND"]', 400);
  check(/Damaged\. A supervisor/.test(text()) && E(`demo.db.problems.find(p => p.equipment_id === '${items[0].id}').notes`) === null, "sending with nothing typed works");
  await click("#reportBtn"); await tap(items[1].uid, 200);
  await click(`[data-reason="${other}"]`);
  check(!!doc.querySelector("#screen .note-box") && !!doc.querySelector('#screen [data-nk="Q"]'), "Other opens a text box with a keyboard");
  check(doc.querySelector('#screen [data-nk="SEND"]').disabled, "Send waits until something is typed");
  await type("HANDLE CRACKE");
  await click('[data-nk="DEL"]', 5); await type("ED");
  check(text().includes("Handle cracked"), "it types in sentence case, and ⌫ deletes");
  check(E("sessMs()") === E("NOTE_MS"), "more time to type before it signs out");
  await click('[data-nk="BACK"]');
  check(!!doc.querySelector(`#screen [data-reason="${other}"]`), "Back goes back to the reasons");
  await click(`[data-reason="${other}"]`); await type("HANDLE CRACKED");
  await click('[data-nk="SEND"]', 400);
  const p = E(`JSON.stringify(demo.db.problems.find(p => p.equipment_id === '${items[1].id}'))`);
  check(p && JSON.parse(p).notes === "Handle cracked" && JSON.parse(p).reason === "Other", "the report is sent with what they typed");
  check(/Other: Handle cracked/.test(text()), "the list shows what they typed");

  // Optional words go with any reason
  await click("#reportBtn"); await tap(items[0].uid, 200);
  const nc = E("reasons().find(r => r.label === 'Not charging').id");
  await click(`[data-reason="${nc}"]`); await type("CABLE FRAYED"); await click('[data-nk="SEND"]', 400);
  check(E(`demo.db.problems.find(p => p.equipment_id === '${items[0].id}' && p.reason === 'Not charging').notes`) === "Cable frayed", "words typed for another reason are sent too");
  await click("#doneBtn", 150); E("endSummary(); S.check = null; S.screen = 'idle'; render()"); await sleep(30);

  // After returns
  await tap(ALEX, 200); await tap(items[2].uid, 400); await click("#doneBtn", 150);
  E("endSummary(); S.check = null; S.screen = 'idle'; render()"); await sleep(30);
  await tap(ALEX, 200); await tap(items[2].uid, 400); await click("#doneBtn", 150);
  check(E("S.screen") === "check", "(returned: asks about problems)");
  await click("#ckYes");
  await click(`[data-ck-item="${items[2].id}"][data-ck-reason="${other}"]`);
  check(!!doc.querySelector("#screen .note-box") && text().includes(items[2].name), "Other after a return opens the text box too");
  await type("LIGHT WONT TURN ON"); await click('[data-nk="SEND"]');
  check(E("S.check.step") === "report" && text().includes("Light wont turn on") && !!doc.querySelector(`#screen [data-ck-reason="${other}"].on`), "Save picks Other and shows the words under the item");
  await click("#ckSend", 500);
  const p2 = E(`JSON.stringify(demo.db.problems.find(p => p.equipment_id === '${items[2].id}'))`);
  check(p2 && JSON.parse(p2).notes === "Light wont turn on", "sent with the words");
  check(/Other: Light wont turn on/.test(text()), "the green summary lists it");
  check(!errors.length, "no script errors" + (errors.length ? ": " + errors.join("; ") : ""));
  process.exit();
})();
