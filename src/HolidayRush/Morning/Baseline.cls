/// What Sam's page shows next to today's numbers: the three tiers of the contest snapshot of Friday 11 Dec (on Monday
/// 14 Dec, the default dataset), what changed over the weekend, whether this week's store orders still ship if every
/// shipment in transit comes a week later, and the data loaded. HolidayRush.Setup stores them when it loads the data
/// (a decision changes no data, so they hold until the next setup); GET /dashboard returns them.
Class HolidayRush.Morning.Baseline
{

/// Days every shipment in transit is moved for the safety margin of this week's store orders.
Parameter SAFETYDAYS = 7;

/// Before Monday is loaded: loads the contest snapshot of <var>dir</var>, counts it on its day with the default rules
/// of the screen and stores the count and the ids the weekend is compared by.
ClassMethod Snapshot(dir As %String)
{
    set loaded = ##class(HolidayRush.Data.Loader).LoadAll(dir)
    set asOf = ##class(HolidayRush.AsOf).#SNAPSHOTDATE
    set ^HolidayRush("snapshot") = ..Tiers(asOf)
    set ^HolidayRush("snapshotPastDue") = ..PastDueIds(asOf)
    set ^HolidayRush("snapshotIds") = ..Ids(asOf)
    write "Contest snapshot loaded and counted for Friday's numbers (asOf ", asOf, "): ", loaded, !
}

/// After the data of the app is loaded (<var>loaded</var>: the answer of the loader): stores it, the safety margin
/// of its day and, on Monday, what changed since the snapshot.
ClassMethod Today(loaded As %String)
{
    set ^HolidayRush("loaded") = loaded
    set ^HolidayRush("safety") = ..Safety(##class(HolidayRush.AsOf).Date())
    if $get(^HolidayRush("snapshotIds")) '= "" {
        set ^HolidayRush("weekend") = ..Weekend(^HolidayRush("snapshotIds"))
        kill ^HolidayRush("snapshotIds")
    }
    write "Baseline of Sam's page: safety ", ^HolidayRush("safety"), ", since the snapshot ", $get(^HolidayRush("weekend"), "-"), !
}

/// The numbers next to today's in GET /dashboard: "data" (files, records and rejected rows loaded), "snapshot" (the
/// three tiers of Friday 11 Dec and its safety margin, on Monday only), "weekend" (since the snapshot, Monday only,
/// with "receipts": what arrived, from the table WeekendReceipt), "safety" (this week's store orders short if every
/// shipment in transit comes SAFETYDAYS days later), "rules" (the rules of damp air: very damp from, the goods
/// sensitive to it).
ClassMethod Add(out As %DynamicObject)
{
    set loaded = {}.%FromJSON($get(^HolidayRush("loaded"), "{}"))
    set data = {"files": 0, "records": 0, "rejected": 0}
    set iter = loaded.%GetIterator()
    while iter.%GetNext(, .t) { set data.files = data.files + 1, data.records = data.records + t.loaded, data.rejected = data.rejected + t.rejected }
    set out.data = data
    // the rules of damp air the page shows as values
    set items = [], ids = ##class(HolidayRush.Morning.Decisions).#DAMPITEMS
    for i = 1:1:$length(ids, ",") {
        set id = $piece(ids, ",", i), rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT %EXACT(name) AS name FROM SC_Data.Product WHERE uid = ?", id)
        do items.%Push({"id": (id), "name": ($select(rs.%Next(): rs.name, 1: id))})
    }
    set out.rules = {"veryDampFrom": (##class(HolidayRush.Humidity.Feed).#THRESHOLD), "dampCategory": (##class(HolidayRush.Morning.Decisions).#DAMPCATEGORY), "dampItems": (items)}
    for key = "snapshot", "weekend", "safety" {
        set v = $get(^HolidayRush(key))
        if v = "" { do out.%Set(key, "", "null") } else { do out.%Set(key, {}.%FromJSON(v)) }
    }
    if $isobject(out.weekend) set out.weekend.receipts = {}.%FromJSON(..Receipts())
}

/// What arrived over the weekend, from the delivery records of the table WeekendReceipt (weekendReceipts.csv of
/// Monday, HolidayRush.Data.Loader), as JSON: deliveries, lots and units in all, and by supplier, with the most days
/// an arrival came after its committed day.
ClassMethod Receipts() As %String [ Language = python ]
{
import json, iris
name = {uid: n for uid, n in iris.sql.exec("SELECT uid, %EXACT(name) FROM SC_Data.Supplier")}
by, shipments = {}, set()
for supplier, shipment, quantity, days in iris.sql.exec(
        "SELECT supplierId, shipmentId, quantity, daysAfterCommitted FROM SC_Data.WeekendReceipt"):
    s = by.setdefault(supplier, {"shipments": set(), "lots": 0, "units": 0.0, "mostDaysLate": None})
    s["shipments"].add(shipment)
    s["lots"] += 1
    s["units"] += float(quantity or 0)
    s["mostDaysLate"] = int(days) if s["mostDaysLate"] is None else max(s["mostDaysLate"], int(days))
    shipments.add(shipment)
rows = [{"supplier": k, "name": name.get(k, k), "shipments": len(v["shipments"]), "lots": v["lots"],
         "units": round(v["units"]), "mostDaysLate": v["mostDaysLate"]} for k, v in sorted(by.items())]
return json.dumps({"shipments": len(shipments), "lots": sum(r["lots"] for r in rows),
                   "units": sum(r["units"] for r in rows), "bySupplier": rows})
}

/// The store orders past their ship date on Friday's snapshot (JSON list of ids; "" on the snapshot itself): the
/// analysis of the orders past due on Monday says whether they are the same.
ClassMethod FridayPastDue() As %String
{
    quit $get(^HolidayRush("snapshotPastDue"))
}

/// The ids of the store orders past their ship date on <var>asOf</var> (the count, default rules), as JSON.
ClassMethod PastDueIds(asOf As %String) As %String [ Language = python ]
{
import json, iris
c = json.loads(iris.cls("HolidayRush.Morning.UsableStock").Count(asOf))
return json.dumps(next((f["ids"] for f in c["findings"] if f["type"] == 4), []))
}

/// The three tiers of the count on <var>asOf</var> with the default rules, and the safety margin, as JSON.
ClassMethod Tiers(asOf As %String) As %String [ Language = python ]
{
import json, iris
c = json.loads(iris.cls("HolidayRush.Morning.UsableStock").Count(asOf))
plan = {k: v for k, v in c["plan"].items() if k != "byProduct"}
out = {"asOf": c["asOf"], "rules": c["rules"], "week": c["week"], "openOrders": c["openOrders"], "plan": plan,
       "stock": c["stock"], "safety": json.loads(iris.cls("HolidayRush.Morning.Baseline").Safety(asOf))}
return json.dumps(out)
}

/// This week's store orders that cannot be made if every shipment in transit comes SAFETYDAYS days later than the
/// count expects it (the default rules otherwise), as JSON: {"shiftDays", "weekShort"}.
ClassMethod Safety(asOf As %String) As %String [ Language = python ]
{
import json, iris
days = int(iris.cls("HolidayRush.Morning.Baseline")._GetParameter("SAFETYDAYS"))
shift = {}
for uid, status in iris.sql.exec("SELECT uid, status FROM SC_Data.SupplyShipment"):
    if str(status).upper() == "SHIPPED":
        shift[uid] = days
c = json.loads(iris.cls("HolidayRush.Morning.UsableStock").Count(asOf, "cautious", 1, "consume", 0, "", "", "", json.dumps(shift)))
return json.dumps({"shiftDays": days, "shipmentsMoved": len(shift), "weekShort": c["openOrders"]["short"]})
}

/// The ids the weekend is compared by, as JSON: shipments in transit, store orders, store shipments.
ClassMethod Ids(asOf As %String) As %String [ Language = python ]
{
import json, iris
transit = [uid for uid, status in iris.sql.exec("SELECT uid, status FROM SC_Data.SupplyShipment") if str(status).upper() == "SHIPPED"]
orders = [r[0] for r in iris.sql.exec("SELECT uid FROM SC_Data.SalesOrder")]
shipments = [r[0] for r in iris.sql.exec("SELECT uid FROM SC_Data.SalesShipment")]
return json.dumps({"asOf": asOf, "transit": transit, "orders": orders, "shipments": shipments})
}

/// What changed since the snapshot (<var>ids</var>: the answer of Ids on it), as JSON: shipments in transit then that
/// have arrived, store orders that are new, store orders with a new shipment.
ClassMethod Weekend(ids As %String) As %String [ Language = python ]
{
import json, iris
f = json.loads(ids)
transit, orders, shipments = set(f["transit"]), set(f["orders"]), set(f["shipments"])
status = {uid: str(s).upper() for uid, s in iris.sql.exec("SELECT uid, status FROM SC_Data.SupplyShipment")}
arrived = sum(1 for uid in transit if status.get(uid, "SHIPPED") != "SHIPPED")
new = sum(1 for r in iris.sql.exec("SELECT uid FROM SC_Data.SalesOrder") if r[0] not in orders)
shipped = {o for s, o in iris.sql.exec("SELECT salesShipmentId, salesOrderId FROM SC_Data.SalesShipmentLine") if s not in shipments}
return json.dumps({"since": f["asOf"], "shipmentsArrived": arrived, "newStoreOrders": new, "ordersShipped": len(shipped)})
}

}
