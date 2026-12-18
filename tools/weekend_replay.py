"""Weekend replay: the CrunchCo snapshot of Friday 11 Dec 2026 carried forward to Monday 14 Dec, 07:00,
written as the same 17 files in the contest format, and one new table the contest data does not have,
weekendReceipts.csv: a delivery record for every arrived shipment line, with its supplier, the committed and the
arrival day and the stock lot it became (rule 3).

Five rules and no random draws: the same input gives the same files, byte for byte.
1. New store orders placed on 12 and 13 Dec. Baskets of each product: the demand plan of that day (rounded
   over the two days). Stores in their shares of the orders of the snapshot; the committed ship date 1-4 days
   after the order and the number of lines (1-3) in their shares of the snapshot. The shares are laid out by a
   weighted round robin; an order takes the products with the most baskets of the day still to place.
2. Supply shipments in transit with ETA up to 11 Dec arrive on their ETA plus the supplier's cautious delay
   (the 80th percentile of its delivered shipments against the committed date, at least 0), not before
   11 Dec. Shipments already later than any delivered shipment of the snapshot (ETA at least 6 days before
   11 Dec) stay in transit; so do shipments with ETA 12 Dec or later, with their ETA.
3. An arrived shipment line becomes a stock lot. It expires on its arrival day plus the longest shelf life
   left among the lots of that item in stock on 11 Dec (the data has no production dates). Its delivery record
   goes into weekendReceipts.csv, in the order the lots are made.
4. Open store orders and the rest of partly shipped store orders with a committed ship date 11-13 Dec ship on
   that day when the stock lots usable that day cover them; units are taken by the task 2 rule (the lot that
   expires next, skipping lots expired or expiring within 3 weeks). A partly shipped order gets a second
   shipment with the lines still to ship. Orders and rests already past due on 11 Dec (ship date before
   11 Dec) stay as they are.
5. Nothing else changes.

Usage: python3 tools/weekend_replay.py [DATASET_DIR [OUT_DIR]]
DATASET_DIR defaults to dataset/; with OUT_DIR the 17 files and weekendReceipts.csv are written there; the summary
of each rule is printed as JSON.
"""
import csv
import io
import json
import os
import sys
import uuid
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta
from decimal import Decimal
from fractions import Fraction

FILES = ["BOM.csv", "carriers.csv", "customers.csv", "demandPlan.csv", "inventoryThresholds.csv", "locations.csv",
         "productInventory.csv", "products.csv", "purchaseOrderLines.csv", "purchaseOrders.csv",
         "salesOrderLines.csv", "salesOrders.csv", "salesShipmentLines.csv", "salesShipments.csv",
         "suppliers.csv", "supplyShipmentLines.csv", "supplyShipments.csv"]
# the new table of Monday: one delivery record per arrived shipment line, the stock lot it became (rule 3)
RECEIPTS = "weekendReceipts.csv"
RECEIPT_FIELDS = ["ID", "ShipmentId", "ShipmentLineId", "SupplierId", "ProductId", "Quantity", "UoM", "CommittedDate",
                  "ArrivalDate", "DaysAfterCommitted", "LotId", "ExpirationDate"]
SNAPSHOT = date(2026, 12, 11)
WEEKEND = [date(2026, 12, 12), date(2026, 12, 13)]
MIN_DAYS = 21            # the ship-by rule of task 2: a lot ships only with 3 weeks of shelf life left
CAUTIOUS = Fraction(4, 5)
NAMESPACE = uuid.uuid5(uuid.NAMESPACE_OID, "crunchco weekend replay 2026-12-12")


def day(s):
    return date.fromisoformat(s[:10])


def stamp(s):
    """A sortable 'YYYY-MM-DD HH:MM:SS'; a bare date means midnight."""
    return s + " 00:00:00" if len(s) == 10 else s[:19]


