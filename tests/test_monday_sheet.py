"""The Monday sheet: the IRIS BI dashboard "Holiday Rush / Monday sheet" and its PDF, GET /api/holidayrush/bi/pdf?dashboard=...

- every table of its PDF is the pivot table of its widget as the IRIS BI REST API answers it (PivotExecute);
- the numbers of the PDF are the numbers of Sam's first screen: the three tiers of GET /api/holidayrush/morning/numbers
  (store orders, the plan to 31 Jan, stock lots), the strip of GET /api/holidayrush/morning/decisions and its decisions
  as SCO issues (by type, state and who decided), on either dataset;
- after one Decide by Sam the sheet follows within SYNC_S seconds: one more decision decided by sam among the SCO issues,
  the strip as the page shows it; Sam's start over at the end leaves every decision open again.
"""
import time
import urllib.parse
from datetime import date

from test_task4_dashboard import sam_login
from test_morning_numbers import page_login
from test_task4_dashboard_pdf import PDF, BI, bi_pivot, fetch, number, read_pdf, sections

SHEET = "Holiday Rush/Monday sheet"
NAME = "Monday sheet: "
# the service HolidayRush.BI.SheetSync looks every 2 s; a Decide takes SCO about 5 s: the budget on a two-core machine
# (t.timing); the check itself waits up to SYNC_LIMIT_S for the sheet to follow
SYNC_S = 20
SYNC_LIMIT_S = 90
STATE = {"open": "Waiting for Sam", "decided": "Decided", "deciding": "Decided"}
TYPES = {1: "Order now", 2: "Shipments that hold orders", 3: "Lots that will not ship", 4: "Store orders past due", 5: "Damp air"}


def group(g):
    """Store orders, baskets, stores, dollars and partly shipped orders of a group of the count."""
    return [g["orders"], g["baskets"], g["stores"], round(g["usd"], 2), g["partlyShipped"]["orders"]]


def rows_of(table):
    """{row label: [numbers]} of a table of the PDF."""
    return {r[0]: [number(s) for s in r[1:]] for r in (table or [])[1:]}


def strip_numbers(s):
    return [s["decisions"], s["made"], s["withoutDecision"]["baskets"], s["withoutDecision"]["orders"], s["withoutDecision"]["plan"],
            s["decidedWaiting"]["baskets"], s["decidedWaiting"]["coveredToday"], s["tooLateToday"]["baskets"]]


def by_issues(table):
    """{(decision type, state, user): issues} of the table "Decisions as SCO issues"."""
    head, out = table[0], {}
    for r in table[1:]:
        for col, cell in zip(head[1:], r[1:]):
            if cell != "":
                state, user = col.split(" / ")
                out[(r[0], state, user)] = number(cell)
    return out


def expected_issues(page):
    out = {}
    for r in page["decisions"]:
        user = (r.get("decided") or r.get("deciding") or {}).get("user") or "nobody yet"
        for label in ("All decisions", TYPES[r["type"]]):
            key = (label, STATE.get(r["state"], "Closed"), user)
            out[key] = out.get(key, 0) + 1
    return out


def expected_list(page):
    return {"{} / {} / {}".format(r["label"], STATE.get(r["state"], "Closed"), (r.get("decided") or r.get("deciding") or {}).get("user") or "nobody yet"): [r["baskets"]]
            for r in page["decisions"]}


def sheet_tables(t, sam):
    """(HTTP status, content type, pages, {widget title: table}) of the PDF of the sheet as Sam."""
    status, ctype, data = fetch(PDF + urllib.parse.quote(SHEET), sam)
    pages = read_pdf(data) if status == 200 else []
    return status, ctype, pages, sections(pages)


def in_step(t, sam, decided=None):
    """(the page's list, the sheet's strip and issues by IRIS BI) once the sheet shows the page's strip (and the decision
    <decided> is decided on the page), or after SYNC_LIMIT_S s."""
    started = time.time()
    while True:
        page = t.get("/api/holidayrush/morning/decisions")
        strip = bi_pivot(t, "Holiday Rush/Decisions today.pivot")
        issues = bi_pivot(t, "Holiday Rush/Decisions as SCO issues.pivot")
        done = decided is None or any(r["decision"] == decided and r["state"] == "decided" for r in page["decisions"])
        if (page.get("state") == "ready" and done and rows_of(strip).get("Today") == strip_numbers(page["strip"]) and by_issues(issues) == expected_issues(page)) \
                or time.time() - started > SYNC_LIMIT_S:
            return page, time.time() - started
        time.sleep(0.5)


