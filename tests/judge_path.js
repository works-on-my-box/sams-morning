// The five steps of a judge on Sam's page, in a browser without a window (not part of ./test.sh: it needs a browser).
// Run against the app (./setup.sh first):  node tests/judge_path.js [page URL] [folder for screenshots]
// Needs Node and Playwright: npm install playwright && npx playwright install chromium
// (or playwright-core with a Chromium of its version already installed). One "ok" or "FAIL" line per check, the time
// of each step, a screenshot after each step (1366x768); at the end Start over brings the page back to where it was.
// After the Decide a second visitor opens the page: on one shared page (DEMO_SLOTS 0) he sees "Decided here ... ago ·
// Start over"; with demo seats (DEMO_SLOTS above 0) he gets a seat of his own with nothing decided, and with every seat
// taken a visitor gets the read-only page (the seats are freed at the end with the superuser login of a local install).
// The second visitor and every seat taken run only on a local address (localhost, 127.0.0.1) or with SEATS_CHECK=1:
// against the online demo the run takes one seat, the page's own (one POST /morning/seat), and frees nothing.
// Exit code 0 only when every check is ok. The times are budgets for a two-core machine, apart from the checks: over a
// budget a line says "slow", not a failure; STRICT_TIMING=1 makes them checks too (as ./test.sh does).
"use strict";
const path = require("path");
const fs = require("fs");
let pw;
try { pw = require("playwright"); } catch (e) { pw = require("playwright-core"); }

const URL = process.argv[2] || "http://localhost:52773/holidayrush/";
const OUT = process.argv[3] || ".";
const STRICT_TIMING = !["", "0", undefined].includes(process.env.STRICT_TIMING);
// the checks that take more seats than the page's own: a local install, or SEATS_CHECK=1
const LOCAL = ["localhost", "127.0.0.1", "[::1]"].includes(new globalThis.URL(URL).hostname);
const SEATS_CHECK = LOCAL || !["", "0", undefined].includes(process.env.SEATS_CHECK);
// the seats this run asks for: POST /morning/seat of every page and request it makes
let seatPosts = 0;
const isSeatPost = (method, url) => method === "POST" && /\/api\/holidayrush\/morning\/seat(\?|$)/.test(url);
const countSeats = context => context.on("request", r => { if (isSeatPost(r.method(), r.url())) seatPosts += 1; });
// how long a step waits for its result before it fails: three times and more what it takes on a machine with two cores;
// a Decide SCO closes late is decided by the keeper up to 60 s after it
const CONFIRM_LIMIT_MS = 90000;
let ok = 0, failed = 0, slow = 0;
function check(name, expected, got) {
  const pass = JSON.stringify(expected) === JSON.stringify(got);
  if (pass) ok += 1; else failed += 1;
  console.log(pass ? "ok: " + name : "FAIL: " + name + ": expected " + JSON.stringify(expected) + ", got " + JSON.stringify(got));
}
// a time apart from the result it belongs to (seconds, null: it never came) against its budget
function timing(name, seconds, budget) {
  const took = seconds === null ? "never" : seconds.toFixed(2) + " s";
  if (seconds !== null && seconds <= budget) console.log("time: " + name + ": " + took + " (budget " + budget + " s)");
  else if (STRICT_TIMING) { failed += 1; console.log("FAIL: " + name + ": " + took + ", budget " + budget + " s"); }
  else { slow += 1; console.log("slow: " + name + ": " + took + " (budget " + budget + " s)"); }
}

