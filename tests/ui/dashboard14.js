// Phone layout (redesign stage 9): tab bar, Show switcher inside the menu.
const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const dom = new JSDOM(src, { runScripts: "dangerously", pretendToBeVisual: true, url: "https://app.example.test/?demo#overview" });
dom.window.addEventListener("error", (e) => errors.push(e.message));
const E = (s) => dom.window.eval(s), doc = dom.window.document, sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + String(t ?? "").slice(0, 400))); if (!c) process.exitCode = 1; };
(async () => {
  await sleep(400);
  const tabs = () => [...doc.querySelectorAll(".tabbar a, .tabbar button")];
  check(tabs().map((x) => x.textContent.replace(/\d+/g, "").trim()).join(",") === "Home,Equipment,People,More", "the tab bar has Home, Equipment, People and More", tabs().map((x) => x.textContent).join(","));
  const n = E("attentionItems().filter(x => !x.acked).length");
  check(doc.querySelector(".tabbar a.on")?.getAttribute("href") === "#overview" && doc.querySelector(".tabbar .n")?.textContent === String(n), "Home is lit and carries the needs-attention count");
  dom.window.location.hash = "#shifts"; await sleep(20);
  check(doc.querySelector(".tabbar a.on")?.getAttribute("href") === "#employees", "Shifts lights People (it lives there)");
  dom.window.location.hash = "#stations"; await sleep(20);
  check(doc.querySelector(".tabbar button.on")?.dataset.act === "navOpen", "Stations lights More");
  doc.querySelector(".tabbar button").click(); await sleep(15);
  check(E("S.navOpen") && doc.querySelector(".app.navopen"), "More opens the full menu");
  const m = doc.querySelector(".side #viewSelM");
  check(m, "the menu carries the Show switcher for phones");
  const id = m.options[1].value; m.value = id; m.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(15);
  check(E("S.view") === id && doc.querySelector("#viewSel").value === id, "and it changes what's shown, like the one at the top");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
