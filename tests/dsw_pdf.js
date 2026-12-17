// The PDF report of DeepSeeWeb (the DSW addon dsw/pdfReport.js) as Sam, in a browser without a window (not part of
// ./test.sh: it needs a browser). Run against the app (./setup.sh first):
//   node tests/dsw_pdf.js [app URL] [folder for the PDF files and screenshots]
// Needs Node and Playwright, as tests/judge_path.js.
// 1. DSW, login sam: no "PDF report" button outside a dashboard; on the dashboard of IRIS BI "Holiday Rush / Monday
//    sheet", which has no widget of the addon, the button is in the header of DSW, seen without scrolling.
// 2. The button opens the window: the 7 widgets of the dashboard, each on Sheet 1. "Stock: lots" moved first, then the
//    three other tiers; "Decisions today" and "Today's decisions" on Sheet 2; "Decisions as SCO issues" not printed.
//    The preview shows the two sheets with their widgets in that order. The arrangement is the same after a reload.
// 3. "PDF": the browser downloads a PDF of 2 pages, each sheet on its page with its widgets in that order; its numbers
//    are those of Sam's first screen (GET /api/holidayrush/morning/numbers, the same tiers; DSW writes 0 where IRIS BI
//    writes 0.00, so the numbers are compared as numbers). No request to the app's REST API and none to another host
//    from the opening of the window to the file: it is made in the browser.
// 4. "Holiday Rush / Warehouse (DSW)", a dashboard with a chart: every widget on Sheet 1, the chart a picture, the
//    totals those of Sam's page (GET /api/holidayrush/dashboard).
// 5. A dashboard made by the test (and deleted after it) with a widget of a third type, a text meter, neither a pivot
//    table nor a Highcharts chart: the PDF has it as a picture or with the line "not drawn", and no error.
// The expected numbers are read with the superuser login of a local install (SAM_PASSWORD: Sam's password if another).
// Exit code 0 only when every check is ok.
"use strict";
const path = require("path");
const fs = require("fs");
let pw;
try { pw = require("playwright"); } catch (e) { pw = require("playwright-core"); }

const APP = (process.argv[2] || "http://localhost:52773").replace(/\/+$/, "").replace(/\/holidayrush$/, "");
const OUT = process.argv[3] || ".";
const SAM = ["sam", process.env.SAM_PASSWORD || "holidayrush"];
const SUPER = "Basic " + Buffer.from("superuser:SYS").toString("base64");
const MONDAY = "Holiday Rush/Monday sheet.dashboard";
const WAREHOUSE = "Holiday Rush/Warehouse in DSW.dashboard";
// the dashboard of the third widget type, made by the test through the Atelier API of IRIS and deleted after it
const THIRD = "Holiday Rush/PDF report test.dashboard";
const THIRD_DOC = "/api/atelier/v1/SC/doc/" + encodeURIComponent("Holiday Rush-PDF report test.dashboard.DFI");
let ok = 0, failed = 0;
function check(name, expected, got) {
  const pass = JSON.stringify(expected) === JSON.stringify(got);
  if (pass) ok += 1; else failed += 1;
  console.log(pass ? "ok: " + name : "FAIL: " + name + ": expected " + JSON.stringify(expected) + ", got " + JSON.stringify(got));
}
async function api(p, method, body) {
  const r = await fetch(APP + p, { method: method || "GET", headers: { Authorization: SUPER, "Content-Type": "application/json" }, body: body ? JSON.stringify(body) : undefined });
  return { status: r.status, json: await r.json().catch(() => null) };
}

