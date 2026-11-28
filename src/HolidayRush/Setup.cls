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
    do ..AddHumidityService()
    quit $$$OK
}

/// Adds the custom objects in <var>dir</var> (*.json) to the SCO data model through the SCO data model API
/// (the same call as POST /api/SC/scmodel/v1/objects and "Add Custom Object" in the SCO Workbench):
/// SCO generates the class SC.Data.{objectName} and its scdata REST API. An object that exists is kept.
/// Runs before the app classes compile: the humidity cubes are built on these classes.
ClassMethod CreateModel(dir As %String)
{
    new %response
    set %response = ##class(%CSP.Response).%New()
    set rs = ##class(%File).FileSetFunc(dir, "*.json")
    while rs.%Next() {
        set body = {}.%FromJSONFile(rs.Name)
        if ##class(%Dictionary.CompiledClass).%ExistsId("SC.Data."_body.objectName) {
            write "Data model object ", body.objectName, ": exists", !
            continue
        }
        set result = ##class(SC.Core.API.Data.CustomObjectApiImpl).CreateCustomDataObject(body)
        write "Data model object ", body.objectName, ": ", $select(##class(%Dictionary.CompiledClass).%ExistsId("SC.Data."_body.objectName): "created", 1: "NOT created "_result.%ToJSON()), !
    }
}

/// Adds the humidity feed to the running SCO production (it fetches on start, then hourly).
ClassMethod AddHumidityService(callInterval As %Integer = 3600)
{
    set name = "HolidayRush.Humidity.Service"
    set prod = ##class(Ens.Config.Production).%OpenId("SC.Core.BP.SCDefaultProduction")
    for i = prod.Items.Count():-1:1 {
        if prod.Items.GetAt(i).Name = name do prod.Items.RemoveAt(i)
    }
    set item = ##class(Ens.Config.Item).%New()
    set item.Name = name, item.ClassName = name, item.Enabled = 1, item.PoolSize = 1
    set setting = ##class(Ens.Config.Setting).%New()
    set setting.Name = "CallInterval", setting.Value = callInterval, setting.Target = "Adapter"
    do item.Settings.Insert(setting)
    do prod.Items.Insert(item)
    set sc = prod.%Save()
    if $$$ISOK(sc) set sc = prod.SaveToClass()
    if $$$ISOK(sc) set sc = ##class(Ens.Director).UpdateProduction()
    write "Production host ", name, ": ", $select($$$ISOK(sc): "added", 1: $system.Status.GetErrorText(sc)), !
}

/// Web application of the Next-Expiring Lot API: /api/holidayrush (password login, like the SCO APIs).
ClassMethod CreateWebApp()
{
    new $namespace
    set $namespace = "%SYS"
    set name = "/api/holidayrush"
    if ##class(Security.Applications).Exists(name) do ##class(Security.Applications).Delete(name)
    set props("NameSpace") = "SC"
    set props("DispatchClass") = "HolidayRush.Api.Rest"
    set props("AutheEnabled") = 32
    set props("Enabled") = 1
    set props("Description") = "Holiday Rush: next-expiring lot API, humidity run and warehouse dashboard"
    set sc = ##class(Security.Applications).Create(name, .props)
    write "Web application ", name, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
}

/// Rebuilds the SCO cubes the KPIs and the dashboard read from.
ClassMethod BuildCubes()
{
    for cube = "SupplyShipmentCube", "SupplierDeliveryCube", "ProductInventoryCube", "SalesOrderCube", "SalesOrderLineCube", "SalesShipmentCube", "HumidityCube", "HumidityDayCube" {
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
