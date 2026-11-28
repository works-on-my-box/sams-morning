/// Humidity Alerts: pulls hourly relative humidity for the warehouse from a weather source,
/// rebuilds HumidityCube, reads the WarehouseDampHours KPI and opens (or refreshes) an SCO issue
/// when damp air is forecast.
/// Weather source: Open-Meteo forecast API (no key; https://open-meteo.com, CC BY 4.0).
/// Offline: set ^HolidayRush("weatherFile") to a saved Open-Meteo JSON answer to replay it.
/// Usage: write ##class(HolidayRush.Humidity.Feed).Run()
Class HolidayRush.Humidity.Feed
{

Parameter LOCATION = "LOC-WARE-001";

/// Relative humidity, percent, at which an hour counts as very damp (must match the cube band).
Parameter THRESHOLD = 90;

ClassMethod Run(locationId As %String = {..#LOCATION}) As %String
{
    set coords = ""
    &sql(SELECT coordinates INTO :coords FROM SC_Data.Location WHERE uid = :locationId)
    if SQLCODE '= 0 quit "location "_locationId_" not found"
    set loaded = ..Fetch(locationId, coords, $get(^HolidayRush("weatherFile")))
    set sc = ##class(%DeepSee.Utils).%BuildCube("HumidityCube", 0, 0)
    quit loaded_"; "_..Evaluate(locationId)
}

/// Replaces the readings of the location with the last day and the next 3 days, hourly.
ClassMethod Fetch(locationId As %String, coordinates As %String, replayFile As %String = "") As %String [ Language = python ]
{
import json, urllib.request, datetime, iris
lat, lon = [c.strip() for c in coordinates.split(",")]
if replayFile:
    data = json.load(open(replayFile))
    source = "sample"
else:
    url = ("https://api.open-meteo.com/v1/forecast?latitude={}&longitude={}"
           "&hourly=relative_humidity_2m&past_days=1&forecast_days=3&timezone=auto").format(lat, lon)
    with urllib.request.urlopen(url, timeout=20) as r:
        data = json.load(r)
    source = "open-meteo"
offset = datetime.timedelta(seconds=data.get("utc_offset_seconds", 0))
now = datetime.datetime.utcnow() + offset
now_local = now.strftime("%Y-%m-%dT%H:00")
times = data["hourly"]["time"]
if replayFile:
    # a saved answer starts one day before the day it was fetched; move it to today
    shift = now.date() - (datetime.date.fromisoformat(times[0][:10]) + datetime.timedelta(days=1))
    times = [(datetime.datetime.fromisoformat(t) + shift).strftime("%Y-%m-%dT%H:%M") for t in times]
try:
    iris.sql.exec("DELETE FROM HolidayRush_Data.HumidityReading WHERE locationId = ?", locationId)
except Exception:
    pass  # nothing to delete
stmt = iris.sql.prepare("INSERT INTO HolidayRush_Data.HumidityReading (locationId, readingTime, relativeHumidity, kind, source) VALUES (?,?,?,?,?)")
n = 0
for t, rh in zip(times, data["hourly"]["relative_humidity_2m"]):
    if rh is None:
        continue
    kind = "forecast" if t > now_local else "observed"
    stmt.execute(locationId, t.replace("T", " ") + ":00", int(rh), kind, source)
    n += 1
return "{} readings from {}".format(n, source)
}

/// Reads the KPI; when very damp hours are forecast, opens or refreshes one issue per location and day.
ClassMethod Evaluate(locationId As %String) As %String
{
    new %request, %response
    set %request = ##class(%CSP.Request).%New()
    set %response = ##class(%CSP.Response).%New()
    // outside a REST request the SCO KPI API writes a dump of %request to the current device
    set io = $io
    open "/dev/null":"W":1
    use "/dev/null"
    try {
        set kpi = ##class(SC.Core.API.KPI.KpiApiImpl).GetKpiValue("WarehouseDampHours")
    } catch ex {}
    use io
    close "/dev/null"
    if $data(ex), $isobject(ex) throw ex
    set hours = +kpi.values.%Get(0).value
    if hours = 0 quit "KPI WarehouseDampHours = 0, no issue"

    // the first very damp forecast hour and the peak, for the issue text
    set first = "", peak = 0, peakTime = ""
    &sql(SELECT TOP 1 readingTime INTO :first FROM HolidayRush_Data.HumidityReading
         WHERE locationId = :locationId AND kind = 'forecast' AND relativeHumidity >= 90 ORDER BY readingTime)
    &sql(SELECT TOP 1 relativeHumidity, readingTime INTO :peak, :peakTime FROM HolidayRush_Data.HumidityReading
         WHERE locationId = :locationId AND kind = 'forecast' ORDER BY relativeHumidity DESC, readingTime)
    set day = $piece(first, " ")
    set uid = "HUMIDITY-"_locationId_"-"_day
    // SC.Data.Issue.description holds 128 characters; the details go to issueData
    set text = $extract("Damp air: "_hours_" h at "_..#THRESHOLD_"%+ humidity from "_$extract(first, 1, 16)_", peak "_peak_"%. Move soft goods away from drafty zones.", 1, 128)

    set id = ""
    &sql(SELECT ID INTO :id FROM SC_Data.Issue WHERE uid = :uid)
    set issue = $select(id '= "": ##class(SC.Data.Issue).%OpenId(id), 1: ##class(SC.Data.Issue).%New())
    set issue.uid = uid
    set issue.description = text
    set issue.issueCategory = "Humidity"
    set issue.impactedObjectType = "Location"
    set issue.impactedObjectId = locationId
    set issue.triggerType = "KPI"
    set issue.triggerObjectId = "WarehouseDampHours"
    set issue.source = "HolidayRush"
    set issue.severity = $select(hours >= 6: 1, 1: 2)
    set issue.issueData = {"veryDampHours": (hours), "firstHour": (first), "peakHumidity": (peak), "peakTime": (peakTime), "advice": "Move cookies and gingerbread away from the dock doors and check them before packing."}.%ToJSON()
    set sc = issue.%Save()
    quit "KPI WarehouseDampHours = "_hours_"; issue "_uid_" "_$select($$$ISERR(sc): $system.Status.GetErrorText(sc), id '= "": "refreshed", 1: "opened")
}

}