// --- the PDF as text: the pages of the page tree, each a list of lines (the strings of one baseline, left to right)
function readPdf(buf) {
  const s = buf.toString("latin1");
  const objs = {};
  for (const m of s.matchAll(/(\d+) 0 obj\s*([\s\S]*?)endobj/g)) objs[m[1]] = m[2];
  const root = Object.values(objs).find(o => /\/Type \/Pages/.test(o));
  const kids = root ? [...root.match(/\/Kids \[([^\]]*)\]/)[1].matchAll(/(\d+) 0 R/g)].map(m => m[1]) : [];
  return kids.map(k => {
    const contents = (objs[k].match(/\/Contents (\d+) 0 R/) || [])[1];
    const stream = ((objs[contents] || "").match(/stream\r?\n([\s\S]*?)endstream/) || [])[1] || "";
    const items = [];
    for (const bt of stream.matchAll(/BT([\s\S]*?)ET/g)) {
      let x = 0, y = 0, size = 0;
      for (const op of bt[1].matchAll(/\/F\d+ ([\d.]+) Tf|([-\d.]+) ([-\d.]+) Td|\(((?:\\.|[^\\)])*)\) Tj/g)) {
        if (op[1] !== undefined) size = Number(op[1]);
        else if (op[2] !== undefined) { x = Number(op[2]); y = Number(op[3]); }
        else items.push({ x, y, size, s: op[4].replace(/\\([()\\])/g, "$1") });
      }
    }
    const lines = {};
    for (const it of items) (lines[Math.round(it.y)] = lines[Math.round(it.y)] || []).push(it);
    const ys = Object.keys(lines).map(Number).sort((a, b) => b - a);
    return {
      lines: ys.map(y => lines[y].sort((a, b) => a.x - b.x).map(it => it.s)),
      // the titles of the widgets: the lines in 11 points
      titles: ys.filter(y => lines[y].every(it => it.size === 11)).map(y => lines[y].map(it => it.s).join(" ")),
      // the pictures the page draws (jsPDF names them /I0, /I1, ...)
      images: (stream.match(/\/I\d+ Do\b/g) || []).length
    };
  });
}
const num = s => Number(String(s).replace(/,/g, ""));
// the numbers of the first line that starts with <label>
function rowOf(page, label) {
  const line = page.lines.find(l => l[0] === label);
  return line ? line.slice(1).filter(x => /^-?[\d,]+(\.\d+)?$/.test(x)).map(num) : null;
}