def nearest_rank(values, p):
    v = sorted(values)
    return v[-(-p.numerator * len(v) // p.denominator) - 1]


def round_half_up(x):
    return int(x + Fraction(1, 2)) if x >= 0 else -int(-x + Fraction(1, 2))


def weighted_round_robin(weights):
    """Keys in proportion to their weights, spread out (smooth weighted round robin; ties by key)."""
    keys, total = sorted(weights), sum(weights.values())
    current = {k: 0 for k in keys}
    while True:
        for k in keys:
            current[k] += weights[k]
        best = max(keys, key=lambda k: current[k])
        current[best] -= total
        yield best


class Table:
    """One CSV file: its rows as dicts; unchanged rows are written back as their original lines."""

    def __init__(self, path):
        with open(path, "rb") as f:
            self.raw = f.read()
        text = self.raw.decode("utf-8")
        self.newline = "\r\n" if "\r\n" in text else "\n"
        lines = text.split(self.newline)
        self.header_line, self.lines = lines[0], [x for x in lines[1:] if x != ""]
        reader = csv.DictReader(io.StringIO(text, newline=""))
        self.fields = reader.fieldnames
        self.rows = list(reader)
        if len(self.rows) != len(self.lines):
            raise ValueError("{}: a row spans several lines".format(path))
        self.original = [dict(r) for r in self.rows]

    def changed(self):
        return len(self.rows) != len(self.original) or any(a != b for a, b in zip(self.rows, self.original))

    def text(self):
        if not self.changed():
            return self.raw
        out = [self.header_line]
        for i, r in enumerate(self.rows):
            if i < len(self.original) and r == self.original[i]:
                out.append(self.lines[i])
            else:
                buf = io.StringIO()
                csv.writer(buf, lineterminator="").writerow([r[k] for k in self.fields])
                out.append(buf.getvalue())
        return (self.newline.join(out) + self.newline).encode("utf-8")


class NewTable:
    """A file the snapshot does not have: its rows, written in the CSV format of the snapshot files."""

    def __init__(self, fields, newline):
        self.fields, self.newline, self.rows = fields, newline, []

    def text(self):
        buf = io.StringIO()
        writer = csv.writer(buf, lineterminator=self.newline)
        writer.writerow(self.fields)
        for r in self.rows:
            writer.writerow([r[k] for k in self.fields])
        return buf.getvalue().encode("utf-8")


def replay(folder):
    """(tables by file name, summary of each rule)."""
    t = {name: Table(os.path.join(folder, name)) for name in FILES}
    rows = {name: t[name].rows for name in FILES}
    summary = {}

    # ---- facts of the snapshot the rules use
    warehouse = next(r for r in rows["locations.csv"] if r["Type"] == "Warehouse")
    customers = {r["ID"]: r for r in rows["customers.csv"]}
    bom = defaultdict(dict)
    for r in rows["BOM.csv"]:
        if r["Is Alternate"].strip().upper() == "NO":
            bom[r["ProductId"]][r["ItemId"]] = int(Fraction(r["Quantity"]))
    delays, beyond = defaultdict(list), 0
    for s in rows["supplyShipments.csv"]:
        if s["DeliveryDate"]:
            delays[s["SupplierId"]].append((day(s["DeliveryDate"]) - day(s["CommittedDeliveryDate"])).days)
            beyond = max(beyond, (day(s["DeliveryDate"]) - day(s["ETA"])).days)
    cautious = {sid: max(0, nearest_rank(v, CAUTIOUS)) for sid, v in sorted(delays.items())}
    freshest = {}  # item -> the latest expiration among its lots in stock on the snapshot
    for r in rows["productInventory.csv"]:
        if float(r["Quantity"]) > 0:
            freshest[r["ProductId"]] = max(freshest.get(r["ProductId"], ""), stamp(r["ExpirationDate"]))
    lines_of = defaultdict(list)
    for r in rows["salesOrderLines.csv"]:
        lines_of[r["OrderId"]].append(r)
    shipped_qty = Counter()
    for r in rows["salesShipmentLines.csv"]:
        shipped_qty[r["OrderLineId"]] += float(r["Quantity"])

    # ---- rule 2: supply shipments in transit
    arrivals = defaultdict(list)  # arrival day -> shipments
    stayed = Counter()
    last_late_eta = SNAPSHOT - timedelta(days=beyond)
    for s in rows["supplyShipments.csv"]:
        if s["Status"].lower() != "shipped":
            continue
        eta = day(s["ETA"])
        if eta <= last_late_eta:
            stayed["later than any delivery of the snapshot"] += 1
        elif eta > SNAPSHOT:
            stayed["ETA after 11 Dec"] += 1
        else:
            arrivals[max(SNAPSHOT, eta + timedelta(days=cautious[s["SupplierId"]]))].append(s)
    if any(d > WEEKEND[-1] for d in arrivals):
        raise ValueError("rule 2: an arrival after {}".format(WEEKEND[-1]))
    supply_lines = defaultdict(list)
    for r in rows["supplyShipmentLines.csv"]:
        supply_lines[r["ShipmentId"]].append(r)
    summary["rule 2"] = {"cautiousDelayDays": cautious, "latestDeliveryAfterEtaDays": beyond,
                         "arrived": {d.isoformat(): len(v) for d, v in sorted(arrivals.items())},
                         "arrivedTotal": sum(len(v) for v in arrivals.values()), "stayedInTransit": dict(stayed)}

    # ---- rule 1: new store orders of the weekend
    orders = rows["salesOrders.csv"]
    store_w = Counter(r["CustomerId"] for r in orders)
    lead_w = Counter((day(r["CommittedShipDate"]) - day(r["PlacedDate"])).days for r in orders)
    lead_w = {k: v for k, v in lead_w.items() if 1 <= k <= 4}
    size_w = Counter(len(v) for v in lines_of.values())
    offsets = {}  # ship lead -> (request ship - placed, requested delivery - request ship, committed delivery - committed ship)
    for k in lead_w:
        same = [r for r in orders if (day(r["CommittedShipDate"]) - day(r["PlacedDate"])).days == k]
        offsets[k] = tuple(nearest_rank([(day(r[b]) - day(r[a])).days for r in same], Fraction(1, 2))
                           for a, b in (("PlacedDate", "RequestShipDate"), ("RequestShipDate", "RequestedDeliveryDate"),
                                        ("CommittedShipDate", "CommittedDeliveryDate")))
    price = {}
    for r in rows["salesOrderLines.csv"]:
        price.setdefault(r["ProductId"], Counter())[r["Value"]] += 1
    price = {p: c.most_common(1)[0][0] for p, c in price.items()}
    plan = defaultdict(Fraction)  # (day, product) -> baskets of the plan
    for r in rows["demandPlan.csv"]:
        start, n = day(r["StartDate"]), int(r["PeriodLength"])
        for d in WEEKEND:
            if start <= d < start + timedelta(days=n):
                plan[(d, r["Product"])] += Fraction(r["Quantity"]) / n
    products = sorted({p for _, p in plan})
    baskets = {}
    for p in products:
        done = 0
        for d in WEEKEND:
            total = round_half_up(sum(plan[(x, p)] for x in WEEKEND if x <= d))
            baskets[(d, p)], done = total - done, total
    stores, leads, sizes = weighted_round_robin(store_w), weighted_round_robin(lead_w), weighted_round_robin(size_w)
    new_orders, new_ids = [], set()
    for d in WEEKEND:
        left = {p: baskets[(d, p)] for p in products if baskets[(d, p)] > 0}
        n = 0
        while left:
            n += 1
            size, store, lead = next(sizes), next(stores), next(leads)
            picked = sorted(sorted(left, key=lambda p: (-left[p], p))[:size])
            for p in picked:
                left[p] -= 1
                if not left[p]:
                    del left[p]
            oid = str(uuid.uuid5(NAMESPACE, "order/{}/{:03d}".format(d.isoformat(), n)))
            rsd, rdd, cdd = offsets[lead]
            ship = d + timedelta(days=lead)
            order = {"ID": oid, "CustomerId": store, "Status": "Open", "Type": "Sales", "PlacedDate": d.isoformat(),
                     "ShipTo": customers[store]["PrimaryLocation"],
                     "OrderValue": "{:.2f}".format(sum(Decimal(price[p]) for p in picked)), "ValueCurrency": "USD",
                     "RequestShipDate": (d + timedelta(days=rsd)).isoformat(),
                     "RequestedDeliveryDate": (d + timedelta(days=rsd + rdd)).isoformat(),
                     "CommittedShipDate": ship.isoformat(),
                     "CommittedDeliveryDate": (ship + timedelta(days=cdd)).isoformat()}
            orders.append(order)
            new_orders.append(order)
            new_ids.add(oid)
            for i, p in enumerate(picked):
                line = {"ID": "{}-{}".format(oid, 10 * (i + 1)), "OrderId": oid, "lineNumber": str(10 * (i + 1)),
                        "ProductId": p, "Quantity": "1", "UoM": "Each", "Status": "Active", "Value": price[p],
                        "Currency": "USD"}
                rows["salesOrderLines.csv"].append(line)
                lines_of[oid].append(line)
    summary["rule 1"] = {
        "orders": {d.isoformat(): sum(o["PlacedDate"] == d.isoformat() for o in new_orders) for d in WEEKEND},
        "baskets": {d.isoformat(): {p: baskets[(d, p)] for p in products if baskets[(d, p)]} for d in WEEKEND},
        "byStore": dict(sorted(Counter(o["CustomerId"] for o in new_orders).items())),
        "byShipDate": dict(sorted(Counter(o["CommittedShipDate"] for o in new_orders).items())),
        "byLines": dict(sorted(Counter(len(lines_of[o["ID"]]) for o in new_orders).items())),
        "usd": float(sum(Decimal(o["OrderValue"]) for o in new_orders))}

    # ---- rules 3 and 4, day by day: arrivals first, then the orders of the day
    lots = rows["productInventory.csv"]
    receipts = NewTable(RECEIPT_FIELDS, t["productInventory.csv"].newline)
    carrier, transit = {}, {}
    ships_of_store = defaultdict(list)
    for s in rows["salesShipments.csv"]:
        ships_of_store[s["CustomerId"]].append(s)
    for c, v in ships_of_store.items():
        carrier[c] = sorted(Counter(s["CarrierID"] for s in v).items(), key=lambda kv: (-kv[1], kv[0]))[0][0]
        transit[c] = nearest_rank([(day(s["ETA"]) - day(s["ShipDate"])).days for s in v], Fraction(1, 2))
    new_lots, shipped, not_shipped, taken = [], [], [], Counter()
    for d in [SNAPSHOT] + WEEKEND:
        for s in arrivals.get(d, []):
            s["Status"], s["DeliveryDate"] = "Delivered", d.isoformat() + s["ETA"][10:]
            s["TransportMode"], s["LatestCoordinate"] = "", ""  # as on every delivered shipment of the snapshot
            for line in supply_lines[s["ID"]]:
                item = line["ProductId"]
                if item not in freshest:
                    raise ValueError("rule 3: no lot of {} in stock on {} to take the shelf life from".format(item, SNAPSHOT))
                expires = datetime.fromisoformat(freshest[item]) + timedelta(days=(d - SNAPSHOT).days)
                lot = {"id": str(uuid.uuid5(NAMESPACE, "lot/" + line["ID"])), "LocationId": s["DestinationId"],
                       "ProductId": item, "Quantity": line["Quantity"], "UoM": line["UoM"],
                       "ExpirationDate": expires.strftime("%Y-%m-%d %H:%M:%S")}
                lots.append(lot)
                new_lots.append(lot)
                receipts.rows.append({
                    "ID": str(uuid.uuid5(NAMESPACE, "receipt/" + line["ID"])), "ShipmentId": s["ID"],
                    "ShipmentLineId": line["ID"], "SupplierId": s["SupplierId"], "ProductId": item,
                    "Quantity": line["Quantity"], "UoM": line["UoM"], "CommittedDate": stamp(s["CommittedDeliveryDate"]),
                    "ArrivalDate": stamp(s["DeliveryDate"]),
                    "DaysAfterCommitted": str((d - day(s["CommittedDeliveryDate"])).days), "LotId": lot["id"],
                    "ExpirationDate": lot["ExpirationDate"]})
        ship_by = stamp((d + timedelta(days=MIN_DAYS)).isoformat())
        # the lines still to ship of each order: all lines of an open order, the rest of a partly shipped one
        rest_of = {o["ID"]: [(line, float(line["Quantity"]) - shipped_qty[line["ID"]]) for line in lines_of[o["ID"]]
                             if float(line["Quantity"]) - shipped_qty[line["ID"]] > 0]
                   for o in orders if o["Status"] in ("Open", "PartialShip") and day(o["CommittedShipDate"]) == d}
        due = sorted((o for o in orders if rest_of.get(o["ID"])),
                     key=lambda o: (stamp(o["CommittedShipDate"]), stamp(o["PlacedDate"]), o["ID"]))
        for o in due:
            need = Counter()
            for line, left in rest_of[o["ID"]]:
                for item, q in bom[line["ProductId"]].items():
                    need[item] += left * q
            usable = {item: sorted((r for r in lots if r["ProductId"] == item and float(r["Quantity"]) > 0
                                    and stamp(r["ExpirationDate"]) >= ship_by),
                                   key=lambda r: (stamp(r["ExpirationDate"]), r["id"])) for item in need}
            short = sorted(item for item in need if sum(float(r["Quantity"]) for r in usable[item]) < need[item])
            if short:
                not_shipped.append({"order": o["ID"], "shipDate": d.isoformat(), "short": short})
                continue
            for item in sorted(need):
                want = need[item]
                for r in usable[item]:
                    if want <= 0:
                        break
                    q = float(r["Quantity"])
                    n = min(q, want)
                    r["Quantity"] = str(q - n) if "." in r["Quantity"] else str(int(q - n))
                    want -= n
                    taken[item] += n
            sid = str(uuid.uuid5(NAMESPACE, "shipment/" + o["ID"]))
            ship_at = datetime.combine(d, datetime.min.time()) + timedelta(hours=9)
            rows["salesShipments.csv"].append({
                "ID": sid, "CustomerId": o["CustomerId"], "Status": "Shipped", "CarrierID": carrier[o["CustomerId"]],
                "OriginId": warehouse["ID"], "DestinationId": o["ShipTo"], "ShipDate": ship_at.strftime("%Y-%m-%d %H:%M:%S"),
                "ETA": (ship_at + timedelta(days=transit[o["CustomerId"]])).strftime("%Y-%m-%d %H:%M:%S"),
                "DeliveryDate": "", "RequestedDeliveryDate": stamp(o["RequestedDeliveryDate"])[:10] + " 09:00:00",
                "CommittedDeliveryDate": stamp(o["CommittedDeliveryDate"])[:10] + " 09:00:00", "TransportMode": "",
                "LatestCoordinate": warehouse["Coordinates"].replace(" ", "")})
            for line, left in rest_of[o["ID"]]:
                rows["salesShipmentLines.csv"].append({
                    "ID": "{}-{}".format(sid, line["lineNumber"]), "ShipmentId": sid, "lineNumber": line["lineNumber"],
                    "OrderLineId": line["ID"], "OrderId": o["ID"], "OrderLineNumber": line["lineNumber"],
                    "ProductId": line["ProductId"], "Quantity": "{:g}".format(left), "UoM": line["UoM"]})
            shipped.append({"order": o["ID"], "shipDate": d.isoformat(), "new": o["ID"] in new_ids,
                            "rest": o["Status"] == "PartialShip", "baskets": sum(left for _, left in rest_of[o["ID"]])})
            o["Status"] = "FullShip"
    summary["rule 3"] = {"lots": len(new_lots), "units": round(sum(float(r["Quantity"]) for r in new_lots)),
                         "byItem": dict(sorted(Counter(r["ProductId"] for r in new_lots).items()))}
    summary["rule 4"] = {
        "due": len(shipped) + len(not_shipped),
        "shipped": {d.isoformat(): sum(x["shipDate"] == d.isoformat() for x in shipped) for d in [SNAPSHOT] + WEEKEND},
        "shippedBaskets": round(sum(x["baskets"] for x in shipped)),
        "shippedNewOrders": sum(x["new"] for x in shipped),
        "shippedRestsOfPartlyShipped": sum(x["rest"] for x in shipped),
        "notShipped": not_shipped,
        "unitsTaken": {k: round(v) for k, v in sorted(taken.items())}}
    summary["rule 5"] = {"unchangedFiles": [name for name in FILES if not t[name].changed()]}
    summary[RECEIPTS] = {"records": len(receipts.rows), "shipments": len({r["ShipmentId"] for r in receipts.rows}),
                         "units": round(sum(float(r["Quantity"]) for r in receipts.rows))}
    t[RECEIPTS] = receipts
    return t, summary


def main(argv):
    folder = argv[1] if len(argv) > 1 else os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "dataset")
    tables, summary = replay(folder)
    if len(argv) > 2:
        os.makedirs(argv[2], exist_ok=True)
        for name, table in tables.items():
            with open(os.path.join(argv[2], name), "wb") as f:
                f.write(table.text())
    print(json.dumps(summary, indent=1))


if __name__ == "__main__":
    main(sys.argv)
