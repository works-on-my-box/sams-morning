// IRIS BI in Streamlit (streamlit/app.py, the service streamlit) as Sam, in a browser without a window (not part of
// ./test.sh: it needs a browser). Run against the app (./setup.sh first):
//   node tests/streamlit_app.js [Streamlit URL] [app URL] [folder for screenshots]
// Needs Node and Playwright, as tests/judge_path.js. Defaults: http://localhost:8501, http://localhost:52773.
// 1. The sign-in form: user sam filled in, the IRIS BI REST API root of the service (Sam's root, /api/holidayrush-bi);
//    with the root /api/deepsee IRIS BI does not let Sam in, and the page says so.
// 2. Sam's dashboards: the list has the two dashboards of the app; "Holiday Rush / Monday sheet" is drawn with its 7
//    widgets, each table the pivot table of its widget as IRIS BI answers it (Data/PivotExecute on /api/deepsee as the
//    superuser: labels and formatted cells), and its numbers are those of Sam's first screen
//    (GET /api/holidayrush/morning/numbers, /morning/decisions).
// 3. A dashboard made by the test (and deleted after it): a pivot table, four charts (columns, bars, a line with markers,
//    a pie), a text meter and a map widget on the same pivot table, and a filter control on the store: every widget
//    drawn (the map as the table of its source,
//    under a line with its type), the meter the total of the table; choosing a store changes the numbers to what IRIS BI
//    answers for that filter (Data/MDXExecute with FILTERS).
// 4. A dashboard Sam may not open (its resource %DeepSee_PortalEdit, made by the test and deleted after it): not in his
//    list, and its address shows the refusal of IRIS BI as text; the superuser opens it.
// 5. The pages "Pivot tables", "MDX" and "Sam example" (his sheet and the share of plan baskets that cannot be assembled).
// 6. No request of the browser to any other address than the Streamlit page (no usage statistics, nothing outside).
// Exit code 0 only when every check is ok.
"use strict";
const path = require("path");
const fs = require("fs");
let pw;
try { pw = require("playwright"); } catch (e) { pw = require("playwright-core"); }

const ST = (process.argv[2] || "http://localhost:8501").replace(/\/+$/, "");
const APP = (process.argv[3] || "http://localhost:52773").replace(/\/+$/, "");
const OUT = process.argv[4] || ".";
const SAM = ["sam", process.env.SAM_PASSWORD || "holidayrush"];
const SUPER_LOGIN = ["superuser", "SYS"];
const SUPER = "Basic " + Buffer.from(SUPER_LOGIN.join(":")).toString("base64");
const ROOT = process.env.IRIS_BI_ROOT || "/api/holidayrush-bi";
const BI = APP + "/api/deepsee/v3/SC/";
const MONDAY = "Holiday Rush/Monday sheet";
const TEST = "Holiday Rush/Streamlit test";
const LOCKED = "Holiday Rush/Streamlit locked";
const doc = name => "/api/atelier/v1/SC/doc/" + encodeURIComponent(name.replace("/", "-") + ".dashboard.DFI");
let ok = 0, failed = 0;
function check(name, expected, got) {
  const pass = JSON.stringify(expected) === JSON.stringify(got);
  if (pass) ok += 1; else failed += 1;
  console.log(pass ? "ok: " + name : "FAIL: " + name + ": expected " + JSON.stringify(expected) + ", got " + JSON.stringify(got));
}
async function api(p, method, body) {
  const r = await fetch(p.startsWith("http") ? p : APP + p, { method: method || "GET", headers: { Authorization: SUPER, "Content-Type": "application/json" }, body: body ? JSON.stringify(body) : undefined });
  return { status: r.status, json: await r.json().catch(() => null) };
}
// [header, rows...] of a pivot table as IRIS BI answers it (formatted cells), as the superuser on /api/deepsee
function table(answer) {
  const axes = answer.Result.Axes, cells = answer.Result.CellData;
  const names = t => t.Members.map(m => m.Name).join(" / ");
  const cols = axes[0].Tuples.map(names), rows = axes.length > 1 ? axes[1].Tuples.map(names) : [""];
  return [["", ...cols], ...rows.map((r, i) => [r, ...cells.slice(i * cols.length, (i + 1) * cols.length).map(c => String(c.ValueFormatted))])];
}
const pivotOf = async name => table((await api(BI + "Data/PivotExecute", "POST", { PIVOT: name })).json);
const num = s => Number(String(s).replace(/,/g, ""));

