/// PDF of any IRIS BI dashboard in one call: GET /api/holidayrush/bi/pdf?dashboard=Holiday Rush/Warehouse.
/// The dashboard is read by its name from the IRIS BI folder items, every widget with the values IRIS BI gives it now: a
/// pivot table widget (table or chart) as its pivot table, the cells formatted as the IRIS BI REST API formats them; a
/// KPI widget (scorecard and others) as its KPI series and properties, the filters of its controls at their default
/// values; any other widget by its title. The PDF is written here with no Java, no FOP and no other program or package:
/// plain PDF 1.4 text with the standard Helvetica fonts. The user needs the right to view the dashboard in IRIS BI: the
/// resource %DeepSee_Portal and the resource of the dashboard or its folder, if it has one.
Class HolidayRush.BI.Pdf
{

/// PDF of the dashboard <var>name</var> ("Folder/Name" with or without ".dashboard"):
/// [200, PDF text] or [code, error object] with code 400 (not a dashboard name, or no such dashboard) or 403. On the open
/// demo (HolidayRush.Api.Rest.Demo) only the dashboards of the folder Holiday Rush: another one is 403.
ClassMethod Pdf(name As %String) As %DynamicArray
{
    set fullName = ..DashboardName(name)
    if fullName = "" quit [400, {"reason": "badRequest", "error": "dashboard is the name of an IRIS BI dashboard, Folder/Name, e.g. Holiday Rush/Warehouse"}]
    if ##class(HolidayRush.Api.Rest).Demo() && ($zconvert($extract(fullName, 1, 13), "L") '= "holiday rush/") quit [403, {"reason": "forbidden", "error": "On the open demo the PDF is for the dashboards of the folder Holiday Rush only"}]
    set doc = ..Read(fullName, .code)
    if code '= 200 quit [(code), (doc)]
    quit [200, (..Render(doc.%ToJSON()))]
}

/// The full name "Folder/Name.dashboard" of a dashboard name, or "" when the name cannot be one: letters, digits,
/// spaces and - _ . , ( ) &amp; + ' only, folders split by single slashes, no empty or dot-only part, up to 255
/// characters. Nothing in the name is run or opened as a file: it is only looked up among the IRIS BI folder items.
ClassMethod DashboardName(name As %String) As %String
{
    if ($length(name) = 0) || ($length(name) > 255) quit ""
    if $zconvert($extract(name, *-9, *), "L") = ".dashboard" set name = $extract(name, 1, *-10)
    for i = 1:1:$length(name) {
        set ch = $extract(name, i)
        if '((ch ? 1A) || (ch ? 1N) || (" -_.,()&+'/" [ ch)) return ""
    }
    for i = 1:1:$length(name, "/") {
        set part = $zstrip($piece(name, "/", i), "<>W")
        if (part = "") || ($translate(part, ".") = "") return ""
    }
    quit name_".dashboard"
}

/// The dashboard <var>fullName</var> and its widgets with their values now, as a dynamic object for Render;
/// <var>code</var> 200, or 400 (no such dashboard) or 403 (the user may not view it) with an error object.
ClassMethod Read(fullName As %String, Output code As %Integer) As %DynamicObject
{
    set code = 400
    if '##class(%DeepSee.UserLibrary.Utils).%FolderItemExists(fullName) quit {"reason": "unknownDashboard", "error": ("No IRIS BI dashboard "_$extract(fullName, 1, *-10))}
    set dashboard = ##class(%DeepSee.UserLibrary.Utils).%OpenFolderItem(fullName, .sc)
    if '$isobject(dashboard) || 'dashboard.%IsA("%DeepSee.Dashboard.Definition") quit {"reason": "unknownDashboard", "error": ("No IRIS BI dashboard "_$extract(fullName, 1, *-10))}
    set code = 403
    if '$system.Security.Check("%DeepSee_Portal", "USE") || 'dashboard.%CheckResource("USE") || ('dashboard.shared && (dashboard.owner '= "") && (dashboard.owner '= $username)) {
        quit {"reason": "forbidden", "error": "Viewing this dashboard in IRIS BI needs the resource %DeepSee_Portal and the dashboard's own resource"}
    }
    set code = 200
    set doc = {"name": ($extract(fullName, 1, *-10)), "title": ($select(dashboard.title '= "": dashboard.title, 1: dashboard.name)), "description": (dashboard.description),
        "printed": ($zdatetime($ztimestamp, 3, 2)_" UTC"), "widgets": []}
    // reading order of the dashboard: top to bottom, then left to right
    for i = 1:1:dashboard.widgets.Count() {
        set w = dashboard.widgets.GetAt(i)
        set order(+w.top, +w.left, i) = w
    }
    set top = ""
    for {
        set top = $order(order(top)) quit:(top = "")
        set left = ""
        for {
            set left = $order(order(top, left)) quit:(left = "")
            set i = ""
            for {
                set i = $order(order(top, left, i), 1, w) quit:(i = "")
                do doc.widgets.%Push(..Widget(w))
            }
        }
    }
    quit doc
}

/// One widget: its title and, for a pivot table or a KPI, its table (columns, and rows of a label and cells as
/// IRIS BI formats them); otherwise a note.
ClassMethod Widget(w As %DeepSee.Dashboard.Widget) As %DynamicObject
{
    set source = w.dataSource
    set out = {"title": ($select(w.title '= "": w.title, source '= "": $piece($piece(source, "/", *), ".", 1, *-1), 1: w.name)), "source": (source), "type": (w.type)}
    set kind = $zconvert($piece(source, ".", *), "L")
    try {
        if (source '[ ".") || '$listfind($lb("pivot", "kpi"), kind) {
            set out.note = $select(source = "": "No data source", 1: "Data source "_source_" is not a pivot table or a KPI")
        } elseif kind = "pivot" {
            set out.table = ..PivotTable(source)
        } else {
            set out.table = ..KpiTable($extract(source, 1, *-4), w)
        }
    } catch ex {
        set out.note = "Could not read "_source_": "_##class(HolidayRush.Api.Rest).Internal("PdfWidget", ex.DisplayString())
    }
    quit out
}

/// The saved pivot table <var>pivot</var> as IRIS BI runs it, with the labels and cell formats of the IRIS BI REST API
/// (PivotExecute): the row format, or the column format when the column has one.
ClassMethod PivotTable(pivot As %String) As %DynamicObject
{
    set rs = ##class(%DeepSee.Utils).%GetResultSetFromPivot(pivot, .sc, 1)
    if $$$ISERR(sc) $$$ThrowStatus(sc)
    if '$isobject(rs) $$$ThrowStatus($$$ERROR($$$GeneralError, "no result set"))
    set table = {"columns": [""], "rows": []}
    set cols = +rs.%GetAxisSize(1), rows = +rs.%GetAxisSize(2)
    for c = 1:1:cols {
        do table.columns.%Push(..Label(rs, 1, c, .fmt))
        set fmt(1, c) = fmt
    }
    if rs.%AxisCount = 0 {
        do table.columns.%Push("Value")
        set v = rs.%GetOrdinalValue(1, 1)
        do table.rows.%Push({"label": "", "cells": [(rs.%FormatNumber(v, $get(@rs.%ResultCacheLocation@(rs.%CubeKey, rs.%QueryKey, "format"))))]})
        quit table
    }
    for r = 1:1:$select(rows: rows, 1: 1) {
        set row = {"label": ($select(rows: ..Label(rs, 2, r, .rowFmt), 1: "")), "cells": []}
        if 'rows set rowFmt = ""
        for c = 1:1:$select(cols: cols, 1: 1) {
            set f = $select($get(fmt(1, c)) '= "": fmt(1, c), 1: rowFmt)
            do row.cells.%Push(rs.%FormatNumber(rs.%GetOrdinalValue(c, r), f))
        }
        do table.rows.%Push(row)
    }
    quit table
}

/// The label of a position of an axis (the names of its members joined by " / ") and its format.
ClassMethod Label(rs As %DeepSee.ResultSet, axis As %Integer, position As %Integer, Output format As %String) As %String
{
    kill labels
    do rs.%GetOrdinalLabel(.labels, axis, position, .format)
    set text = "", k = ""
    for {
        set k = $order(labels(k), 1, part) quit:(k = "")
        set text = text_$select(text = "": "", 1: " / ")_part
    }
    quit text
}

/// The KPI <var>kpi</var> of a widget as IRIS BI gives it to the widget: its series (rows) and the data properties of
/// the widget (columns; all properties of the KPI when the widget lists none), with the filters of the widget's controls
/// at their default values.
ClassMethod KpiTable(kpi As %String, w As %DeepSee.Dashboard.Widget) As %DynamicObject
{
    set class = ##class(%DeepSee.Utils).%GetKPIClass(kpi, .sc)
    if $$$ISERR(sc) $$$ThrowStatus(sc)
    if class = "" $$$ThrowStatus($$$ERROR($$$GeneralError, "no KPI "_kpi))
    set table = {"columns": [""], "rows": []}
    set props = "", n = 0
    for i = 1:1:w.dataProperties.Count() {
        set p = w.dataProperties.GetAt(i)
        set name = $select(p.dataValue '= "": p.dataValue, 1: p.name)
        continue:((name = "") || ($extract(name) = "="))
        set props = props_$lb(name), n = n + 1, format(n) = p.format
        do table.columns.%Push($select(p.label '= "": p.label, 1: name))
    }
    if props = "" {
        set sc = $classmethod(class, "%GetKPIPropertyInfo", .info)
        if $$$ISERR(sc) $$$ThrowStatus(sc)
        set k = ""
        for {
            set k = $order(info(k), 1, name) quit:(k = "")
            set props = props_$lb(name), n = n + 1, format(n) = ""
            do table.columns.%Push($select($get(info(k, "caption")) '= "": info(k, "caption"), 1: name))
        }
    }
    set table.filters = ""
    for i = 1:1:w.controls.Count() {
        set control = w.controls.GetAt(i)
        continue:'((control.action = "applyFilter") && (control.targetProperty '= "") && (control.value '= ""))
        set filters(control.targetProperty) = control.value
        set table.filters = table.filters_$select(table.filters = "": "Filters: ", 1: "; ")_$select(control.label '= "": control.label, 1: control.targetProperty)_" = "_control.value
    }
    set sc = $classmethod(class, "%GetKPIValueArray", kpi, .values, $lb("%series")_props, .filters)
    if $$$ISERR(sc) $$$ThrowStatus(sc)
    set k = ""
    for {
        set k = $order(values(k), 1, item) quit:(k = "")
        set row = {"label": ($listget(item, 1)), "cells": []}
        for i = 1:1:n {
            set v = $listget(item, i + 1)
            do row.cells.%Push($select((format(i) '= "") && $isvalidnum(v): ##class(%DeepSee.ResultSet).%FormatNumber(v, format(i)), 1: v))
        }
        do table.rows.%Push(row)
    }
    quit table
}

/// The PDF of a dashboard read by Read (its JSON text): A4 landscape pages with the dashboard title, the name and the
/// time it was printed, then each widget with its table. Plain PDF 1.4 in ASCII: the standard Helvetica fonts
/// (WinAnsiEncoding), text in literal strings, an exact cross-reference table. Python standard library only.
ClassMethod Render(json As %String) As %String [ Language = python ]
{
    import json as _json

    doc = _json.loads(json)
    W, H, M = 842.0, 595.0, 36.0
    # widths of the standard Helvetica fonts, characters 32-126, per 1000 units of the font size
    REG = [278,278,355,556,556,889,667,191,333,333,389,584,278,333,278,278,556,556,556,556,556,556,556,556,556,556,278,278,584,584,584,556,
           1015,667,667,722,722,667,611,778,722,278,500,667,556,833,722,778,667,778,722,667,611,722,667,944,667,667,611,278,278,278,469,556,
           333,556,556,500,556,556,278,556,556,222,222,500,222,833,556,556,556,556,333,500,278,556,500,722,500,500,500,334,260,334,584]
    BOLD = [278,333,474,556,556,889,722,238,333,333,389,584,278,333,278,278,556,556,556,556,556,556,556,556,556,556,333,333,584,584,584,611,
            975,722,722,722,722,667,611,778,722,278,556,722,611,833,722,778,667,778,722,667,611,722,667,944,667,667,611,333,278,333,584,556,
            333,556,611,556,611,556,333,611,611,278,278,556,278,889,611,611,611,611,389,556,333,611,556,778,556,556,500,389,280,389,584]

    def width(text, size, bold=False):
        table = BOLD if bold else REG
        return sum(table[ord(ch) - 32] if 32 <= ord(ch) <= 126 else 556 for ch in text) * size / 1000.0

    def fit(text, size, room, bold=False):
        if width(text, size, bold) <= room:
            return text
        while text and width(text + "...", size, bold) > room:
            text = text[:-1]
        return text + "..."

    def literal(text):
        out = []
        for b in str(text).encode("cp1252", "replace"):
            ch = chr(b)
            if ch in "\\()":
                out.append("\\" + ch)
            elif 32 <= b <= 126:
                out.append(ch)
            else:
                out.append("\\%03o" % b)
        return "(" + "".join(out) + ")"

    pages = []

    def new_page():
        pages.append([])
        return H - M

    def text(x, y, s, size, bold=False, gray=0.0):
        pages[-1].append("%.2f g BT /%s %.2f Tf %.2f %.2f Td %s Tj ET" % (gray, "F2" if bold else "F1", size, x, y, literal(s)))

    def rect(x, y, w, h, gray):
        pages[-1].append("%.2f g %.2f %.2f %.2f %.2f re f" % (gray, x, y, w, h))

    def line(x1, y1, x2, y2, gray):
        pages[-1].append("%.2f G 0.5 w %.2f %.2f m %.2f %.2f l S" % (gray, x1, y1, x2, y2))

    def wrap(s, size, room):
        lines, cur = [], ""
        for word in str(s).split():
            nxt = word if not cur else cur + " " + word
            if width(nxt, size) <= room or not cur:
                cur = nxt
            else:
                lines.append(cur)
                cur = word
        return lines + ([cur] if cur else [])

    room = W - 2 * M
    y = new_page()
    text(M, y - 16, doc["title"], 16, True)
    y -= 30
    for s in wrap(doc.get("description") or "", 9, room):
        text(M, y - 9, s, 9, False, 0.25)
        y -= 12
    y -= 8

    for widget in doc["widgets"]:
        table = widget.get("table")
        size = 9.0
        if table:
            columns, rows = [str(c) for c in table["columns"]], table["rows"]
            n = len(columns)
            label_w = min(max([width(columns[0], size, True)] + [width(str(r["label"]), size) for r in rows]) + 12, 0.45 * room)
            widths = [label_w] + [max([width(columns[i], size, True)] + [width(str(r["cells"][i - 1]), size) for r in rows if i - 1 < len(r["cells"])]) + 14
                                  for i in range(1, n)]
            if sum(widths) > room:
                scale = max(room / sum(widths), 0.6)
                size, widths = size * scale, [w * scale for w in widths]
            step = size * 1.5
        else:
            step = 12
        # the title and the first rows stay together
        if y - (18 + 3 * step) < M + 12:
            y = new_page()
        text(M, y - 12, widget["title"], 12, True)
        y -= 20
        if table and table.get("filters"):
            text(M, y - 9, table["filters"], 9, False, 0.35)
            y -= 14
        if not table:
            text(M, y - 9, widget.get("note") or "", 9, False, 0.35)
            y -= 24
            continue

        def header(y):
            x = M
            for i, c in enumerate(columns):
                c = fit(c, size, widths[i] - 6, True)
                if i == 0:
                    text(x + 2, y - size, c, size, True)
                else:
                    text(x + widths[i] - 4 - width(c, size, True), y - size, c, size, True)
                x += widths[i]
            line(M, y - step + 1, M + sum(widths), y - step + 1, 0.4)
            return y - step

        y = header(y)
        for k, r in enumerate(rows):
            if y - step < M + 12:
                y = new_page()
                text(M, y - 10, widget["title"] + " (continued)", 10, True)
                y = header(y - 16)
            if k % 2:
                rect(M, y - step + 1, sum(widths), step, 0.94)
            x = M
            cells = [str(r["label"])] + [str(c) for c in r["cells"]]
            for i, s in enumerate(cells[:n]):
                s = fit(s, size, widths[i] - 6)
                if i == 0:
                    text(x + 2, y - size, s, size)
                else:
                    text(x + widths[i] - 4 - width(s, size), y - size, s, size)
                x += widths[i]
            y -= step
        y -= 14

    # objects: 1 catalog, 2 pages, 3-4 fonts, 5 info, then a page and its content for each page
    total = len(pages)
    objects = [None] * (5 + 2 * total)
    kids = " ".join("%d 0 R" % (6 + 2 * i) for i in range(total))
    objects[0] = "<< /Type /Catalog /Pages 2 0 R >>"
    objects[1] = "<< /Type /Pages /Kids [%s] /Count %d >>" % (kids, total)
    objects[2] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
    objects[3] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"
    stamp = "".join(ch for ch in doc["printed"] if ch.isdigit())[:14]
    objects[4] = "<< /Title %s /Subject %s /Producer (Holiday Rush: PDF of an IRIS BI dashboard) /CreationDate (D:%sZ) >>" % (
        literal(doc["title"]), literal(doc["name"]), stamp)
    for i, ops in enumerate(pages):
        foot = "Page %d of %d" % (i + 1, total)
        stream = "\n".join(ops + [
            "0.35 g BT /F1 8 Tf %.2f %.2f Td %s Tj ET" % (M, M / 2, literal("IRIS BI dashboard " + doc["name"] + " - printed " + doc["printed"])),
            "0.35 g BT /F1 8 Tf %.2f %.2f Td %s Tj ET" % (W - M - width(foot, 8), M / 2, literal(foot))]) + "\n"
        objects[5 + 2 * i] = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents %d 0 R >>" % (W, H, 7 + 2 * i)
        objects[6 + 2 * i] = "<< /Length %d >>\nstream\n%sendstream" % (len(stream), stream)

    out = "%PDF-1.4\n"
    offsets = []
    for i, body in enumerate(objects):
        offsets.append(len(out))
        out += "%d 0 obj\n%s\nendobj\n" % (i + 1, body)
    xref = len(out)
    out += "xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)
    out += "".join("%010d 00000 n \n" % o for o in offsets)
    out += "trailer\n<< /Size %d /Root 1 0 R /Info 5 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, xref)
    return out
}

}
