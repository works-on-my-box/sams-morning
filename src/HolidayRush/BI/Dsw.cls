/// DeepSeeWeb (DSW, the IPM package dsw with MDX2JSON) for Sam: http://localhost:52773/dsw/index.html (login sam,
/// namespace SC) shows the IRIS BI dashboards of the app, and the DSW addon "PDF report" (dsw/pdfReport.js, the portlet
/// DSW.Addons.pdfReport) puts the widgets of a dashboard on sheets and prints them as one PDF file in the browser.
/// Setup(root), the last step of HolidayRush.Setup:Run (DSW is installed before it: a dependency of the IPM package,
/// a step of the Docker build):
/// - the web application /MDX2JSON gives Sam the application role HolidayRushBI, as /csp/holidayrush does (without it
///   MDX2JSON answers him 403), and dispatches to HolidayRush.BI.DswRest: Sam reads, he does not edit the dashboards;
/// - the addon file goes to the addons folder of /dsw, and MDX2JSON creates its portlet class;
/// - two copies laid out on the DSW grid, with the PDF report on them: Holiday Rush/Monday sheet in DSW and
///   Holiday Rush/Warehouse in DSW (with a chart), titled "... (DSW)". DSW draws a dashboard by its grid (homeRowL, homeColL, colSpanL,
///   rowSpanL), not by the pixels IRIS BI uses, so the dashboards themselves would show as small tiles; the dashboards
///   of IRIS BI, their PDF (GET /api/holidayrush/bi/pdf) and Sam's page do not change.
Class HolidayRush.BI.Dsw
{

/// The addon: dsw/<ADDON>.js of the app's folder, the portlet DSW.Addons.<ADDON>.
Parameter ADDON = "pdfReport";

ClassMethod Setup(root As %String) As %Status
{
    set sc = ..WebApp()
    if $$$ISOK(sc) set sc = ..Addon(root_"/dsw/"_..#ADDON_".js")
    if $$$ISOK(sc) set sc = ..Dashboards()
    write "DeepSeeWeb with the PDF report: ", $select($$$ISOK(sc): "ready", 1: $system.Status.GetErrorText(sc)), !
    quit sc
}

/// Sam's application role and the dispatch class of /MDX2JSON, the web application the package MDX2JSON creates.
ClassMethod WebApp() As %Status
{
    new $namespace
    set $namespace = "%SYS"
    set name = "/MDX2JSON"
    if '##class(Security.Applications).Exists(name) quit $$$ERROR($$$GeneralError, "DeepSeeWeb is not installed: no web application "_name)
    set props("MatchRoles") = "HolidayRushSam:HolidayRushBI"
    set props("DispatchClass") = "HolidayRush.BI.DswRest"
    set sc = ##class(Security.Applications).Modify(name, .props)
    write "Web application ", name, " for Sam, dashboards read only: ", $select($$$ISOK(sc): "set", 1: $system.Status.GetErrorText(sc)), !
    quit sc
}

/// The addon file into the addons folder of the web application /dsw, and its portlet class, as MDX2JSON makes it when
/// DSW lists the addons (/MDX2JSON/Addons): made here, Sam's first visit finds it compiled.
ClassMethod Addon(file As %String) As %Status
{
    set dir = ##class(%File).NormalizeDirectory($system.CSP.GetFileName("/dsw/"))
    if '##class(%File).Exists(dir_"index.html") quit $$$ERROR($$$GeneralError, "DeepSeeWeb is not installed: no "_dir_"index.html")
    set dir = ##class(%File).SubDirectoryName(dir, "addons", 1)
    if '##class(%File).DirectoryExists(dir) do ##class(%File).CreateDirectoryChain(dir)
    set target = dir_..#ADDON_".js"
    if '##class(%File).CopyFile(file, target, 1, .ret) quit $$$ERROR($$$GeneralError, "Cannot copy "_file_" to "_target_": "_ret)
    set list = ##class(%ListOfDataTypes).%New()
    do list.Insert("/dsw/addons/"_..#ADDON_".js")
    set sc = ##class(MDX2JSON.Utils).CreateAddons(list)
    write "DSW addon ", target, ", portlet DSW.Addons.", ..#ADDON, ": ", $select($$$ISOK(sc): "ready", 1: $system.Status.GetErrorText(sc)), !
    quit sc
}

/// The two dashboards for DSW, each a copy of a dashboard of the app on a grid of 12 columns with the PDF report;
/// the place of a widget: $lb(row, column, columns, rows).
ClassMethod Dashboards() As %Status
{
    set place("w1") = $lb(0, 0, 6, 4), place("w2") = $lb(0, 6, 3, 4), place("w3") = $lb(4, 5, 4, 3), place("w4") = $lb(4, 0, 5, 3)
    set place("w5") = $lb(7, 0, 12, 3), place("w6") = $lb(10, 0, 6, 4), place("w7") = $lb(10, 6, 6, 4)
    set sc = ..Copy("Holiday Rush/Monday sheet", "Monday sheet in DSW", .place, $lb(0, 9, 3, 7))
    quit:$$$ISERR(sc) sc
    kill place
    set place("w1") = $lb(0, 0, 5, 5), place("w2") = $lb(0, 5, 4, 8), place("w6") = $lb(5, 0, 5, 3)
    set place("w4") = $lb(8, 0, 5, 4), place("w5") = $lb(8, 5, 4, 4), place("w3") = $lb(8, 9, 3, 4)
    // a chart: the late store orders by store
    set chart = $lb("c1", "Late store orders (chart)", "barChart", "Holiday Rush/Late store orders.pivot", $lb(12, 0, 6, 6))
    quit ..Copy("Holiday Rush/Warehouse", "Warehouse in DSW", .place, $lb(0, 9, 3, 8), chart)
}

/// Saves a copy of the dashboard <var>source</var> as Holiday Rush/<var>name</var> (a name without parentheses: DSW
/// opens a dashboard by its name in the address, where they would be read as a route of the page): its widgets at their
/// <var>place</var> on the grid, the PDF report at <var>report</var>, and a chart if <var>chart</var> is given
/// ($lb(name, title, subtype, pivot, place)). An earlier copy is replaced.
ClassMethod Copy(source As %String, name As %String, ByRef place, report As %List, chart As %List = "") As %Status
{
    set from = ##class(%DeepSee.UserLibrary.Utils).%OpenFolderItem(source_".dashboard", .sc)
    quit:'$isobject(from) $$$ERROR($$$GeneralError, "No dashboard "_source_": "_$system.Status.GetErrorText(sc))
    set full = "Holiday Rush/"_name_".dashboard"
    if ##class(%DeepSee.UserLibrary.Utils).%FolderItemExists(full) set sc = ##class(%DeepSee.UserLibrary.Utils).%DeleteFolderItem(full)
    set d = from.%ConstructClone(1)
    set d.name = name, d.folderName = "Holiday Rush", d.title = from.title_" (DSW)"
    set d.description = "The dashboard "_from.title_" laid out for DeepSeeWeb, with the PDF report of DSW (the addon pdfReport)"
    set d.snapGrid = 1, d.gridCols = 12, d.gridRows = 16
    for i = 1:1:d.widgets.Count() {
        set w = d.widgets.GetAt(i)
        do ..Place(w, $get(place(w.name), $lb(16, 0, 4, 3)))
    }
    if chart '= "" {
        set w = ##class(%DeepSee.Dashboard.Widget).%New()
        set w.name = $list(chart, 1), w.title = $list(chart, 2), w.type = "pivot", w.subtype = $list(chart, 3), w.dataSource = $list(chart, 4)
        do ..Place(w, $list(chart, 5))
        do d.widgets.Insert(w)
    }
    set w = ##class(%DeepSee.Dashboard.Widget).%New()
    set w.name = "pdfReport", w.title = "PDF report", w.type = "portlet", w.subtype = "DSW.Addons."_..#ADDON
    do ..Place(w, report)
    do d.widgets.Insert(w)
    set sc = d.%Save()
    write "Dashboard ", full, ": ", $select($$$ISOK(sc): d.widgets.Count()_" widgets", 1: $system.Status.GetErrorText(sc)), !
    quit sc
}

/// A widget at $lb(row, column, columns, rows) of the DSW grid; its pixels for IRIS BI from the same place.
ClassMethod Place(w As %DeepSee.Dashboard.Widget, at As %List)
{
    set w.homeRowL = $list(at, 1), w.homeColL = $list(at, 2), w.colSpanL = $list(at, 3), w.rowSpanL = $list(at, 4)
    set w.top = $list(at, 1) * 60, w.left = $list(at, 2) * 120, w.width = $list(at, 3) * 120 - 10, w.height = $list(at, 4) * 60 - 10
}

}
