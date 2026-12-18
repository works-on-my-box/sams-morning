"""Checks of the weekend replay (tools/weekend_replay.py) and of the count of tests/monday_numbers.py, from the
CSV files only (no app needed): python3 tests/check_weekend_replay.py [DATASET_DIR]

- the replay gives the same 17 files and weekendReceipts.csv on every run, and they are the files of dataset-monday/;
- each of its five rules, recomputed here from the snapshot by separate code;
- weekendReceipts.csv, the new table: one record per arrived shipment line, each matching its shipment line and the
  stock lot it became in productInventory.csv (92 records, 49 deliveries, 25,373 units);
- the count of monday_numbers.py gives the numbers of tests/test_morning_numbers.py on both datasets;
- the honesty check of the screen: the top decision is the same (type and object) on Friday and on Monday; the
  orders past due on Monday are those of Friday; the top decision of Monday is due by the Sunday of the screen's
  week, on the last day an order loses no basket; Monday has no finding Friday does not have;
- the four numbers of each "order now" option add up to the baskets of its finding.
Prints "ok: <name>" or "FAIL: <name>: ..." per check; exit code 0 only when all are ok.
"""
import csv
import io
import os
import sys
import uuid
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta
from fractions import Fraction

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "tools"))
import monday_numbers  # noqa: E402
import test_morning_numbers  # noqa: E402
import weekend_replay  # noqa: E402

SNAPSHOT, LAST = date(2026, 12, 11), date(2026, 12, 13)


class Checks:
    def __init__(self):
        self.ok = self.failed = 0

    def check(self, name, expected, got):
        if expected == got:
            self.ok += 1
            print("ok: " + name)
        else:
            self.failed += 1
            print("FAIL: {}: expected {!r}, got {!r}".format(name, expected, got))


def d(s):
    return date.fromisoformat(s[:10])


def rows_of(table):
    return list(csv.DictReader(io.StringIO(table.text().decode("utf-8"), newline="")))


