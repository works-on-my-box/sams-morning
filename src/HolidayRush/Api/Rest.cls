/// Holiday Rush REST API (web application /api/holidayrush, namespace SC).
/// GET /dashboard.html — Sam's warehouse dashboard; GET /dashboard — its numbers as JSON.
/// POST /humidity/run[?replay=sample] — runs the humidity feed now.
/// GET /lots/next?item=PART003[&amp;asOf=2026-12-11][&amp;minDays=21][&amp;location=LOC-WARE-001]
/// returns the in-stock lot (quantity above 0) of the item that expires next: lots that expire before
/// <var>asOf</var> (expired) or before <var>asOf</var> + <var>minDays</var> days, 00:00 (too soon to ship)
/// are skipped and counted; of the rest the earliest expiration wins, equal ones by the smaller lot id.
/// <var>asOf</var> defaults to the dataset snapshot date, Friday 2026-12-11. Errors: 400 bad or missing
/// parameter, 404 with reason unknownItem or noLotToShip, 401 without a login.
Class HolidayRush.Api.Rest Extends %CSP.REST
{

Parameter CONTENTTYPE = "application/json";

Parameter CHARSET = "utf-8";

Parameter SNAPSHOTDATE = "2026-12-11";

Parameter MINDAYS = 21;

XData UrlMap [ XMLNamespace = "http://www.intersystems.com/urlmap" ]
{
<Routes>
<Route Url="/lots/next" Method="GET" Call="NextLot"/>
<Route Url="/humidity/run" Method="POST" Call="RunHumidity"/>
<Route Url="/dashboard" Method="GET" Call="Dashboard"/>
<Route Url="/dashboard.html" Method="GET" Call="DashboardPage"/>
</Routes>
}

ClassMethod NextLot() As %Status
{
    set item = $get(%request.Data("item", 1))
    if item = "" quit ..Reply(400, {"reason": "badRequest", "error": "item is required, e.g. /lots/next?item=PART003"})
    set asOf = $get(%request.Data("asOf", 1), ..#SNAPSHOTDATE)
    set asOfH = $select(asOf ? 4N1"-"2N1"-"2N: $zdateh(asOf, 3, , , , , , , -1), 1: -1)
    if asOfH = -1 quit ..Reply(400, {"reason": "badRequest", "error": "asOf must be a date like 2026-12-11"})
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
    if rs.%SQLCODE < 0 quit ..Reply(500, {"error": (rs.%Message)})
    do rs.%Next()
    set skipped = {"expired": (+rs.expired), "tooSoonToShip": (+rs.tooSoon)}

    set answer = {"item": (item), "asOf": ($zdate(asOfH, 3)), "minDays": (+minDays), "shipByCutoff": ($piece(cutoff, " ")), "skippedLots": (skipped)}
    set args = args + 1, args(args) = cutoff
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT TOP 1 %EXACT(uid) AS uid, siteLocationId, quantity, quantityUom, expirationDate"
        _where_" AND expirationDate >= ? ORDER BY expirationDate, %EXACT(uid)", args...)
    if rs.%SQLCODE < 0 quit ..Reply(500, {"error": (rs.%Message)})
    if 'rs.%Next() {
        set answer.reason = "noLotToShip"
        set answer.error = "No in-stock lot of "_item_" expires on or after "_answer.shipByCutoff_" (asOf + minDays days)"
        quit ..Reply(404, answer)
    }
    set answer.lot = {"lotId": (rs.uid), "location": (rs.siteLocationId), "quantity": (+rs.quantity), "uom": (rs.quantityUom), "expirationDate": (rs.expirationDate)}
    quit ..Reply(200, answer)
}

