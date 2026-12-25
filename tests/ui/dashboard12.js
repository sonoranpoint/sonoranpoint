// Shift handoff page (redesign stage 6).
const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const dom = new JSDOM(src, { runScripts: "dangerously", pretendToBeVisual: true, url: "https://app.example.test/?demo#handoff" });
dom.window.addEventListener("error", (e) => errors.push(e.message));
const E = (s) => dom.window.eval(s), doc = dom.window.document, sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + String(t ?? "").slice(0, 400))); if (!c) process.exitCode = 1; };
const click = async (sel) => { const el = doc.querySelector(sel); if (!el) throw new Error("missing " + sel); el.click(); await sleep(15); };
(async () => {
  await sleep(400); let printed = 0; dom.window.print = () => { printed++; };
  const txt = () => doc.querySelector(".wrap").textContent;
  check(E("S.route") === "handoff" && /shift handoff/.test(txt()) && doc.querySelector(".sectabs a.on")?.textContent === "Shift handoff", "Reports has a Shift handoff tab that opens the page", txt());
  const outN = E("handCurrent()[1].out.length");
  check(new RegExp(`Still checked out \\(${outN}\\)`).test(txt()) && /overdue/.test(txt()) && /Open problems/.test(txt()), `lists what's still out (${outN}), overdue and problems`, txt());
  // Which shift is picked first depends on the time of day; use one whose contract has vehicles
  const withVeh = E("(handReports().find(r => handoffData(r).vs.length) || {}).key");
  if (withVeh && E("handCurrent()[1].vs.length") === 0) { const p0 = doc.querySelector("#handPick"); p0.value = withVeh; p0.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(15); }
  check(withVeh && /Vehicle inspections today/.test(txt()), "shows today's vehicle inspections");
  const ended = E("handReports().find(r => !r.inProgress && !r.ack).key");
  const pick = doc.querySelector("#handPick"); pick.value = ended; pick.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(15);
  const note = doc.querySelector("#handNote"); note.value = "PDA 02 back Monday"; note.dispatchEvent(new dom.window.Event("input", { bubbles: true }));
  await click('[data-act="handPrint"]'); await sleep(80);
  check(printed === 1, "Print prints the page");
  const text = E("handoffText(...(c => c)(handCurrent()))");
  check(/STILL CHECKED OUT/.test(text) && /PDA 02 back Monday/.test(text), "the email text has the list and the notes", text);
  await click('[data-act="handSign"]');
  check(E(`DB.reportAcks["${ended}"]?.note`) === "PDA 02 back Monday" && /Signed off by/.test(txt()), "Sign off saves the notes with the shift report");
  dom.window.location.hash = "#shifts"; await sleep(20);
  E(`openDrawer("report", "${ended}")`); await sleep(10);
  await click('.drawer [data-act="openHandoff"]'); await sleep(20);
  check(E("S.route") === "handoff" && E("S.f.handoff") === ended && !E("S.drawer"), "a shift report opens its handoff page");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
