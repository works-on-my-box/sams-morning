"""The new table of Monday in the app: weekendReceipts.csv of dataset-monday/ (tools/weekend_replay.py: one delivery
record per supply shipment line that arrived over the weekend, with the stock lot it became) is loaded into the custom
object WeekendReceipt of the SCO data model, and Sam's page uses it: GET /api/holidayrush/dashboard, "weekend",
"receipts" (what arrived, by supplier, under "Since Friday's snapshot"), counted from the table.
- GET /api/SC/scdata/v1/weekendreceipts, the SCO data API of the custom object, answers the records of the CSV file;
- "receipts" equals the same numbers recomputed here from the CSV file by separate code, and its deliveries are the
  shipments the weekend counted as arrived;
- Sam reads the same through the API of his page;
- the decisions on lots that will not ship (type 3, ship-by day this week or later) say in their analysis how many of
  their lots came on the weekend's deliveries and from which suppliers, recomputed here from the lots of the count
  and the LotId of the CSV file;
- on the contest snapshot (DATASET=snapshot) there is no such file: the table is empty, the dashboard has no weekend and
  the analyses say nothing about the weekend's deliveries;
- an install over an earlier version gets the table too: the setup fetches and builds the data when the Monday folder
  lacks a file of tools/dataset-monday.sha256 (HolidayRush.Setup.MondayMissing, asked over the superserver), as the
  folder of 1.0.0 lacks weekendReceipts.csv; dataset/ of the app, the 17 files without it, stands for that folder.
"""
import os
import re
import sys
import time
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_bi_report import connect  # noqa: E402
from test_morning_decisions import lot_rows  # noqa: E402
from test_morning_numbers import DATA, compute, sam_login  # noqa: E402

NAME = "weekend receipts: "
FILE = "weekendReceipts.csv"
WONT_SHIP = ("3-boundaryThisWeek", "3-boundaryLater")
CAME = re.compile(r"(?:None of these [\d,]+ lots|[\d,]+ of these [\d,]+ lots) came on the weekend's deliveries(?:, from .*?\))?\.")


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


def came_sentence(t, rows, row):
    """The sentence of a type 3 row on the lots that came on the weekend's deliveries, from the CSV files (None
    without delivery records)."""
    if not rows:
        return None
    supplier = {r["LotId"]: r["SupplierId"] for r in rows}
    name = {r["ID"]: r["Name"] for r in t.csv("suppliers.csv")}
    by = Counter(supplier[i] for i in row["ids"] if i in supplier)
    if not by:
        return "None of these {:,} lots came on the weekend's deliveries.".format(row["lots"])
    parts = ["{} ({})".format(name[s], k) for s, k in sorted(by.items(), key=lambda x: (-x[1], x[0]))]
    return "{:,} of these {:,} lots came on the weekend's deliveries, from {}.".format(
        sum(by.values()), row["lots"], parts[0] if len(parts) == 1 else ", ".join(parts[:-1]) + " and " + parts[-1])


def analyses(t, keys):
    """The analysis of each decision of keys on GET /morning/decisions; waits up to 60 s for every analysis."""
    for _ in range(60):
        rows = {d["decision"]: d for d in t.get("/api/holidayrush/morning/decisions").get("decisions", [])}
        got = {k: (rows.get(k) or {}).get("analysis") or {} for k in keys}
        if all(a.get("impact") for a in got.values()):
            break
        time.sleep(1)
    return got


def upgrade(t):
    """When the setup fetches and builds the data: HolidayRush.Setup.MondayMissing on the app's own folder (whole), on
    dataset/ (the 17 files of the snapshot, as the Monday folder of 1.0.0, without weekendReceipts.csv) and on no folder."""
    conn = connect("superuser", "SYS")
    try:
        import iris
        server = iris.createIRIS(conn)
        root = server.get("HolidayRush", "root")
        missing = lambda *folder: server.classMethodValue("HolidayRush.Setup", "MondayMissing", root, *folder)
        t.check(NAME + "upgrade: the Monday folder of the app has every file of tools/dataset-monday.sha256, the setup "
                "uses it as it is", 0, missing())
        t.check(NAME + "upgrade: a Monday folder without " + FILE + " (as 1.0.0 left it; dataset/ here): the setup fetches "
                "and builds the data", (False, 1), (os.path.exists(os.path.join(DATA, "dataset", FILE)), missing("dataset")))
        t.check(NAME + "upgrade: no Monday folder (the first IPM install): the setup fetches and builds the data", 1,
                missing("no-such-folder"))
    finally:
        conn.close()


def run(t):
    upgrade(t)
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

    # the decisions on lots that will not ship: how many of their lots came on the weekend's deliveries, from whom
    rows3 = {k: v for k, v in lot_rows(compute(t.csv, as_of=t.as_of), t.as_of).items() if k in WONT_SHIP}
    got = analyses(t, rows3)
    t.check_map(NAME + "type 3, lots that will not ship: the lots that came on the weekend's deliveries, by supplier (by LotId)",
                {k: came_sentence(t, rows, row) for k, row in rows3.items()},
                {k: (CAME.search(a.get("impact") or "") or [None])[0] for k, a in got.items()})
    if rows:
        t.check(NAME + "Monday: lots that will not ship that came on the weekend's deliveries, of all that will not ship",
                (63, 96), (sum(1 for row in rows3.values() for i in row["ids"] if i in {r["LotId"] for r in rows}),
                           sum(row["lots"] for row in rows3.values())))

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
