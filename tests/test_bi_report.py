"""The Power BI report: the three SQL views it reads (schema HolidayRush_BI) and the user report it signs in as.

Read as Power BI reads them: SQL over the superserver (port 1972 of the container sco, namespace SC) under the user
report, with the DB-API of the InterSystems Python package that ships in the SCO image
(/usr/irissys/dev/python/intersystems_irispython-*.whl, unpacked for this run).
Expected numbers:
- delivered, on time and late of each supplier: the SCO KPIs on Sam's page, supplierOnTime and supplierLate of
  GET /api/holidayrush/dashboard (the totals: kpis.supplierOnTime);
- shipments in transit and those past their committed delivery date on asOf, the days late of every late or overdue
  shipment, the order of "who to call first" and the supplier of each "order now" decision: from the CSV files of the
  dataset the app loaded (supplyShipments.csv, suppliers.csv, supplyShipmentLines.csv);
- the state of each "order now" decision: GET /api/holidayrush/morning/decisions.
The user report reads the three views and nothing else.
"""
import glob
import os
import sys
import time
import zipfile
from collections import Counter, defaultdict
from datetime import datetime
from decimal import Decimal, ROUND_HALF_UP

VIEWS = ("SupplierCalls", "LateShipments", "SupplierDecisions")
USER = ("report", os.environ.get("REPORT_PASSWORD", "holidayrush"))
# the container of the app on the compose network (./test.sh: SCO_HOST); "sco" in this container is the container itself
HOST = os.environ.get("SCO_HOST") or "sco"


def connect(user, password):
    if "/tmp/irispy" not in sys.path:
        zipfile.ZipFile(glob.glob("/usr/irissys/dev/python/intersystems_irispython-*.whl")[0]).extractall("/tmp/irispy")
        sys.path.insert(0, "/tmp/irispy")
    import iris
    # right after ./setup.sh the superserver can leave the first connection unanswered: up to 3 tries, 5 s apart, on a
    # connection error only (any other error, and every check, fails at once)
    for attempt in range(3):
        try:
            return iris.connect(HOST, 1972, "SC", user, password)
        except Exception as e:
            if attempt == 2 or not ("COMMUNICATION LINK" in str(e) or "timed out" in str(e).lower()):
                raise
            time.sleep(5)


def rows(cur, sql):
    cur.execute(sql)
    names = [d[0] for d in cur.description]
    return [dict(zip(names, r)) for r in cur.fetchall()]


def ts(v):
    return datetime.fromisoformat(v if len(v) > 10 else v + " 00:00:00")


def days(a, b):
    return Decimal((b - a).total_seconds() / 86400).quantize(Decimal("0.1"), ROUND_HALF_UP)