/// POST /humidity/run[?replay=sample] — runs the humidity feed now (live Open-Meteo, or the saved
/// sample answer moved to today) and returns the result, the open humidity issues (one per very damp
/// forecast day, raised by the SCO KPI issue step) and the state of the feed's host in the SCO production.
ClassMethod RunHumidity() As %Status
{
    set replay = $get(%request.Data("replay", 1))
    if replay = "sample" set ^HolidayRush("weatherFile") = "/opt/holidayrush/data/weather/open-meteo-sample.json"
    try {
        set result = ##class(HolidayRush.Humidity.Feed).Run()
    } catch ex {
        set result = "failed: "_ex.DisplayString()
    }
    if replay = "sample" kill ^HolidayRush("weatherFile")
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
    quit ..Reply(200, {"result": (result), "openHumidityIssues": (issues), "service": (service)})
}

/// GET /dashboard — the warehouse dashboard numbers, read from the SCO Business KPIs.
ClassMethod Dashboard() As %Status
{
    set asOf = $get(%request.Data("asOf", 1), ..#SNAPSHOTDATE)
    set asOfH = $zdateh(asOf, 3, , , , , , , -1)
    if asOfH = -1 quit ..Reply(400, {"error": "asOf must be a date like 2026-12-11"})
    set cutoff = $zdate(asOfH + ..#MINDAYS, 3)_" 00:00:00"
    set out = {"asOf": (asOf), "kpis": {}}
    set out.kpis.expiringInventoryPct = ##class(HolidayRush.KpiReader).Value("ExpiringInventoryShare")
    set out.kpis.lateStoreOrders = ##class(HolidayRush.KpiReader).Value("LateSalesOrders")
    set out.kpis.revenueUsd = ##class(HolidayRush.KpiReader).Value("RevenueByProduct")
    set out.kpis.supplierOnTimePct = ##class(HolidayRush.KpiReader).Value("SupplierOnTimeDelivery")
    set out.kpis.veryDampHoursAhead = ##class(HolidayRush.KpiReader).Value("WarehouseDampHours")
    set out.revenueByProduct = ##class(HolidayRush.KpiReader).Read("RevenueByProduct", "product").values
    set out.supplierOnTime = ##class(HolidayRush.KpiReader).Read("SupplierOnTimeDelivery", "supplier").values
    set out.supplierLate = ##class(HolidayRush.KpiReader).Read("SupplierLateDeliveries", "supplier").values
    set out.lateOrdersByStore = ##class(HolidayRush.KpiReader).Read("LateSalesOrders", "store").values
    set out.expiringByCategory = ##class(HolidayRush.KpiReader).Read("ExpiringInventoryShare", "category").values

    // next good lot per item: the Next-Expiring Lot rule applied to every item in stock
    set lots = []
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT i.productId, %EXACT(p.name) AS name,"
        _" MIN(CASE WHEN i.expirationDate >= ? THEN i.expirationDate END) AS nextGood,"
        _" SUM(CASE WHEN i.expirationDate < ? THEN i.quantity ELSE 0 END) AS tooSoon"
        _" FROM SC_Data.ProductInventory i LEFT JOIN SC_Data.Product p ON p.uid = i.productId"
        _" WHERE i.quantity > 0 GROUP BY i.productId, %EXACT(p.name) ORDER BY i.productId", cutoff, cutoff)
    while rs.%Next() {
        do lots.%Push({"item": (rs.productId), "name": (rs.name), "nextGoodLotExpires": (rs.nextGood), "unitsTooSoonToShip": (+rs.tooSoon)})
    }
    set out.nextLots = lots
    set issues = []
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, description, severity FROM SC_Data.Issue WHERE status = 'open' AND issueCategory = 'Humidity' ORDER BY uid")
    while rs.%Next() { do issues.%Push({"uid": (rs.uid), "description": (rs.description), "severity": (rs.severity)}) }
    set out.humidityIssues = issues
    quit ..Reply(200, out)
}

/// GET /dashboard.html — one screen for Sam, drawn from GET /dashboard.
ClassMethod DashboardPage() As %Status
{
    set %response.ContentType = "text/html"
    set xdata = ##class(%Dictionary.CompiledXData).%OpenId(..%ClassName(1)_"||DashboardHtml")
    while 'xdata.Data.AtEnd { write xdata.Data.ReadLine(), ! }
    quit $$$OK
}

XData DashboardHtml [ MimeType = text/html ]
{
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>CrunchCo warehouse - Monday morning</title>
<style>
body{font-family:Segoe UI,Arial,sans-serif;margin:24px;background:#f6f7f9;color:#1d2433}
h1{font-size:22px;margin:0 0 16px}.tiles{display:flex;gap:12px;flex-wrap:wrap}
.tile{background:#fff;border-radius:8px;padding:14px 18px;min-width:170px;box-shadow:0 1px 3px rgba(0,0,0,.12)}
.tile b{display:block;font-size:28px;margin-top:4px}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(360px,1fr));gap:12px;margin-top:16px}
table{width:100%;border-collapse:collapse;font-size:13px}td,th{padding:4px 6px;border-bottom:1px solid #e3e6ea;text-align:left}
.card{background:#fff;border-radius:8px;padding:12px 16px;box-shadow:0 1px 3px rgba(0,0,0,.12)}.warn{color:#b42318}
</style></head><body>
<h1>CrunchCo Distribution Center <span id="asof"></span></h1>
<div class="tiles" id="tiles"></div>
<div class="grid">
<div class="card"><h3>Humidity alerts</h3><div id="humidity"></div></div>
<div class="card"><h3>Supplier on-time delivery</h3><table id="suppliers"></table></div>
<div class="card"><h3>Next good lot per item (ships 3+ weeks before expiry)</h3><table id="lots"></table></div>
<div class="card"><h3>Revenue by product</h3><table id="revenue"></table></div>
<div class="card"><h3>Late orders by store</h3><table id="stores"></table></div>
</div>
<script>
const fmt = n => typeof n === "number" ? n.toLocaleString("en-US") : (n || "-");
const rows = (id, head, data) => { document.getElementById(id).innerHTML = "<tr>" + head.map(h => "<th>" + h + "</th>").join("") + "</tr>" + data.map(r => "<tr>" + r.map(c => "<td>" + c + "</td>").join("") + "</tr>").join(""); };
fetch("dashboard").then(r => r.json()).then(d => {
  document.getElementById("asof").textContent = "- as of " + d.asOf;
  const k = d.kpis;
  const t = [["Expiring inventory", k.expiringInventoryPct + "%"], ["Late store orders", fmt(k.lateStoreOrders)], ["Revenue", "$" + fmt(k.revenueUsd)], ["Supplier on-time", k.supplierOnTimePct + "%"], ["Very damp hours ahead", fmt(k.veryDampHoursAhead)]];
  document.getElementById("tiles").innerHTML = t.map(x => "<div class='tile'>" + x[0] + "<b>" + x[1] + "</b></div>").join("");
  document.getElementById("humidity").innerHTML = d.humidityIssues.length ? d.humidityIssues.map(i => "<p class='warn'>" + i.description + "</p>").join("") : "<p>No damp air in the forecast.</p>";
  const late = Object.fromEntries(d.supplierLate.map(s => [s.label, s.value]));
  rows("suppliers", ["Supplier", "On time %", "Late deliveries", "Delivered"], d.supplierOnTime.sort((a, b) => a.value - b.value).map(s => [s.label, s.value, late[s.label], s.details.baseValue]));
  rows("lots", ["Item", "Next good lot expires", "Units too soon to ship"], d.nextLots.map(l => [l.item + " " + (l.name || ""), l.nextGoodLotExpires || "<span class='warn'>none</span>", fmt(l.unitsTooSoonToShip)]));
  rows("revenue", ["Product", "Revenue, $"], d.revenueByProduct.sort((a, b) => b.value - a.value).map(p => [p.label, fmt(p.value)]));
  rows("stores", ["Store", "Late orders"], d.lateOrdersByStore.sort((a, b) => b.value - a.value).map(s => [s.label, s.value]));
});
</script></body></html>
}

ClassMethod Reply(code As %Integer, body As %DynamicObject) As %Status
{
    set %response.Status = $case(code, 200: "200 OK", 400: "400 Bad Request", 404: "404 Not Found", : "500 Internal Server Error")
    write body.%ToJSON()
    quit $$$OK
}

}
