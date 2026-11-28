/// One-step setup of the Holiday Rush application inside the SCO namespace (SC):
/// loads the CrunchCo data, rebuilds the SCO cubes and deploys the Business KPI definitions.
/// Usage: do ##class(HolidayRush.Setup).Run("/opt/holidayrush")
Class HolidayRush.Setup
{

ClassMethod Run(root As %String = "/opt/holidayrush") As %Status
{
    write "Loading CrunchCo data: ", ##class(HolidayRush.Data.Loader).LoadAll(root_"/dataset"), !
    do ..BuildCubes()
    do ..LoadKpis(root_"/src/kpi")
    do ..CreateWebApp()
    quit $$$OK
}

/// Web application of the Next-Expiring Lot API: /api/holidayrush (password login, like the SCO APIs).
ClassMethod CreateWebApp()
{
    new $namespace
    set $namespace = "%SYS"
    set name = "/api/holidayrush"
    if ##class(Security.Applications).Exists(name) do ##class(Security.Applications).Delete(name)
    set props("NameSpace") = "SC"
    set props("DispatchClass") = "HolidayRush.Api.Lots"
    set props("AutheEnabled") = 32
    set props("Enabled") = 1
    set props("Description") = "Holiday Rush: next-expiring lot API"
    set sc = ##class(Security.Applications).Create(name, .props)
    write "Web application ", name, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
}

/// Rebuilds the SCO cubes the KPIs and the dashboard read from.
ClassMethod BuildCubes()
{
    for cube = "SupplyShipmentCube", "ProductInventoryCube", "SalesOrderCube", "SalesOrderLineCube", "SalesShipmentCube" {
        set sc = ##class(%DeepSee.Utils).%BuildCube(cube, 0, 0)
        write "Cube ", cube, ": ", $select($$$ISOK(sc): "built", 1: $system.Status.GetErrorText(sc)), !
    }
}

/// Deploys every KPI definition in <var>dir</var> (*.json) through the SCO KPI API class,
/// replacing a definition of the same name.
ClassMethod LoadKpis(dir As %String)
{
    // the SCO API implementation reports status codes on %response
    new %response
    set %response = ##class(%CSP.Response).%New()
    set rs = ##class(%File).FileSetFunc(dir, "*.json")
    while rs.%Next() {
        set body = {}.%FromJSONFile(rs.Name)
        try {
            do ##class(SC.Core.API.KPI.KpiApiImpl).DeleteKpiDefinition(body.name)
        } catch {}
        do ##class(SC.Core.API.KPI.KpiApiImpl).CreateKpiDefinition(body)
        write "KPI ", body.name, ": ", $select(##class(SC.Core.API.KPI.KpiApiImpl).GetKpiIdByName(body.name) '= "": "deployed", 1: "NOT deployed"), !
    }
}

}