(async () => {
  fs.mkdirSync(OUT, { recursive: true });
  const browser = await pw.chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH || undefined });
  const context = await browser.newContext({ viewport: { width: 1366, height: 768 } });
  countSeats(context);
  // the Monday sheet opens as a PDF in a new tab: the size and type of the file the page made are kept for the check
  await context.addInitScript(() => {
    const make = URL.createObjectURL;
    URL.createObjectURL = blob => { window.sheetPdf = { size: blob.size, type: blob.type }; return make(blob); };
  });
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", e => errors.push(String(e)));
  const top = () => page.locator("#list .row").first();
  const times = {};
  const shot = name => page.screenshot({ path: path.join(OUT, name + ".png") });

  // 1. Open the page: three tiers, each number with Friday's value next to it (on Monday)
  let t0 = Date.now();
  // the page's own seat answer: one shared page, a seat of its own, or read only
  const seatAnswer = page.waitForResponse(r => isSeatPost(r.request().method(), r.url()), { timeout: 60000 }).then(r => r.json()).catch(() => ({}));
  await page.goto(URL, { waitUntil: "networkidle" });
  await page.waitForSelector("#list .row");
  times.open = (Date.now() - t0) / 1000;
  const seatMode = await seatAnswer;
  const tiers = await page.evaluate(() => [...document.querySelectorAll("#tiers .tier")].map(t => ({
    title: t.querySelector("h2").firstChild.textContent, source: t.querySelector(".src").textContent, friday: t.querySelectorAll(".fri").length })));
  const monday = await page.evaluate(() => !document.querySelector("#day .tag"));
  check("1. three tiers with their sources", [["This week — store orders", "open orders"], ["Next weeks — plan", "plan"], ["Stock", "stock"]],
    tiers.map(t => [t.title, t.source]));
  check("1. Friday's value next to the numbers of each tier" + (monday ? "" : " (the snapshot: none, its numbers are Friday's)"),
    true, tiers.every(t => monday ? t.friday > 0 : t.friday === 0));
  check("1. the top decision: Order Dark Chocolate Santas", true, /^Order Dark Chocolate Santas \(PART008\)/.test(await top().locator(".title").textContent()));
  check("1. where Monday comes from, under the day" + (monday ? "" : " (the snapshot: no line)"),
    monday ? "This Monday is built from the contest snapshot of Friday 11 Dec by five rules, with no random draws." : "",
    await page.evaluate(() => document.getElementById("basis").hidden ? "" : document.getElementById("basis").textContent));
  // the first screen, before any click or scroll: the top decision open, "SCO" and its recommended Decide in view
  const firstScreen = await top().evaluate(r => {
    const inView = e => { const b = e && e.getBoundingClientRect(); return !!b && b.height > 0 && b.top >= 0 && b.bottom <= window.innerHeight; };
    return [r.open, inView(r.querySelector(".rec")) && /SCO/.test(r.querySelector(".rec").textContent), inView(r.querySelector(".opt.recommended .decide"))];
  });
  check("1. the first screen: the top decision open, \"SCO\" and its recommended Decide in view", [true, true, true], firstScreen);
  // Sam's three problems on the first screen: damp air too, in a line under the day, the same text as its row below
  const damp = await page.evaluate(() => {
    const e = document.getElementById("damp"), b = e.getBoundingClientRect();
    const row = [...document.querySelectorAll("#list .row")].find(r => (r.querySelector(".kind") || {}).textContent === "Damp air");
    return [!e.hidden && /^Damp air on \w{3} \d{1,2} \w{3}: \d+ h at \d+%\+/.test(e.textContent), !!row && row.querySelector(".title").textContent === e.textContent,
      b.height > 0 && b.top >= 0 && b.bottom <= window.innerHeight];
  });
  check("1. the first screen: \"Damp air\" under the day, the text of its row, in view", [true, true, true], damp);
  // the recommended option of the order says what its Decide does; no other decision has the line
  const decideNote = await page.evaluate(() => {
    const notes = [...document.querySelectorAll("#list .decideNote")], n = notes[0], b = n && n.getBoundingClientRect();
    return [notes.length, n ? n.textContent : null, !!n && !!n.closest(".row.biggest .opt.recommended"),
      !!b && b.height > 0 && b.top >= 0 && b.bottom <= window.innerHeight];
  });
  check("1. the first screen: \"Decide: SCO creates this purchase order\" at the order's recommended option only, in view",
    [1, "Decide: SCO creates this purchase order", true, true], decideNote);
  await shot("step-1-open");

  // 2. The top decision, open from the start: why, the chain order - item - supplier - delay, the options with their effects
  t0 = Date.now();
  if (!(await top().evaluate(r => r.open))) await top().locator("summary").click();
  times.openTop = (Date.now() - t0) / 1000;
  const body = await top().evaluate(r => ({ why: r.querySelector(".why").textContent, options: [...r.querySelectorAll(".opt")].map(o => ({
    name: o.querySelector("b").textContent, facts: o.querySelector(".facts").textContent, recommended: o.classList.contains("recommended") })),
    wait: r.querySelectorAll(".wait .c").length }));
  check("2. why: the KPI and the chain plan -> item -> supplier with its delay", true, /^KPI MorningDecisions:/.test(body.why) && /Chain: .+ -> PART008 -> .+delay/.test(body.why));
  check("2. three options, one recommended, each with its effect", [3, 1, true],
    [body.options.length, body.options.filter(o => o.recommended).length, body.options.every(o => /closes|free until/.test(o.facts))]);
  check("2. waiting: the baskets lost by order day, seven cells", 7, body.wait);
  await shot("step-2-top-decision");

  // 3. Decide: the row and the strip change at once; SCO's confirmation comes into the row; Issue in SCO is closed by sam
  const stripBefore = await page.textContent("#strip");
  t0 = Date.now();
  const decideStart = t0;
  const decide = await top().evaluate((r, limit) => new Promise(resolve => {
    const start = performance.now();
    r.querySelector(".opt.recommended .decide").click();
    const row = () => document.querySelector(`#list .row[data-decision="${r.dataset.decision}"]`);
    const response = { ms: Math.round(performance.now() - start), state: row().dataset.state };
    const obs = new MutationObserver(() => {
      const s = row() && row().querySelector(".sub.decided");
      if (s) { obs.disconnect(); resolve({ response, confirmMs: Math.round(performance.now() - start), confirm: s.textContent }); }
    });
    obs.observe(document.getElementById("list"), { childList: true, subtree: true });
    setTimeout(() => { obs.disconnect(); resolve({ response, confirmMs: null }); }, limit);
  }), CONFIRM_LIMIT_MS);
  times.decide = (Date.now() - t0) / 1000;
  const stripAfter = await page.textContent("#strip");
  check("3. Decide: the row is deciding at once", "deciding", decide.response.state);
  timing("3. Decide: the row is deciding", decide.response.ms / 1000, 0.3);
  check("3. SCO's confirmation in the row", "Closed in SCO · resolution user sam", decide.confirm);
  // SCO closes an issue in steps of 5 s: 5.03 s, now and then 10.04 s
  timing("3. SCO's confirmation in the row", decide.confirmMs === null ? null : decide.confirmMs / 1000, 12);
  const without = s => Number((s.match(/without a decision: ([\d,]+)/) || [0, "-1"])[1].replace(/,/g, ""));
  check("3. baskets without a decision fall", true, without(stripAfter) < without(stripBefore));
  // the purchase order SCO holds for the choice: its line under "Decided: ..." (the process writes it before the close)
  const orderLine = await top().locator(".orderLine").textContent({ timeout: CONFIRM_LIMIT_MS }).catch(() => null);
  const orderSeconds = orderLine === null ? null : (Date.now() - decideStart) / 1000;
  const orderMatch = (orderLine || "").match(/^Purchase order in SCO: (HolidayRush-[0-9A-Fa-f-]+) · ([\d,]+) PART008 from .+ · requested for \w{3} \d{1,2} \w{3}$/);
  check("3. the purchase order in SCO in the row: its uid, the units of PART008, the supplier, the day requested", true, !!orderMatch);
  timing("3. the purchase order line in the row", orderSeconds, 12);
  t0 = Date.now();
  await top().locator(".links a").click();
  await top().locator("pre.sco").filter({ hasText: '"status"' }).waitFor({ timeout: 30000 });
  times.issueInSco = (Date.now() - t0) / 1000;
  const sco = JSON.parse(await top().locator("pre.sco").textContent());
  check("3. Issue in SCO: closed, resolution user sam, the options of the analysis", ["closed", "sam", 3],
    [sco.status, sco.resolutionUser, ((sco.latestAnalysis || {}).scenarios || []).length]);
  const po = JSON.parse(await top().locator("pre.scoOrder").textContent({ timeout: 10000 }).catch(() => "{}"));
  check("3. Issue in SCO: SCO's answer for the purchase order of the line, PART008", [orderMatch && orderMatch[1], "PART008", orderMatch && Number(orderMatch[2].replace(/,/g, ""))],
    [po.uid, ((po.lineItems || [])[0] || {}).productId, ((po.lineItems || [])[0] || {}).quantity]);
  await shot("step-3-decided");

  // a second visitor after the Decide: one shared page, or a seat of his own (not on the online demo: a second seat)
  if (SEATS_CHECK) {
    const second = await browser.newContext({ viewport: { width: 1366, height: 768 } });
    countSeats(second);
    const page2 = await second.newPage();
    page2.on("pageerror", e => errors.push(String(e)));
    await page2.goto(URL, { waitUntil: "networkidle" });
    await page2.waitForSelector("#list .row");
    const seen2 = await page2.evaluate(() => ({ line: document.getElementById("startOverLine").hidden ? "" : document.getElementById("startOverLine").textContent,
      state: document.querySelector("#list .row").dataset.state, strip: document.getElementById("strip").textContent }));
    if (seatMode.mode === "seat") {
      check("3b. seats: a second visitor gets a seat of his own, nothing decided there", ["open", "", stripBefore], [seen2.state, seen2.line, seen2.strip]);
    } else {
      check("3b. one shared page: a second visitor sees the decision and the line \"Decided here ... ago · Start over\"",
        ["decided", "Decided here less than a minute ago · Start over"], [seen2.state, seen2.line]);
    }
    await page2.screenshot({ path: path.join(OUT, "step-3b-second-visitor.png") });
    await second.close();
  } else {
    console.log("skip: 3b. the second visitor (not a local address: he would take a second seat; SEATS_CHECK=1 runs it)");
  }

  // 4. CrunchCo rules: customer first -> cheapest; the recommended option changes at once, and so does the line under
  // the switch on the same tab
  await page.click("#tabRules");
  const recommended = () => top().evaluate(r => r.querySelector(".opt.recommended b").textContent);
  const before = await recommended();
  const lineBefore = await page.textContent("#rules .topNow");
  t0 = Date.now();
  await page.locator(".sw", { hasText: "cheapest" }).click();
  const after = await recommended();
  const lineAfter = await page.textContent("#rules .topNow");
  times.priority = (Date.now() - t0) / 1000;
  const caption = await top().evaluate(r => r.querySelector(".rec").textContent);
  check("4. cheapest: another option recommended at once, from the SCO issue analysis", [true, "Recommended under 'cheapest' · from the SCO issue analysis"],
    [before !== after, caption]);
  check("4. the line under the switch: the top decision's option now, at once, and the one under the other rule",
    ['Top decision now recommends: ' + before + ' (under "cheapest": ' + after + ')',
      'Top decision now recommends: ' + after + ' (under "customer first": ' + before + ')'],
    [lineBefore, lineAfter]);
  await shot("step-4-rules-cheapest");
  await page.click("#tabToday");

  // 5. Monday sheet (PDF)
  t0 = Date.now();
  const [tab] = await Promise.all([context.waitForEvent("page"), page.click("text=Monday sheet (PDF)")]);
  await page.waitForFunction(() => window.sheetPdf, null, { timeout: 60000 });
  times.pdf = (Date.now() - t0) / 1000;
  const pdf = await page.evaluate(() => window.sheetPdf);
  check("5. Monday sheet: a PDF opens in a new tab", ["application/pdf", true, true], [pdf.type, pdf.size > 1000, !!tab]);
  await tab.close().catch(() => {});
  await shot("step-5-monday-sheet");

  // Start over: back to where the page was
  t0 = Date.now();
  await page.click("#startOverButton");
  await page.waitForFunction(() => { const r = document.querySelector("#list .row");
    return r && r.dataset.state === "open" && document.getElementById("startOverLine").hidden; }, null, { timeout: 90000 });
  times.startOver = (Date.now() - t0) / 1000;
  check("Start over: the strip and the rule as they were", [stripBefore, "customer first"],
    [await page.textContent("#strip"), await page.evaluate(() => document.querySelector(".sw.on").textContent)]);
  await shot("step-6-started-over");

  // with demo seats: every seat taken by other visitors, the next one reads only (buttons off, the line of the demo)
  if (seatMode.mode === "seat" && SEATS_CHECK) {
    const origin = new globalThis.URL(URL).origin;
    const sam = "Basic " + Buffer.from(await page.evaluate(() => window.HOLIDAYRUSH.demoLogin.user + ":" + window.HOLIDAYRUSH.demoLogin.password)).toString("base64");
    const holders = [];
    for (let i = 0; i < 60; i++) {
      const rc = await pw.request.newContext({ baseURL: origin });
      seatPosts += 1;
      const got = await (await rc.post("/api/holidayrush/morning/seat", { headers: { Authorization: sam } })).json();
      holders.push(rc);
      if (got.mode !== "seat") break;
    }
    const third = await browser.newContext({ viewport: { width: 1366, height: 768 } });
    countSeats(third);
    const page3 = await third.newPage();
    page3.on("pageerror", e => errors.push(String(e)));
    await page3.goto(URL, { waitUntil: "networkidle" });
    await page3.waitForSelector("#list .row");
    await page3.locator("#list .row").first().locator("summary").click();
    const ro = await page3.evaluate(() => ({ line: document.getElementById("startOverLine").textContent,
      decide: [...document.querySelectorAll(".decide")].every(b => b.disabled), startOver: document.getElementById("startOverButton").disabled }));
    check("seats: every seat taken, the next visitor reads only: the line, Decide and Start over off",
      ["All demo seats are busy \u2014 the page is read-only for now", true, true], [ro.line, ro.decide, ro.startOver]);
    await page3.screenshot({ path: path.join(OUT, "step-7-read-only.png") });
    await third.close();
    for (const rc of holders) await rc.dispose();
    const su = await pw.request.newContext({ baseURL: origin });
    await su.post("/api/holidayrush/morning/seats", { headers: { Authorization: "Basic " + Buffer.from("superuser:SYS").toString("base64") }, data: { action: "free" } });
    await su.dispose();
  } else if (seatMode.mode === "seat") {
    console.log("skip: every seat taken (not a local address: it would take every seat; SEATS_CHECK=1 runs it)");
  }
  console.log("POST /morning/seat sent: " + seatPosts);
  if (!SEATS_CHECK) check("not a local address: one seat, the page's own (one POST /morning/seat)", 1, seatPosts);
  check("no error in the page", [], errors);
  console.log("times, s: " + JSON.stringify(times));
  console.log(ok + " ok, " + failed + " failed, " + slow + " slow" + (STRICT_TIMING ? " (STRICT_TIMING)" : ""));
  await browser.close();
  process.exit(failed === 0 && ok > 0 ? 0 : 1);
})().catch(e => { console.error("FAIL: " + e.message); process.exit(1); });
