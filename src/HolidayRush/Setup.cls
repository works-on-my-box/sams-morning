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
    quit $$$OK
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