def run(c, folder):
    snap = test_morning_numbers.read_dataset(folder)
    tables, summary = weekend_replay.replay(folder)
    again, _ = weekend_replay.replay(folder)
    c.check("replay: the same 17 files and weekendReceipts.csv on a second run", {n: t.text() for n, t in tables.items()},
            {n: t.text() for n, t in again.items()})
    c.check("replay: its files are the 17 of the snapshot and weekendReceipts.csv", sorted(weekend_replay.FILES + ["weekendReceipts.csv"]),
            sorted(tables))
    if os.path.abspath(folder) == os.path.abspath(os.path.join(test_morning_numbers.DATA, "dataset")):
        files = {}
        for n in weekend_replay.FILES + ["weekendReceipts.csv"]:
            with open(os.path.join(test_morning_numbers.DATA, "dataset-monday", n), "rb") as f:
                files[n] = f.read()
        c.check("replay: dataset-monday/ is the replay of dataset/, byte for byte, weekendReceipts.csv too (files that differ)",
                [], [n for n in files if tables[n].text() != files[n]])
    out = {n: rows_of(t) for n, t in tables.items()}
    c.check("replay: 17 files with the headers of the snapshot", {n: list(snap(n)[0].keys()) for n in weekend_replay.FILES},
            {n: list(out[n][0].keys()) for n in weekend_replay.FILES})

    # ---- rule 5: what the other rules do not touch stays as it was
    touched = {"productInventory.csv", "salesOrderLines.csv", "salesOrders.csv", "salesShipmentLines.csv",
               "salesShipments.csv", "supplyShipments.csv"}
    for n in weekend_replay.FILES:
        if n not in touched:
            with open(os.path.join(folder, n), "rb") as f:
                c.check("rule 5: {} unchanged, byte for byte".format(n), f.read(), tables[n].text())
    for n in ("salesOrderLines.csv", "salesShipmentLines.csv", "salesShipments.csv"):
        c.check("rule 5: {}: the rows of the snapshot unchanged, new rows after them".format(n), snap(n), out[n][:len(snap(n))])

    # ---- rule 2: shipments in transit
    delays = defaultdict(list)
    for s in snap("supplyShipments.csv"):
        if s["DeliveryDate"]:
            delays[s["SupplierId"]].append((d(s["DeliveryDate"]) - d(s["CommittedDeliveryDate"])).days)
    cautious = {k: max(0, sorted(v)[-(-4 * len(v) // 5) - 1]) for k, v in delays.items()}
    c.check("rule 2: cautious delay of the suppliers (80th percentile): 2 days, SUP-0003 1 day",
            {k: 1 if k == "SUP-0003" else 2 for k in cautious}, cautious)
    latest = max((d(s["DeliveryDate"]) - d(s["ETA"])).days for s in snap("supplyShipments.csv") if s["DeliveryDate"])
    c.check("rule 2: the latest delivery of the snapshot against its ETA: 6 days", 6, latest)
    before = {s["ID"]: s for s in snap("supplyShipments.csv")}
    after = {s["ID"]: s for s in out["supplyShipments.csv"]}
    want, kept = {}, Counter()
    for sid, s in before.items():
        if s["Status"] != "Shipped":
            continue
        eta = d(s["ETA"])
        if eta <= SNAPSHOT - timedelta(days=6):
            kept["later than any delivery"] += 1
        elif eta > SNAPSHOT:
            kept["ETA 12 Dec or later"] += 1
        else:
            want[sid] = max(SNAPSHOT, eta + timedelta(days=cautious[s["SupplierId"]]))
    c.check("rule 2: 49 arrive, 7 later than any delivery and 54 with ETA 12 Dec or later stay in transit",
            (49, {"later than any delivery": 7, "ETA 12 Dec or later": 54}), (len(want), dict(kept)))
    arrived = {sid: d(s["DeliveryDate"]) for sid, s in after.items() if s["Status"] == "Delivered" and before[sid]["Status"] == "Shipped"}
    c.check("rule 2: the arrival day of each shipment: ETA + cautious delay, not before 11 Dec", want, arrived)
    c.check("rule 2: no arrival after 13 Dec", True, all(x <= LAST for x in arrived.values()))
    changed = {k for sid in arrived for k in after[sid] if after[sid][k] != before[sid][k]}
    c.check("rule 2: an arrived shipment changes only status, delivery date, transport mode, position",
            {"Status", "DeliveryDate", "TransportMode", "LatestCoordinate"}, changed)
    c.check("rule 2: the shipments that stay in transit are unchanged", True,
            all(after[sid] == s for sid, s in before.items() if sid not in arrived))

    # ---- rule 3: arrived lines become lots
    freshest = {}
    for r in snap("productInventory.csv"):
        if float(r["Quantity"]) > 0:
            freshest[r["ProductId"]] = max(freshest.get(r["ProductId"], ""), r["ExpirationDate"])
    arriving = defaultdict(list)  # day -> (lot id, item, quantity, expiration)
    for r in snap("supplyShipmentLines.csv"):
        if r["ShipmentId"] in arrived:
            day = arrived[r["ShipmentId"]]
            exp = datetime.fromisoformat(freshest[r["ProductId"]]) + timedelta(days=(day - SNAPSHOT).days)
            lot = str(uuid.uuid5(weekend_replay.NAMESPACE, "lot/" + r["ID"]))
            arriving[day].append((lot, r["ProductId"], float(r["Quantity"]), exp.strftime("%Y-%m-%d %H:%M:%S")))
    old_ids = {r["id"] for r in snap("productInventory.csv")}
    out_lots = {r["id"]: r for r in out["productInventory.csv"]}
    new_lots = {k: (r["ProductId"], r["ExpirationDate"]) for k, r in out_lots.items() if k not in old_ids}
    c.check("rule 3: one lot per arrived line, expiring on arrival + the longest shelf life left on 11 Dec",
            {x[0]: (x[1], x[3]) for v in arriving.values() for x in v}, new_lots)
    c.check("rule 3: the lots of the snapshot keep item and expiration", True,
            all(out_lots[r["id"]]["ProductId"] == r["ProductId"] and out_lots[r["id"]]["ExpirationDate"] == r["ExpirationDate"]
                for r in snap("productInventory.csv")))

    # ---- the new table weekendReceipts.csv: one delivery record per arrived line, with the lot it became
    receipts = out["weekendReceipts.csv"]
    c.check("receipts: the columns of weekendReceipts.csv",
            ["ID", "ShipmentId", "ShipmentLineId", "SupplierId", "ProductId", "Quantity", "UoM", "CommittedDate",
             "ArrivalDate", "DaysAfterCommitted", "LotId", "ExpirationDate"],
            next(csv.reader(io.StringIO(tables["weekendReceipts.csv"].text().decode("utf-8")))))
    expires = {x[0]: x[3] for v in arriving.values() for x in v}
    full = lambda v: v if len(v) > 10 else v + " 00:00:00"
    want = {}
    for r in snap("supplyShipmentLines.csv"):
        if r["ShipmentId"] in arrived:
            s, lot = before[r["ShipmentId"]], str(uuid.uuid5(weekend_replay.NAMESPACE, "lot/" + r["ID"]))
            rid = str(uuid.uuid5(weekend_replay.NAMESPACE, "receipt/" + r["ID"]))
            want[rid] = {"ID": rid, "ShipmentId": s["ID"], "ShipmentLineId": r["ID"], "SupplierId": s["SupplierId"],
                         "ProductId": r["ProductId"], "Quantity": r["Quantity"], "UoM": r["UoM"],
                         "CommittedDate": full(s["CommittedDeliveryDate"]), "ArrivalDate": full(after[s["ID"]]["DeliveryDate"]),
                         "DaysAfterCommitted": str((arrived[s["ID"]] - d(s["CommittedDeliveryDate"])).days),
                         "LotId": lot, "ExpirationDate": expires[lot]}
    c.check("receipts: one record per arrived shipment line, recomputed (supplier, committed and arrival day, days after, lot)",
            want, {r["ID"]: r for r in receipts})
    c.check("receipts: in the order the lots are made", [r["id"] for r in out["productInventory.csv"] if r["id"] not in old_ids],
            [r["LotId"] for r in receipts])
    line_of = {r["ID"]: r for r in snap("supplyShipmentLines.csv")}
    c.check("receipts: each record is its shipment line (shipment, item, quantity, unit)", True,
            all(tuple(line_of[r["ShipmentLineId"]][k] for k in ("ShipmentId", "ProductId", "Quantity", "UoM"))
                == (r["ShipmentId"], r["ProductId"], r["Quantity"], r["UoM"]) for r in receipts))
    c.check("receipts: each record is a lot of Monday's productInventory.csv (item, expiration, the warehouse it arrived at, "
            "no more units than arrived)", True,
            all(r["LotId"] in out_lots and out_lots[r["LotId"]]["ProductId"] == r["ProductId"]
                and out_lots[r["LotId"]]["ExpirationDate"] == r["ExpirationDate"]
                and out_lots[r["LotId"]]["LocationId"] == before[r["ShipmentId"]]["DestinationId"]
                and float(out_lots[r["LotId"]]["Quantity"]) <= float(r["Quantity"]) for r in receipts))
    c.check("receipts: 92 records, 49 deliveries (every shipment that arrived), 25,373 units",
            (92, 49, True, 25373), (len(receipts), len({r["ShipmentId"] for r in receipts}),
                                     {r["ShipmentId"] for r in receipts} == set(arrived), round(sum(float(r["Quantity"]) for r in receipts))))

    # ---- rule 1: new store orders of 12 and 13 Dec
    old = snap("salesOrders.csv")
    old_status = {r["ID"]: r["Status"] for r in old}
    new = [r for r in out["salesOrders.csv"] if r["ID"] not in old_status]
    lines = defaultdict(list)
    for r in out["salesOrderLines.csv"]:
        lines[r["OrderId"]].append(r)
    plan = defaultdict(Fraction)
    for r in snap("demandPlan.csv"):
        n = int(r["PeriodLength"])
        for k in range(n):
            x = d(r["StartDate"]) + timedelta(days=k)
            if x in (date(2026, 12, 12), LAST):
                plan[(x, r["Product"])] += Fraction(r["Quantity"]) / n
    want_b = {}
    for p in sorted({p for _, p in plan}):
        a = plan[(date(2026, 12, 12), p)]
        first, both = int(a + Fraction(1, 2)), int(a + plan[(LAST, p)] + Fraction(1, 2))
        want_b.update({("2026-12-12", p): first, ("2026-12-13", p): both - first})
    got_b = Counter((o["PlacedDate"], ln["ProductId"]) for o in new for ln in lines[o["ID"]])
    c.check("rule 1: baskets per product and day = the demand plan of that day, rounded over the two days",
            {k: v for k, v in want_b.items() if v}, dict(got_b))
    c.check("rule 1: placed on 12 or 13 Dec, one basket per line, products not repeated in an order",
            True, all(o["PlacedDate"] in ("2026-12-12", "2026-12-13") and all(ln["Quantity"] == "1" for ln in lines[o["ID"]])
                      and len({ln["ProductId"] for ln in lines[o["ID"]]}) == len(lines[o["ID"]]) for o in new))
    old_lines = Counter(r["OrderId"] for r in snap("salesOrderLines.csv"))
    shares = {"store": (Counter(r["CustomerId"] for r in old), Counter(o["CustomerId"] for o in new)),
              "ship date 1-4 days after the order": (
                  Counter(k for k in ((d(r["CommittedShipDate"]) - d(r["PlacedDate"])).days for r in old) if 1 <= k <= 4),
                  Counter((d(o["CommittedShipDate"]) - d(o["PlacedDate"])).days for o in new)),
              "lines per order": (Counter(old_lines.values()), Counter(len(lines[o["ID"]]) for o in new))}
    for name, (hist, got) in shares.items():
        total = sum(hist.values())
        c.check("rule 1: {} in the shares of the snapshot (each count within 1 of its share)".format(name), True,
                set(got) <= set(hist) and all(abs(got[k] - Fraction(hist[k] * len(new), total)) < 1 for k in hist))
    location = {r["ID"]: r["PrimaryLocation"] for r in snap("customers.csv")}
    c.check("rule 1: ship-to = the store, order value = its lines", True,
            all(o["ShipTo"] == location[o["CustomerId"]]
                and abs(float(o["OrderValue"]) - sum(float(ln["Value"]) for ln in lines[o["ID"]])) < 0.005 for o in new))

    # ---- rule 4: open orders and the rest of partly shipped orders due 11-13 Dec, recomputed day by day with the
    # task 2 rule
    bom = defaultdict(dict)
    for r in snap("BOM.csv"):
        if r["Is Alternate"] == "NO":
            bom[r["ProductId"]][r["ItemId"]] = int(r["Quantity"])
    stock = {r["id"]: [r["ProductId"], float(r["Quantity"]), r["ExpirationDate"]] for r in snap("productInventory.csv")}
    shipped_before = Counter()
    for r in snap("salesShipmentLines.csv"):
        shipped_before[r["OrderLineId"]] += float(r["Quantity"])
    order_lines = defaultdict(list)  # order -> (line, quantity still to ship)
    for r in snap("salesOrderLines.csv"):
        if float(r["Quantity"]) > shipped_before[r["ID"]]:
            order_lines[r["OrderId"]].append((r, float(r["Quantity"]) - shipped_before[r["ID"]]))
    for o in new:
        order_lines[o["ID"]] = [(ln, float(ln["Quantity"])) for ln in lines[o["ID"]]]
    due = [r for r in old if r["Status"] in ("Open", "PartialShip") and SNAPSHOT <= d(r["CommittedShipDate"]) <= LAST
           and order_lines[r["ID"]]]
    due += [o for o in new if d(o["CommittedShipDate"]) <= LAST]
    ships = set()
    for day in (SNAPSHOT, date(2026, 12, 12), LAST):
        for lot, item, q, exp in arriving.get(day, []):
            stock[lot] = [item, q, exp]
        cut = (day + timedelta(days=21)).isoformat() + " 00:00:00"
        for o in sorted((o for o in due if d(o["CommittedShipDate"]) == day),
                        key=lambda o: (o["CommittedShipDate"], o["PlacedDate"], o["ID"])):
            need = Counter()
            for ln, rest in order_lines[o["ID"]]:
                for item, q in bom[ln["ProductId"]].items():
                    need[item] += q * rest
            good = {i: sorted((k for k, v in stock.items() if v[0] == i and v[1] > 0 and v[2] >= cut),
                              key=lambda k: (stock[k][2], k)) for i in need}
            if all(sum(stock[k][1] for k in good[i]) >= need[i] for i in need):
                for i in sorted(need):
                    left = need[i]
                    for k in good[i]:
                        n = min(stock[k][1], left)
                        stock[k][1] -= n
                        left -= n
                ships.add(o["ID"])
    all_orders = {r["ID"]: r for r in out["salesOrders.csv"]}
    c.check("rule 4: the orders that ship (recomputed with the task 2 rule)", sorted(ships),
            sorted(i for i, o in all_orders.items()
                   if o["Status"] == "FullShip" and old_status.get(i, "Open") in ("Open", "PartialShip")))
    kinds = Counter("new" if i not in old_status else old_status[i] for i in ships)
    c.check("rule 4: shipped 67: 15 open orders of the snapshot, 22 new orders, 30 rests of partly shipped orders; "
            "15 / 15 / 37 on 11 / 12 / 13 Dec", (67, {"Open": 15, "new": 22, "PartialShip": 30}, [15, 15, 37]),
            (len(ships), dict(kinds), [sum(d(all_orders[i]["CommittedShipDate"]) == x for i in ships)
                                       for x in (SNAPSHOT, date(2026, 12, 12), LAST)]))
    c.check("rule 4: lot quantities after the weekend (recomputed)", {k: v[1] for k, v in stock.items()},
            {k: float(r["Quantity"]) for k, r in out_lots.items()})
    c.check("rule 4: no other order changes status; new orders not shipped stay open", True,
            all(all_orders[i]["Status"] == st for i, st in old_status.items() if i not in ships)
            and all(all_orders[o["ID"]]["Status"] == "Open" for o in new if o["ID"] not in ships))
    ship_of = {}
    for r in out["salesShipmentLines.csv"][len(snap("salesShipmentLines.csv")):]:
        ship_of.setdefault(r["OrderId"], set()).add(r["ShipmentId"])
    new_ships = {s["ID"]: s for s in out["salesShipments.csv"][len(snap("salesShipments.csv")):]}
    c.check("rule 4: one new shipment per shipped order, on its committed ship date, with the lines still to ship",
            True, set(ship_of) == ships and set(new_ships) == {x for v in ship_of.values() for x in v}
            and all(len(v) == 1 and d(new_ships[next(iter(v))]["ShipDate"]) == d(all_orders[o]["CommittedShipDate"])
                    for o, v in ship_of.items())
            and Counter((r["OrderLineId"], float(r["Quantity"]))
                        for r in out["salesShipmentLines.csv"][len(snap("salesShipmentLines.csv")):])
            == Counter((ln["ID"], rest) for o in ships for ln, rest in order_lines[o]))
    shipments_of = defaultdict(set)
    for r in out["salesShipmentLines.csv"]:
        shipments_of[r["OrderId"]].add(r["ShipmentId"])
    rests = sorted(i for i in ships if old_status.get(i) == "PartialShip")
    c.check("rule 4: a partly shipped order that ships gets its second shipment", {i: 2 for i in rests},
            {i: len(shipments_of[i]) for i in rests})
    c.check("rule summary: counts", (49, 92, len(new), len(ships)),
            (summary["rule 2"]["arrivedTotal"], summary["rule 3"]["lots"], sum(summary["rule 1"]["orders"].values()),
             sum(summary["rule 4"]["shipped"].values())))

    # ---- the count of monday_numbers.py = the count of test_morning_numbers.py
    monday = monday_numbers.monday_rows(folder)
    for label, rows, as_of in (("Friday", snap, "2026-12-11"), ("Monday", monday, "2026-12-14")):
        for rules in ({"delay": "cautious", "partial": 1}, {"delay": "normal", "partial": 0}):
            ref = test_morning_numbers.compute(rows, as_of=as_of, **rules)
            got = monday_numbers.count(rows, as_of, **rules)
            name = "count = test_morning_numbers, {} {}".format(label, rules)
            c.check(name + ": orders", {k: v["status"] for k, v in ref["orders"].items()},
                    {o["id"]: o["status"] for o in got["orders"]})
            c.check(name + ": plan short, baskets, by item",
                    (ref["plan"]["short"], ref["plan"]["baskets"], ref["plan"]["byComponent"]),
                    (round(monday_numbers.total_short(got)), round(got["planBaskets"]),
                     {k: {"short": round(v), "firstShortDay": test_morning_numbers.day_str(got["itemFirst"][k])}
                      for k, v in sorted(got["itemShort"].items())}))
            c.check(name + ": lots", {k: v["status"] for k, v in ref["lots"].items()}, {x["id"]: x["status"] for x in got["lots"]})
            c.check(name + ": suppliers", ref["suppliers"],
                    {k: {"allowanceDays": v["allowanceDays"], "leadDays": v["leadDays"]} for k, v in got["suppliers"].items()})

    # ---- honesty check of the screen: the replay does not make the Monday screen up
    fri = monday_numbers.screen(snap, "2026-12-11")
    mon = monday_numbers.screen(monday, "2026-12-14")
    c.check("honesty: the top decision is the same on Friday and on Monday (type, object)", fri["top"], mon["top"])
    past_due = {}
    for label, rows, as_of in (("Friday", snap, "2026-12-11"), ("Monday", monday, "2026-12-14")):
        res = monday_numbers.count(rows, as_of, **monday_numbers.SCREEN)
        past_due[label] = sorted(o["id"] for o in res["orders"] if o["csd"] < res["a0"])
    c.check("honesty: the orders past due on Monday are those of Friday, by id: the replay adds no late order",
            past_due["Friday"], past_due["Monday"])
    top, sunday = mon["firstFive"][0], test_morning_numbers.day_str(monday_numbers.week_of(test_morning_numbers.day_no("2026-12-14"))[1])
    c.check("honesty: the top decision of Monday is due by Sunday {} and on the last day an order loses no basket".format(sunday),
            (True, top.get("options", {}).get("wait", {}).get("freeUntil")), (top["deadline"] <= sunday, top["deadline"]))
    c.check("honesty: every finding of Monday is a finding of Friday (a new one needs its replay rule in the README)", [],
            sorted({(x["type"], x["object"]) for x in mon["decisions"]} - {(x["type"], x["object"]) for x in fri["decisions"]}))
    # the four numbers of each option of the top decision add up to the baskets of its finding
    names = ("order the window", "order to the upper threshold", "wait")
    for label, s in (("Friday", fri), ("Monday", mon)):
        opts = next((x["options"] for x in s["firstFive"] if "options" in x), None)
        c.check("type 1 options, {}: closes + remains + can't save + after the window = the baskets of the finding".format(label),
                {k: opts["finding"]["baskets"] for k in names} if opts else "a type 1 decision on the first screen",
                {k: opts[k]["closes"] + opts[k]["remains"] + opts[k]["cantSave"] + opts[k]["beyond"] for k in names} if opts else None)


if __name__ == "__main__":
    folder = sys.argv[1] if len(sys.argv) > 1 else os.path.join(test_morning_numbers.DATA, "dataset")
    checks = Checks()
    run(checks, folder)
    print("{} ok, {} failed".format(checks.ok, checks.failed))
    sys.exit(0 if checks.failed == 0 else 1)
