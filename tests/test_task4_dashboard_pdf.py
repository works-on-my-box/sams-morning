"""PDF of any IRIS BI dashboard in one call: GET /api/holidayrush/bi/pdf?dashboard=<Folder/Name>.

The PDF is read here with the Python standard library only: the cross-reference table (every offset must point at its
object), the page tree, and the text operators of each page (position and text of every string). Expected values:
- every table of the dashboard "Holiday Rush / Warehouse" is the pivot table of its widget as the IRIS BI REST API
  answers it (PivotExecute): the same column and row labels and the same formatted cells;
- the totals of its widgets (the "All ..." rows) are the numbers of Sam's page, /api/holidayrush/dashboard: % expiring
  inventory and its parts, late store orders, revenue, supplier on-time delivery and very damp hours;
- a second dashboard, "Ens/Analytics/ActivityVolumeAndDuration", which ships with the SCO image (one scorecard widget on
  a KPI, not a pivot table), gives the KPI table of the IRIS BI REST API (KPIExecute) with the filters of its controls;
- a parameter that is not a dashboard name (a file path, an expression, a pivot table, an unknown name) gives 400.
"""
import base64
import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request
import zlib

from test_task4_dashboard import sam_login

APP = os.environ.get("APP_URL", "http://webgateway")
BI = "/api/deepsee/v3/SC/Data/"
PDF = "/api/holidayrush/bi/pdf?dashboard="
WAREHOUSE = "Holiday Rush/Warehouse"
ENS = "Ens/Analytics/ActivityVolumeAndDuration"


def fetch(path, login):
    """(HTTP status, content type, body bytes) of GET <app><path> under a login (None: no login)."""
    headers = {"Authorization": "Basic " + base64.b64encode(":".join(login).encode()).decode()} if login else {}
    try:
        with urllib.request.urlopen(urllib.request.Request(APP + path, headers=headers), timeout=120) as r:
            return r.status, r.headers.get("Content-Type", ""), r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.headers.get("Content-Type", ""), e.read()


def unescape(raw):
    """Bytes of a PDF literal string (without its parentheses)."""
    out, i = bytearray(), 0
    while i < len(raw):
        b = raw[i]
        if b == 0x5C:
            i += 1
            c = raw[i:i + 1]
            if c.isdigit():
                digits = re.match(rb"[0-7]{1,3}", raw[i:i + 3]).group(0)
                out.append(int(digits, 8))
                i += len(digits)
                continue
            out += {b"n": b"\n", b"r": b"\r", b"t": b"\t", b"b": b"\b", b"f": b"\f"}.get(c, c)
        else:
            out.append(b)
        i += 1
    return bytes(out)


TOKEN = re.compile(rb"\((?:\\.|[^\\)])*\)|\[|\]|/[^\s/\[\]()<>]+|[-+]?\d*\.?\d+|[A-Za-z*'\"]+")


def page_texts(stream):
    """[(x, y, font size, text)] of the strings shown by a content stream (Tf, Td, Tm, Tj and TJ inside BT ... ET)."""
    texts, args, x, y, size, array = [], [], 0.0, 0.0, 0.0, None
    for tok in TOKEN.findall(stream):
        if tok.startswith(b"("):
            s = unescape(tok[1:-1]).decode("cp1252")
            (array if array is not None else args).append(s)
        elif tok == b"[":
            array = []
        elif tok == b"]":
            args.append(array)
            array = None
        elif re.fullmatch(rb"[-+]?\d*\.?\d+", tok):
            (array if array is not None else args).append(float(tok))
        elif tok.startswith(b"/"):
            args.append(tok)
        else:
            op = tok.decode()
            if op == "BT":
                x, y = 0.0, 0.0
            elif op == "Td":
                x, y = x + args[-2], y + args[-1]
            elif op == "Tm":
                x, y = args[-2], args[-1]
            elif op == "Tf":
                size = args[-1]
            elif op == "Tj":
                texts.append((x, y, size, args[-1]))
            elif op == "TJ":
                texts.append((x, y, size, "".join(a for a in args[-1] if isinstance(a, str))))
            args = []
    return texts


