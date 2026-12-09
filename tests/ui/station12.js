// Sounds: on by default (the Pi has no test bench to turn them on), turned off/on and tested from Admin menu › Station.
const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [], tones = [];
const dom = new JSDOM("<!doctype html><html><body>" + src + "</body></html>", { runScripts: "dangerously", pretendToBeVisual: true, url: "https://example.test/",
  beforeParse(w) { w.crypto.randomUUID ??= () => require("crypto").randomUUID();
    w.AudioContext = class { constructor() { this.state = "suspended"; this.currentTime = 0; this.destination = {}; w.__resumed = 0; }
      resume() { this.state = "running"; w.__resumed++; return Promise.resolve(); }
      createOscillator() { const o = { type: "", frequency: {}, connect: (g) => g, start() { tones.push(o.frequency.value); }, stop() {} }; return o; }
      createGain() { return { gain: { setValueAtTime() {}, exponentialRampToValueAtTime() {} }, connect: (d) => d }; } }; } });
dom.window.addEventListener("error", (e) => errors.push(e.message));
const E = (s) => dom.window.eval(s), doc = dom.window.document, sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const text = () => doc.querySelector("#screen").textContent.replace(/\s+/g, " ");
const check = (c, m) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + text().slice(0, 300))); if (!c) process.exitCode = 1; };
const click = async (sel, ms = 60) => { const el = doc.querySelector("#screen " + sel); if (!el) throw new Error("no " + sel + " :: " + text().slice(0, 200)); el.click(); await sleep(ms); };
const tap = async (uid, ms = 450) => { E(`handleTag('${uid}')`); await sleep(ms); };
const pin = async (digits) => { for (const d of digits) await click(`[data-pin="${d}"]`, 5); await click(`[data-pin="OK"]`, 450); };
const ALEX = "04BA00000001", MORGAN = "04BA0000000B";
(async () => {
  await sleep(300);
  check(doc.querySelector("#sound").checked, "sounds start on (the test bench switch shows it)");
  E("demoDevice.skip(); wizStart(); S.wiz.code='DEMO0001'"); await E("activate()"); await sleep(300); E("finishSetup()"); await sleep(300);
  tones.length = 0;
  await tap(ALEX); await tap("04DE000101", 600);
  check(tones.length >= 2 && dom.window.__resumed >= 1, "a checkout beeps with nobody touching the screen first (audio is woken up)");
  E("endSession(); endSummary()"); await sleep(50);
  await tap(MORGAN, 100); doc.querySelector("#staffBtn").click(); await sleep(100); await pin("1357");
  await click('[data-act="station"]', 100);
  check(/Sounds ?On/.test(text()) && !!doc.querySelector('#screen [data-act="soundTest"]'), "Admin menu › Station shows Sounds: On, with a Test button");
  tones.length = 0; await click('[data-act="soundTest"]', 1600);
  check(tones.length === 6 && /Playing: checkout, return, error/.test(text()), "Test plays the checkout, return and error sounds");
  await click('[data-act="soundToggle"]', 60);
  check(/Sounds ?Off/.test(text()) && E("S.saved.sound") === false && !doc.querySelector("#sound").checked && JSON.parse(dom.window.localStorage.getItem("station.v2")).sound === false,
    "Turn off saves it on the station");
  tones.length = 0; await click('[data-act="soundTest"]', 1600);
  check(tones.length === 6, "Test still plays when sounds are off (to check the speaker)");
  E("S.overlay=null; S.staff=null; renderLayer()"); await sleep(50);
  tones.length = 0; await tap(ALEX); await tap("04DE000101", 600);
  check(tones.length === 0, "with sounds off, taps are silent");
  E("endSession(); endSummary()"); await sleep(50);
  await tap(MORGAN, 100); doc.querySelector("#staffBtn").click(); await sleep(100); await pin("1357"); await click('[data-act="station"]', 100);
  await click('[data-act="soundToggle"]', 60);
  check(/Sounds ?On/.test(text()) && E("S.saved.sound") === true, "and back on");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