(async () => {
  fs.mkdirSync(OUT, { recursive: true });
  const browser = await pw.chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH || undefined });
  const context = await browser.newContext({ viewport: { width: 1600, height: 1000 } });
  const requests = [];
  context.on("request", r => requests.push(r.url()));
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", e => errors.push(String(e)));

  // the widgets drawn: [title, table rows (header first) or null, metric values, chart drawn, caption]
  const widgets = () => page.evaluate(() => [...document.querySelectorAll("[data-testid=stMain] [data-testid=stColumn]")].map(c => {
    const t = c.querySelector("[data-testid=stTable] table");
    return [
      (c.querySelector("[data-testid=stMarkdown]") || {}).textContent || "",
      t ? [...t.querySelectorAll("tr")].map(r => [...r.querySelectorAll("th,td")].map(x => x.textContent.trim())) : null,
      [...c.querySelectorAll("[data-testid=stMetricValue]")].map(m => m.textContent.trim()),
      !!c.querySelector("[data-testid=stVegaLiteChart] canvas, [data-testid=stVegaLiteChart] svg, .vega-embed"),
      [...c.querySelectorAll("[data-testid=stCaptionContainer]")].map(x => x.textContent.trim()).join(" ")
    ];
  }));
  const waitWidgets = async (n, tables) => page.waitForFunction(([n, tables]) => {
    const cols = [...document.querySelectorAll("[data-testid=stMain] [data-testid=stColumn]")];
    const running = document.querySelector("[data-testid=stStatusWidget]");
    return !running && cols.length >= n && cols.filter(c => c.querySelector("[data-testid=stTable] table td")).length >= tables;
  }, [n, tables], { timeout: 60000 });
  const settle = async () => {
    await page.waitForTimeout(500);
    await page.waitForFunction(() => !document.querySelector("[data-testid=stStatusWidget]"), null, { timeout: 60000 });
    await page.waitForTimeout(500);
  };
  // the sign-in form on <address>: user, password and, if given, the root of the REST API
  const signIn = async (address, login, root) => {
    await page.goto(ST + address, { waitUntil: "domcontentloaded" });
    await page.getByLabel("User", { exact: true }).waitFor({ timeout: 60000 });
    const filled = [await page.getByLabel("User", { exact: true }).inputValue(), null];
    await page.getByText("Connection", { exact: true }).click();
    filled[1] = await page.getByLabel("IRIS BI REST API root", { exact: true }).inputValue();
    await page.getByLabel("User", { exact: true }).fill(login[0]);
    await page.getByLabel("Password", { exact: true }).fill(login[1]);
    if (root) await page.getByLabel("IRIS BI REST API root", { exact: true }).fill(root);
    await page.getByRole("button", { name: "Sign in" }).click();
    await settle();
    return filled;
  };
  const choose = async (label, option) => {
    await page.locator("[data-testid=stSelectbox]").filter({ hasText: label }).locator("[data-baseweb=select], input").first().click();
    const options = await page.getByRole("option").allTextContents();
    if (option !== undefined) await page.getByRole("option", { name: option, exact: true }).click();
    else await page.keyboard.press("Escape");
    await settle();
    return options;
  };

  // 1. sign in
  let filled = await signIn("/?dashboard=" + encodeURIComponent(MONDAY), SAM, "/api/deepsee");
  const refused = await page.locator("[data-testid=stAlertContentError]").allTextContents();
  check("1. the form: user sam filled in, the root of the service " + ROOT, ["sam", ROOT], filled);
  check("1. Sam with the root /api/deepsee: IRIS BI does not let him in (ERROR #20121), the page says so", true,
    refused.some(t => /did not let sam in/.test(t) && /#20121/.test(t)));
  filled = await signIn("/?dashboard=" + encodeURIComponent(MONDAY), SAM);

  // 2. the Monday sheet
  await waitWidgets(7, 7);
  const def = (await api(BI + "Data/GetDashboard/" + encodeURI(MONDAY + ".dashboard"))).json.Result;
  const drawn = await widgets();
  check("2. Monday sheet: the title of the dashboard", "Holiday Rush / Monday sheet",
    await page.locator("[data-testid=stMain] [data-testid=stHeading]").first().textContent());
  check("2. Monday sheet: its 7 widgets, by their titles", def.widgets.map(w => w.title).sort(), drawn.map(w => w[0]).sort());
  for (const w of def.widgets) {
    const got = drawn.find(d => d[0] === w.title);
    check("2. " + w.title + " = the pivot table of IRIS BI (labels, formatted cells)", await pivotOf(w.dataSource), got ? got[1] : null);
  }
  const rowOf = (title, label) => {
    const w = drawn.find(d => d[0] === title), r = w && w[1] ? w[1].find(x => x[0] === label) : null;
    return r ? r.slice(1).map(num) : null;
  };
  const n = (await api("/api/holidayrush/morning/numbers")).json, o = n.openOrders, plan = n.plan, stock = n.stock;
  const group = g => [g.orders, g.baskets, g.stores, Math.round(g.usd * 100) / 100, g.partlyShipped.orders];
  check("2. this week's store orders = Sam's first screen (orders, baskets, stores, dollars, partly shipped)", group(o.week), rowOf("This week: store orders", "This week"));
  check("2. past due = Sam's first screen", group(o.pastDue), rowOf("This week: store orders", "Past due"));
  check("2. plan to 31 Jan, all products = Sam's first screen (cannot be assembled, plan baskets)", [plan.short, plan.baskets], rowOf("Next weeks: plan to 31 Jan", "All products to 31 Jan"));
  for (const [label, key] of [["Will not ship before their ship-by day", "wontMakeIt"], ["Already past their ship-by day", "pastBoundary"], ["Expired", "expired"]]) {
    check("2. stock lots, " + label + " = Sam's first screen (lots, units, dollars)", ["lots", "units", "usd"].map(k => stock[key][k]), rowOf("Stock: lots", label));
  }
  const s = (await api("/api/holidayrush/morning/decisions")).json.strip;
  check("2. the strip = /morning/decisions", [s.decisions, s.made, s.withoutDecision.baskets, s.withoutDecision.orders, s.withoutDecision.plan,
    s.decidedWaiting.baskets, s.decidedWaiting.coveredToday, s.tooLateToday.baskets], rowOf("Decisions today", "Today"));
  await page.screenshot({ path: path.join(OUT, "streamlit-monday-sheet.png") });
  const listed = await choose("Dashboard");
  check("2. Sam's list of dashboards has the two of the app", [true, true], [listed.includes(MONDAY), listed.includes("Holiday Rush/Warehouse")]);

  // 3. a dashboard of the test: a pivot table, a chart, a meter, a map; a filter on the store
  const late = "Holiday Rush/Late store orders.pivot";
  const xml = ['<?xml version="1.0"?>',
    '<dashboard xmlns="http://www.intersystems.com/deepsee/library" name="Streamlit test" folderName="Holiday Rush" title="Streamlit test" shared="true" public="true" snapGrid="true" gridRows="16" gridCols="12">',
    '  <widget name="w1" type="pivot" subtype="pivot" title="Late store orders" dataSource="' + late + '" homeRowL="0" homeColL="0" colSpanL="6" rowSpanL="5">',
    '    <control name="f1" action="applyFilter" target="*" targetProperty="[customer].[H1].[name]" location="dashboard" type="auto" label="Store"></control>',
    '  </widget>',
    '  <widget name="c1" type="pivot" subtype="columnChart" title="Late store orders, chart" dataSource="' + late + '" homeRowL="0" homeColL="6" colSpanL="6" rowSpanL="5"></widget>',
    '  <widget name="m1" type="meter" subtype="textMeter" title="Late store orders, meter" dataSource="' + late + '" homeRowL="5" homeColL="0" colSpanL="6" rowSpanL="4">',
    '    <dataProperty name="" label="Late store orders" dataValue="Late store orders" format="#,###"></dataProperty>',
    '  </widget>',
    '  <widget name="x1" type="map" subtype="map" title="Late store orders, map" dataSource="' + late + '" homeRowL="5" homeColL="6" colSpanL="6" rowSpanL="4"></widget>',
    // the other kinds of chart: bars, a line with markers, a pie
    '  <widget name="c2" type="pivot" subtype="barChart" title="Late store orders, bars" dataSource="' + late + '" homeRowL="9" homeColL="0" colSpanL="4" rowSpanL="4"></widget>',
    '  <widget name="c3" type="pivot" subtype="lineChartMarkers" title="Late store orders, line" dataSource="' + late + '" homeRowL="9" homeColL="4" colSpanL="4" rowSpanL="4"></widget>',
    '  <widget name="c4" type="pivot" subtype="pieChart" title="Late store orders, pie" dataSource="' + late + '" homeRowL="9" homeColL="8" colSpanL="4" rowSpanL="4"></widget>',
    '</dashboard>'];
  const made = await api(doc(TEST) + "?ignoreConflict=1", "PUT", { enc: false, content: xml });
  check("3. the test dashboard saved (Atelier API, superuser)", true, made.status < 300);
  try {
    await signIn("/?dashboard=" + encodeURIComponent(TEST), SAM);
    await waitWidgets(7, 2);
    await page.waitForFunction(() => document.querySelectorAll("[data-testid=stMain] [data-testid=stMetricValue]").length > 0
      && document.querySelectorAll("[data-testid=stMain] [data-testid=stVegaLiteChart] canvas, [data-testid=stMain] [data-testid=stVegaLiteChart] svg").length >= 4, null, { timeout: 60000 });
    await page.waitForTimeout(1500);
    let t = await widgets();
    const by = title => t.find(w => w[0] === title) || [];
    const whole = await pivotOf(late);
    check("3. the pivot table = IRIS BI", whole, by("Late store orders")[1]);
    check("3. the charts drawn: columns, bars, a line with markers, a pie", [true, true, true, true],
      ["chart", "bars", "line", "pie"].map(x => by("Late store orders, " + x)[3]));
    check("3. the text meter: one metric, the total of the pivot table", [whole[1][1]], by("Late store orders, meter")[2]);
    check("3. the map widget: the table of its source under a line with its type", [true, whole],
      [/type map/.test(by("Late store orders, map")[4]), by("Late store orders, map")[1]]);
    await page.screenshot({ path: path.join(OUT, "streamlit-test-dashboard.png") });
    // the filter: the first store of the list
    const stores = await choose("Store");
    const store = stores[1];
    await choose("Store", store);
    await page.waitForFunction(v => {
      const m = document.querySelector("[data-testid=stMain] [data-testid=stMetricValue]");
      return m && m.textContent.trim() !== v;
    }, whole[1][1], { timeout: 60000 });
    await settle();
    t = await widgets();
    const key = (await api(BI + "Info/FilterMembers/StoreOrderCube/" + encodeURIComponent("[customer].[H1].[name]"))).json.Result.FilterMembers.find(m => m.text === store).value;
    const pdef = (await api(BI + "Data/GetPivot/" + encodeURI(late))).json.Result;
    const filtered = table((await api(BI + "Data/MDXExecute", "POST", { MDX: pdef.userMDX || pdef.mdx, FILTERS: ["[customer].[H1].[name]." + key] })).json);
    check("3. the filter: options from IRIS BI (All and the stores)", [true, true], [stores[0] === "All", stores.length > 2]);
    check("3. store " + store + ": the pivot table = IRIS BI with the filter, other numbers than without it", [filtered, true],
      [by("Late store orders")[1], filtered[1][1] !== whole[1][1]]);
    check("3. store " + store + ": the meter follows", [filtered[1][1]], by("Late store orders, meter")[2]);
    check("3. store " + store + ": the map widget follows", filtered, by("Late store orders, map")[1]);
    await page.screenshot({ path: path.join(OUT, "streamlit-test-dashboard-filtered.png") });
  } finally {
    const gone = await api(doc(TEST), "DELETE");
    check("3. the test dashboard deleted", true, gone.status < 300);
  }

  // 4. a dashboard Sam may not open
  const lockedXml = ['<?xml version="1.0"?>',
    '<dashboard xmlns="http://www.intersystems.com/deepsee/library" name="Streamlit locked" folderName="Holiday Rush" title="Streamlit locked" resource="%DeepSee_PortalEdit" shared="true" public="true">',
    '  <widget name="w1" type="pivot" subtype="pivot" title="Late store orders" dataSource="' + late + '"></widget>',
    '</dashboard>'];
  const lockedMade = await api(doc(LOCKED) + "?ignoreConflict=1", "PUT", { enc: false, content: lockedXml });
  check("4. the locked dashboard saved (resource %DeepSee_PortalEdit)", true, lockedMade.status < 300);
  try {
    await signIn("/?dashboard=" + encodeURIComponent(LOCKED), SAM);
    await page.waitForSelector("[data-testid=stAlertContentError]", { timeout: 60000 });
    const said = await page.locator("[data-testid=stAlertContentError]").allTextContents();
    check("4. Sam: IRIS BI refuses the locked dashboard, the page shows its words", true, said.some(x => /IRIS BI: ERROR #20050/.test(x)));
    check("4. Sam: no table of it", 0, await page.locator("[data-testid=stMain] [data-testid=stTable]").count());
    await signIn("/", SAM);
    const list = await choose("Dashboard");
    check("4. Sam's list has no locked dashboard (and has the Monday sheet)", [false, true], [list.includes(LOCKED), list.includes(MONDAY)]);
    await signIn("/?dashboard=" + encodeURIComponent(LOCKED), SUPER_LOGIN);
    await waitWidgets(1, 1);
    check("4. the superuser opens it", "Streamlit locked", await page.locator("[data-testid=stMain] [data-testid=stHeading]").first().textContent());
  } finally {
    const gone = await api(doc(LOCKED), "DELETE");
    check("4. the locked dashboard deleted", true, gone.status < 300);
  }

  // 5. the other pages, as Sam
  await signIn("/pivots?pivot=" + encodeURIComponent("Holiday Rush/Late store orders"), SAM);
  await page.waitForSelector("[data-testid=stMain] [data-testid=stTable] td", { timeout: 60000 });
  await page.waitForSelector("[data-testid=stMain] [data-testid=stVegaLiteChart]", { timeout: 60000 });
  const pt = await page.evaluate(() => [...document.querySelectorAll("[data-testid=stMain] [data-testid=stTable] tr")].map(r => [...r.querySelectorAll("th,td")].map(x => x.textContent.trim())));
  check("5. Pivot tables: Late store orders as IRIS BI answers it, and its chart", await pivotOf(late), pt);
  await page.getByRole("link", { name: "MDX", exact: true }).click();
  await settle();
  const query = "SELECT [Measures].[Orders] ON 0, [group].[H1].[group].Members ON 1 FROM [BasketsAtRiskCube] WHERE [row].[H1].[kind].&[Count]";
  await page.getByLabel("MDX query").fill(query);
  await page.getByRole("button", { name: "Run" }).click();
  await page.waitForSelector("[data-testid=stMain] [data-testid=stTable] td", { timeout: 60000 });
  await settle();
  const mt = await page.evaluate(() => [...document.querySelectorAll("[data-testid=stMain] [data-testid=stTable] tr")].map(r => [...r.querySelectorAll("th,td")].map(x => x.textContent.trim())));
  check("5. MDX: the answer of IRIS BI", table((await api(BI + "Data/MDXExecute", "POST", { MDX: query })).json), mt);
  await page.getByRole("link", { name: "Sam example", exact: true }).click();
  await page.waitForFunction(() => document.querySelectorAll("[data-testid=stMain] [data-testid=stTable] td").length > 0
    && document.querySelector("[data-testid=stMain] [data-testid=stMetricValue]"), null, { timeout: 60000 });
  await settle();
  const share = Math.round(1000 * plan.short / plan.baskets) / 10;
  check("5. Sam example: his sheet (7 tables) and the share of plan baskets that cannot be assembled", [7, share.toFixed(1) + "%"],
    [await page.locator("[data-testid=stMain] [data-testid=stTable]").count(), (await page.locator("[data-testid=stMain] [data-testid=stMetricValue]").first().textContent()).trim()]);
  await page.screenshot({ path: path.join(OUT, "streamlit-sam-example.png"), fullPage: true });

  // 6. nothing outside
  const origin = new URL(ST).origin;
  check("6. every request of the browser to the Streamlit page only (" + requests.length + " requests)", [],
    [...new Set(requests.filter(u => !u.startsWith(origin) && !/^(data|blob):/.test(u)))]);
  check("6. no error on the page", [], errors);
  await browser.close();
  console.log(ok + " ok, " + failed + " failed");
  process.exit(failed ? 1 : 0);
})().catch(e => { console.log("FAIL: stopped with " + (e && e.stack || e)); process.exit(1); });
