// Phone app (migration 46) against a real database: phone PIN sign-in, a pre-shift with a photo and an out-of-service,
// a problem report, and what the dashboard can read back.
const { JSDOM } = require("jsdom");
const fs = require("fs");
const { start } = require("./backend");
const src = fs.readFileSync(process.argv[2], "utf8");
const check = (c, m, t) => { console.log((c ? "pass  " : "FAIL  ") + m + (c ? "" : "\n      " + String(t ?? "").slice(0, 400))); if (!c) process.exitCode = 1; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
(async () => {
  const b = await start(); const psql = b.psql;
  const ORG = "00000000-0000-0000-0000-00000000d3e0";
  const ck = psql(`insert into checklists (org_id, name, items) values ('${ORG}', 'Lav truck POI', '[{"id":"tires","text":"Tires"},{"id":"hose","text":"Hoses and valves"}]') returning id`);
  const lav = psql(`insert into equipment (org_id, name, checklist_id) values ('${ORG}', 'Lav truck 1', '${ck}') returning id`);
  const emp = psql(`select id from employees where org_id='${ORG}' and employee_number is not null and active order by employee_number limit 1`);
  const num = psql(`select employee_number from employees where id='${emp}'`);
  psql(`insert into private.mobile_pins (employee_id, pin_hash) values ('${emp}', private.sha256_hex('m:${emp}:4321'))`);
  const errors = [];
  const dom = new JSDOM("<!doctype html><html><body>" + src + "</body></html>", { runScripts: "dangerously", pretendToBeVisual: true, url: `http://localhost/m/?c=demo&v=${lav}`,
    beforeParse(w) { w.SP_CONFIG = { url: b.url, key: b.key }; w.fetch = fetch; w.scrollTo = () => {}; w.CSS = { escape: (s) => s };
      w.createImageBitmap = () => Promise.reject(new Error("no canvas")); w.URL.createObjectURL = () => ""; } });
  dom.window.addEventListener("error", (e) => errors.push(e.message));
  const doc = dom.window.document, E = (s) => dom.window.eval(s), text = () => doc.querySelector("#app").textContent.replace(/\s+/g, " ");
  const until = async (fn, ms = 8000) => { const t0 = Date.now(); while (Date.now() - t0 < ms) { try { if (fn()) return true; } catch {} await sleep(60); } return false; };
  const submit = (sel, vals) => { const f = doc.querySelector(sel); for (const [k, v] of Object.entries(vals)) f.elements[k].value = v; f.dispatchEvent(new dom.window.Event("submit", { bubbles: true, cancelable: true })); };
  await sleep(100);
  check(!E("DEMO"), "talks to the real server");
  submit('[data-form="signin"]', { number: num, pin: "4321" });
  check(await until(() => E("S.view") === "vehicle" && /Lav truck 1/.test(text())), "employee # + phone PIN signs in and opens the vehicle from its label", text());
  doc.querySelector('[data-act="inspect"][data-kind="pre"]').click(); await sleep(50);
  doc.querySelector('[data-act="answer"][data-item="tires"][data-ok="1"]').click(); await sleep(30);
  doc.querySelector('[data-act="answer"][data-item="hose"][data-ok="0"]').click(); await sleep(30);
  doc.querySelector('[data-note="hose"]').value = "Valve drips";
  await E("addPhoto('hose', new Blob([new Uint8Array([255, 216, 255, 224, 1, 2, 3])], { type: 'image/jpeg' }))");
  check(await until(() => !!E("S.form.answers.hose.photos[0]?.id")), "the photo uploads to the server");
  doc.querySelector('[data-act="next"]').click(); await sleep(50);
  const oos = doc.querySelector('[data-act-change="oos"]'); oos.checked = true; oos.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(30);
  doc.querySelector('[data-act="submitInspect"]').click();
  check(await until(() => psql(`select kind || ' ' || problems || ' ' || out_of_service from inspections where equipment_id='${lav}'`) === "pre 1 true"), "the pre-shift is saved", E("S.err"));
  check(psql(`select status from equipment where id='${lav}'`) === "maintenance"
        && psql(`select reason || '|' || notes || '|' || cardinality(photos) from equipment_problems where equipment_id='${lav}' and cleared_at is null`) === "Pre-shift: Hoses and valves|Valve drips|1",
        "the truck is out of service and the problem is open with its photo");
  check(await until(() => /Out of service/.test(text())), "the phone shows it out of service");
  doc.querySelector('[data-act="report"]').click(); await sleep(50);
  const sel = doc.querySelector("[data-reason]"); sel.value = sel.options[1].value; sel.dispatchEvent(new dom.window.Event("change", { bubbles: true })); await sleep(30);
  doc.querySelector("[data-notes]").value = "Noticed at the gate";
  doc.querySelector('[data-act="submitReport"]').click();
  check(await until(() => psql(`select count(*) from equipment_problems where equipment_id='${lav}' and notes='Noticed at the gate'`) === "1"), "a problem reported mid-shift is saved");
  const photo = psql(`select photos[1] from equipment_problems where equipment_id='${lav}' and notes='Valve drips'`);
  check(psql(`select octet_length(data) from private.photos where id='${photo}'`) === "7", "the photo's bytes are stored");
  await until(() => E("S.view") === "vehicle"); doc.querySelector('[data-act="home"]').click(); await until(() => doc.querySelector('[data-act="me"]'));
  doc.querySelector('[data-act="me"]').click(); await until(() => doc.querySelector('[data-act="signout"]')); doc.querySelector('[data-act="signout"]').click();
  check(await until(() => psql(`select count(*) from private.mobile_sessions where employee_id='${emp}'`) === "0"), "signing out ends the session on the server");
  check(errors.length === 0, "no script errors " + errors.join(";"));
  b.pg.kill(); b.server.close(); process.exit();
})().catch((e) => { console.log("CRASH", e.stack); process.exit(1); });
