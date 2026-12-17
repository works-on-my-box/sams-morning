"""IRIS BI in Streamlit: the client of the module iris_bi_streamlit (streamlit/iris_bi_streamlit/client.py, the Python
standard library only, without Streamlit) on the IRIS BI REST API, and the service streamlit.

- the client by both roots of the same classes of InterSystems (%DeepSee.REST.v3): /api/deepsee as the superuser, and
  Sam's root /api/holidayrush-bi as Sam; the lists of dashboards and pivot tables, the definition of the Monday sheet,
  every pivot table of it (= the IRIS BI answer the other tests read, labels and formatted cells), an MDX query with and
  without a filter, the values of a filter: the same by both roots; the numbers of the sheet are Sam's first screen;
- refusals: Sam on /api/deepsee (IRIS BI asks for a namespace he may use); on his root, Command/BuildCube and another
  namespace (404) and no login (401); a dashboard whose resource he lacks (made by the test, deleted after it): IRIS BI
  says it does not exist; /api/mgmnt for Sam: 403;
- what stays as it was: Sam's login roles (HolidayRushSam only), /api/deepsee (no application roles); Sam's root:
  the map of paths HolidayRush.BI.RestApi with Sam's IRIS BI role;
- the service streamlit (./setup.sh, second step): its health and its page; without it these checks are skipped, the
  others run.
"""
import os
import sys
import urllib.parse
import urllib.request

from test_bi_report import HOST, connect, rows
from test_morning_numbers import sam_login
from test_task4_dashboard_pdf import bi_pivot

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "streamlit"))
from iris_bi_streamlit.client import Client, IrisBIError  # noqa: E402

APP = os.environ.get("APP_URL", "http://webgateway")
SAM_ROOT = "/api/holidayrush-bi"
STREAMLIT = os.environ.get("STREAMLIT_URL", "http://streamlit:8501")
MONDAY = "Holiday Rush/Monday sheet"
LOCKED = "Holiday Rush/Streamlit test locked"
NAME = "Streamlit: "
QUERY = "SELECT [Measures].[Orders] ON 0, [group].[H1].[group].Members ON 1 FROM [BasketsAtRiskCube] WHERE [row].[H1].[kind].&[Count]"


def table(t):
    """[header, rows...] of a client Table, as test_task4_dashboard_pdf.bi_pivot writes a pivot table."""
    return [[""] + t.columns] + [[r] + f for r, f in zip(t.rows, t.formatted)]


def refused(call):
    try:
        call()
    except IrisBIError as e:
        return str(e)
    return "not refused"


def group(g):
    return [g["orders"], g["baskets"], g["stores"], round(g["usd"], 2), g["partlyShipped"]["orders"]]


