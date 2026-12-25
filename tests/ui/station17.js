// Station 2.0: dark screen, centered waiting screen with the reader arrow, full-screen result after each tap, Admin menu icons.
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
const ALEX = "04BA00000001", PRIYA = "04BA0000000C";
(async () => {
  await sleep(300);
  E("demoDevice.skip(); wizStart(); S.wiz.code='DEMO0001'"); await E("activate()"); await sleep(300); E("finishSetup()"); await sleep(300);
  check(/^station-2\.0\.0/.test(E("VERSION")), "version is 2.0.0");
  check(E("getComputedStyle(document.documentElement).getPropertyValue('--screen').trim()") === "#0e1622", "the screen is dark");

  // Waiting screen
  check(!!doc.querySelector("#screen .idle2 h2") && /Tap your badge/.test(text()) && !doc.querySelector("#screen .steps"), "waiting screen: just Tap your badge, centered, no step chips");
  check(!!doc.querySelector("#screen .reader.at-below") && /Reader/.test(text()), "an arrow points at the reader, below the screen by default");

  // A tap shows the full-screen result
  const free = E("demo.db.equipment.filter(q => q.status === 'available' && !q.current_employee_id && q.nfc_uid && !q.problem).slice(0, 2).map(q => ({ uid: q.nfc_uid, id: q.id, name: q.name }))");
  await tap(ALEX, 200);
  check(!doc.querySelector("#flash"), "signing in doesn't flash");
  await tap(free[0].uid, 500);
  const fl = doc.querySelector("#flash");
  check(fl && fl.classList.contains("ok") && /Checked out to you/.test(fl.textContent) && fl.textContent.includes(free[0].name), "checking out turns the screen green with the item's name");
  check(/Tap the next item, or press Done/.test(fl.textContent), "and says what to do next");
  check(text().includes(free[0].name) && !!doc.querySelector("#screen .results"), "the list underneath has it too");
  await sleep(1900);
  check(!doc.querySelector("#flash"), "it goes away on its own");
  await tap(free[0].uid, 500);
  check(!doc.querySelector("#flash") && doc.querySelector("#screen .results")?.textContent.includes(free[0].name), "returning doesn't flash: it just joins the list");
  // Something that can't go out: red, stays longer, a touch closes it
  E(`demo.db.equipment.find(q => q.id === '${free[1].id}').status = 'maintenance'; demo.save()`);
  E(`S.saved.cache.equipment.find(q => q.id === '${free[1].id}').status = 'maintenance'`);
  await tap(free[1].uid, 500);
  const bad = doc.querySelector("#flash");
  check(bad?.classList.contains("bad") && /Can't check out/.test(bad.textContent) && /out of service/.test(bad.textContent), "an out-of-service item turns it red and says why");
  check(/Touch the screen to go back/.test(bad.textContent), "red says how to close it");
  await sleep(2000);
  check(!!doc.querySelector("#flash"), "red stays up longer");
  doc.querySelector("#flash").click(); await sleep(30);
  check(!doc.querySelector("#flash"), "a touch closes it");
  await tap(free[0].uid, 300);
  check(!!doc.querySelector("#flash"), "(flash up again)");
  await click("#doneBtn", 100);
  check(!doc.querySelector("#flash") && !E("S.flash"), "Done clears it");
  E("endSummary(); S.check = null; S.screen = 'idle'; render()"); await sleep(30);
  // Bring things back, then Done (or the timer): green check, everything brought back listed
  await tap(ALEX, 200); await tap(free[0].uid, 400);
  check(!doc.querySelector("#flash"), "(return: no flash)");
  await click("#doneBtn", 150);
  if (E("S.screen") === "check") await click("#ckNo", 150);
  const sum = doc.querySelector("#screen .summary");
  check(sum?.classList.contains("good") && sum.querySelector(".sum-check") && /Checked in/.test(sum.textContent)
        && sum.querySelector(".sum-col.ins")?.textContent.includes(free[0].name), "Done: green check, Checked in, and the list of what was brought back");
  E("endSummary()"); await sleep(30);
  await tap(ALEX, 200); E(`handleTag('${free[0].uid}')`); await sleep(300); E(`handleTag('${free[0].uid}')`); await sleep(400);
  E("S.session.last = Date.now() - SESSION_MS - 10"); await sleep(700);
  if (E("S.screen") === "check") await click("#ckNo", 150);
  check(doc.querySelector("#screen .summary.good .sum-col.ins")?.textContent.includes(free[0].name), "the timer running out shows the same confirmation");
  E("endSummary()"); await sleep(30);

  // Admin menu: icons, and the reader arrow can be moved
  await tap(PRIYA, 100); doc.querySelector("#staffBtn").click(); await sleep(100); await pin("1470");
  const tiles = [...doc.querySelectorAll("#screen .tile")];
  check(tiles.length >= 3 && tiles.every((t) => t.querySelector(".ti svg")), "every Admin menu tile has an icon");
  const fits = (n) => { const html = E(`tilesHtml(Array.from({ length: ${n} }, (_, i) => tileHtml("x" + i, "T" + i, "", "gear")))`);
    const d = doc.createElement("div"); d.innerHTML = html; const g = d.firstChild, cols = +g.style.gridTemplateColumns.match(/repeat\((\d+)/)[1];
    const used = [...g.children].reduce((a, t) => a + (+(t.style.gridColumn.match(/span (\d+)/) || [0, 1])[1]), 0);
    return { cols, rows: Math.ceil(used / cols), full: used % cols === 0 }; };
  const f7 = fits(7), f8 = fits(8), f5 = fits(5);
  check(f8.cols === 4 && f8.rows === 2 && f7.cols === 4 && f7.rows === 2 && f7.full && f5.rows === 2 && f5.full, "7 or 8 tiles (Admin, master card) fit in two rows with no empty square");
  E("S.staff.emp.perms = [...(S.staff.emp.perms || []), 'stations']"); E("S.staff.view = 'station'; renderMain()"); await sleep(20);
  check(/Reader/.test(text()) && /Below the screen/.test(text()), "Station settings show where the reader arrow points");
  await click('[data-act="readerNext"]', 30);
  check(E("S.saved.readerAt") === "left" && /Left of the screen/.test(text()), "Move it: left");
  await click('[data-act="readerNext"]', 30); await click('[data-act="readerNext"]', 30); await click('[data-act="readerNext"]', 30);
  check(E("S.saved.readerAt") === "off" && /Hidden/.test(text()), "… right, above, then hidden");
  E("exitStaff()"); await sleep(50);
  check(!doc.querySelector("#screen .reader") && /Tap your badge/.test(text()), "hidden: no arrow on the waiting screen");
  E("S.saved.readerAt = 'right'; renderMain()");
  check(!!doc.querySelector("#screen .reader.at-right"), "right: the arrow sits on the right");
  E("S.saved.readerAt = 'nonsense'; renderMain()");
  check(!!doc.querySelector("#screen .reader.at-below"), "an unknown value falls back to below");

  // Drag to scroll (touches that arrive as mouse presses, or a mouse)
  const box = doc.createElement("div"); box.style.overflowY = "auto"; box.innerHTML = "<button id='inList'>Row</button>"; doc.querySelector("#screen").append(box);
  Object.defineProperty(box, "scrollHeight", { value: 900 }); Object.defineProperty(box, "clientHeight", { value: 300 });
  let top = 0; Object.defineProperty(box, "scrollTop", { get: () => top, set: (v) => { top = v; } });
  let pressed = 0; doc.querySelector("#inList").addEventListener("click", () => pressed++);
  const ptr = (type, y, el = doc.querySelector("#inList")) => { const ev = new dom.window.MouseEvent(type, { bubbles: true, cancelable: true, clientY: y, button: 0 });
    Object.defineProperty(ev, "pointerType", { value: "mouse" }); el.dispatchEvent(ev); };
  ptr("pointerdown", 400); ptr("pointermove", 395); check(top === 0, "a small wobble isn't a scroll");
  ptr("pointermove", 320); check(top === 80, "dragging up scrolls the list down");
  ptr("pointerup", 320); doc.querySelector("#inList").click(); await sleep(100);
  check(pressed === 0, "the drag doesn't press the row it started on");
  ptr("pointerdown", 300); ptr("pointerup", 300); doc.querySelector("#inList").click();
  check(pressed === 1, "a plain tap still presses it");
  box.remove();
  check(!errors.length, "no script errors " + errors.join("; "));
  process.exit();
})();