def run(t):
    sam = sam_login(t)
    # who decides and starts over on Sam's own page: Sam; with demo seats, the superuser in his place (page_login)
    actor = page_login(t)
    page, waited = in_step(t, sam)
    numbers = t.get("/api/holidayrush/morning/numbers")
    o, plan, stock = numbers["openOrders"], numbers["plan"], numbers["stock"]

    status, ctype, pages, tables = sheet_tables(t, sam)
    t.check(NAME + "PDF of the IRIS BI dashboard Holiday Rush / Monday sheet as Sam: 200 application/pdf", (200, "application/pdf"), (status, ctype.split(";")[0]))
    t.check(NAME + "PDF: dashboard title on page 1, every page numbered", (["Holiday Rush / Monday sheet"], ["Page {} of {}".format(i + 1, len(pages)) for i in range(len(pages))]),
            ([s for _, _, s in pages[0][0]] if pages else None, [p[-1][-1][2] for p in pages]))
    status, d = t.call(BI + "GetDashboard/" + urllib.parse.quote(SHEET + ".dashboard"))
    widgets = {w["title"]: w["dataSource"] for w in d["Result"]["widgets"]}
    t.check(NAME + "PDF: one table for each of the 7 widgets", (7, sorted(widgets)), (len(widgets), sorted(tables)))
    for title, source in sorted(widgets.items()):
        t.check(NAME + "PDF = IRIS BI: widget {} (labels and formatted cells)".format(title), bi_pivot(t, source), tables.get(title))

    # --- the numbers of the sheet = the numbers of Sam's first screen
    week = rows_of(tables.get("This week: store orders"))
    from_stock = [o["week"][k] - o["waiting"][k] for k in ("orders", "baskets")] + [round(o["week"]["usd"] - o["waiting"]["usd"], 2)]
    t.check_map(NAME + "tier 1, store orders = /morning/numbers openOrders (orders, baskets, stores, dollars, partly shipped)",
                {"This week": group(o["week"]), "Waiting for shipments in transit": group(o["waitingShipments"]),
                 "Waiting for open purchase orders": group(o["waitingPurchases"]), "Short": group(o["short"]),
                 "Due before this week": group(o["beforeWeek"]), "Past due": group(o["pastDue"]), "Past due, short": group(o["pastDueShort"])},
                {k: v for k, v in week.items() if k != "From stock"})
    t.check(NAME + "tier 1, from stock = this week's orders less those waiting (orders, baskets, dollars)", from_stock,
            [week.get("From stock", [None] * 4)[i] for i in (0, 1, 3)])
    t.check_map(NAME + "tier 2, plan to 31 Jan = /morning/numbers plan (cannot be assembled, plan baskets), all products and each",
                dict({"All products to 31 Jan": [plan["short"], plan["baskets"]]}, **{p: [x["short"], x["baskets"]] for p, x in plan["byProduct"].items()}),
                rows_of(tables.get("Next weeks: plan to 31 Jan")))
    t.check_map(NAME + "tier 2, the component that runs out and its day = /morning/numbers plan byComponent",
                {"{} / {}".format(c, date.fromisoformat(x["firstShortDay"]).strftime("%b %-d %Y")): [x["short"]] for c, x in plan["byComponent"].items() if x["short"] > 0},
                rows_of(tables.get("Component that runs out")))
    lots = rows_of(tables.get("Stock: lots"))
    ex = t.get("/api/holidayrush/dashboard")["kpis"]["expiringInventory"]
    t.check_map(NAME + "tier 3, stock lots = /morning/numbers stock (lots, units, dollars); past ship-by day and expired = the expiring units of task 4",
                {"Will not ship before their ship-by day": [stock["wontMakeIt"][k] for k in ("lots", "units", "usd")],
                 "Already past their ship-by day": [stock["pastBoundary"][k] for k in ("lots", "units", "usd")],
                 "Expired": [stock["expired"][k] for k in ("lots", "units", "usd")],
                 "Past ship-by day and expired (task 4)": [stock["pastBoundary"]["lots"] + stock["expired"]["lots"], ex["units"],
                                                           round(stock["pastBoundary"]["usd"] + stock["expired"]["usd"], 2)]}, lots)
    t.check(NAME + "the strip = /morning/decisions strip (decisions, made, without a decision: baskets, orders, plan; decided, waiting; closed; too late), in step after {:.1f} s".format(waited),
            strip_numbers(page["strip"]), rows_of(tables.get("Decisions today")).get("Today"))
    t.check_map(NAME + "decisions as SCO issues = the decisions of the page by type, state and who decided", expected_issues(page), by_issues(tables.get("Decisions as SCO issues", [[""]])))
    t.check_map(NAME + "today's decisions = the decisions of the page (label, state, who decided, baskets)", expected_list(page), rows_of(tables.get("Today's decisions")))

    # --- one Decide by Sam: the sheet follows
    row = next((r for r in page["decisions"] if r["type"] == 4 and r["state"] == "open"), None) or next(r for r in page["decisions"] if r["state"] == "open")
    before = by_issues(bi_pivot(t, "Holiday Rush/Decisions as SCO issues.pivot"))
    asked = time.time()
    status, body = t.call("/api/holidayrush/morning/decide", auth=actor, method="POST", body={"issue": row["issue"], "option": row["options"][0]["option"]})
    page, _ = in_step(t, sam, row["decision"])
    took = time.time() - asked
    _, _, _, tables = sheet_tables(t, sam)
    after = by_issues(tables.get("Decisions as SCO issues", [[""]]))
    key = ("All decisions", "Decided", actor[0])
    # 200 once SCO has closed the issue, 202 when SCO closes it later than 25 s (the keeper then decides the row)
    t.check(NAME + "after one Decide by Sam ({}) the PDF shows one more decision decided by {}".format(row["decision"], actor[0]),
            (True, before.get(key, 0) + 1), (status in (200, 202), after.get(key, 0)))
    t.timing(NAME + "after one Decide by Sam the PDF follows", took, SYNC_S)
    t.check(NAME + "after the Decide the strip of the PDF = the strip of the page", strip_numbers(page["strip"]), rows_of(tables.get("Decisions today")).get("Today"))

    # --- Sam's start over: every decision open again, the sheet with it
    t.call("/api/holidayrush/morning/start-over", auth=actor, method="POST")
    started = time.time()
    while time.time() - started < SYNC_LIMIT_S:
        page = t.get("/api/holidayrush/morning/decisions")
        if page.get("state") == "ready" and page["strip"]["made"] == 0 and all((r.get("analysis") or {}).get("status") == "workflow" for r in page["decisions"]):
            break
        time.sleep(0.2)
    page, _ = in_step(t, sam)
    t.check(NAME + "after Sam's start over the strip of the sheet = the page, no decision made", (strip_numbers(page["strip"]), 0),
            (rows_of(bi_pivot(t, "Holiday Rush/Decisions today.pivot")).get("Today"), page["strip"]["made"]))
