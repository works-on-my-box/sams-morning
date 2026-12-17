"""DeepSeeWeb (DSW) for Sam and its PDF report addon, without a browser (the PDF itself: node tests/dsw_pdf.js).

- the IPM packages dsw 4.x and mdx2json are installed in SC (SQL over the superserver, as test_bi_report.py connects);
- DSW is served at /dsw/ without a login, and so is the addon /dsw/addons/pdfReport.js: the component dsw-pdf-report
  with jsPDF in the same file; its portlet class DSW.Addons.pdfReport is compiled, and MDX2JSON lists the addon to Sam;
- Sam's dashboards in DSW: "Holiday Rush/Monday sheet in DSW" and "Holiday Rush/Warehouse in DSW" are the widgets of
  the IRIS BI dashboards (and a chart on the second) with the PDF report, on the grid of DSW; the dashboards of IRIS BI
  have no DSW widget;
- Sam reads in DSW (an MDX query answers him) and cannot change a dashboard: /MDX2JSON/saveWidget and /deleteWidget
  give him 403 and the dashboard keeps its widgets; the superuser gets past that check.
"""
import json

from test_bi_report import connect, rows
from test_task4_dashboard import sam_login

ADDON = "/dsw/addons/pdfReport.js"
DASHBOARDS = {"Holiday Rush/Monday sheet in DSW": "Holiday Rush/Monday sheet", "Holiday Rush/Warehouse in DSW": "Holiday Rush/Warehouse"}


def dashboard(t, login, name):
    """The widgets of a dashboard as MDX2JSON gives them to DSW: [(name, type, title)]."""
    status, d = t.call("/MDX2JSON/Dashboard", auth=login, method="POST", body={"Dashboard": name + ".dashboard"})
    return status, [(w["name"], w["type"], w["title"]) for w in d.get("widgets", [])] if isinstance(d, dict) else d


def run(t):
    sam = sam_login(t)
    cur = connect("superuser", "SYS").cursor()
    installed = {r["Name"]: r["VersionString"] for r in rows(cur, "SELECT Name, VersionString FROM %IPM_Storage.ModuleItem WHERE Name IN ('dsw', 'mdx2json')")}
    t.check("DSW: the IPM packages dsw 4.x and mdx2json installed in SC", (True, True),
            (installed.get("dsw", "").split(".")[0] == "4", "mdx2json" in installed))
    t.check("DSW: the portlet class of the addon, DSW.Addons.pdfReport, compiled", 1,
            len(rows(cur, "SELECT ID FROM %Dictionary.CompiledClass WHERE ID = 'DSW.Addons.pdfReport'")))

    status, page = t.call("/dsw/index.html", auth=False)
    t.check("DSW: /dsw/index.html without a login", (200, True), (status, "<html" in str(page).lower()))
    status, addon = t.call(ADDON, auth=False)
    addon = str(addon)
    t.check("DSW: the addon " + ADDON + " with jsPDF in the same file", (200, True, True, True),
            (status, "dsw-pdf-report" in addon, "exports.PdfReport" in addon, "jsPDF - PDF Document creation from JavaScript" in addon))
    status, addons = t.call("/MDX2JSON/Addons", auth=sam)
    t.check("DSW: MDX2JSON lists the addon to Sam", (200, True), (status, isinstance(addons, list) and ADDON in addons))

    # --- Sam's dashboards in DSW: the widgets of IRIS BI, the PDF report, on the grid
    for name, source in DASHBOARDS.items():
        _, widgets = dashboard(t, sam, name)
        _, original = dashboard(t, sam, source)
        extra = [("pdfReport", "DSW.Addons.pdfReport", "PDF report")] + ([("c1", "barChart", "Late store orders (chart)")] if "Warehouse" in name else [])
        t.check("DSW: {} = the widgets of {} with the PDF report{}".format(name, source, " and a chart" if len(extra) > 1 else ""),
                sorted(original + extra), sorted(widgets) if isinstance(widgets, list) else widgets)
        t.check("DSW: the IRIS BI dashboard {} has no DSW widget".format(source), [],
                [w for w in original if w[1].startswith("DSW.")] if isinstance(original, list) else original)
        status, d = t.call("/MDX2JSON/Dashboard", auth=sam, method="POST", body={"Dashboard": name + ".dashboard"})
        t.check("DSW: {} on a grid of 12 columns, titled (DSW)".format(name), (12, source.replace("/", " / ") + " (DSW)"),
                (d.get("displayInfo", {}).get("gridCols"), d.get("info", {}).get("title")) if isinstance(d, dict) else d)

    # --- Sam reads, he does not edit
    status, data = t.call("/MDX2JSON/MDX", auth=sam, method="POST", body={"MDX": "SELECT [Measures].[Baskets] ON 0 FROM [BasketsAtRiskCube]"})
    t.check("DSW: an MDX query as Sam (what DSW asks for a pivot table)", (200, True), (status, isinstance(data, dict) and "Data" in data))
    # calls that would change nothing even if they got through: a widget the dashboard does not have, one without data
    sheet = "Holiday Rush/Monday sheet in DSW"
    _, before = dashboard(t, sam, sheet)
    status, _ = t.call("/MDX2JSON/deleteWidget", auth=sam, method="POST", body={"Dashboard": sheet + ".dashboard", "key": "no such widget"})
    status2, _ = t.call("/MDX2JSON/saveWidget", auth=sam, method="POST",
                        body={"Dashboard": sheet + ".dashboard", "key": "", "WidgetData": {"name": "x", "type": "pivot", "title": "x"}})
    _, after = dashboard(t, sam, sheet)
    t.check("DSW: Sam cannot change a dashboard (/MDX2JSON/deleteWidget, /saveWidget: 403), it keeps its widgets",
            (403, 403, before), (status, status2, after))
    status, body = t.call("/MDX2JSON/deleteWidget", method="POST", body={"Dashboard": "Holiday Rush/No such dashboard.dashboard", "key": "x"})
    t.check("DSW: the superuser gets past that check (a dashboard that does not exist: its error, not 403)",
            (True, True), (status != 403, "does not exist" in json.dumps(body)))