def run(t):
    sam = sam_login(t)
    clients = {"superuser on /api/deepsee": Client(APP, "SC", "superuser", "SYS", "/api/deepsee"),
               "Sam on " + SAM_ROOT: Client(APP, "SC", sam[0], sam[1], SAM_ROOT)}
    answers = {}
    for who, c in clients.items():
        a = answers[who] = {}
        a["dashboards"], a["pivots"] = c.dashboards(), c.pivots()
        d = c.dashboard(MONDAY)
        a["widgets"] = [(w["name"], w["type"], w["subtype"], w["dataSource"]) for w in d["widgets"]]
        a["tables"] = {w["dataSource"]: table(c.pivot(w["dataSource"])) for w in d["widgets"]}
        a["mdx"] = table(c.mdx(QUERY))
        a["filtered"] = table(c.mdx(QUERY, ["[store].[H1].[store].&[CUST001]"]))
        a["pivotFiltered"] = table(c.pivot("Holiday Rush/Store orders this week", ["[store].[H1].[store].&[CUST001]"]))
        a["members"] = c.filter_members("BasketsAtRiskCube", "[group].[H1].[group]")
        t.check(NAME + who + ": the two dashboards of the app listed", [True, True], [MONDAY in a["dashboards"], "Holiday Rush/Warehouse" in a["dashboards"]])
        t.check(NAME + who + ": the 13 pivot tables of the app listed", 13, len([p for p in a["pivots"] if p.startswith("Holiday Rush/")]))
        t.check(NAME + who + ": the Monday sheet, 7 pivot table widgets", (7, {"pivot"}), (len(a["widgets"]), {w[1] for w in a["widgets"]}))
        for source, got in sorted(a["tables"].items()):
            t.check(NAME + who + ": " + source + " = the IRIS BI answer of the other checks", bi_pivot(t, source), got)
    su, sm = answers.values()
    for key in ("dashboards", "pivots", "widgets", "mdx", "filtered", "pivotFiltered", "members"):
        t.check(NAME + "the same {} by both roots".format(key), su[key], sm[key])
    week = {r[0]: r[1:] for r in sm["tables"]["Holiday Rush/Store orders this week.pivot"][1:]}
    o = t.get("/api/holidayrush/morning/numbers")["openOrders"]
    t.check(NAME + "Sam: this week's store orders of the sheet = his first screen", group(o["week"]),
            [float(x.replace(",", "")) if "." in x else int(x.replace(",", "")) for x in week.get("This week", [])])
    mdx = {r[0]: r[1] for r in sm["mdx"][1:]}
    t.check(NAME + "Sam: an MDX query (orders by group): this week = his first screen", str(o["week"]["orders"]), mdx.get("This week"))
    filtered = {r[0]: r[1] for r in sm["filtered"][1:]}
    t.check(NAME + "Sam: the same query with a filter on a store: other numbers, a part of the whole", (True, True),
            (filtered.get("This week") != mdx.get("This week"), 0 < int(filtered.get("This week", "0").replace(",", "")) < o["week"]["orders"]))
    t.check(NAME + "Sam: a saved pivot table with a filter = its MDX with the filter (this week, the store's orders)",
            filtered.get("This week"), sm["pivotFiltered"][1][1] if len(sm["pivotFiltered"]) > 1 else None)

    # --- refusals
    t.check(NAME + "Sam on /api/deepsee: refused (IRIS BI asks for a namespace he may use, #20121)", True,
            "#20121" in refused(lambda: Client(APP, "SC", sam[0], sam[1], "/api/deepsee").dashboards()))
    status, _ = t.call(SAM_ROOT + "/v3/SC/Command/BuildCube", auth=sam, method="POST", body={"cubeName": "BasketsAtRiskCube"})
    status2, _ = t.call(SAM_ROOT + "/v3/USER/Info/Dashboards", auth=sam)
    status3, _ = t.call(SAM_ROOT + "/v3/SC/Info/Dashboards", auth=False)
    status4, _ = t.call("/api/mgmnt/v2/SC/", auth=sam)
    t.check(NAME + "Sam's root: Command/BuildCube 404, another namespace 404, no login 401; /api/mgmnt for Sam 403",
            (404, 404, 401, 403), (status, status2, status3, status4))
    doc = "/api/atelier/v1/SC/doc/" + urllib.parse.quote(LOCKED.replace("/", "-") + ".dashboard.DFI")
    xml = ['<?xml version="1.0"?>',
           '<dashboard xmlns="http://www.intersystems.com/deepsee/library" name="Streamlit test locked" folderName="Holiday Rush" '
           'title="Streamlit test locked" resource="%DeepSee_PortalEdit" shared="true" public="true">',
           '  <widget name="w1" type="pivot" subtype="pivot" title="Late" dataSource="Holiday Rush/Late store orders.pivot"></widget>',
           '</dashboard>']
    made, _ = t.call(doc + "?ignoreConflict=1", method="PUT", body={"enc": False, "content": xml})
    try:
        locked = refused(lambda: clients["Sam on " + SAM_ROOT].dashboard(LOCKED))
        t.check(NAME + "a dashboard whose resource Sam lacks: IRIS BI refuses it (#20050), not in his list; the superuser opens it",
                (True, True, False, True, "Streamlit test locked"),
                (made < 300, "#20050" in locked, LOCKED in clients["Sam on " + SAM_ROOT].dashboards(), LOCKED in clients["superuser on /api/deepsee"].dashboards(),
                 clients["superuser on /api/deepsee"].dashboard(LOCKED).get("title")))
    finally:
        t.call(doc, method="DELETE")

    # --- what stays as it was, and Sam's root
    connect("superuser", "SYS")  # unpacks the InterSystems Python package of the image (test_bi_report.py)
    import iris
    sys_cur = iris.connect(HOST, 1972, "%SYS", "superuser", "SYS").cursor()
    roles = rows(sys_cur, "SELECT Roles FROM Security.Users WHERE Name = 'sam'")
    apps = {r["Name"]: (r["MatchRoles"] or "", r["DispatchClass"], r["NameSpace"])
            for r in rows(sys_cur, "SELECT Name, MatchRoles, DispatchClass, NameSpace FROM Security.Applications WHERE Name IN ('/api/deepsee', '/api/holidayrush-bi')")}
    t.check(NAME + "Sam's login roles: HolidayRushSam only", ["HolidayRushSam"], [r["Roles"] for r in roles])
    t.check(NAME + "/api/deepsee as IRIS has it (%Api.DeepSee, no application roles); Sam's root: the map of paths, his IRIS BI role, SC",
            {"/api/deepsee": ("", "%Api.DeepSee", "%SYS"), "/api/holidayrush-bi": ("HolidayRushSam:HolidayRushBI", "HolidayRush.BI.RestApi", "SC")}, apps)

    # --- the service streamlit
    try:
        with urllib.request.urlopen(STREAMLIT + "/_stcore/health", timeout=10) as r:
            health = r.read().decode()
    except OSError as e:
        print("skipped: {}the service streamlit ({}: {}): not started, ./setup.sh says why".format(NAME, STREAMLIT, getattr(e, "reason", e)))
        return
    with urllib.request.urlopen(STREAMLIT + "/", timeout=10) as r:
        page = r.read().decode(errors="replace")
    t.check(NAME + "the service streamlit: healthy, its page served", ("ok", True), (health, "<html" in page.lower()))
