// Phone app (migration 46) on its built-in demo: sign in, vehicles, pre-shift with a problem, report a problem, PIN, sign out.
const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const mk = (url) => new JSDOM("<!doctype html><html><body>" + src + "</body></html>", { runScripts: "dangerously", pretendToBeVisual: true, url,
  beforeParse(w) { w.SP_CONFIG = {}; w.matchMedia = () => ({ matches: false, addEventListener() {} }); w.scrollTo = () => {}; w.CSS = { escape: (s) => s };
    w.createImageBitmap = () => Promise.reject(new Error("no canvas")); w.URL.createObjectURL = () => ""; } });
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + String(t ?? "").slice(0, 400))); if (!c) process.exitCode = 1; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
(async () => {
  const dom = mk("https://app.sonoranpoint.com/m/?demo&c=demo&v=v1");
  dom.window.addEventListener("error", (e) => errors.push(e.message));
  const doc = dom.window.document, E = (s) => dom.window.eval(s), text = () => doc.querySelector("#app").textContent.replace(/\s+/g, " ");
  const click = async (sel) => { const el = doc.querySelector(sel); if (!el) throw new Error("missing " + sel + " :: " + text().slice(0, 200)); el.click(); await sleep(80); };
  const submit = async (sel, vals) => { const f = doc.querySelector(sel); for (const [k, v] of Object.entries(vals)) f.elements[k].value = v; f.dispatchEvent(new dom.window.Event("submit", { bubbles: true, cancelable: true })); await sleep(150); };
  await sleep(50);
  check(/Sign in with your employee number and phone PIN/.test(text()) && !doc.querySelector('[name=company]:not([type=hidden])'), "opened from a vehicle label: sign in, the company comes from the link");
  await submit('[data-form="signin"]', { number: "E1001", pin: "9999" });
  check(/don't match/.test(text()), "a wrong PIN is refused");
  await submit('[data-form="signin"]', { number: "E1001", pin: "1234" });
  check(/Lav truck 1/.test(text()) && /Pre-shift inspection/.test(text()) && E("S.view") === "vehicle", "signed in, it goes straight to the vehicle on the label");
  check(!!E("JSON.parse(localStorage.getItem('sp.mobile.session')).token"), "stays signed in on the phone");
  await click('[data-act="inspect"][data-kind="pre"]');
  check(/Step 1 of 6/.test(text()) && /Tires and wheels/.test(text()) && /What to look for/.test(text()) && /No cuts, bulges/.test(text()) && !doc.querySelector('[data-act="next"]'),
    "the pre-shift starts at step 1 with what to look for, and needs an answer");
  await click('[data-act="answer"][data-item="tires"][data-ok="1"]');
  check(/Step 2 of 6/.test(text()) && /Lights, beacon and horn/.test(text()), "looks good goes straight to the next step");
  await click('[data-act="stepBack"]');
  check(/Step 1 of 6/.test(text()) && doc.querySelector('[data-act="answer"][data-ok="1"]').getAttribute("aria-pressed") === "true" && !!doc.querySelector('[data-act="next"]'), "back shows the earlier answer");
  await click('[data-act="next"]');
  await click('[data-act="answer"][data-item="lights"][data-ok="1"]'); await click('[data-act="answer"][data-item="brakes"][data-ok="1"]');
  await click('[data-act="answer"][data-item="hose"][data-ok="0"]');
  check(/Step 4 of 6/.test(text()) && !!doc.querySelector('[data-note="hose"]') && !!doc.querySelector('[data-photo="hose"]'), "a problem stays on the step and asks what's wrong and for a photo");
  await click('[data-act="next"]');
  check(/Say what's wrong/.test(text()) && /Step 4 of 6/.test(text()), "a problem needs a note before moving on");
  doc.querySelector('[data-note="hose"]').value = "Valve drips";
  await click('[data-act="next"]');
  check(/Add a photo for each problem/.test(text()) && E("S.form.answers.hose.note") === "Valve drips", "a problem needs a photo (and the note is kept)");
  await E("addPhoto('hose', new Blob(['fake'], { type: 'image/jpeg' }))"); await sleep(120);
  check(E("S.form.answers.hose.photos.length") === 1 && !!E("S.form.answers.hose.photos[0].id") && doc.querySelectorAll(".thumb").length === 1, "the photo uploads and shows");
  await click('[data-act="next"]');
  await click('[data-act="answer"][data-item="tank"][data-ok="1"]'); await click('[data-act="answer"][data-item="body"][data-ok="1"]');
  check(/Check and submit/.test(text()) && doc.querySelectorAll(".rv").length === 6 && /1 problem/.test(text()) && /Valve drips/.test(text()), "the last step leads to a review of every answer");
  await click('[data-act="goStep"][data-i="3"]');
  check(/Step 4 of 6/.test(text()) && doc.querySelector('[data-note="hose"]').value === "Valve drips", "tapping a step on the review goes back to it");
  await click('[data-act="next"]'); await click('[data-act="next"]'); await click('[data-act="next"]');
  check(/Check and submit/.test(text()), "and Next walks back to the review");
  const oos = doc.querySelector('[data-act-change="oos"]'); oos.checked = true; oos.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(60);
  check(!!doc.querySelector('[data-photo="tag"]'), "taking it out of service offers the OOS tag photo");
  await E("addPhoto('tag', new Blob(['tag'], { type: 'image/jpeg' }))"); await sleep(120);
  await click('[data-act="submitInspect"]'); await sleep(150);
  check(E("demo.db.inspections.length") === 1 && E("demo.db.inspections[0].problems") === 1 && E("demo.db.vehicles[0].status") === "maintenance", "pre-shift saved with the problem; truck out of service");
  check(/Out of service/.test(text()) && /Pre-shift: Hoses/.test(text()) && /Pre-shift saved with 1 problem/.test(doc.querySelector("#toast").textContent), "the vehicle shows it, with the open problem");
  check(doc.querySelector('[data-act="inspect"][data-kind="post"]').classList.contains("primary") && !doc.querySelector('[data-act="inspect"][data-kind="pre"]').classList.contains("primary"),
    "after today's pre-shift, the post-shift is the one that stands out");
  check(/Lav truck 1 48734/.test(doc.querySelector("main h2").textContent), "the vehicle shows its asset number");
  // Report a problem any time
  await click('[data-act="report"]');
  await click('[data-act="submitReport"]');
  check(/Pick what's wrong/.test(text()), "a report needs a reason");
  const sel = doc.querySelector("[data-reason]"); sel.value = "other"; sel.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(60);
  doc.querySelector("[data-text]").value = "Mirror cracked"; doc.querySelector("[data-notes]").value = "Hit by a cart at gate B4";
  await click('[data-act="submitReport"]'); await sleep(150);
  check(E("demo.db.problems.some(p => p.reason === 'Mirror cracked' && p.notes === 'Hit by a cart at gate B4')"), "report a problem mid-shift");
  // Home list
  await click('[data-act="home"]'); await sleep(100);
  check(/Pick the vehicle you're inspecting/.test(text()) && /Lav truck 2/.test(text()) && /Van/.test(text()) && /needs attention/.test(text()), "home lists the vehicles and flags the one that needs attention");
  // PIN and sign out
  await click('[data-act="me"]');
  await submit('[data-form="pin"]', { old: "0000", new: "5678" });
  check(/don't match/.test(text()), "changing the PIN needs the current one");
  await submit('[data-form="pin"]', { old: "1234", new: "5678" });
  check(E("demo.db.people[0].pin") === "5678", "change your PIN");
  await click('[data-act="signout"]');
  check(/Sign in/.test(text()) && !E("localStorage.getItem('sp.mobile.session')"), "sign out");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})();