def read_pdf(data):
    """Pages of a PDF, each a list of rows (strings of the same baseline, left to right), and its page count."""
    if not data.startswith(b"%PDF-1."):
        raise ValueError("not a PDF: " + repr(data[:40]))
    xref = int(re.search(rb"startxref\s+(\d+)\s+%%EOF\s*$", data).group(1))
    if data[xref:xref + 4] != b"xref":
        raise ValueError("startxref does not point at the cross-reference table")
    lines = data[xref:].split(b"\n")
    first, count = map(int, lines[1].split())
    offsets = {first + i: int(lines[2 + i][:10]) for i in range(count) if lines[2 + i].split()[2] == b"n"}

    def obj(n):
        head = b"%d 0 obj" % n
        start = offsets[n]
        if data[start:start + len(head)] != head:
            raise ValueError("the cross-reference offset of object %d does not point at it" % n)
        return data[start + len(head):data.index(b"endobj", start)]

    trailer = data[xref:].split(b"trailer", 1)[1]
    catalog = obj(int(re.search(rb"/Root (\d+) 0 R", trailer).group(1)))
    tree = obj(int(re.search(rb"/Pages (\d+) 0 R", catalog).group(1)))
    kids = [int(k) for k in re.findall(rb"(\d+) 0 R", re.search(rb"/Kids \[(.*?)\]", tree).group(1))]
    if int(re.search(rb"/Count (\d+)", tree).group(1)) != len(kids):
        raise ValueError("the page count of the page tree differs from its pages")
    pages = []
    for kid in kids:
        body = obj(int(re.search(rb"/Contents (\d+) 0 R", obj(kid)).group(1)))
        length = int(re.search(rb"/Length (\d+)", body).group(1))
        start = body.index(b"stream") + len(b"stream")
        start += 2 if body[start:start + 2] == b"\r\n" else 1
        stream = body[start:start + length]
        if b"/FlateDecode" in body:
            stream = zlib.decompress(stream)
        rows = {}
        for x, y, size, s in page_texts(stream):
            rows.setdefault(round(y, 1), []).append((x, size, s))
        pages.append([[t for t in sorted(r)] for _, r in sorted(rows.items(), reverse=True)])
    return pages


def sections(pages):
    """{widget title: [rows of its table]} of a dashboard PDF: a section starts at a row of one string in the 12-point
    title font and goes on, over page breaks (a 10-point "<title> (continued)" row and the repeated header), to the next."""
    out, current = {}, None
    for page in pages:
        for row in page[:-1]:  # the last row of a page is its footer
            texts = [s for _, _, s in row]
            if len(row) == 1 and row[0][1] == 12:
                current = out.setdefault(texts[0], [])
                continue
            if len(row) == 1 and row[0][1] == 10 and texts[0].endswith(" (continued)"):
                current = out[texts[0][:-len(" (continued)")]]
                current.append("continued")
                continue
            if current is not None and row[0][1] < 10:
                current.append(texts)
    tables = {}
    for title, rows in out.items():
        table, skip = [], False
        for r in rows:
            if r == "continued":
                skip = True
            elif skip:
                skip = False
            else:
                table.append(r)
        tables[title] = table
    return tables


def bi_pivot(t, name):
    """[header, rows...] of a pivot table as the IRIS BI REST API answers it, as strings."""
    status, r = t.call(BI + "PivotExecute", method="POST", body={"PIVOT": name})
    if status != 200 or r["Info"].get("Error"):
        raise RuntimeError("PivotExecute {}: {} {}".format(name, status, str(r)[:300]))
    axes, cells = r["Result"]["Axes"], r["Result"]["CellData"]
    cols = [" / ".join(m["Name"] for m in tu["Members"]) for tu in axes[0]["Tuples"]]
    rows = [" / ".join(m["Name"] for m in tu["Members"]) for tu in axes[1]["Tuples"]] if len(axes) > 1 else [""]
    n = len(cols)
    return [[""] + cols] + [[row] + [c["ValueFormatted"] for c in cells[i * n:(i + 1) * n]] for i, row in enumerate(rows)]


def number(s):
    return float(s.replace(",", "")) if s not in ("", None) else 0.0


def same(a, b):
    """Equal as text, or as numbers when both are numbers (0.5 and .5)."""
    try:
        return float(a) == float(b)
    except ValueError:
        return a == b


