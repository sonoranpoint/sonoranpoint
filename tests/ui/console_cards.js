// Master cards and tech cards in the console (migration 50).
const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const dom = new JSDOM("<!doctype html><html><body>" + src + "</body></html>", { runScripts: "dangerously", pretendToBeVisual: true, url: "https://example.test/",
  beforeParse(w) { w.matchMedia = () => ({ matches: false, addEventListener() {} }); w.scrollTo = () => {}; Object.defineProperty(w, "crypto", { value: require("crypto").webcrypto }); } });
dom.window.addEventListener("error", (e) => errors.push(e.message + " @" + e.lineno));
const E = (s) => dom.window.eval(s), doc = dom.window.document;
const page = () => doc.querySelector(".main").textContent.replace(/\s+/g, " ");
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + (t || page().slice(0, 300)))); if (!c) process.exitCode = 1; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const go = async (r) => { dom.window.location.hash = r; await sleep(40); };
const fill = (form, vals) => { for (const [k, v] of Object.entries(vals)) doc.querySelector(`[data-form="${form}"] [name="${k}"]`).value = v; };
const submit = async (form) => { doc.querySelector(`[data-form="${form}"]`).dispatchEvent(new dom.window.Event("submit", { bubbles: true, cancelable: true })); await sleep(40); };
(async () => {
  await sleep(100);
  const id = E("DB.customers[0].id");
  await go("#customer/" + id);
  check(/Master cards/.test(page()) && /master card 1/i.test(page()) && /04:AC:00:00:00:01/.test(page()), "the customer page lists their master cards");
  fill("master", { tag: "04:A1:B2:C3:D4:E5:F6", pin: "4321", pin2: "4321" }); await submit("master");
  check(E(`custOf('${id}').masters.length`) === 2 && /Master card 2/.test(page()), "add a master card to ship with a unit");
  fill("master", { tag: "04A1B2C3D4E5F6", pin: "4321", pin2: "4321" }); await submit("master");
  check(/already in use/.test(page()), "the same card can't be added twice");
  doc.querySelectorAll('[data-act="dropMaster"]')[1].click(); await sleep(40);
  check(E(`custOf('${id}').masters.length`) === 1, "turn one off");
  await go("#team");
  check(/Tech cards/.test(page()) && /Dez/.test(page()), "Team lists the tech cards");
  fill("tech", { label: "Sam", tag: "04112233445566", pin: "1234", pin2: "1234" }); await submit("tech");
  check(/6 to 8 digits/.test(page()), "tech PINs are longer");
  fill("tech", { label: "Sam", tag: "04112233445566", pin: "123456", pin2: "123456" }); await submit("tech");
  check(E("DB.techCards.length") === 2 && /Sam/.test(page()), "add a tech card");
  doc.querySelectorAll('[data-act="dropTech"]')[1].click(); await sleep(40);
  check(E("DB.techCards.length") === 1, "turn a tech card off");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