def run(t):
    as_of = datetime.fromisoformat(t.as_of)
    name = {r["ID"]: r["Name"] for r in t.csv("suppliers.csv")}
    ships = t.csv("supplyShipments.csv")

    # --- expected from the CSV files: in transit, overdue on asOf, late deliveries (SCO rule: above 8 hours)
    in_transit, overdue, late = Counter(), Counter(), Counter()
    late_rows = {}
    for s in ships:
        sup, promised = name[s["SupplierId"]], ts(s["CommittedDeliveryDate"])
        if not s["DeliveryDate"]:
            in_transit[sup] += 1
            if promised < as_of:
                overdue[sup] += 1
                late_rows[s["ID"]] = (sup, "In transit, overdue", days(promised, as_of))
        elif (ts(s["DeliveryDate"]) - promised).total_seconds() > 8 * 3600:
            late[sup] += 1
            late_rows[s["ID"]] = (sup, "Arrived late", days(promised, ts(s["DeliveryDate"])))
    order = sorted(name.values(), key=lambda n: (-overdue[n], -late[n], n))
    lines = defaultdict(Counter)
    sup_of = {s["ID"]: s["SupplierId"] for s in ships}
    for l in t.csv("supplyShipmentLines.csv"):
        lines[l["ProductId"]][sup_of[l["ShipmentId"]]] += 1

    # --- the views under the user report
    started = time.time()
    conn = connect(*USER)
    try:
        cur = conn.cursor()
        calls = {r["Supplier"]: r for r in rows(cur, "SELECT * FROM HolidayRush_BI.SupplierCalls")}
        shipments = rows(cur, "SELECT * FROM HolidayRush_BI.LateShipments")
        decisions = rows(cur, "SELECT * FROM HolidayRush_BI.SupplierDecisions")
        t.timing("Power BI report: the three views read by the user report", time.time() - started, 5)
        refused = {}
        for sql in ("SELECT COUNT(*) FROM SC_Data.SupplyShipment", "SELECT COUNT(*) FROM SC_Data.MorningDecision",
                    "SELECT HolidayRush_BI.AsOf()", "DELETE FROM HolidayRush_BI.LateShipments",
                    "UPDATE HolidayRush_BI.SupplierCalls SET Supplier = 'x'"):
            try:
                cur.execute(sql)
                refused[sql] = "allowed"
            except Exception as e:
                # a read: refused for the privilege (SQLCODE -99); a write into a view: any SQL error
                refused[sql] = "refused" if "SQLCODE: <-99>" in str(e) or not sql.startswith("SELECT") else str(e)[:120]
    finally:
        conn.close()

    # --- SupplierCalls = the SCO KPIs of Sam's page; in transit and overdue = the CSV files; the order
    d = t.get("/api/holidayrush/dashboard")
    late_of = {s["label"]: s["value"] for s in d["supplierLate"]}
    t.check_map("Power BI report: delivered, on time and late of each supplier = KPIs SupplierOnTimeDelivery, SupplierLateDeliveries",
                {s["label"]: (s["whole"], s["part"], late_of[s["label"]]) for s in d["supplierOnTime"]},
                {n: (r["Delivered"], r["OnTime"], r["Late"]) for n, r in calls.items()})
    k = d["kpis"]["supplierOnTime"]
    t.check("Power BI report: all suppliers = Sam's page (on time, delivered, late)", (k["onTime"], k["delivered"], k["late"]),
            tuple(sum(r[c] for r in calls.values()) for c in ("OnTime", "Delivered", "Late")))
    t.check_map("Power BI report: shipments in transit and overdue on asOf of each supplier",
                {n: (in_transit[n], overdue[n]) for n in name.values()}, {n: (r["InTransit"], r["OverdueInTransit"]) for n, r in calls.items()})
    t.check("Power BI report: who to call first (most overdue in transit, then most late, then by name)",
            order, [n for n, _ in sorted(calls.items(), key=lambda kv: kv[1]["CallOrder"])])

    # --- LateShipments: every late delivery and every overdue shipment in transit, with its days late
    t.check_map("Power BI report: late and overdue shipments (supplier, state, days late)", late_rows,
                {r["Shipment"]: (r["Supplier"], r["State"], Decimal(str(r["DaysLate"]))) for r in shipments})

    # --- SupplierDecisions: the "order now" decisions of Sam's page, their supplier and state
    status, page = t.call("/api/holidayrush/morning/decisions")
    state = {"open": "Waiting for Sam", "closed": "Closed in SCO"}
    expected = {}
    for r in page["decisions"] if status == 200 else []:
        if r["type"] == 1:
            top = sorted(lines[r["id"]].items(), key=lambda kv: (-kv[1], kv[0]))[0][0]
            expected[r["decision"]] = (name[top], r["deadline"], r["baskets"],
                                       "Decided by " + r["decided"]["user"] if r["state"] == "decided" else state.get(r["state"], r["state"]))
    t.check("Power BI report: Sam's page has an \"order now\" decision", True, len(expected) > 0)
    t.check_map("Power BI report: Sam's decisions that wait for a supplier (supplier, decide by, baskets, state)", expected,
                {r["Decision"]: (r["Supplier"], str(r["DecideBy"]), r["Baskets"], r["State"]) for r in decisions})

    # --- the user report: the views only
    t.check_map("Power BI report: the user report gets nothing but the three views", {q: "refused" for q in refused}, refused)
    t.check("Power BI report: the user report on Sam's page API: refused", True, t.call("/api/holidayrush/dashboard", auth=USER)[0] in (401, 403))
