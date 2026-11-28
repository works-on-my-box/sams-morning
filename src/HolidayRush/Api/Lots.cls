/// Next-Expiring Lot API (web application /api/holidayrush, namespace SC).
/// GET /lots/next?item=PART003[&amp;asOf=2026-12-11][&amp;minDays=21][&amp;location=LOC-WARE-001]
/// returns the in-stock lot of the item that expires next, skipping lots that are already
/// expired or expire within <var>minDays</var> days of <var>asOf</var> (too soon to ship).
/// <var>asOf</var> defaults to the dataset snapshot date, Friday 2026-12-11.
Class HolidayRush.Api.Lots Extends %CSP.REST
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
</Routes>
}

ClassMethod NextLot() As %Status
{
    set item = $get(%request.Data("item", 1))
    if item = "" quit ..Reply(400, {"error": "item is required, e.g. /lots/next?item=PART003"})
    set asOf = $get(%request.Data("asOf", 1), ..#SNAPSHOTDATE)
    set minDays = $get(%request.Data("minDays", 1), ..#MINDAYS)
    set location = $get(%request.Data("location", 1))
    set asOfH = $zdateh(asOf, 3, , , , , , , -1)
    if asOfH = -1 quit ..Reply(400, {"error": "asOf must be a date like 2026-12-11"})
    set cutoff = $zdate(asOfH + minDays, 3)_" 00:00:00"

    set sql = "SELECT uid, productId, siteLocationId, quantity, quantityUom, expirationDate"
        _" FROM SC_Data.ProductInventory WHERE productId = ? AND quantity > 0"
        _" AND expirationDate >= ?"_$select(location '= "": " AND siteLocationId = ?", 1: "")
        _" ORDER BY expirationDate, uid"
    set rs = $select(location '= "": ##class(%SQL.Statement).%ExecDirect(, sql, item, cutoff, location),
        1: ##class(%SQL.Statement).%ExecDirect(, sql, item, cutoff))
    if rs.%SQLCODE < 0 quit ..Reply(500, {"error": (rs.%Message)})

    // how many in-stock lots were skipped as expired or expiring too soon
    set skipSql = "SELECT COUNT(*) FROM SC_Data.ProductInventory WHERE productId = ? AND quantity > 0 AND expirationDate < ?"
        _$select(location '= "": " AND siteLocationId = ?", 1: "")
    set cnt = $select(location '= "": ##class(%SQL.Statement).%ExecDirect(, skipSql, item, cutoff, location),
        1: ##class(%SQL.Statement).%ExecDirect(, skipSql, item, cutoff))
    do cnt.%Next()

    set answer = {"item": (item), "asOf": (asOf), "minDays": (+minDays), "shipByCutoff": ($piece(cutoff, " ")), "skippedLots": (+cnt.%GetData(1))}
    if 'rs.%Next() {
        set answer.lot = ""
        set answer.message = "No in-stock lot of this item expires on or after the cutoff"
        quit ..Reply(404, answer)
    }
    set answer.lot = {"lotId": (rs.uid), "location": (rs.siteLocationId), "quantity": (+rs.quantity), "uom": (rs.quantityUom), "expirationDate": (rs.expirationDate)}
    quit ..Reply(200, answer)
}

/// POST /humidity/run[?replay=sample] — runs the humidity feed now (live Open-Meteo, or the saved
/// sample answer moved to today) and returns the result with the open humidity issues.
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
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, description, severity, status FROM SC_Data.Issue WHERE issueCategory = 'Humidity' AND status = 'open' ORDER BY uid")
    while rs.%Next() {
        do issues.%Push({"uid": (rs.uid), "description": (rs.description), "severity": (rs.severity), "status": (rs.status)})
    }
    quit ..Reply(200, {"result": (result), "openHumidityIssues": (issues)})
}

ClassMethod Reply(code As %Integer, body As %DynamicObject) As %Status
{
    set %response.Status = $case(code, 200: "200 OK", 400: "400 Bad Request", 404: "404 Not Found", : "500 Internal Server Error")
    write body.%ToJSON()
    quit $$$OK
}

}
