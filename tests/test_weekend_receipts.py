"""The new table of Monday in the app: weekendReceipts.csv of dataset-monday/ (tools/weekend_replay.py: one delivery
record per supply shipment line that arrived over the weekend, with the stock lot it became) is loaded into the custom
object WeekendReceipt of the SCO data model, and Sam's page uses it: GET /api/holidayrush/dashboard, "weekend",
"receipts" (what arrived, by supplier, under "Since Friday's snapshot"), counted from the table.
- GET /api/SC/scdata/v1/weekendreceipts, the SCO data API of the custom object, answers the records of the CSV file;
- "receipts" equals the same numbers recomputed here from the CSV file by separate code, and its deliveries are the
  shipments the weekend counted as arrived;
- Sam reads the same through the API of his page;
- on the contest snapshot (DATASET=snapshot) there is no such file: the table is empty and the dashboard has no weekend.
"""
import os
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_morning_numbers import DATA, sam_login  # noqa: E402

NAME = "weekend receipts: "
FILE = "weekendReceipts.csv"


def expected(t):
    """The records of weekendReceipts.csv of the dataset the app loaded ([] on the snapshot, which has no such file),
    and the section "receipts" recomputed from them: deliveries, lots, units, and by supplier with the most days an
    arrival came after its committed day."""
    rows = t.csv(FILE) if os.path.exists(os.path.join(DATA, t.loaded()[0], FILE)) else []
    name = {r["ID"]: r["Name"] for r in t.csv("suppliers.csv")}
    by = defaultdict(list)
    for r in rows:
        by[r["SupplierId"]].append(r)
    suppliers = [{"supplier": k, "name": name.get(k, k), "shipments": len({r["ShipmentId"] for r in v}), "lots": len(v),
                  "units": round(sum(float(r["Quantity"]) for r in v)),
                  "mostDaysLate": max(int(r["DaysAfterCommitted"]) for r in v)} for k, v in sorted(by.items())]
    return rows, {"shipments": len({r["ShipmentId"] for r in rows}), "lots": len(rows),
                  "units": round(sum(float(r["Quantity"]) for r in rows)), "bySupplier": suppliers}


def record(shipment, line, supplier, item, quantity, unit, days, lot):
    return shipment, line, supplier, item, float(quantity), unit, int(days), lot


def run(t):
    rows, receipts = expected(t)
    status, got = t.call("/api/SC/scdata/v1/weekendreceipts")
    got = got if isinstance(got, list) else []
    t.check(NAME + "GET /api/SC/scdata/v1/weekendreceipts: one record per line of " + FILE, (200, len(rows)), (status, len(got)))
    t.check_map(NAME + "the records of the SCO data API are those of " + FILE
                + " (shipment, line, supplier, item, quantity, unit, days after the committed day, lot)",
                {r["ID"]: record(r["ShipmentId"], r["ShipmentLineId"], r["SupplierId"], r["ProductId"], r["Quantity"], r["UoM"],
                                 r["DaysAfterCommitted"], r["LotId"]) for r in rows},
                {g.get("uid"): record(g.get("shipmentId"), g.get("shipmentLineId"), g.get("supplierId"), g.get("productId"),
                                      g.get("quantity") or 0, g.get("unitOfMeasure"), g.get("daysAfterCommitted") or 0, g.get("lotId"))
                 for g in got})
    t.check_map(NAME + "the days of the records: committed, arrival, expiration of the lot",
                {r["ID"]: (r["CommittedDate"][:10], r["ArrivalDate"][:10], r["ExpirationDate"][:10]) for r in rows},
                {g.get("uid"): tuple(str(g.get(k) or "")[:10] for k in ("committedDate", "arrivalDate", "expirationDate")) for g in got})

    dash = t.get("/api/holidayrush/dashboard")
    if not rows:
        t.check(NAME + "no " + FILE + " in the dataset loaded: no weekend on the dashboard", None, dash.get("weekend"))
        return
    weekend = dash.get("weekend") or {}
    t.check(NAME + "dashboard, weekend, receipts: recomputed from " + FILE, receipts, weekend.get("receipts"))
    t.check(NAME + "Monday: 92 records, 49 deliveries, 25,373 units", (92, 49, 25373),
            (receipts["lots"], receipts["shipments"], receipts["units"]))
    t.check(NAME + "its deliveries are the shipments the weekend counted as arrived", weekend.get("shipmentsArrived"),
            (weekend.get("receipts") or {}).get("shipments"))
    status, sam = t.call("/api/holidayrush/dashboard", auth=sam_login(t))
    t.check(NAME + "Sam's login: the same receipts", (200, receipts),
            (status, ((sam if isinstance(sam, dict) else {}).get("weekend") or {}).get("receipts")))
