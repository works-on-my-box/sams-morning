/// One-step setup of the Holiday Rush application inside the SCO namespace (SC):
/// loads the CrunchCo data (Monday 14 Dec by default, the contest snapshot of Friday 11 Dec with the environment
/// variable DATASET=snapshot) and sets the app's asOf to its day, rebuilds the SCO cubes and deploys the Business
/// KPI definitions, creates Sam's user, the user of the Power BI report (HolidayRush.BI.Report) and the web
/// applications of his page, the API, IRIS BI and the IRIS BI REST API (/api/holidayrush-bi), adds the humidity
/// feed and the analysis of Sam's decisions to the SCO production, opens today's decisions as SCO issues, builds the
/// cubes of the Monday sheet and sets up DeepSeeWeb for Sam with its PDF report (HolidayRush.BI.Dsw).
/// Usage: do ##class(HolidayRush.Setup).Run("/opt/holidayrush"), the folder with src/, tools/ and the data (the
/// Docker image; the IPM package sams-morning runs it on its copy in the manager directory, module.xml, where the data
/// is fetched by the setup itself).
/// Sam's password: holidayrush; another one is set after the build by SamPassword (./setup.sh with
/// SAM_PASSWORD). The page signs in as Sam by itself unless DEMO_LOGIN is 0.
Class HolidayRush.Setup
{

Parameter SAMPASSWORD = "holidayrush";

ClassMethod Run(root As %String = "/opt/holidayrush", source As %String = "") As %Status
{
    // the dataset: Monday 14 Dec (dataset-monday/: the contest snapshot after the weekend replay of
    // tools/weekend_replay.py) by default, the contest snapshot of Friday 11 Dec (dataset/) with DATASET=snapshot
    set dataset = $system.Util.GetEnviron("DATASET")
    if '$listfind($lb("", "monday", "snapshot"), dataset) write "DATASET must be monday or snapshot, not ", dataset, ! do $system.Process.Terminate(, 1)
    // no data in root yet (the IPM install), or the data of an earlier version without a file of this one (an IPM
    // upgrade over 1.0.0, which has no weekendReceipts.csv): fetched and checked as in the Docker build, a file of
    // source (dataset/ of the folder the package is loaded from) with the right SHA-256 used as it is
    if ..MondayMissing(root) {
        // on a line of its own after the phase line of IPM
        write:$x !
        set failed = ..FetchData(root, source)
        if failed '= "" write failed, ! quit $$$ERROR($$$GeneralError, failed)
    }
    set ^HolidayRush("dataset") = $select(dataset = "snapshot": "snapshot", 1: "monday")
    // the folder of the page files and the saved forecasts after setup (DemoLogin, HolidayRush.Humidity.Feed)
    set ^HolidayRush("root") = root
    set ^HolidayRush("asOf") = $parameter("HolidayRush.AsOf", $select(dataset = "snapshot": "SNAPSHOTDATE", 1: "MONDAYDATE"))
    // Friday's numbers next to Monday's on Sam's page: the contest snapshot is loaded and counted first
    kill ^HolidayRush("snapshot"), ^HolidayRush("snapshotIds"), ^HolidayRush("snapshotPastDue"), ^HolidayRush("weekend")
    if ^HolidayRush("dataset") = "monday" do ##class(HolidayRush.Morning.Baseline).Snapshot(root_"/dataset")
    set loaded = ##class(HolidayRush.Data.Loader).LoadAll(root_$select(dataset = "snapshot": "/dataset", 1: "/dataset-monday"))
    // the answers of GET /morning/numbers kept for the data before, and the options of the seats' analyses
    kill ^HolidayRush("numbers"), ^HolidayRush("seatOptions")
    write "Loading CrunchCo data (", ^HolidayRush("dataset"), ", asOf ", ^HolidayRush("asOf"), "): ", loaded, !
    do ##class(HolidayRush.Morning.Baseline).Today(loaded)
    do ..BuildCubes()
    do ..LoadKpis(root_"/src/kpi")
    do ..CreateSam(..#SAMPASSWORD)
    do ##class(HolidayRush.BI.Report).CreateUser()
    do ..CreateWebApp()
    do ..CreatePageApp(root_"/src/web/")
    do ..DemoLogin($system.Util.GetEnviron("DEMO_LOGIN") '= "0", ..#SAMPASSWORD)
    do ..CreateBIApp()
    do ..CreateBIRestApp()
    do ..CreateScoCaller()
    do ..Weather(..ForecastFile(root))
    do ..AddHumidityService()
    do ..AddDecisionProcess()
    do ..WarmUp()
    do ..OpenDecisions()
    do ..MondaySheet()
    // DeepSeeWeb for Sam with the PDF report (DSW is installed first: a dependency of the IPM package, a step of the Docker build)
    quit ##class(HolidayRush.BI.Dsw).Setup(root)
}

/// 1 when <var>folder</var> of <var>root</var> (the Monday dataset) lacks a file named in tools/dataset-monday.sha256 of
/// root: no folder yet (the first IPM install) or the folder of an earlier version without a file this version adds (an
/// IPM upgrade over 1.0.0: no weekendReceipts.csv). Then Run fetches and builds the data; in the Docker image the build
/// has made the folder whole, and Run uses it as it is.
ClassMethod MondayMissing(root As %String, folder As %String = "dataset-monday") As %Boolean [ Language = python ]
{
import os
try:
    with open(os.path.join(root, "tools", "dataset-monday.sha256"), encoding="ascii") as f:
        names = [line.split()[-1] for line in f if line.strip()]
except OSError:
    return 1
return int(not names or any(not os.path.isfile(os.path.join(root, folder, name)) for name in names))
}

/// The CrunchCo data into <var>root</var> by tools/fetch_dataset.py of root: the 17 files of the contest snapshot and
/// Monday 14 Dec built from them, each checked by its SHA-256. Returns "" or the line that says what failed and what to do.
ClassMethod FetchData(root As %String, source As %String = "") As %String [ Language = python ]
{
import os, sys
sys.path.insert(0, os.path.join(root, "tools"))
import fetch_dataset
return fetch_dataset.fetch(root, source)
}

/// The Monday sheet (IRIS BI dashboard "Holiday Rush / Monday sheet"): the rows of the cube of the baskets at risk from
/// the count and the decisions, its two cubes built, and the service HolidayRush.BI.SheetSync in the SCO production,
/// which keeps them in step with Sam's decisions every <var>callInterval</var> seconds.
ClassMethod MondaySheet(callInterval As %Integer = 2)
{
    write "Monday sheet: ", ##class(HolidayRush.BI.MondaySheet).Sync(1), !
    set name = "HolidayRush.BI.SheetSync"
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
    write "Production host ", name, " every ", callInterval, " s: ", $select($$$ISOK(sc): "added", 1: $system.Status.GetErrorText(sc)), !
}

/// Runs the usable stock count once, so that its SQL queries are prepared in the image and the first
/// request of Sam's page does not wait for them.
ClassMethod WarmUp()
{
    set json = ##class(HolidayRush.Morning.UsableStock).Count()
    write "Usable stock count: ", {}.%FromJSON(json).elapsedMs, " ms", !
}

/// Opens the decisions of Sam's page as SCO issues (the count, the KPI issue step, an analysis for each) and waits
/// until each analysis waits for Sam. The issues an earlier install opened (an IPM upgrade) are closed and deleted
/// first, as the full reset does, so that every analysis is made by this version; a new install has none.
ClassMethod OpenDecisions()
{
    set answer = ##class(HolidayRush.Morning.Decisions).FullReset(), done = (answer.%Get(0) = 200)
    set result = $select(done: answer.%Get(1).refresh, 1: ##class(HolidayRush.Morning.Decisions).Refresh())
    write "Morning decisions: ", result.decisions, ", SCO KPI issues: ", $select($isobject(result.kpiIssues): result.kpiIssues.%ToJSON(), 1: result.%ToJSON()),
        ", kpiStep: ", $select($isobject(result.kpiStep): result.kpiStep.%ToJSON(), 1: "none"),
        ", issues of an earlier install deleted: ", $select(done: answer.%Get(1).deleted, 1: "none, "_answer.%Get(1).error), !
    write "Analyses waiting for Sam after ", ##class(HolidayRush.Morning.Decisions).WaitForAnalyses(), " s", !
}

/// The issue analysis of Sam's decisions in the SCO production: the business process
/// HolidayRush.Morning.DecisionAnalysis (the analysis service of the KPI MorningDecisions), the SCO workflow role
/// HolidayRush.Decisions with Sam as its user, the keeper of the state of Sam's page (HolidayRush.Morning.Keeper,
/// every second) and the queue of issue analyses polled every second instead of 30.
ClassMethod AddDecisionProcess(queueInterval As %Integer = 1)
{
    set role = ##class(HolidayRush.Morning.Decisions).#WORKFLOWROLE
    set sc = ##class(EnsLib.Workflow.RoleDefinition).CreateRole(role)
    if '##class(EnsLib.Workflow.UserDefinition).%ExistsId("sam") set sc = ##class(EnsLib.Workflow.UserDefinition).CreateUser("sam", "Sam, warehouse manager")
    // Sam is already in the role when the setup runs again (an IPM upgrade): adding him twice is an error
    set member = ##class(EnsLib.Workflow.RoleMembership).%ExistsId(role_"||sam"), sc = $$$OK
    if 'member set sc = ##class(EnsLib.Workflow.RoleDefinition).AddUserToRole(role, "sam")
    write "Workflow role ", role, ", user sam: ", $select('$$$ISOK(sc): $system.Status.GetErrorText(sc), member: "already in it", 1: "added"), !
    set prod = ##class(Ens.Config.Production).%OpenId("SC.Core.BP.SCDefaultProduction")
    set process = ##class(HolidayRush.Morning.Decisions).#PROCESS, keeper = "HolidayRush.Morning.Keeper"
    for i = prod.Items.Count():-1:1 {
        set item = prod.Items.GetAt(i)
        if (item.Name = process) || (item.Name = role) || (item.Name = keeper) do prod.Items.RemoveAt(i) continue
        if item.Name = "Queue Issue Analysis" {
            for j = 1:1:item.Settings.Count() {
                if item.Settings.GetAt(j).Name = "CallInterval" set item.Settings.GetAt(j).Value = queueInterval
            }
        }
    }
    for name = process, role, keeper {
        set item = ##class(Ens.Config.Item).%New()
        set item.Name = name, item.ClassName = $select(name = role: "EnsLib.Workflow.Operation", 1: name), item.Enabled = 1, item.PoolSize = 1
        if name = keeper {
            set setting = ##class(Ens.Config.Setting).%New()
            set setting.Name = "CallInterval", setting.Value = 1, setting.Target = "Adapter"
            do item.Settings.Insert(setting)
        }
        do prod.Items.Insert(item)
    }
    set sc = prod.%Save()
    if $$$ISOK(sc) set sc = prod.SaveToClass()
    if $$$ISOK(sc) set sc = ##class(Ens.Director).UpdateProduction()
    write "Production hosts ", process, ", ", role, " and ", keeper, ", Queue Issue Analysis every ", queueInterval, " s: ", $select($$$ISOK(sc): "set", 1: $system.Status.GetErrorText(sc)), !
}

/// Sets Sam's password to the environment variable SAM_PASSWORD on the running instance, and the page's
/// demo login with it unless DEMO_LOGIN is 0. ./setup.sh calls it when SAM_PASSWORD is set, so the password
/// is not a build argument of the image. Exits with code 1 when the password is not accepted.
ClassMethod SamPassword()
{
    set password = $system.Util.GetEnviron("SAM_PASSWORD")
    new $namespace
    set $namespace = "%SYS"
    set props("Password") = password
    set sc = $select(password = "": $$$ERROR($$$GeneralError, "SAM_PASSWORD is empty"), 1: ##class(Security.Users).Modify("sam", .props))
    write "Password of sam: ", $select($$$ISOK(sc): "set", 1: $system.Status.GetErrorText(sc)), !
    if '$$$ISOK(sc) do $system.Process.Terminate(, 1)
    do ..DemoLogin($system.Util.GetEnviron("DEMO_LOGIN") '= "0", password)
}

/// User sam (Sam, the warehouse manager) with the role HolidayRushSam. The role itself gives no database and
/// no portal: only the resources HolidayRush_App, which opens the API, and HolidayRush_Decide (his choices on the
/// decisions of his page), and SQL SELECT on the tables the API
/// reads. The rest Sam gets inside two web applications only, as their application roles: HolidayRushAPI in
/// /api/holidayrush and HolidayRushBI (IRIS BI dashboards, view only) in /csp/holidayrush. No %All, no
/// %Development, no %Admin, no %Ens_Portal, no SQL INSERT, UPDATE or DELETE.
ClassMethod CreateSam(password As %String)
{
    new $namespace
    set $namespace = "%SYS"
    for res = "HolidayRush_App", "HolidayRush_Run", "HolidayRush_Decide" {
        if '##class(Security.Resources).Exists(res) do ##class(Security.Resources).Create(res, $case(res, "HolidayRush_App": "Holiday Rush: Sam's page API", "HolidayRush_Decide": "Holiday Rush: Sam's decisions on his page", : "Holiday Rush: run the humidity feed and the decisions now"), "")
    }
    // the SCO KPI API and IRIS BI keep their query cache in the SC database: both application roles write there
    set roles(1) = $lb("HolidayRushSam", "Sam: opens the Holiday Rush API and decides on his page; reads the tables it needs (SQL SELECT)", "HolidayRush_App:U,HolidayRush_Decide:U")
    // %DeepSee_Portal: the right to view IRIS BI dashboards, which the PDF of a dashboard (GET /bi/pdf) asks for
    set roles(2) = $lb("HolidayRushAPI", "Application role of /api/holidayrush for Sam", "%DB_SC:RW,%DB_IRISTEMP:RW,%DeepSee_Portal:U")
    set roles(3) = $lb("HolidayRushBI", "Application role of /csp/holidayrush for Sam: views IRIS BI dashboards", "%DeepSee_Portal:U,%DB_SC:RW,%DB_IRISTEMP:RW")
    for i = 1:1:3 {
        set role = roles(i)
        if ##class(Security.Roles).Exists($list(role, 1)) do ##class(Security.Roles).Delete($list(role, 1))
        set sc = ##class(Security.Roles).Create($list(role, 1), $list(role, 2), $list(role, 3))
        write "Role ", $list(role, 1), ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
    }
    if ##class(Security.Users).Exists("sam") do ##class(Security.Users).Delete("sam")
    set sc = ##class(Security.Users).Create("sam", "HolidayRushSam", password, "Sam, warehouse manager", "SC", "", "", 0, 1)
    write "User sam: ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
    set $namespace = "SC"
    // the tables of the dashboard KPIs, of the usable stock count (HolidayRush.Morning.UsableStock) and of the decisions
    set rs = ##class(%SQL.Statement).%ExecDirect(, "GRANT SELECT ON SC_Data.Product, SC_Data.ProductInventory, SC_Data.Issue,"
        _" SC_Core_Analytics_KPI.KpiDefinition, SC_Core_Analytics_KPI.DeepseeKpiSpec, SC_Core_Analytics_KPI.KpiDimension,"
        _" SC_Data.Supplier, SC_Data.Customer, SC_Data.BOM, SC_Data.InventoryThreshold, SC_Data.DemandPlan, SC_Data.PurchaseOrder,"
        _" SC_Data.PurchaseOrderLine, SC_Data.SupplyShipment, SC_Data.SupplyShipmentLine, SC_Data.SalesOrder, SC_Data.SalesOrderLine,"
        _" SC_Data.SalesShipmentLine, SC_Data.MorningDecision, SC_Data.WeekendReceipt TO HolidayRushSam")
    write "SQL SELECT for HolidayRushSam: ", $select(rs.%SQLCODE = 0: "granted", 1: rs.%Message), !
}

/// Web application of Sam's page: /holidayrush/, the page files (HTML and JS, no data) of <var>dir</var>,
/// open without a login; the page reads its numbers from /api/holidayrush with Sam's login.
ClassMethod CreatePageApp(dir As %String)
{
    new $namespace
    set $namespace = "%SYS"
    set name = "/holidayrush"
    if ##class(Security.Applications).Exists(name) do ##class(Security.Applications).Delete(name)
    set props("NameSpace") = "SC"
    set props("Path") = dir
    set props("ServeFiles") = 1
    set props("CSPZENEnabled") = 0
    set props("Recurse") = 0
    set props("AutheEnabled") = 64
    set props("Enabled") = 1
    set props("Description") = "Holiday Rush: Sam's page (files only, no data)"
    set sc = ##class(Security.Applications).Create(name, .props)
    write "Web application ", name, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
}

/// Demo login of the page: on, the page signs in as Sam by itself (config.js carries his password);
/// off, the page starts with a login form. do ##class(HolidayRush.Setup).DemoLogin(0)
ClassMethod DemoLogin(on As %Boolean = 1, password As %String = {..#SAMPASSWORD}, dir As %String = {$get(^HolidayRush("root"), "/opt/holidayrush")_"/src/web/"})
{
    set login = $select(on: {"user": "sam", "password": (password)}, 1: "")
    set file = ##class(%Stream.FileCharacter).%New()
    do file.LinkToFile(dir_"config.js")
    do file.WriteLine("// Written by HolidayRush.Setup.DemoLogin: demo login "_$select(on: "on, the page signs in as Sam by itself", 1: "off, the page starts with a login form"))
    do file.WriteLine("window.HOLIDAYRUSH = "_{"demoLogin": (login)}.%ToJSON()_";")
    set sc = file.%Save()
    write "Demo login: ", $select('$$$ISOK(sc): $system.Status.GetErrorText(sc), on: "on", 1: "off"), !
}

/// Privileged routine application HolidayRushSCO: the roles SCO gives its own REST API (scbi: SC_SC_API_Analytics and
/// its application role SC_SC_KPI_Select; scdata: SC_SC_API_CRUD and SC_SC_Dictionary_All) and HolidayRushSCORun,
/// SQL SELECT on the two production tables SCO reads for the state of an analysis process run (without it the SCO
/// answer for an issue under analysis is "Error getting status of Custom Business Process run"). They are added only
/// during one of the named SCO calls of HolidayRush.Morning.ScoCalls, the only routine of the application, and only for
/// a user with the resource HolidayRush_Decide.
ClassMethod CreateScoCaller()
{
    new $namespace
    set $namespace = "%SYS"
    if '##class(Security.Roles).Exists("HolidayRushSCORun") do ##class(Security.Roles).Create("HolidayRushSCORun", "Holiday Rush: reads the state of SCO analysis process runs (SQL SELECT)", "")
    set $namespace = "SC"
    set rs = ##class(%SQL.Statement).%ExecDirect(, "GRANT SELECT ON Ens.BusinessProcess, Ens.MessageHeader TO HolidayRushSCORun")
    write "SQL SELECT for HolidayRushSCORun: ", $select(rs.%SQLCODE >= 0: "granted", 1: rs.%SQLCODE_" "_rs.%Message), !
    set $namespace = "%SYS"
    set name = "HolidayRushSCO"
    if ##class(Security.Applications).Exists(name) do ##class(Security.Applications).Delete(name)
    set props("Type") = 4
    set props("Routines") = "HolidayRush.Morning.ScoCalls:SC:1"
    set props("MatchRoles") = ":SC_SC_API_Analytics:SC_SC_KPI_Select:SC_SC_API_CRUD:SC_SC_Dictionary_All:HolidayRushSCORun"
    set props("Resource") = "HolidayRush_Decide"
    set props("Enabled") = 1
    set props("Description") = "Holiday Rush: the roles of the SCO REST API for the SCO calls of Sam's decisions"
    set sc = ##class(Security.Applications).Create(name, .props)
    write "Privileged routine application ", name, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
}

/// Web application of IRIS BI for Sam: /csp/holidayrush (the IRIS login form). Inside it Sam has the
/// application role HolidayRushBI: he views the dashboards, he cannot edit them or open the Analyzer.
ClassMethod CreateBIApp()
{
    new $namespace
    set $namespace = "%SYS"
    set name = "/csp/holidayrush"
    if ##class(Security.Applications).Exists(name) do ##class(Security.Applications).Delete(name)
    set props("NameSpace") = "SC"
    set props("Path") = "/usr/irissys/csp/sc/"
    set props("AutheEnabled") = 32
    set props("DeepSeeEnabled") = 1
    set props("CSPZENEnabled") = 1
    set props("MatchRoles") = "HolidayRushSam:HolidayRushBI"
    set props("Enabled") = 1
    set props("Description") = "Holiday Rush: IRIS BI dashboards for Sam"
    set sc = ##class(Security.Applications).Create(name, .props)
    write "Web application ", name, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
}

/// Web application of the IRIS BI REST API for Sam: /api/holidayrush-bi, the classes of InterSystems that answer
/// /api/deepsee (%DeepSee.REST.v3, Info and Data only) through the map of paths HolidayRush.BI.RestApi. Inside it Sam has
/// the application role HolidayRushBI, as in /csp/holidayrush; /api/deepsee sets a request back to the login roles, and
/// Sam has no database at login. Sam's user and /api/deepsee stay as they are.
ClassMethod CreateBIRestApp()
{
    new $namespace
    set $namespace = "%SYS"
    set name = "/api/holidayrush-bi"
    if ##class(Security.Applications).Exists(name) do ##class(Security.Applications).Delete(name)
    set props("NameSpace") = "SC"
    set props("DispatchClass") = "HolidayRush.BI.RestApi"
    set props("AutheEnabled") = 32
    set props("MatchRoles") = "HolidayRushSam:HolidayRushBI"
    set props("Enabled") = 1
    set props("Description") = "Holiday Rush: the IRIS BI REST API (Info and Data of %DeepSee.REST.v3) for Sam"
    set sc = ##class(Security.Applications).Create(name, .props)
    write "Web application ", name, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
}

/// Removes the web application /api/holidayrush-bi, whose class goes with the package (IPM uninstall).
ClassMethod RemoveBIRestApp() As %Status
{
    new $namespace
    set $namespace = "%SYS"
    set name = "/api/holidayrush-bi"
    set sc = $select(##class(Security.Applications).Exists(name): ##class(Security.Applications).Delete(name), 1: $$$OK)
    write "Web application ", name, ": ", $select($$$ISOK(sc): "removed", 1: $system.Status.GetErrorText(sc)), !
    quit sc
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

/// The saved Open-Meteo answer of the dataset in <var>root</var>: the sample storm, or with the environment variable
/// FORECAST=saved the forecast saved for the warehouse on asOf (data/weather/open-meteo-2026-12-14.json on Monday 14 Dec)
/// when there is one; the service weather of docker-compose.yml answers the same (tools/weather_server.py).
ClassMethod ForecastFile(root As %String) As %String
{
    set forecast = $system.Util.GetEnviron("FORECAST")
    if '$listfind($lb("", "sample", "saved"), forecast) write "FORECAST must be sample or saved, not ", forecast, ! do $system.Process.Terminate(, 1)
    set file = root_"/data/weather/open-meteo-"_^HolidayRush("asOf")_".json"
    quit $select((forecast = "saved") && ##class(%File).Exists(file): file, 1: root_"/data/weather/open-meteo-sample.json")
}

/// The forecast of the dataset: the saved Open-Meteo answer <var>file</var>, loaded once before the decisions open,
/// read from the file itself (during the Docker build the service weather is not running). After it the hourly service
/// asks its WeatherUrl (AddHumidityService); without that setting it replays the file.
ClassMethod Weather(file As %String)
{
    set ^HolidayRush("weatherDataset") = file, ^HolidayRush("weatherReplay") = ""
    set result = ##class(HolidayRush.Humidity.Feed).Run(, 0, file, .step)
    write "Humidity feed (", file, "): ", result, ", kpiStep: ", $select($isobject($get(step)): step.%ToJSON(), 1: "none"), !
}

/// Takes the app's hosts out of the SCO production: the humidity feed, the analysis of Sam's decisions, its workflow
/// role, the keeper and the Monday sheet service. The IPM package sams-morning calls it before it is uninstalled
/// (module.xml), so that no host is left without its class; the data, the KPIs, the dashboards, Sam's user and the
/// web applications stay.
ClassMethod RemoveHosts() As %Status
{
    set names = $lb("HolidayRush.Humidity.Service", ##class(HolidayRush.Morning.Decisions).#PROCESS, ##class(HolidayRush.Morning.Decisions).#WORKFLOWROLE, "HolidayRush.Morning.Keeper", "HolidayRush.BI.SheetSync")
    set prod = ##class(Ens.Config.Production).%OpenId("SC.Core.BP.SCDefaultProduction")
    set removed = 0
    for i = prod.Items.Count():-1:1 {
        if $listfind(names, prod.Items.GetAt(i).Name) do prod.Items.RemoveAt(i) set removed = removed + 1
    }
    set sc = prod.%Save()
    if $$$ISOK(sc) set sc = prod.SaveToClass()
    if $$$ISOK(sc) set sc = ##class(Ens.Director).UpdateProduction()
    write "Production hosts of the app removed: ", removed, ", ", $select($$$ISOK(sc): "production updated", 1: $system.Status.GetErrorText(sc)), !
    quit sc
}

/// Adds the humidity feed to the running SCO production (it fetches on start, then hourly), with the setting WeatherUrl
/// from the environment variable WEATHER_URL (docker-compose.yml: the service weather; none: the saved answer files).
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
    set url = $system.Util.GetEnviron("WEATHER_URL")
    if url '= "" {
        set setting = ##class(Ens.Config.Setting).%New()
        set setting.Name = "WeatherUrl", setting.Value = url, setting.Target = "Host"
        do item.Settings.Insert(setting)
    }
    do prod.Items.Insert(item)
    set sc = prod.%Save()
    if $$$ISOK(sc) set sc = prod.SaveToClass()
    if $$$ISOK(sc) set sc = ##class(Ens.Director).UpdateProduction()
    write "Production host ", name, $select(url '= "": " (weather from "_url_")", 1: " (weather from the saved answer files)"), ": ", $select($$$ISOK(sc): "added", 1: $system.Status.GetErrorText(sc)), !
}

/// Web application of the API: /api/holidayrush (password login, like the SCO APIs). Users need the resource
/// HolidayRush_App; Sam (role HolidayRushSam) gets the application role HolidayRushAPI here.
ClassMethod CreateWebApp()
{
    new $namespace
    set $namespace = "%SYS"
    set name = "/api/holidayrush"
    if ##class(Security.Applications).Exists(name) do ##class(Security.Applications).Delete(name)
    set props("NameSpace") = "SC"
    set props("DispatchClass") = "HolidayRush.Api.Rest"
    set props("AutheEnabled") = 32
    set props("Resource") = "HolidayRush_App"
    set props("MatchRoles") = "HolidayRushSam:HolidayRushAPI"
    set props("Enabled") = 1
    set props("Description") = "Holiday Rush: next-expiring lot API, humidity run and warehouse dashboard"
    set sc = ##class(Security.Applications).Create(name, .props)
    write "Web application ", name, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
}

/// Rebuilds the SCO cubes the KPIs and the dashboard read from. SCO synchronizes its own cubes once a minute; a cube
/// it holds at that moment (ERROR #20005, the lock on the cube) is built again 5 s later, up to three tries.
ClassMethod BuildCubes()
{
    for cube = "SupplyShipmentCube", "SupplierDeliveryCube", "ProductInventoryCube", "WarehouseStockCube", "SalesOrderCube", "StoreOrderCube", "SalesOrderLineCube", "SalesShipmentCube", "HumidityCube", "HumidityDayCube", "MorningDecisionCube" {
        for try = 1:1:3 {
            set sc = ##class(%DeepSee.Utils).%BuildCube(cube, 0, 0)
            quit:($$$ISOK(sc) || '$system.Status.Equals(sc, 20005) || (try = 3))
            hang 5
        }
        write "Cube ", cube, ": ", $select($$$ISOK(sc): "built", 1: $system.Status.GetErrorText(sc)), $select(try > 1: " (try "_try_": SCO was synchronizing the cube)", 1: ""), !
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
