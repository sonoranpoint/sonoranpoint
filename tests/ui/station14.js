// Screen saver after a while on the waiting screen; touch or a badge tap wakes it. Category left out when the name says it.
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
const tap = async (uid, ms = 450) => { E(`handleTag('${uid}')`); await sleep(ms); };
const on = () => !!doc.querySelector("#saver.on");
(async () => {
  await sleep(300);
  E("demoDevice.skip(); wizStart(); S.wiz.code='DEMO0001'"); await E("activate()"); await sleep(300); E("finishSetup()"); await sleep(300);
  check(E("catLabel('Battery', 'Battery 01')") === "" && E("catLabel('Batteries', 'Battery 02')") === "" && E("catLabel('Radios', 'radio 3')") === ""
        && E("catLabel('Vehicles', 'Lav truck')") === "Vehicles" && E("catLabel('', 'X')") === "", "the category is left out when the name already says it");
  E("S.saverAfter = 50"); await sleep(80); E("saverTick()");
  check(on() && /Tap your badge to start/.test(text()), "after a while on the waiting screen the screen saver comes on");
  const spot = E("S.saverSpot.at"); E("S.saverSpot.at -= 31000"); E("saverTick()");
  check(E("S.saverSpot.at") !== spot, "it moves every 30 seconds");
  doc.querySelector("#saver").dispatchEvent(new dom.window.Event("pointerdown", { bubbles: true })); await sleep(20);
  check(!on(), "a touch wakes it");
  await sleep(80); E("saverTick()"); check(on(), "and it comes back after another quiet spell");
  await tap("04BA00000001", 450);
  check(!on() && E("S.screen") === "session", "a badge tap wakes it and starts checking out straight away");
  E("S.saverAfter = 1"); await sleep(20); E("saverTick()");
  check(!on(), "never during a checkout");
  E("endSession(); endSummary()"); await sleep(50);
  E("S.saverAfter = 60000"); E("saverTick()"); check(!on(), "not before the wait is up");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
