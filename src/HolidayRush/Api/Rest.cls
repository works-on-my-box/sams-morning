/// Holiday Rush REST API (web application /api/holidayrush, namespace SC, password login).
/// GET /dashboard — the numbers of Sam's page (/holidayrush/) as JSON, with the data loaded, the three tiers of the
/// contest snapshot of Friday 11 Dec and what changed since (on Monday) and the safety margin of this week's orders.
/// GET /morning/numbers[?asOf=2026-12-11][&amp;delay=cautious|normal][&amp;partial=1|0][&amp;netting=consume|add][&amp;detail=1] — the
/// usable stock count by date (HolidayRush.Morning.UsableStock): the three tiers of Sam's morning screen and the findings.
/// GET /morning/decisions — Sam's decisions from their SCO issues (HolidayRush.Morning.Decisions): options with effects,
/// baskets without a decision and decided, waiting. POST /morning/decide {"issue": uid, "option": "1"} — Sam's choice,
/// through SCO workflow (needs the resource HolidayRush_Decide). POST /morning/rules {"priority": "cheapest"} — the rule
/// that picks the recommended option, customer first or cheapest (HolidayRush_Decide; SCO is not called).
/// GET /morning/issue/{uid} — the SCO answer for the issue of a decision, read only. POST /morning/start-over — Sam's
/// start over: a request to the keeper of the state in the SCO production, 202 (HolidayRush_Decide). POST
/// /morning/full-reset — every issue of the decisions closed, deleted and opened again (HolidayRush_Run, not Sam's).
/// POST /morning/refresh — the count and the SCO KPI issue step now (HolidayRush_Run, not Sam's). POST
/// /morning/close-delay {"seconds": n} — for the checks: SCO's close of the next decided issue waits n s (HolidayRush_Run).
/// POST /morning/count-hold {"seconds": n} — for the checks: the lock of the counts of /morning/numbers held n s, as a
/// long count would hold it (HolidayRush_Run).
/// POST /morning/seat — the visitor's demo seat when the app runs with DEMO_SLOTS above 0 (HolidayRush.Morning.Seats):
/// {"mode": "seat"} with a cookie, {"mode": "readOnly"} when every seat is busy, {"mode": "shared"} without seats. With
/// the cookie the decisions, Decide, the rules, the issue answer and Start over are those of the visitor's seat (another
/// seat's issue: 403; a seat that is no longer his: 409 seatLost); without it, of Sam's own page, which with seats is
/// read only: Decide, the rules and Start over without the cookie get 403 seatRequired, unless the user has
/// HolidayRush_Run. GET /morning/seats and POST /morning/seats — the seats for the checks (HolidayRush_Run, not Sam's).
/// POST /humidity/run[?replay=sample|dry|dataset] — the humidity feed now: a saved forecast as its source, or one live
/// run (needs the resource HolidayRush_Run, not Sam's).
/// GET /bi/pdf?dashboard=Holiday Rush/Warehouse — PDF of any IRIS BI dashboard with its values now (HolidayRush.BI.Pdf),
/// for a user who may view the dashboard in IRIS BI. Errors: 400 not a dashboard name or no such dashboard, 403.
/// GET /lots/next?item=PART003[&amp;asOf=2026-12-11][&amp;minDays=21][&amp;location=LOC-WARE-001]
/// returns the in-stock lot (quantity above 0) of the item that expires next: lots that expire before
/// <var>asOf</var> (expired) or before <var>asOf</var> + <var>minDays</var> days, 00:00 (too soon to ship)
/// are skipped and counted; of the rest the earliest expiration wins, equal ones by the smaller lot id.
/// <var>asOf</var> defaults to the app's asOf (HolidayRush.AsOf: Monday 2026-12-14 on the default dataset, Friday 2026-12-11 on the snapshot). Errors: 400 bad or missing
/// parameter, 404 with reason unknownItem or noLotToShip, 401 without a login.
Class HolidayRush.Api.Rest Extends %CSP.REST
{

Parameter CONTENTTYPE = "application/json";

Parameter CHARSET = "utf-8";

Parameter MINDAYS = 21;

/// Seconds a request for a count of /morning/numbers waits while another count runs, before 429.
Parameter COUNTWAIT = 5;

/// Answers of /morning/numbers kept at most (each set of rules and asOf is one).
Parameter KEEP = 64;

XData UrlMap [ XMLNamespace = "http://www.intersystems.com/urlmap" ]
{
<Routes>
<Route Url="/lots/next" Method="GET" Call="NextLot"/>
<Route Url="/humidity/run" Method="POST" Call="RunHumidity"/>
<Route Url="/dashboard" Method="GET" Call="Dashboard"/>
<Route Url="/morning/numbers" Method="GET" Call="MorningNumbers"/>
<Route Url="/morning/decisions" Method="GET" Call="MorningDecisions"/>
<Route Url="/morning/decide" Method="POST" Call="MorningDecide"/>
<Route Url="/morning/rules" Method="POST" Call="MorningRules"/>
<Route Url="/morning/issue/:uid" Method="GET" Call="MorningIssue"/>
<Route Url="/morning/start-over" Method="POST" Call="MorningStartOver"/>
<Route Url="/morning/full-reset" Method="POST" Call="MorningFullReset"/>
<Route Url="/morning/refresh" Method="POST" Call="MorningRefresh"/>
<Route Url="/morning/close-delay" Method="POST" Call="MorningCloseDelay"/>
<Route Url="/morning/count-hold" Method="POST" Call="MorningCountHold"/>
<Route Url="/morning/seat" Method="POST" Call="MorningSeat"/>
<Route Url="/morning/seats" Method="GET" Call="MorningSeats"/>
<Route Url="/morning/seats" Method="POST" Call="MorningSeatsManage"/>
<Route Url="/bi/pdf" Method="GET" Call="BIPdf"/>
</Routes>
}

ClassMethod NextLot() As %Status
{
    set item = $get(%request.Data("item", 1))
    if item = "" quit ..Reply(400, {"reason": "badRequest", "error": "item is required, e.g. /lots/next?item=PART003"})
    set asOf = $get(%request.Data("asOf", 1), ##class(HolidayRush.AsOf).Date())
    set asOfH = ..DateH(asOf)
    if asOfH = -1 quit ..Reply(400, {"reason": "badRequest", "error": "asOf must be a date like 2026-12-11, from 2000 to 2100"})
    set minDays = $get(%request.Data("minDays", 1), ..#MINDAYS)
    if minDays '? 1.4N quit ..Reply(400, {"reason": "badRequest", "error": "minDays must be a whole number of days, e.g. 21"})
    set location = $get(%request.Data("location", 1))

    // the item as the SCO product master spells it
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT %EXACT(uid) AS uid FROM SC_Data.Product WHERE uid = ?", item)
    if 'rs.%Next() quit ..Reply(404, {"reason": "unknownItem", "error": ("No item "_item_" in the SCO product master"), "item": (item)})
    set item = rs.uid

    set asOfTs = $zdate(asOfH, 3)_" 00:00:00"
    set cutoff = $zdate(asOfH + minDays, 3)_" 00:00:00"
    set where = " FROM SC_Data.ProductInventory WHERE productId = ? AND quantity > 0"_$select(location '= "": " AND siteLocationId = ?", 1: "")
    kill args set args = 1, args(1) = item
    if location '= "" set args = 2, args(2) = location

    // in-stock lots skipped: expired before asOf, or expiring before the cutoff (too soon to ship)
    kill skipArgs set skipArgs = 3, skipArgs(1) = asOfTs, skipArgs(2) = asOfTs, skipArgs(3) = cutoff
    for i = 1:1:args set skipArgs = skipArgs + 1, skipArgs(skipArgs) = args(i)
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT SUM(CASE WHEN expirationDate < ? THEN 1 ELSE 0 END) AS expired,"
        _" SUM(CASE WHEN expirationDate >= ? AND expirationDate < ? THEN 1 ELSE 0 END) AS tooSoon"_where, skipArgs...)
    if rs.%SQLCODE < 0 quit ..Reply(500, {"error": (..Internal("NextLot", rs.%Message))})
    do rs.%Next()
    set skipped = {"expired": (+rs.expired), "tooSoonToShip": (+rs.tooSoon)}

    set answer = {"item": (item), "asOf": ($zdate(asOfH, 3)), "minDays": (+minDays), "shipByCutoff": ($piece(cutoff, " ")), "skippedLots": (skipped)}
    set args = args + 1, args(args) = cutoff
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT TOP 1 %EXACT(uid) AS uid, siteLocationId, quantity, quantityUom, expirationDate"
        _where_" AND expirationDate >= ? ORDER BY expirationDate, %EXACT(uid)", args...)
    if rs.%SQLCODE < 0 quit ..Reply(500, {"error": (..Internal("NextLot", rs.%Message))})
    if 'rs.%Next() {
        set answer.reason = "noLotToShip"
        set answer.error = "No in-stock lot of "_item_" expires on or after "_answer.shipByCutoff_" (asOf + minDays days)"
        quit ..Reply(404, answer)
    }
    set answer.lot = {"lotId": (rs.uid), "location": (rs.siteLocationId), "quantity": (+rs.quantity), "uom": (rs.quantityUom), "expirationDate": (rs.expirationDate)}
    quit ..Reply(200, answer)
}

/// POST /humidity/run[?replay=sample|dry|dataset] — the humidity feed now. With replay, the forecast it names (a sample
/// storm, the same days dry, or the forecast of the dataset) becomes the feed's source, asked over HTTP when the service
/// has a WeatherUrl (the service weather of docker-compose.yml: /sample/v1/forecast, /dry/v1/forecast, the WeatherUrl
/// itself), else read from the saved answer files, for the days of the screen; Sam's decisions are counted again (the
/// damp-air row comes and goes with it); 409 while Sam's page starts over. Without replay, one run of the live
/// Open-Meteo forecast of today: the source stays, the decisions are not counted again, and the hourly service asks the
/// source again. Returns the result, the source, the WeatherUrl, the open humidity issues (one per very damp forecast
/// day, raised by the SCO KPI issue step), kpiStep (when the cube builds and the KPI issue step began, the seconds
/// waited outside the moment of SCO's own step: HolidayRush.ScoMinute) and the state and last run of the feed's host in
/// the SCO production.
ClassMethod RunHumidity() As %Status
{
    if '$system.Security.Check("HolidayRush_Run", "USE") quit ..Reply(403, {"error": "Running the humidity feed needs the resource HolidayRush_Run (superuser has it; Sam reads only)"})
    set replay = $get(%request.Data("replay", 1))
    if (replay '= "") && '$listfind($lb("sample", "dry", "dataset"), replay) quit ..Reply(400, {"reason": "badRequest", "error": "replay is sample, dry or dataset"})
    if (replay '= "") && (##class(HolidayRush.Morning.Keeper).State() = "resetting") quit ..Reply(409, {"error": "Sam's page is starting over", "state": "resetting"})
    if replay '= "" set ^HolidayRush("weatherReplay") = $case(replay, "dataset": "", : replay)
    try {
        set result = ##class(HolidayRush.Humidity.Feed).Run(, replay = "", , .step)
    } catch ex {
        set result = "failed: "_ex.DisplayString()
    }
    set issues = []
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, description, severity, status, triggerObjectId, impactedObjectType, impactedObjectId FROM SC_Data.Issue"
        _" WHERE issueCategory = 'Humidity' AND status = 'open' ORDER BY impactedObjectId, uid")
    while rs.%Next() {
        do issues.%Push({"uid": (rs.uid), "description": (rs.description), "severity": (rs.severity), "status": (rs.status), "kpi": (rs.triggerObjectId), "impactedObjectType": (rs.impactedObjectType), "impactedObjectId": (rs.impactedObjectId)})
    }
    // the host as the production monitor sees it (status OK while the service runs)
    set host = "HolidayRush.Humidity.Service"
    set service = {"host": (host), "productionRunning": (''##class(Ens.Director).IsProductionRunning()), "enabled": (''##class(Ens.Director).IsItemEnabled(host)), "status": ""}
    set stats = ##class(%ResultSet).%New("Ens.Util.Statistics:EnumerateHostStatus")
    do stats.Execute()
    while stats.Next() {
        if stats.Get("Name") = host set service.status = stats.Get("Status"), service.lastActivityUtc = stats.Get("LastActivity")
    }
    set last = $get(^HolidayRush("weatherService"))
    if last '= "" set service.lastRun = {"timeUtc": ($list(last, 1)), "source": ($list(last, 2)), "result": ($list(last, 3))}
    set out = {"result": (result), "source": ($get(^HolidayRush("weatherFile"))), "weatherUrl": (##class(HolidayRush.Humidity.Feed).Url()), "openHumidityIssues": (issues), "service": (service)}
    // when the cube builds and the KPI issue step of the run began, and the seconds it waited for SCO's own step
    if $isobject($get(step)) set out.kpiStep = step
    if replay '= "" set out.decisions = ##class(HolidayRush.Morning.Decisions).Refresh()
    quit ..Reply(200, out)
}

/// GET /dashboard — the numbers of Sam's page, read from the SCO Business KPIs, for the app's asOf
/// (HolidayRush.AsOf; the cubes of the expiring stock and late store orders KPIs are built for it).
/// The IRIS BI dashboard "Holiday Rush / Warehouse" shows the same numbers from the same cubes.
ClassMethod Dashboard() As %Status
{
    set asOf = ##class(HolidayRush.AsOf).Date()
    set asOfH = $zdateh(asOf, 3)
    set out = {"asOf": (asOf), "dataset": ($get(^HolidayRush("dataset"))), "kpis": {}}

    // % expiring inventory: units in lots that cannot ship on asOf (expired or within 3 weeks of expiry)
    set share = ##class(HolidayRush.KpiReader).Read("ExpiringInventoryShare").values.%Get(0)
    set units = {}
    set iter = ##class(HolidayRush.KpiReader).Read("ExpiringInventoryUnits", "reason").values.%GetIterator()
    while iter.%GetNext(, .v) { do units.%Set(v.label, v.value) }
    set out.kpis.expiringInventory = {"pct": (..Pct(share)), "units": (share.details.rawValue), "inStockUnits": (share.details.baseValue),
        "expiredUnits": (+units.%Get("Expired")), "tooSoonToShipUnits": (+units.%Get("Too soon to ship"))}
    set out.kpis.lateStoreOrders = ##class(HolidayRush.KpiReader).Value("LateSalesOrders")
    set out.kpis.revenueUsd = ##class(HolidayRush.KpiReader).Value("RevenueByProduct")
    set onTime = ##class(HolidayRush.KpiReader).Read("SupplierOnTimeDelivery").values.%Get(0)
    set out.kpis.supplierOnTime = {"pct": (..Pct(onTime)), "onTime": (onTime.details.rawValue), "delivered": (onTime.details.baseValue),
        "late": (##class(HolidayRush.KpiReader).Value("SupplierLateDeliveries"))}
    set out.kpis.veryDampHoursAhead = ##class(HolidayRush.KpiReader).Value("WarehouseDampHours")

    set out.expiringByCategory = ..PctList(##class(HolidayRush.KpiReader).Read("ExpiringInventoryShare", "category").values)
    set out.revenueByProduct = ##class(HolidayRush.KpiReader).Read("RevenueByProduct", "product").values
    set out.supplierOnTime = ..PctList(##class(HolidayRush.KpiReader).Read("SupplierOnTimeDelivery", "supplier").values)
    set out.supplierLate = ##class(HolidayRush.KpiReader).Read("SupplierLateDeliveries", "supplier").values
    set out.lateOrdersByStore = ##class(HolidayRush.KpiReader).Read("LateSalesOrders", "store").values
    set out.dampHoursByDay = ##class(HolidayRush.KpiReader).Read("WarehouseDampHours", "day").values

    // next good lot per item: the Next-Expiring Lot rule applied to every item in stock
    set asOfTs = $zdate(asOfH, 3)_" 00:00:00", cutoff = $zdate(asOfH + ..#MINDAYS, 3)_" 00:00:00"
    set lots = []
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT i.productId, %EXACT(p.name) AS name,"
        _" MIN(CASE WHEN i.expirationDate >= ? THEN i.expirationDate END) AS nextGood,"
        _" SUM(CASE WHEN i.expirationDate < ? THEN i.quantity ELSE 0 END) AS expired,"
        _" SUM(CASE WHEN i.expirationDate >= ? AND i.expirationDate < ? THEN i.quantity ELSE 0 END) AS tooSoon"
        _" FROM SC_Data.ProductInventory i LEFT JOIN SC_Data.Product p ON p.uid = i.productId"
        _" WHERE i.quantity > 0 GROUP BY i.productId, %EXACT(p.name) ORDER BY i.productId", cutoff, asOfTs, asOfTs, cutoff)
    if rs.%SQLCODE < 0 quit ..Reply(500, {"error": (..Internal("Dashboard", rs.%Message))})
    while rs.%Next() {
        do lots.%Push({"item": (rs.productId), "name": (rs.name), "nextGoodLotExpires": (rs.nextGood), "unitsExpired": (+rs.expired), "unitsTooSoonToShip": (+rs.tooSoon)})
    }
    set out.nextLots = lots
    // open humidity issues, one per very damp forecast day (SCO KPI issue step); severity 1 is the most critical
    set issues = []
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, description, severity, impactedObjectId FROM SC_Data.Issue WHERE status = 'open' AND issueCategory = 'Humidity' ORDER BY impactedObjectId")
    if rs.%SQLCODE < 0 quit ..Reply(500, {"error": (..Internal("Dashboard", rs.%Message))})
    while rs.%Next() {
        do issues.%Push({"uid": (rs.uid), "description": (rs.description), "severity": (rs.severity), "severityText": ($case(rs.severity, 1: "critical", 2: "high", 3: "medium", 4: "low", 5: "lowest", : "")), "day": (rs.impactedObjectId)})
    }
    set out.humidityIssues = issues
    // the IRIS BI viewer is not open on the open demo (its proxy and web gateway serve the page and the API only)
    if '..Demo() set out.irisBiDashboard = "/csp/holidayrush/_DeepSee.UserPortal.DashboardViewer.zen?DASHBOARD=Holiday%20Rush/Warehouse.dashboard"
    // next to today's numbers: the data loaded, Friday's snapshot and the weekend (Monday only), the safety margin
    do ##class(HolidayRush.Morning.Baseline).Add(out)
    quit ..Reply(200, out)
}

/// GET /morning/numbers — the usable stock count by date for asOf (default: the app's asOf) and the rules:
/// delay cautious (default: the supplier's 80th percentile delay) or normal (its median), partial 1 (default: the rest
/// of partly shipped store orders counts) or 0, netting consume or add (open orders inside or on top of the plan),
/// detail 1 for every order and lot (2: and the exact numbers). The answer of each set of these is kept until the data is
/// loaded again (HolidayRush.Setup.Run): a second request reads it. One count runs at a time: a request for another one
/// waits for it up to COUNTWAIT seconds, then gets 429. On the open demo (Demo) asOf is one of the two days of the data,
/// the app's asOf or Friday's snapshot. Errors: 400 bad parameter, 429 another count is running.
ClassMethod MorningNumbers() As %Status
{
    set asOf = $get(%request.Data("asOf", 1), ##class(HolidayRush.AsOf).Date())
    if ..DateH(asOf) = -1 quit ..Reply(400, {"reason": "badRequest", "error": "asOf must be a date like 2026-12-11, from 2000 to 2100"})
    set days = $lb(##class(HolidayRush.AsOf).#SNAPSHOTDATE)
    if '$listfind(days, ##class(HolidayRush.AsOf).Date()) set days = days_$lb(##class(HolidayRush.AsOf).Date())
    if ..Demo() && '$listfind(days, asOf) quit ..Reply(400, {"reason": "badRequest", "error": ("On the open demo asOf is "_$listtostring(days, " or "))})
    set delay = $get(%request.Data("delay", 1), "cautious")
    if '$listfind($lb("normal", "cautious"), delay) quit ..Reply(400, {"reason": "badRequest", "error": "delay must be normal or cautious"})
    set partial = $get(%request.Data("partial", 1), 1)
    if '$listfind($lb("0", "1"), partial) quit ..Reply(400, {"reason": "badRequest", "error": "partial must be 0 or 1"})
    set netting = $get(%request.Data("netting", 1), "consume")
    if '$listfind($lb("consume", "add"), netting) quit ..Reply(400, {"reason": "badRequest", "error": "netting must be consume or add"})
    set detail = $get(%request.Data("detail", 1), 0)
    if '$listfind($lb("0", "1", "2"), detail) quit ..Reply(400, {"reason": "badRequest", "error": "detail must be 0, 1 or 2"})
    set key = asOf_" "_delay_" "_partial_" "_netting_" "_detail, error = ""
    set json = $get(^HolidayRush("numbers", key))
    if json = "" {
        lock +^HolidayRush("numbers"):..#COUNTWAIT
        if '$test quit ..Reply(429, {"reason": "busy", "error": "Another count is running: try again in a few seconds"})
        // the count of this set may have come while this request waited
        set json = $get(^HolidayRush("numbers", key))
        if json = "" {
            try {
                set json = ##class(HolidayRush.Morning.UsableStock).Count(asOf, delay, +partial, netting, +detail)
                // up to KEEP answers are kept: when they are all taken, they go and the keeping starts again
                if $get(^HolidayRush("numbers")) >= ..#KEEP kill ^HolidayRush("numbers")
                set ^HolidayRush("numbers", key) = json, ^HolidayRush("numbers") = $get(^HolidayRush("numbers")) + 1
            } catch ex {
                set json = "", error = ex.DisplayString()
            }
        }
        lock -^HolidayRush("numbers")
    }
    if error '= "" quit ..Reply(500, {"error": (..Internal("MorningNumbers", error))})
    set %response.Status = "200 OK"
    write json
    quit $$$OK
}

/// The day ($horolog) of a date YYYY-MM-DD from 2000 to 2100, or -1.
ClassMethod DateH(date As %String) As %Integer
{
    quit:'(date ? 4N1"-"2N1"-"2N) -1
    quit:(($extract(date, 1, 4) < 2000) || ($extract(date, 1, 4) > 2100)) -1
    quit $zdateh(date, 3, , , , , , , -1)
}

/// GET /morning/decisions — the decisions of Sam's page and the strip of numbers, from the SCO issues of the KPI
/// MorningDecisions.
ClassMethod MorningDecisions() As %Status
{
    set seat = ##class(HolidayRush.Morning.Seats).Visitor()
    if seat < 0 set answer = ##class(HolidayRush.Morning.Seats).Lost() quit ..Reply(answer.%Get(0), answer.%Get(1))
    quit ..Reply(200, ##class(HolidayRush.Morning.Decisions).List(seat))
}

/// POST /morning/decide, body {"issue": "<issue uid>", "option": "<option number>"} — Sam's choice for one decision:
/// SCO workflow takes it, the analysis process closes the issue. 400 an issue that is not an issue uid or an option that
/// is not an option of the issue's analysis (checked before SCO sees it), 403 without HolidayRush_Decide, 404 not a
/// decision issue, 409 the issue does not wait for a decision or is being decided; 202 deciding when SCO has taken the
/// choice and not closed the issue in 25 s (the list shows the row decided once SCO closes it, or the reason after 60 s).
ClassMethod MorningDecide() As %Status
{
    set body = $select($isobject(%request.Content): %request.Content.Read(), 1: "")
    try {
        set body = {}.%FromJSON(body)
    } catch {
        set body = ""
    }
    if '$isobject(body) || $isobject(body.issue) || $isobject(body.option) || (body.issue = "") || (body.option = "") quit ..Reply(400, {"reason": "badRequest", "error": "the body is JSON with issue (the issue uid) and option (the option number)"})
    set seat = ##class(HolidayRush.Morning.Seats).Visitor(), answer = ##class(HolidayRush.Morning.Seats).Required(seat)
    if '$isobject(answer) set answer = $select(seat < 0: ##class(HolidayRush.Morning.Seats).Lost(), 1: ##class(HolidayRush.Morning.Decisions).Decide(body.issue, body.option, seat))
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// POST /morning/rules, body {"priority": "customer first" | "cheapest"} — the rule that picks the recommended option
/// of each decision; the analyses already hold the choice for both values, so SCO is not called. 400 another body.
ClassMethod MorningRules() As %Status
{
    set body = $select($isobject(%request.Content): %request.Content.Read(), 1: "")
    try {
        set body = {}.%FromJSON(body)
    } catch {
        set body = ""
    }
    set keys = 0
    if $isobject(body) && (body.%ClassName(1) = "%Library.DynamicObject") {
        set iter = body.%GetIterator()
        while iter.%GetNext(.k) { set keys = keys + 1 }
    }
    if (keys '= 1) || (body.priority = "") quit ..Reply(400, {"reason": "badRequest", "error": "the body is JSON with priority only: customer first or cheapest"})
    set seat = ##class(HolidayRush.Morning.Seats).Visitor(), answer = ##class(HolidayRush.Morning.Seats).Required(seat)
    if '$isobject(answer) set answer = $select(seat < 0: ##class(HolidayRush.Morning.Seats).Lost(), 1: ##class(HolidayRush.Morning.Decisions).SetPriority(body.priority, seat))
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// GET /morning/issue/{uid} — the answer of the SCO data API for the issue of a decision (read only).
ClassMethod MorningIssue(uid As %String) As %Status
{
    set seat = ##class(HolidayRush.Morning.Seats).Visitor()
    set answer = $select(seat < 0: ##class(HolidayRush.Morning.Seats).Lost(), 1: ##class(HolidayRush.Morning.Decisions).Issue(uid, seat))
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// POST /morning/start-over — Sam's start over: the keeper of the state (HolidayRush.Morning.Keeper) deletes what Sam
/// decided and the SCO KPI issue step opens it again, the open decisions stay; 202 {"state": "resetting"}, and
/// GET /morning/decisions shows the state until it is ready. On a demo seat: 200 and another seat that is ready, or 202
/// while the visitor's seat starts over (HolidayRush.Morning.Seats).
ClassMethod MorningStartOver() As %Status
{
    set seat = ##class(HolidayRush.Morning.Seats).Visitor(), answer = ##class(HolidayRush.Morning.Seats).Required(seat)
    if '$isobject(answer) set answer = $select(seat = "": ##class(HolidayRush.Morning.Decisions).StartOver(), seat < 0: ##class(HolidayRush.Morning.Seats).Lost(), 1: ##class(HolidayRush.Morning.Seats).StartOver(seat))
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// POST /morning/full-reset — every issue of the decisions closed (about 5 s each), deleted and opened again.
ClassMethod MorningFullReset() As %Status
{
    set answer = ##class(HolidayRush.Morning.Decisions).FullReset()
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// POST /morning/refresh — the usable stock count and the SCO KPI issue step for the decisions now.
ClassMethod MorningRefresh() As %Status
{
    if '$system.Security.Check("HolidayRush_Run", "USE") quit ..Reply(403, {"error": "Refresh needs the resource HolidayRush_Run (superuser has it; Sam reads only)"})
    quit ..Reply(200, ##class(HolidayRush.Morning.Decisions).Refresh())
}

/// POST /morning/close-delay {"seconds": n} — for the checks of a Decide SCO closes late (HolidayRush_Run).
ClassMethod MorningCloseDelay() As %Status
{
    set body = $select($isobject(%request.Content): %request.Content.Read(), 1: "")
    try {
        set body = {}.%FromJSON(body)
    } catch {
        set body = ""
    }
    set answer = ##class(HolidayRush.Morning.Decisions).SetCloseDelay($select($isobject(body) && (body.%ClassName(1) = "%Library.DynamicObject"): body.seconds, 1: ""))
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// POST /morning/count-hold {"seconds": n} — for the checks of /morning/numbers: holds the lock of its counts n seconds
/// (1 to 10), as a long count would, then answers; meanwhile a new count waits COUNTWAIT seconds and gets 429, a kept
/// answer comes at once (HolidayRush_Run).
ClassMethod MorningCountHold() As %Status
{
    if '$system.Security.Check("HolidayRush_Run", "USE") quit ..Reply(403, {"error": "Holding the count is for the checks: it needs the resource HolidayRush_Run"})
    set body = $select($isobject(%request.Content): %request.Content.Read(), 1: "")
    try {
        set body = {}.%FromJSON(body)
    } catch {
        set body = ""
    }
    set seconds = $select($isobject(body) && (body.%ClassName(1) = "%Library.DynamicObject"): body.seconds, 1: "")
    if $isobject(seconds) || (seconds '? 1.2N) || (seconds < 1) || (seconds > 10) quit ..Reply(400, {"reason": "badRequest", "error": "seconds is a whole number from 1 to 10"})
    lock +^HolidayRush("numbers"):..#COUNTWAIT
    if '$test quit ..Reply(429, {"reason": "busy", "error": "Another count is running: try again in a few seconds"})
    hang seconds
    lock -^HolidayRush("numbers")
    quit ..Reply(200, {"held": (+seconds)})
}

/// POST /morning/seat — the visitor's demo seat (HolidayRush.Morning.Seats.Take).
ClassMethod MorningSeat() As %Status
{
    set answer = ##class(HolidayRush.Morning.Seats).Take()
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// GET /morning/seats — the demo seats, for the checks (HolidayRush_Run).
ClassMethod MorningSeats() As %Status
{
    set answer = ##class(HolidayRush.Morning.Seats).Status()
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// POST /morning/seats {"action": "free"} or {"action": "idle", "seat": n, "minutes": m} — for the checks (HolidayRush_Run).
ClassMethod MorningSeatsManage() As %Status
{
    set body = $select($isobject(%request.Content): %request.Content.Read(), 1: "")
    try {
        set body = {}.%FromJSON(body)
    } catch {
        set body = ""
    }
    set answer = ##class(HolidayRush.Morning.Seats).Manage(body)
    quit ..Reply(answer.%Get(0), answer.%Get(1))
}

/// GET /bi/pdf?dashboard=Folder/Name — the PDF of an IRIS BI dashboard (HolidayRush.BI.Pdf).
ClassMethod BIPdf() As %Status
{
    set answer = ##class(HolidayRush.BI.Pdf).Pdf($get(%request.Data("dashboard", 1)))
    if answer.%Get(0) '= 200 quit ..Reply(answer.%Get(0), answer.%Get(1))
    set %response.ContentType = "application/pdf", %response.CharSet = ""
    do %response.SetHeader("Content-Disposition", "inline; filename=""dashboard.pdf""")
    write answer.%Get(1)
    quit $$$OK
}

/// Exact percentage of a percentage KPI value (SCO rounds its "value" up): 100 * rawValue / baseValue.
ClassMethod Pct(v As %DynamicObject) As %Numeric [ Private ]
{
    quit:'$isobject(v) ""
    quit:'v.details.baseValue ""
    quit +$fnumber(100 * v.details.rawValue / v.details.baseValue, "", 2)
}

/// The values of an expanded percentage KPI with the exact percentage of each.
ClassMethod PctList(values As %DynamicArray) As %DynamicArray [ Private ]
{
    set out = []
    set iter = values.%GetIterator()
    while iter.%GetNext(, .v) { do out.%Push({"label": (v.label), "pct": (..Pct(v)), "part": (v.details.rawValue), "whole": (v.details.baseValue)}) }
    quit out
}

/// True on the open demo: the flag ^HolidayRush("demo") in SC, which the demo's hardening step sets after ./test.sh (the
/// app and its install never set it). Then the API answers Sam only (OnPreDispatch) and GET /dashboard gives no IRIS BI
/// link.
ClassMethod Demo() As %Boolean
{
    quit ''$get(^HolidayRush("demo"))
}

/// On the open demo (Demo) the API answers one user, Sam: any other login gets 403 before the route runs, so a built-in
/// password that is guessed or left as it was gives nothing through the demo's only way in.
ClassMethod OnPreDispatch(pUrl As %String, pMethod As %String, ByRef pContinue As %Boolean) As %Status
{
    if ..Demo() && ($zconvert($username, "L") '= "sam") {
        set pContinue = 0
        do ..Reply(403, {"error": "On the open demo the API answers Sam only"})
    }
    quit $$$OK
}

/// The text of an unexpected error for an answer: the error itself; on the open demo (Demo) "internal error", and the
/// error goes to the event log of the SCO production (Interoperability, Event Log) with <var>where</var> as its method.
ClassMethod Internal(where As %String, error As %String) As %String
{
    quit:'..Demo() error
    try {
        do ##class(Ens.Util.Log).LogError($classname(), where, error)
    } catch {
        // the answer does not wait for the log
    }
    quit "internal error"
}

/// An error that no route caught, which %CSP.REST answers with the error itself: on the open demo (Demo) "internal
/// error", the error goes to the event log (Internal).
ClassMethod Http500(pE As %Exception.AbstractException) As %Status
{
    quit:'..Demo() ##super(pE)
    set %response.Status = "500 Internal Server Error"
    write {"error": (..Internal("Http500", pE.DisplayString()))}.%ToJSON()
    quit $$$OK
}

ClassMethod Reply(code As %Integer, body As %DynamicObject) As %Status
{
    set %response.Status = $case(code, 200: "200 OK", 202: "202 Accepted", 400: "400 Bad Request", 403: "403 Forbidden", 404: "404 Not Found", 409: "409 Conflict", 429: "429 Too Many Requests", 504: "504 Gateway Timeout", : "500 Internal Server Error")
    write body.%ToJSON()
    quit $$$OK
}

}