(async () => {
  fs.mkdirSync(OUT, { recursive: true });
  const browser = await pw.chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH || undefined });
  const context = await browser.newContext({ viewport: { width: 1600, height: 1000 }, acceptDownloads: true });
  // every request of the browser: the app's REST API or another host while the PDF is made is a failure
  const requests = [];
  context.on("request", r => requests.push(r.url()));
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", e => errors.push(String(e)));
  const outside = list => list.filter(u => /\/api\/holidayrush\//.test(u) || !u.startsWith(APP) && !/^(data|blob):/.test(u));

  // 1. DSW as Sam
  await page.goto(APP + "/dsw/index.html#/login", { waitUntil: "networkidle" });
  await page.fill("#dswLogin", SAM[0]);
  await page.fill("#dswPasword", SAM[1]);
  await page.fill("#ns", "SC");
  await page.click("#login");
  await page.waitForURL(/#\/SC/, { timeout: 30000 });
  await page.waitForTimeout(1500);
  check("1. no PDF report button outside a dashboard (the folder screen)", 0, await page.locator(".dsw-pdfr-open").count());
  const open = async (dashboard, pivots, charts, others) => {
    await page.goto(APP + "/dsw/index.html#/SC/" + encodeURI(dashboard), { waitUntil: "networkidle" });
    await page.waitForSelector("dsw-header .dsw-pdfr-open", { timeout: 60000 });
    // every pivot table with its cells, every chart drawn, every other widget with its component
    await page.waitForFunction(([p, c, o]) => {
      const items = [...document.querySelectorAll("dsw-dashboard-screen dsw-widget")];
      return items.filter(i => i.querySelector(".lpt-tableBlock td")).length === p
        && document.querySelectorAll("dsw-widget svg.highcharts-root .highcharts-series").length >= c
        && items.filter(i => !i.querySelector(".lpt, svg.highcharts-root") && i.querySelector("dsw-widget-header + dsw-widget-filter + *")).length >= o;
    }, [pivots, charts, others || 0], { timeout: 60000 });
    await page.waitForTimeout(1000);
  };
  // the window of the PDF report, read once its widgets are read
  const openWindow = async () => {
    await page.click("dsw-header .dsw-pdfr-open");
    await page.waitForSelector(".dsw-pdfr-window", { timeout: 10000 });
    await page.waitForFunction(() => !document.querySelector(".dsw-pdfr-print").disabled, null, { timeout: 60000 });
  };
  const rows = () => page.evaluate(() => [...document.querySelectorAll(".dsw-pdfr-window tr.dsw-pdfr-row")].map(r =>
    [r.querySelector(".dsw-pdfr-title").textContent, Number(r.querySelector("select.dsw-pdfr-sheet").value)]));
  const previewSheets = () => page.evaluate(() => [...document.querySelectorAll(".dsw-pdfr-preview .dsw-pdfr-sheet")].map(s =>
    [Number(s.dataset.sheet), [...s.querySelectorAll(".dsw-pdfr-w-title")].map(t => t.textContent)]));
  const row = title => page.locator(".dsw-pdfr-window tr.dsw-pdfr-row").filter({ has: page.locator("td.dsw-pdfr-title", { hasText: new RegExp("^" + title.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + "$") }) });

  await open(MONDAY, 7, 0);
  check("1. Monday sheet of IRIS BI in DSW: 7 widgets, none of them the addon's", [7, 0],
    await page.evaluate(() => [document.querySelectorAll("dsw-dashboard-screen dsw-widget").length, document.querySelectorAll("dsw-pdf-report").length]));
  const box = await page.locator("dsw-header .dsw-pdfr-open").boundingBox();
  check("1. the button \"PDF report\" in the header of DSW, seen without scrolling", ["PDF report", true],
    [(await page.textContent("dsw-header .dsw-pdfr-open")).trim(), !!box && box.y >= 0 && box.y + box.height <= 100 && box.x + box.width <= 1600]);
  await page.screenshot({ path: path.join(OUT, "dsw-monday-sheet-button.png") });

  // 2. the window and the arrangement: "Stock: lots" first, decisions on Sheet 2, the SCO issues not printed
  let before = requests.length;
  await openWindow();
  const tiers = ["This week: store orders", "Next weeks: plan to 31 Jan", "Component that runs out", "Stock: lots"];
  const decisions = ["Decisions today", "Decisions as SCO issues", "Today's decisions"];
  check("2. the window lists the 7 widgets of the dashboard, each on Sheet 1", [...tiers, ...decisions].map(t => [t, 1]), await rows());
  for (let i = 0; i < 3; i++) await row("Stock: lots").locator("button.dsw-pdfr-up").click();
  await row("Decisions today").locator("select.dsw-pdfr-sheet").selectOption("2");
  await row("Today's decisions").locator("select.dsw-pdfr-sheet").selectOption("2");
  await row("Decisions as SCO issues").locator("select.dsw-pdfr-sheet").selectOption("0");
  const arranged = [["Stock: lots", 1], ["This week: store orders", 1], ["Next weeks: plan to 31 Jan", 1], ["Component that runs out", 1],
    ["Decisions today", 2], ["Decisions as SCO issues", 0], ["Today's decisions", 2]];
  const sheets = [[1, ["Stock: lots", ...tiers.slice(0, 3)]], [2, ["Decisions today", "Today's decisions"]]];
  check("2. arranged: Stock: lots first, the decisions on Sheet 2, the SCO issues not printed", arranged, await rows());
  check("2. the preview: Sheet 1 and Sheet 2 with their widgets in that order", sheets, await previewSheets());
  await page.screenshot({ path: path.join(OUT, "dsw-monday-sheet.png") });
  await page.reload({ waitUntil: "networkidle" });
  await open(MONDAY, 7, 0);
  before = requests.length;
  await openWindow();
  check("2. the arrangement after a reload (kept in the DSW settings of the dashboard)", arranged, await rows());
  check("2. the preview after a reload", sheets, await previewSheets());
  check("2. kept in the browser's storage of DSW, with the settings of the dashboard's widgets", true,
    await page.evaluate(() => /_pdfReport/.test(localStorage.getItem("userSettings") || "")));

  // 3. PDF
  const pdfOf = async (file, from) => {
    const t0 = Date.now();
    const [download] = await Promise.all([page.waitForEvent("download", { timeout: 30000 }), page.click(".dsw-pdfr-window .dsw-pdfr-print")]);
    const f = path.join(OUT, file);
    await download.saveAs(f);
    return { buf: fs.readFileSync(f), ms: Date.now() - t0, name: download.suggestedFilename(), during: requests.slice(from) };
  };
  const monday = await pdfOf("monday-sheet-dsw.pdf", before);
  console.log("time: PDF of the Monday sheet: " + monday.ms + " ms, " + monday.buf.length + " bytes, " + monday.name);
  check("3. PDF: a PDF file", "%PDF-", monday.buf.slice(0, 5).toString());
  check("3. PDF: no request to the app's REST API or to another host from the window to the file", [], outside(monday.during));
  const pages = readPdf(monday.buf);
  check("3. PDF: 2 pages, a sheet on each", 2, pages.length);
  check("3. page 1: Sheet 1, its widgets in the order set", sheets[0][1], pages[0] ? pages[0].titles : null);
  check("3. page 2: Sheet 2, without the widget not printed", sheets[1][1], pages[1] ? pages[1].titles : null);
  check("3. every page: the dashboard title, the sheet, the page number",
    [["Holiday Rush / Monday sheet", "Sheet 1"], ["Holiday Rush / Monday sheet", "Sheet 2"], "Page 1 of 2", "Page 2 of 2"],
    pages.length === 2 ? [pages[0].lines[0], pages[1].lines[0], pages[0].lines[pages[0].lines.length - 1].slice(-1)[0], pages[1].lines[pages[1].lines.length - 1].slice(-1)[0]] : null);
  check("3. the window says what was printed", "PDF: 2 pages, 6 widgets on 2 sheets", await page.textContent(".dsw-pdfr-status"));

  // the numbers of Sam's first screen
  const n = (await api("/api/holidayrush/morning/numbers")).json;
  const o = n.openOrders, plan = n.plan, stock = n.stock;
  const group = g => [g.orders, g.baskets, g.stores, Math.round(g.usd * 100) / 100, g.partlyShipped.orders];
  const p1 = pages[0] || { lines: [] };
  check("3. tier 1, this week's store orders = /morning/numbers (orders, baskets, stores, dollars, partly shipped)", group(o.week), rowOf(p1, "This week"));
  check("3. tier 1, past due = /morning/numbers", group(o.pastDue), rowOf(p1, "Past due"));
  check("3. tier 2, plan to 31 Jan, all products = /morning/numbers (cannot be assembled, plan baskets)", [plan.short, plan.baskets], rowOf(p1, "All products to 31 Jan"));
  const comp = Object.entries(plan.byComponent).filter(([, x]) => x.short > 0).map(([c, x]) => {
    const d = new Date(x.firstShortDay + "T00:00:00Z");
    return [d.toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric", timeZone: "UTC" }).replace(",", "") + " " + c, x.short];
  });
  const compRows = p1.lines.map(l => l.join(" ")).filter(t => comp.some(([label]) => t.startsWith(label + " ")));
  check("3. tier 2, the component that runs out, its day and its baskets = /morning/numbers byComponent",
    comp.map(([label, v]) => label + " " + v.toLocaleString("en-US")), compRows);
  for (const [label, key] of [["Will not ship before their ship-by day", "wontMakeIt"], ["Already past their ship-by day", "pastBoundary"], ["Expired", "expired"]]) {
    check("3. tier 3, stock lots: " + label + " = /morning/numbers (lots, units, dollars)", ["lots", "units", "usd"].map(k => stock[key][k]), rowOf(p1, label));
  }
  const d = (await api("/api/holidayrush/morning/decisions")).json;
  const p2 = pages[1] || { lines: [] };
  const s = d.strip;
  check("3. Sheet 2: the strip = /morning/decisions (decisions, made, without a decision: baskets, orders, plan; decided, waiting; closed)",
    [s.decisions, s.made, s.withoutDecision.baskets, s.withoutDecision.orders, s.withoutDecision.plan, s.decidedWaiting.baskets, s.decidedWaiting.coveredToday, s.tooLateToday.baskets],
    rowOf(p2, "Today"));
  await page.click(".dsw-pdfr-window .dsw-pdfr-cancel");
  check("3. Close: the window is gone", 0, await page.locator(".dsw-pdfr-window").count());
  await page.goto(APP + "/dsw/index.html#/SC/Holiday%20Rush", { waitUntil: "networkidle" });
  await page.waitForTimeout(1500);
  check("3. out of the dashboard (its folder): no button", 0, await page.locator(".dsw-pdfr-open").count());

  // 4. another dashboard, with a chart
  await open(WAREHOUSE, 6, 1);
  check("4. Warehouse (DSW): 7 widgets, none of them the addon's", [7, 0],
    await page.evaluate(() => [document.querySelectorAll("dsw-dashboard-screen dsw-widget").length, document.querySelectorAll("dsw-pdf-report").length]));
  before = requests.length;
  await openWindow();
  const wrows = await rows();
  check("4. Warehouse (DSW): the window lists its 7 widgets (6 pivot tables, a chart), each on Sheet 1",
    [7, true], [wrows.length, wrows.every(r => r[1] === 1)]);
  check("4. the preview: the chart a picture", 1, await page.locator(".dsw-pdfr-preview img").count());
  await page.screenshot({ path: path.join(OUT, "dsw-warehouse.png") });
  const wh = await pdfOf("warehouse-dsw.pdf", before);
  console.log("time: PDF of the Warehouse: " + wh.ms + " ms, " + wh.buf.length + " bytes");
  const wpages = readPdf(wh.buf);
  const wtitles = wrows.map(r => r[0]);
  check("4. PDF: every widget with its title, in the order of the list", wtitles, [].concat(...wpages.map(p => p.titles)));
  check("4. PDF: the chart as a picture (one JPEG image drawn)", [1, true],
    [wpages.reduce((a, p) => a + p.images, 0), /\/Subtype \/Image[\s\S]*?\/Filter \/DCTDecode/.test(wh.buf.toString("latin1"))]);
  check("4. PDF: no request to the app's REST API or to another host from the window to the file", [], outside(wh.during));
  const k = (await api("/api/holidayrush/dashboard")).json.kpis;
  const ex = k.expiringInventory;
  const wl = { lines: [].concat(...wpages.map(p => p.lines)) };
  check("4. PDF totals = page: expiring inventory (%, expired, too soon to ship, in stock)",
    [Math.round(1000 * ex.units / ex.inStockUnits) / 10, ex.expiredUnits, ex.tooSoonToShipUnits, ex.inStockUnits], rowOf(wl, "All categories"));
  check("4. PDF totals = page: late store orders", [k.lateStoreOrders], rowOf(wl, "All stores"));
  await page.click(".dsw-pdfr-window .dsw-pdfr-close");

  // 5. a widget of a third type: a text meter on the pivot of the late store orders, next to the pivot table itself
  const xml = ['<?xml version="1.0"?>',
    '<dashboard xmlns="http://www.intersystems.com/deepsee/library" name="PDF report test" folderName="Holiday Rush" title="PDF report test" shared="true" public="true" snapGrid="true" gridRows="16" gridCols="12">',
    '  <widget name="w1" type="pivot" subtype="pivot" title="Late store orders" dataSource="Holiday Rush/Late store orders.pivot" homeRowL="0" homeColL="0" colSpanL="6" rowSpanL="5"></widget>',
    '  <widget name="m1" type="meter" subtype="textMeter" title="Late store orders, text meter" dataSource="Holiday Rush/Late store orders.pivot" homeRowL="0" homeColL="6" colSpanL="6" rowSpanL="5">',
    '    <dataProperty name="" label="Late store orders" dataValue="Late store orders" format="#,###"></dataProperty>',
    '  </widget>',
    '</dashboard>'];
  const made = await api(THIRD_DOC + "?ignoreConflict=1", "PUT", { enc: false, content: xml });
  check("5. the test dashboard with a text meter saved (Atelier API, superuser)", [true, []], [made.status < 300, made.json ? made.json.status.errors : null]);
  try {
    await open(THIRD, 1, 0, 1);
    // the text meter with its number (DSW draws it as SVG text, not as a Highcharts chart)
    await page.waitForFunction(() => /\d/.test((document.querySelector("dsw-wtext text") || {}).textContent || ""), null, { timeout: 30000 });
    const third = await page.evaluate(() => {
      const w = [...document.querySelectorAll("dsw-dashboard-screen dsw-widget")][1];
      return w ? [!!w.querySelector(".lpt"), !!w.querySelector("svg.highcharts-root"), w.querySelector("dsw-widget-header + dsw-widget-filter + *").tagName.toLowerCase()] : null;
    });
    console.log("the third widget in DSW: pivot table, Highcharts chart, component: " + JSON.stringify(third));
    check("5. the text meter is neither a pivot table nor a Highcharts chart in DSW", [false, false], third ? third.slice(0, 2) : null);
    before = requests.length;
    await openWindow();
    await page.screenshot({ path: path.join(OUT, "dsw-third-type.png") });
    const t = await pdfOf("third-type-dsw.pdf", before);
    const tpages = readPdf(t.buf);
    const titles = [].concat(...tpages.map(p => p.titles));
    const images = tpages.reduce((a, p) => a + p.images, 0);
    const notDrawn = tpages.some(p => p.lines.some(l => l.join(" ") === "not drawn"));
    console.log("the text meter in the PDF: " + (images ? images + " picture(s)" : notDrawn ? "not drawn" : "neither"));
    check("5. PDF: both widgets with their titles", ["Late store orders", "Late store orders, text meter"], titles);
    check("5. PDF: the text meter a picture, or the line \"not drawn\"", true, images === 1 || (images === 0 && notDrawn));
    check("5. PDF: no request to the app's REST API or to another host from the window to the file", [], outside(t.during));
  } finally {
    const gone = await api(THIRD_DOC, "DELETE");
    check("5. the test dashboard deleted", true, gone.status < 300);
  }

  check("no error in the page", [], errors);
  check("no request to another host during the run", [], requests.filter(u => !u.startsWith(APP) && !/^(data|blob):/.test(u)));
  await browser.close();
  console.log(ok + " ok, " + failed + " failed");
  process.exit(failed ? 1 : 0);
})().catch(e => { console.error("FAIL: " + (e.stack || e)); process.exit(1); });