def run(t):
    sam = sam_login(t)

    # --- the dashboard of task 4, as Sam (the right to view it in IRIS BI)
    status, ctype, data = fetch(PDF + urllib.parse.quote(WAREHOUSE), sam)
    t.check("PDF of IRIS BI dashboard Holiday Rush / Warehouse as Sam: 200 application/pdf", (200, "application/pdf"), (status, ctype.split(";")[0]))
    pages = read_pdf(data)
    first = [s for _, _, s in pages[0][0]]
    t.check("PDF Holiday Rush / Warehouse: read with the standard library, dashboard title on page 1", ["Holiday Rush / Warehouse"], first)
    t.check("PDF Holiday Rush / Warehouse: every page numbered", ["Page {} of {}".format(i + 1, len(pages)) for i in range(len(pages))],
            [p[-1][-1][2] for p in pages])
    tables = sections(pages)
    status, d = t.call(BI + "GetDashboard/" + urllib.parse.quote(WAREHOUSE + ".dashboard"))
    widgets = {w["title"]: w["dataSource"] for w in d["Result"]["widgets"]}
    t.check("PDF Holiday Rush / Warehouse: one table for each widget", sorted(widgets), sorted(tables))
    for title, source in sorted(widgets.items()):
        t.check("PDF Holiday Rush / Warehouse = IRIS BI: widget {} (labels and formatted cells)".format(title), bi_pivot(t, source), tables.get(title))

    # --- the totals of the widgets = the numbers of Sam's page
    k = t.get("/api/holidayrush/dashboard")["kpis"]
    ex, so = k["expiringInventory"], k["supplierOnTime"]

    def total(title, label):
        row = next((r for r in tables.get(title, []) if r[0] == label), None)
        return [number(s) for s in row[1:]] if row else None

    t.check("PDF totals = page: expiring inventory (%, expired, too soon to ship, in stock)",
            [round(100 * ex["units"] / ex["inStockUnits"], 1), ex["expiredUnits"], ex["tooSoonToShipUnits"], ex["inStockUnits"]],
            total("Expiring stock", "All categories"))
    t.check("PDF totals = page: late store orders", [k["lateStoreOrders"]], total("Late store orders", "All stores"))
    t.check("PDF totals = page: total revenue", [round(k["revenueUsd"], 2)], total("Revenue by product", "All products"))
    t.check("PDF totals = page: supplier on-time delivery (%, late, delivered)",
            [round(100 * so["onTime"] / so["delivered"], 1), so["late"], so["delivered"]], total("Supplier on time delivery", "All suppliers"))
    damp = total("Very damp hours", "All days")
    t.check("PDF totals = page: very damp hours ahead", k["veryDampHoursAhead"] or 0, damp[0] if damp else 0)

    # --- any dashboard: a dashboard of the SCO image, a KPI scorecard (needs the KPI's resource: superuser)
    status, ctype, data = fetch(PDF + urllib.parse.quote(ENS), ("superuser", "SYS"))
    t.check("PDF of the image's IRIS BI dashboard Ens/Analytics/ActivityVolumeAndDuration: 200 application/pdf", (200, "application/pdf"), (status, ctype.split(";")[0]))
    pages = read_pdf(data)
    status, d = t.call(BI + "GetDashboard/" + urllib.parse.quote(ENS + ".dashboard"))
    dash = d["Result"]
    t.check("PDF Ens/Analytics/ActivityVolumeAndDuration: dashboard title on page 1", [dash["title"]], [s for _, _, s in pages[0][0]])
    widget = dash["widgets"][0]
    kpi = widget["dataSource"][:-len(".kpi")]
    filters = [{"name": c["targetProperty"], "value": c["value"]} for c in widget["controls"]
               if c["action"] == "applyFilter" and c["targetProperty"] and c["value"]]
    status, r = t.call(BI + "KPIExecute", method="POST", body={"KPI": kpi, "FILTERS": filters})
    props = r["Result"]["Properties"]
    expected = [[""] + [p["caption"] or p["name"] for p in props]]
    expected += [[s["seriesName"]] + ["" if s.get(p["name"]) in ("", None) else str(s[p["name"]]) for p in props] for s in r["Result"]["Series"]]
    got = sections(pages).get(widget["title"] or kpi.split("/")[-1], [])
    got = [row for row in got if not (len(row) == 1 and row[0].startswith("Filters: "))]
    t.check("PDF Ens/Analytics/ActivityVolumeAndDuration = IRIS BI: KPI {} with the filters of its controls ({} series)".format(kpi, len(expected) - 1),
            True, len(got) == len(expected) and all(len(a) == len(b) and all(same(x, y) for x, y in zip(a, b)) for a, b in zip(expected, got)))

    # --- not a dashboard name: 400; no login: 401
    bad = ["", "../../etc/passwd", "/usr/irissys/iris.cpf", "C:\\Windows\\win.ini", '$zf(-1,"id")', "##class(%SYSTEM.OBJ).Delete()",
           'Holiday Rush/Warehouse" OR 1=1', "Holiday Rush/Late store orders.pivot", "Holiday Rush/No such dashboard", "x" * 300]
    t.check_map("PDF of a dashboard: a parameter that is not a dashboard name gives 400", {b: 400 for b in bad},
                {b: fetch(PDF + urllib.parse.quote(b), sam)[0] for b in bad})
    t.check("PDF of a dashboard without a login: 401", 401, fetch(PDF + urllib.parse.quote(WAREHOUSE), None)[0])
