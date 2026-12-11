const { JSDOM } = require("jsdom");
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const errors = [];
const dom = new JSDOM("<!doctype html><html><body>" + src + "</body></html>", { runScripts: "dangerously", pretendToBeVisual: true, url: "https://example.test/",
  beforeParse(w) { w.matchMedia = () => ({ matches: false, addEventListener() {} }); w.scrollTo = () => {}; } });
dom.window.addEventListener("error", (e) => errors.push(e.message + " @" + e.lineno));
const E = (s) => dom.window.eval(s), doc = dom.window.document;
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + (t || ""))); if (!c) process.exitCode = 1; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const go = async (r) => { dom.window.location.hash = r; await sleep(30); };
const submit = async (sel, vals) => { const f = doc.querySelector(sel); for (const [k, v] of Object.entries(vals)) f.elements[k].value = v; f.dispatchEvent(new dom.window.Event("submit", { bubbles: true, cancelable: true })); await sleep(20); };
const drawer = () => doc.querySelector(".drawer")?.textContent.replace(/\s+/g, " ") || "";
const change = async (el, v) => { el.value = v; el.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(15); };
const access = () => doc.querySelector('.drawer select[name=access]');
// Vehicles (migration 46): inspections from the phone app, checklists, QR labels, phone PINs, flags.
(async () => {
  await sleep(100);
  await go("activity");
  check(!!doc.querySelector('.sectabs a[href="#vehicles"]'), "Reports has a Vehicle checks tab");
  await go("vehicles");
  const main = () => doc.querySelector(".main").textContent.replace(/\s+/g, " ");
  check(doc.querySelectorAll(".vcard").length === 3 && /Lav truck 1/.test(main()) && /Van/.test(main()), "one card per vehicle");
  check(/Lav truck 2 ?Out of service/.test(main().replace("Lav truck 2Maintenance", "Lav truck 2")) || /Out of service/.test(doc.querySelectorAll(".vcard")[1].textContent), "the truck taken out of service is flagged");
  check(/Pre-shift today[^]*Priya Shah/.test(doc.querySelectorAll(".vcard")[0].textContent), "today's pre-shift shows who did it");
  const rows = () => doc.querySelectorAll(".main tbody tr").length;
  const n = rows();
  check(n === 4 && /1 problem · out of service/.test(main()) && /All OK/.test(main()), "the inspections list, with results", n);
  doc.querySelectorAll(".vcard")[1].click(); await sleep(20);
  check(rows() === 1 && /Inspections · Lav truck 2/.test(main()), "pick a vehicle to see just its inspections");
  doc.querySelector('.main tbody tr').click(); await sleep(40);
  check(/Pre-shift · Lav truck 2/.test(drawer()) && /Drain valve drips/.test(drawer()) && /Taken out of service/.test(drawer()) && /Out-of-service tag/.test(drawer()), "an inspection shows each item, the note and the OOS tag");
  await sleep(40);
  check([...doc.querySelectorAll(".drawer img[data-photo]")].every((im) => im.src.startsWith("data:")) && doc.querySelectorAll(".drawer img[data-photo]").length === 2, "its photos load");
  doc.querySelector('.drawer .pthumb').click(); await sleep(40);
  check(/Photo/.test(drawer()) && doc.querySelector(".drawer img").src.startsWith("data:"), "a photo opens big");
  E("S.drawer = null; renderLayer()");
  doc.querySelector('[data-act="vPick"][data-id=""]').click(); await sleep(20);
  // Checklists
  check(/Lav truck POI/.test(main()) && /6 steps · Lav truck 1, Lav truck 2/.test(main()), "checklists say how many steps and which vehicles use them");
  doc.querySelector('[data-open="checklistForm:"]').click(); await sleep(30);
  await submit('[data-form="checklist:"]', { name: "Tug check" });
  check(/at least one thing to check/.test(drawer()), "a checklist needs steps");
  const ckf = () => doc.querySelector(".drawer form"), act = async (sel) => { doc.querySelector(".drawer " + sel).click(); await sleep(30); };
  ckf().elements.ck_paste.value = "Tires: no cuts or bulges, tread showing\nLights\n\nHitch pin: pin and clip in place";
  await act('[data-act="ckPaste"]');
  const vals = (n) => [...ckf().querySelectorAll(`[name=${n}]`)].map((x) => x.value);
  check(vals("ck_text").join() === "Tires,Lights,Hitch pin" && vals("ck_hint")[0] === "no cuts or bulges, tread showing" && vals("ck_hint")[1] === ""
        && ckf().elements.name.value === "Tug check", "paste a list: a colon splits what to check from what to look for (and the name is kept)", vals("ck_text").join());
  await act('[data-act="ckAdd"]');
  const last = [...ckf().querySelectorAll("[name=ck_text]")].pop(); last.value = "Seat belt"; [...ckf().querySelectorAll("[name=ck_hint]")].pop().value = "Clicks in and pulls out";
  check(doc.activeElement === last, "add a step puts you in it");
  await act('[data-act="ckMove"][data-i="3"][data-d="-1"]');
  check(vals("ck_text").join() === "Tires,Lights,Seat belt,Hitch pin" && vals("ck_hint")[2] === "Clicks in and pulls out", "move a step up, with its description");
  await act('[data-act="ckDel"][data-i="1"]');
  check(vals("ck_text").join() === "Tires,Seat belt,Hitch pin", "remove a step");
  [...ckf().querySelectorAll("[name=ck_text]")][1].value = "";
  await submit('[data-form="checklist:"]', {});
  check(/Step 2 needs to say what to check/.test(drawer()) && vals("ck_hint")[1] === "Clicks in and pulls out", "a step with only a description is pointed out (nothing lost)");
  [...ckf().querySelectorAll("[name=ck_text]")][1].value = "Seat belt";
  [...ckf().querySelectorAll('[name=vehicles]')].find((x) => E(`eqOf('${x.value}').name`) === "Battery 01").checked = true;
  await submit('[data-form="checklist:"]', {});
  check(E("JSON.stringify(DB.checklists.find(c => c.name === 'Tug check').items.map(i => [i.text, i.hint || '']))") === JSON.stringify([["Tires", "no cuts or bulges, tread showing"], ["Seat belt", "Clicks in and pulls out"], ["Hitch pin", "pin and clip in place"]])
        && E("eqOf('c3-1').checklist") === E("DB.checklists.find(c => c.name === 'Tug check').id"), "add a checklist with what to look for, and pick the vehicles that use it");
  check(doc.querySelectorAll(".vcard").length === 4, "that makes it a vehicle");
  const lav = E("DB.checklists[0].id"), oldIds = E("DB.checklists[0].items.map(i => i.id).join()");
  doc.querySelector(`[data-open="checklistForm:${lav}"]`).click(); await sleep(30);
  check(vals("ck_hint")[0].startsWith("No cuts") && vals("ck_text").length === 6, "editing shows each step with what to look for");
  [...ckf().querySelectorAll("[name=ck_text]")][0].value = "Tires, wheels and lug nuts";
  await act('[data-act="ckAdd"]'); [...ckf().querySelectorAll("[name=ck_text]")].pop().value = "Fire extinguisher";
  await act('[data-act="ckMove"][data-i="5"][data-d="-1"]');
  await submit(`[data-form="checklist:${lav}"]`, {});
  const ids = E("DB.checklists[0].items.map(i => i.id)");
  check(E("DB.checklists[0].items.length") === 7 && [ids[0], ids[1], ids[2], ids[3], ids[5], ids[4]].join() === oldIds && E("DB.checklists[0].items[0].text") === "Tires, wheels and lug nuts",
        "editing keeps each step's id even when it's reworded or moved (history still lines up)", ids.join() + " / " + oldIds);
  // QR labels
  dom.window.print = () => { E("window.__printed = document.querySelectorAll('#printRoot .qrlabel').length"); };
  dom.window.qrcode = (t, e) => { const o = { addData() {}, make() {}, getModuleCount: () => 21, isDark: () => false }; return o; };
  doc.querySelector('[data-act="printQr"]').click(); await sleep(150);
  check(E("window.__printed") === 4, "prints a QR label for each vehicle");
  check(E("phoneLink('v1')") === "https://app.sonoranpoint.com/m/?c=demo&v=v1", "each QR opens that vehicle in the phone app");
  // Phone PIN on the employee page
  await go("employees");
  const alex = E("DB.employees.find(e => e.name === 'Alex Rivera').id");
  E(`openDrawer('employee', '${alex}')`); await sleep(20);
  check(/Phone app ?No phone PIN/.test(drawer()), "employee page says whether they have a phone PIN");
  E(`openDrawer('empForm', '${alex}')`); await sleep(20);
  await submit('[data-form^="emp:"]', { mpin: "12" });
  check(/Phone PINs are 4 to 8 digits/.test(drawer()), "phone PINs are 4 to 8 digits");
  await submit('[data-form^="emp:"]', { mpin: "2580" });
  check(E(`DB.mobilePins.includes('${alex}')`) && /Phone app ?Phone PIN set/.test(drawer()), "a supervisor sets their phone PIN");
  E(`openDrawer('empForm', '${alex}')`); await sleep(20);
  doc.querySelector('.drawer [name=mpinOff]').checked = true; await submit('[data-form^="emp:"]', {});
  check(!E(`DB.mobilePins.includes('${alex}')`), "and can remove it");
  // Overview flags, and equipment page
  await go("overview");
  check(/Lav truck 2: Pre-shift: Hoses/.test(main()), "the dashboard home shows the open problem from the inspection");
  E("eqOf('v3').holder = DB.employees[0].id; eqOf('v3').out_at = Date.now() - 3600000; eqOf('v3').status = 'checked_out'; render()"); await sleep(20);
  check(/Van: Out without a pre-shift/.test(main()), "a vehicle taken out without a pre-shift is flagged");
  E("openDrawer('equipment', 'v1')"); await sleep(20);
  check(/Inspections ?Lav truck POI/.test(drawer()), "a vehicle's page links its inspections");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  process.exit();
})();
