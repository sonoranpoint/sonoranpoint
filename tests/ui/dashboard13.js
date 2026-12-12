// Empty pages and "?" tips (redesign stage 7).
const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const dom = new JSDOM(src, { runScripts: "dangerously", pretendToBeVisual: true, url: "https://app.example.test/?demo#equipment" });
dom.window.addEventListener("error", (e) => errors.push(e.message));
const E = (s) => dom.window.eval(s), doc = dom.window.document, sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + String(t ?? "").slice(0, 400))); if (!c) process.exitCode = 1; };
const go = async (r) => { dom.window.location.hash = "#" + r; await sleep(25); };
const wrap = () => doc.querySelector(".wrap");
(async () => {
  await sleep(400);
  // A search that finds nothing offers to clear it.
  E('S.f.eqSearch = "zzzz"; render()'); await sleep(10);
  check(/Nothing matches/.test(wrap().textContent) && wrap().querySelector('[data-act="clearEqFilters"]'), "a search with no results says so and offers Clear filters");
  wrap().querySelector('[data-act="clearEqFilters"]').click(); await sleep(10);
  check(E("S.f.eqSearch") === "" && wrap().querySelectorAll(".eqgroup").length > 0, "Clear filters brings the list back");
  // A company with nothing yet: every page says what it's for and offers the first step.
  E("for (const k of ['txns','alerts','problems','loans','inspections','occs','taps','audit']) if (Array.isArray(DB[k])) DB[k] = []; DB.equipment = []; DB.employees = DB.employees.filter(e => e.role !== 'employee'); DB.shifts = []; DB.stations = []; render()"); await sleep(10);
  check(/No equipment yet/.test(wrap().textContent) && wrap().querySelector('.emptybox [data-act="newEq"]') && wrap().querySelector('.emptybox a[href="#import-equipment"]'), "Equipment: Add equipment or import a spreadsheet");
  await go("stations"); check(/No stations yet/.test(wrap().textContent) && wrap().querySelector('.emptybox [data-act="addStation"]'), "Stations: Add a station");
  await go("shifts"); check(/No shifts yet/.test(wrap().textContent) && wrap().querySelector('.emptybox [data-open="shiftForm:"]'), "Shifts: Add your first shift");
  wrap().querySelector('.emptybox [data-open="shiftForm:"]').click(); await sleep(15);
  check(E("S.drawer?.kind") === "shiftForm", "and that opens the new shift form");
  E("S.drawer = null; render()");
  await go("overview");
  const setup = doc.querySelector(".setup");
  check(setup && /2 of 5/.test(setup.textContent) && setup.querySelector('[data-act="newEq"]') && setup.querySelector('[data-act="newEmp"]') && setup.querySelector('a[href="#import-employees"]'), "Home shows the set-up steps with buttons that do each one", setup?.textContent);
  // "?" tips
  E("S.drawer = null; render()"); await go("settings");
  const q = doc.querySelector(".tipq");
  check(q && doc.getElementById(q.getAttribute("aria-describedby"))?.textContent.length > 20, "Settings explains time limits with a ? tip");
  q.click(); await sleep(10);
  check(q.closest(".tipw").classList.contains("open"), "tapping ? shows the tip (phones have no hover)");
  doc.body.click(); await sleep(10);
  check(!doc.querySelector(".tipw.open"), "tapping anywhere else hides it");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
