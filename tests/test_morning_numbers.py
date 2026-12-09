"""C1, the morning numbers: GET /api/holidayrush/morning/numbers recomputed from the CSV files by separate code.

The expected answer is built here from the CSV files only (compute below), with no code shared with the app.
The rule, in short: every component has a supply pool (stock lots, in-transit shipment lines, open purchase
lines), a unit is used first when its expiry (lots) or arrival day (shipments, purchases) comes first, and a
stock lot is usable on day t only while it still has minDays left. Open store orders take supply first, one
order at a time, whole or nothing (an order that cannot be covered in full is short and takes nothing).
Then the demand plan (days asOf ... horizon, minus the open orders of the same days when netting=consume)
takes what is left, day by day, product by product; baskets that cannot be made are short and are not
carried over. Stock lots are finally sorted into expired, past the ship-by boundary, won't make it
(boundary day within asOf ... horizon and at least 0.5 left), used, and later.
The findings (components to order now, orders held by shipments, lots that will not be used, orders past
due) are built from the same state. The default rules are also checked for the counting time and for the
same numbers under Sam's login.
Run directly (python3 tests/test_morning_numbers.py), it prints the numbers for four rule sets.
"""
import csv
import json
import math
import os
import sys
import time
from collections import defaultdict
from datetime import date
from fractions import Fraction

# the folder with the CSV files of both datasets (dataset/, dataset-monday/): DATA_DIR, else the copy the setup made in
# the image (/opt/holidayrush, where ./test.sh runs), else the clone (after python3 tools/fetch_dataset.py .)
DATA = os.environ.get("DATA_DIR") or ("/opt/holidayrush" if os.path.isdir("/opt/holidayrush/dataset")
                                      else os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
URL = "/api/holidayrush/morning/numbers?asOf={}&delay={}&partial={}&netting={}"
# name, rules; the first set is the default one (delay=cautious, partial=1, netting=consume) and is checked in full
RULE_SETS = [
    ("snapshot", {}),
    ("delay=normal", {"delay": "normal"}),
    ("partial=0", {"partial": 0}),
    ("netting=add", {"netting": "add"}),
]
GROUPS = ["week", "fromStock", "waiting", "waitingShipments", "waitingPurchases", "short",
          "beforeWeek", "beforeWeekWaiting", "pastDue", "pastDueShort"]
STOCK_GROUPS = ["wontMakeIt", "expired", "pastBoundary"]
SHORT_EPS = 1e-6
# the fields every finding has, and the fields of each finding type
FINDING_COMMON = ["type", "kind", "deadline", "deadlineToday", "deadlineByMonday", "baskets"]
FINDING_FIELDS = {
    1: ["usableOnHand", "lowerThreshold", "upperThreshold", "belowLower", "inTransit", "openPurchases", "firstShortDay",
        "supplier", "secondSupplier", "leadDays", "orderBy", "orderQtyToUpper", "unitPrice", "planShortByProduct"],
    2: ["ids", "purchaseOrders", "components", "orders", "stores", "usd"],
    3: ["lots", "units", "usd", "ids"],
    4: ["ids", "orders", "stores", "usd", "fromStock", "short"],
}


def day_no(s):
    return date.fromisoformat(s[:10]).toordinal()


def day_str(n):
    return date.fromordinal(n).isoformat()


def stamp(s):
    """A sortable 'YYYY-MM-DD HH:MM:SS'; a bare date means midnight."""
    s = s.strip()
    return s + " 00:00:00" if len(s) == 10 else s[:19]


def nearest_rank(values, p):
    if not values:
        return 0
    v = sorted(values)
    return v[math.ceil(p * len(v)) - 1]


class Unit:
    """One supply unit of a component: a stock lot, an in-transit shipment line or an open purchase line."""

    def __init__(self, kind, left, ref, comp, supplier=None, lot_id=None, from_day=0, expiry_day=0):
        self.kind = kind          # "stock" | "ship" | "buy"
        self.left = left
        self.orig = left          # the quantity before any demand
        self.comp = comp
        self.supplier = supplier  # supplier of the shipment / of the purchase order (None for stock)
        self.ref = ref            # shipment id / purchase order id (None for stock)
        self.lot_id = lot_id
        self.from_day = from_day  # arrival day (ship, buy)
        self.expiry_day = expiry_day  # stock only


def compute(rows, as_of="2026-12-11", min_days=21, delay="cautious", partial=1, netting="consume", horizon="2027-01-31",
            extra=(), daily=None, relax=None):
    """extra: new orders (component, quantity, arrival day) added as purchases; daily: a component, for "planDays"
    (each day: plan baskets short by product of the products made with it, its units they lack, the plan's need of it);
    relax: (days, lot ids), those lots ship with that many days of shelf life left instead of min_days (statuses and
    ship-by days stay those of min_days)."""
    relax_days, relax_ids = (relax[0], set(relax[1])) if relax else (min_days, set())
    a0, hz = day_no(as_of), day_no(horizon)
    daily_comp = daily  # the name daily is used below for the plan's daily quantity

    # ---- suppliers: allowance and lead time
    order_row = {r["ID"]: r for r in rows("purchaseOrders.csv")}
    order_of_shipment = {}
    for r in rows("supplyShipmentLines.csv"):
        order_of_shipment.setdefault(r["ShipmentId"], r["OrderId"])
    p_allow = Fraction(4, 5) if delay == "cautious" else Fraction(1, 2)
    delays, leads = defaultdict(list), defaultdict(list)
    for s in rows("supplyShipments.csv"):
        if s["DeliveryDate"]:
            delays[s["SupplierId"]].append(day_no(s["DeliveryDate"]) - day_no(s["CommittedDeliveryDate"]))
        po = order_row.get(order_of_shipment.get(s["ID"]))
        if po:
            leads[s["SupplierId"]].append(day_no(s["CommittedDeliveryDate"]) - day_no(po["PlacedDate"]))
    allowance, suppliers = {}, {}
    for r in rows("suppliers.csv"):
        sid = r["ID"]
        allowance[sid] = max(0, nearest_rank(delays[sid], p_allow))
        suppliers[sid] = {"allowanceDays": allowance[sid], "leadDays": nearest_rank(leads[sid], Fraction(1, 2))}

    # ---- supply pool per component
    stock, ships, buys = defaultdict(list), defaultdict(list), defaultdict(list)
    lots = []  # (lot id, component, unit)
    for r in rows("productInventory.csv"):
        q = float(r["Quantity"])
        if q > 0:
            u = Unit("stock", q, None, r["ProductId"], lot_id=r["id"], expiry_day=day_no(r["ExpirationDate"]))
            stock[r["ProductId"]].append((stamp(r["ExpirationDate"]), r["id"], u))
            lots.append((r["id"], r["ProductId"], u, stamp(r["ExpirationDate"])))
    ship_row = {s["ID"]: s for s in rows("supplyShipments.csv")}
    taken_on_line = defaultdict(float)  # purchase order line -> quantity on supply shipment lines, any status
    for r in rows("supplyShipmentLines.csv"):
        taken_on_line[r["OrderLineId"]] += float(r["Quantity"])
        s = ship_row[r["ShipmentId"]]
        if s["Status"].lower() == "shipped":
            arrival = max(a0, day_no(s["ETA"]) + allowance[s["SupplierId"]])
            unit = Unit("ship", float(r["Quantity"]), s["ID"], r["ProductId"], supplier=s["SupplierId"], from_day=arrival)
            ships[r["ProductId"]].append((arrival, s["ID"], r["ID"], unit))
    for r in rows("purchaseOrderLines.csv"):
        po = order_row[r["OrderId"]]
        if po["Status"].lower() not in ("open", "partialship"):
            continue
        left = float(r["Quantity"]) - taken_on_line[r["ID"]]
        if left > 0:
            arrival = max(a0, day_no(po["RequestedDeliveryDate"]) + allowance[po["SupplierId"]])
            unit = Unit("buy", left, r["OrderId"], r["ProductId"], supplier=po["SupplierId"], from_day=arrival)
            buys[r["ProductId"]].append((arrival, r["OrderId"], r["ID"], unit))
    for n, (comp, q, arrival) in enumerate(extra):
        ref, arrival = "new-order-%d" % (n + 1), max(a0, day_no(arrival))
        buys[comp].append((arrival, ref, "", Unit("buy", float(q), ref, comp, from_day=arrival)))
    supply = {}
    for c in set(stock) | set(ships) | set(buys):
        supply[c] = ([x[2] for x in sorted(stock[c], key=lambda x: x[:2])]
                     + [x[3] for x in sorted(ships[c], key=lambda x: x[:3])]
                     + [x[3] for x in sorted(buys[c], key=lambda x: x[:3])])

    def usable(u, t):
        return u.expiry_day >= t + (relax_days if u.lot_id in relax_ids else min_days) if u.kind == "stock" else u.from_day <= t

    def grab(comp, need, t):
        """(units taken, quantities, still missing); nothing is booked."""
        taken = []
        for u in supply.get(comp, ()):
            if need <= 0:
                break
            if u.left > 0 and usable(u, t):
                n = min(u.left, need)
                taken.append((u, n))
                need -= n
        return taken, need

    bom = defaultdict(dict)
    for r in rows("BOM.csv"):
        if r["Is Alternate"].strip().upper() == "NO":
            bom[r["ProductId"]][r["ItemId"]] = float(r["Quantity"])

    # ---- demand 1: open store orders
    open_status = {"open", "partialship"} if partial else {"open"}
    shipped = defaultdict(float)
    for r in rows("salesShipmentLines.csv"):
        shipped[r["OrderLineId"]] += float(r["Quantity"])
    lines = defaultdict(list)
    for r in rows("salesOrderLines.csv"):
        left = float(r["Quantity"]) - shipped[r["ID"]]
        if left > 0:
            lines[r["OrderId"]].append((r["ProductId"], left))
    orders = []
    for r in rows("salesOrders.csv"):
        if r["Status"].lower() in open_status and lines[r["ID"]]:
            need, by_product = defaultdict(float), defaultdict(float)
            for p, left in lines[r["ID"]]:
                by_product[p] += left
                for c, q in bom[p].items():
                    need[c] += left * q
            csd = day_no(r["CommittedShipDate"])
            orders.append({"id": r["ID"], "customer": r["CustomerId"], "value": float(r["OrderValue"]),
                           "partly": r["Status"].lower() == "partialship",
                           "csd": csd, "ship": max(a0, csd), "baskets": sum(by_product.values()),
                           "by_product": by_product, "need": need,
                           "key": (max(a0, csd), stamp(r["CommittedShipDate"]), stamp(r["PlacedDate"]), r["ID"])})
    orders.sort(key=lambda o: o["key"])
    for o in orders:
        got, short = [], False
        for c in sorted(o["need"]):
            taken, missing = grab(c, o["need"][c], o["ship"])
            if missing > 1e-9:
                short = True
                break
            got += taken
        if short:
            o["status"], o["shipments"], o["purchases"], o["took"] = "short", [], [], []
            continue
        o["took"] = got
        for u, n in got:
            u.left -= n
        o["status"] = "waiting" if any(u.kind != "stock" for u, _ in got) else "fromStock"
        o["shipments"] = sorted({u.ref for u, _ in got if u.kind == "ship"})
        o["purchases"] = sorted({u.ref for u, _ in got if u.kind == "buy"})

    # ---- demand 2: the demand plan
    ordered = defaultdict(float)  # (product, committed ship day) -> remaining baskets in the orders above
    for o in orders:
        for p, n in o["by_product"].items():
            ordered[(p, o["csd"])] += n
    demand = defaultdict(float)  # (day, product) -> baskets
    for r in rows("demandPlan.csv"):
        n, start = int(r["PeriodLength"]), day_no(r["StartDate"])
        days = [d for d in range(start, start + n) if a0 <= d <= hz]
        daily = float(r["Quantity"]) / n
        if netting == "consume" and days:
            plan_r = daily * len(days)
            orders_r = sum(ordered[(r["Product"], d)] for d in days)
            if plan_r > 0:
                daily = daily * max(0, plan_r - orders_r) / plan_r
        for d in days:
            demand[(d, r["Product"])] += daily
    plan_products = sorted({p for _, p in demand})
    p_baskets, p_short, p_first = defaultdict(float), defaultdict(float), {}
    c_short, c_first = defaultdict(float), {}
    c_by = defaultdict(lambda: defaultdict(float))  # component -> product -> plan baskets short for want of it
    plan_days = {}
    for t in range(a0, hz + 1):
        for p in plan_products:
            w = demand.get((t, p), 0)
            if w <= 0:
                continue
            p_baskets[p] += w
            avail = {c: sum(u.left for u in supply.get(c, ()) if u.left > 0 and usable(u, t)) for c in bom[p]}
            can = min([w] + [avail[c] / q for c, q in bom[p].items()])
            for c in sorted(bom[p]):
                taken, _ = grab(c, can * bom[p][c], t)
                for u, n in taken:
                    u.left -= n
            if daily_comp in bom[p]:
                pd = plan_days.setdefault(day_str(t), {"short": {}, "shortUnits": 0.0, "need": 0.0})
                pd["need"] += w * bom[p][daily_comp]
                if w - can > SHORT_EPS:
                    pd["short"][p] = w - can
                    pd["shortUnits"] += (w - can) * bom[p][daily_comp]
            if w - can > SHORT_EPS:
                p_short[p] += w - can
                p_first.setdefault(p, day_str(t))
                for c, q in bom[p].items():
                    if avail[c] / q < w - SHORT_EPS:
                        c_short[c] += w - can
                        c_first.setdefault(c, day_str(t))
                        c_by[c][p] += w - can
    total_short = sum(p_short.values())
    first_short = min(p_first.values()) if p_first else None

    # ---- lots after both demands
    price = {}
    value, qty = defaultdict(float), defaultdict(float)
    for r in rows("purchaseOrderLines.csv"):
        value[r["ProductId"]] += float(r["Value"])
        qty[r["ProductId"]] += float(r["Quantity"])
    for c in qty:
        price[c] = value[c] / qty[c] if qty[c] else 0.0
    lot_out, lots_exact, sums = {}, {}, {g: [0, 0.0, 0.0] for g in STOCK_GROUPS}
    lots_of = defaultdict(list)  # (status, component) -> [(expiry timestamp, lot id, unit)]
    for lot_id, comp, u, exp in lots:
        boundary = u.expiry_day - min_days
        if exp < stamp(as_of):
            status = "expired"
        elif exp < stamp(day_str(a0 + min_days)):
            status = "pastBoundary"
        elif boundary > hz:
            status = "later"
        else:
            status = "wontMakeIt" if u.left >= 0.5 else "used"
        lot_out[lot_id] = {"left": round(u.left, 2), "status": status}
        lots_exact[lot_id] = {"left": u.left, "comp": comp, "boundary": day_str(boundary), "status": status}
        if status in sums:
            lots_of[(status, comp)].append((exp, lot_id, u))
            sums[status][0] += 1
            sums[status][1] += u.left
            sums[status][2] += u.left * price.get(comp, 0.0)

    # ---- the three tiers
    monday = a0 + (-date.fromordinal(a0).weekday()) % 7
    sunday = monday + 6

    def group(items):
        partly = [o for o in items if o["partly"]]
        started = [o for o in items if not o["partly"]]
        return {"orders": len(items), "baskets": round(sum(o["baskets"] for o in items)),
                "stores": len({o["customer"] for o in items}), "usd": round(sum(o["value"] for o in items), 2),
                "notStarted": {"orders": len(started), "baskets": round(sum(o["baskets"] for o in started))},
                "partlyShipped": {"orders": len(partly), "baskets": round(sum(o["baskets"] for o in partly))}}

    week = [o for o in orders if monday <= o["csd"] <= sunday]
    before = [o for o in orders if a0 <= o["csd"] < monday]
    past = [o for o in orders if o["csd"] < a0]
    not_stock = lambda items: [o for o in items if o["status"] != "fromStock"]
    open_orders = {
        "week": group(week),
        "fromStock": group([o for o in week if o["status"] == "fromStock"]),
        "waiting": group(not_stock(week)),
        "waitingShipments": group([o for o in week if o["shipments"]]),
        "waitingPurchases": group([o for o in week if o["purchases"]]),
        "short": group([o for o in week if o["status"] == "short"]),
        "beforeWeek": group(before),
        "beforeWeekWaiting": group(not_stock(before)),
        "pastDue": group(past),
        "pastDueShort": group([o for o in past if o["status"] == "short"]),
    }

    # ---- findings
    findings = {}

    def add(key, kind_type, kind, deadline, baskets, **fields):
        findings[key] = dict({"type": kind_type, "kind": kind, "deadline": deadline, "deadlineToday": deadline <= as_of,
                              "deadlineByMonday": deadline <= day_str(monday), "baskets": baskets}, **fields)

    # type 1: order now
    usual = defaultdict(lambda: defaultdict(int))  # component -> supplier -> supply shipment lines, any status
    for r in rows("supplyShipmentLines.csv"):
        usual[r["ProductId"]][ship_row[r["ShipmentId"]]["SupplierId"]] += 1
    thresholds = {r["ProductId"]: (float(r["UpperThreshold"]), float(r["LowerThreshold"]))
                  for r in rows("inventoryThresholds.csv")}
    for c in sorted(set(c_first) | set(thresholds)):
        pool = supply.get(c, [])
        on_hand = sum(u.orig for u in pool if u.kind == "stock" and u.expiry_day >= a0 + min_days)
        upper, lower = thresholds.get(c, (None, None))
        below = lower is not None and on_hand < lower
        if not (c in c_first or (pool and below)):
            continue
        in_transit = sum(u.orig for u in pool if u.kind == "ship")
        ranked = sorted(usual[c].items(), key=lambda kv: (-kv[1], kv[0]))
        supplier = ranked[0][0] if ranked else None
        lead = suppliers[supplier]["leadDays"] + suppliers[supplier]["allowanceDays"] if supplier else None
        order_by = day_str(day_no(c_first[c]) - lead) if c in c_first and lead is not None else None
        add("1-" + c, 1, "orderNow", as_of if below else max(as_of, order_by or as_of), round(c_short.get(c, 0)),
            usableOnHand=round(on_hand), lowerThreshold=lower, upperThreshold=upper, belowLower=below,
            inTransit=round(in_transit), openPurchases=round(sum(u.orig for u in pool if u.kind == "buy")),
            firstShortDay=c_first.get(c), supplier=supplier, secondSupplier=ranked[1][0] if len(ranked) > 1 else None,
            leadDays=lead, orderBy=order_by, unitPrice=round(price.get(c, 0.0), 4),
            planShortByProduct={p: round(n) for p, n in sorted(c_by[c].items())},
            orderQtyToUpper=max(0, round(upper - on_hand - in_transit)) if upper is not None else None)

    # type 2: orders held by shipments (not short, to be shipped by the end of the week)
    held = defaultdict(lambda: {"orders": {}, "ships": set(), "buys": set(), "comps": set()})
    for o in orders:
        if o["csd"] <= sunday and o["status"] != "short":
            for u, _ in o["took"]:
                if u.kind != "stock":
                    h = held[u.supplier]
                    h["orders"][o["id"]] = o
                    h["ships" if u.kind == "ship" else "buys"].add(u.ref)
                    h["comps"].add(u.comp)
    for sid in sorted(held):
        h = held[sid]
        g = group(list(h["orders"].values()))
        add("2-" + sid, 2, "heldByShipments", day_str(min(o["ship"] for o in h["orders"].values())), g["baskets"],
            ids=sorted(h["ships"]), purchaseOrders=sorted(h["buys"]), components=sorted(h["comps"]),
            orders=g["orders"], stores=g["stores"], usd=g["usd"])

    # type 3: lots that will not be used
    for status, comp in sorted(lots_of):
        items = sorted(lots_of[(status, comp)], key=lambda x: x[:2])
        deadline = day_str(min(u.expiry_day for _, _, u in items) - min_days) if status == "wontMakeIt" else as_of
        add("3-{}-{}".format(status, comp), 3, status, deadline, 0, lots=len(items),
            units=round(sum(u.left for _, _, u in items)),
            usd=round(sum(u.left * price.get(comp, 0.0) for _, _, u in items), 2), ids=[x[1] for x in items])

    # type 4: orders past due
    if past:
        g = group(past)
        add("4-pastDue", 4, "pastDue", as_of, g["baskets"],
            ids=[o["id"] for o in sorted(past, key=lambda o: (o["csd"], o["id"]))], orders=g["orders"],
            stores=g["stores"], usd=g["usd"], fromStock=sum(o["status"] == "fromStock" for o in past),
            short=sum(o["status"] == "short" for o in past))

    return {
        "asOf": as_of,
        "rules": {"minDays": min_days, "delay": delay, "partial": partial, "netting": netting, "horizon": horizon},
        "week": {"from": day_str(monday), "to": day_str(sunday)},
        "openOrders": open_orders,
        "plan": {
            "from": as_of, "to": horizon,
            "baskets": round(sum(p_baskets.values())), "short": round(total_short), "shortExact": round(total_short, 6),
            "firstShortDay": first_short,
            "byProduct": {p: {"baskets": round(p_baskets[p]), "short": round(p_short[p]), "firstShortDay": p_first.get(p)}
                          for p in plan_products if p_baskets[p] > 0},
            "byComponent": {c: {"short": round(c_short[c]), "firstShortDay": c_first[c]} for c in sorted(c_first)},
        },
        "stock": {g: {"lots": sums[g][0], "units": round(sums[g][1]), "usd": round(sums[g][2], 2)} for g in STOCK_GROUPS},
        "suppliers": suppliers,
        "orders": {o["id"]: {"shipDay": day_str(o["ship"]), "status": o["status"],
                             "shipments": o["shipments"], "purchases": o["purchases"]} for o in orders},
        "lots": lot_out,
        "lotsExact": lots_exact,
        "price": price,
        "pastDueOrders": {o["id"]: {"baskets": o["baskets"], "usd": o["value"], "store": o["customer"], "status": o["status"]} for o in past},
        "findings": findings,
        "planDays": plan_days,
    }


def check_rule_set(t, label, rules, rows, full):
    """Checks one rule set against the app; `full` also compares the detail maps (the default rules)."""
    exp = compute(rows, as_of=t.as_of, **rules)
    r = {"delay": "cautious", "partial": 1, "netting": "consume"}
    r.update(rules)
    url = URL.format(t.as_of, r["delay"], r["partial"], r["netting"])
    got = t.get(url + ("&detail=1" if full else ""))
    name = "C1 morning numbers, {}: ".format(label)
    for g in GROUPS if full else ["week", "waiting", "short", "pastDue"]:
        t.check(name + "open orders: " + g, exp["openOrders"][g], got["openOrders"][g])
    for k in ("baskets", "short", "firstShortDay"):
        t.check(name + "plan: " + k, exp["plan"][k], got["plan"][k])
    if full:
        t.check_map(name + "plan: by product", exp["plan"]["byProduct"], got["plan"]["byProduct"])
        t.check_map(name + "plan: by component", exp["plan"]["byComponent"], got["plan"]["byComponent"])
    for g in STOCK_GROUPS:
        t.check(name + "stock: " + g, exp["stock"][g], got["stock"][g])
    if full:
        t.check_map(name + "suppliers", exp["suppliers"], got["suppliers"])
        t.check_map(name + "orders", exp["orders"], got["orders"])
        t.check_map(name + "lots", exp["lots"], got["lots"])
        t.check(name + "week", exp["week"], got["week"])
        # findings: a map key -> the fields of the finding type, and the keys of each type
        want = exp["findings"]
        have = {f["key"]: {k: f.get(k) for k in FINDING_COMMON + FINDING_FIELDS.get(f.get("type"), [])}
                for f in got["findings"]}
        t.check_map(name + "findings", want, have)
        for ty in sorted(FINDING_FIELDS):
            t.check(name + "findings type {} keys".format(ty),
                    sorted(k for k, f in want.items() if f["type"] == ty),
                    sorted(f["key"] for f in got["findings"] if f.get("type") == ty))
        t.check(name + "count time under 2 s", True, got.get("elapsedMs", 10 ** 9) < 2000)
        # Sam sees the same numbers as the superuser
        plain = t.get(url)
        status, sam = t.call(url, auth=sam_login(t))
        sam = sam if isinstance(sam, dict) else {}
        t.check(name + "same numbers with Sam's login", (200, plain["openOrders"], plain["plan"], plain["stock"]),
                (status, sam.get("openOrders"), sam.get("plan"), sam.get("stock")))


def sam_login(t):
    """Sam's user and password as the page gets them: config.js of the page when the demo login is on."""
    status, text = t.call("/holidayrush/config.js", auth=False)
    if status == 200 and "window.HOLIDAYRUSH = " in str(text):
        login = json.loads(text.split("window.HOLIDAYRUSH = ", 1)[1].strip().rstrip(";")).get("demoLogin")
        if login:
            return login["user"], login["password"]
    return "sam", os.environ.get("SAM_PASSWORD", "holidayrush")


def page_login(t):
    """Who decides, sets the rule and starts over on Sam's own page in the checks: Sam; with demo seats (DEMO_SLOTS above
    0) Sam's own page changes only for a user who may run the app (a visitor decides on his seat), so the superuser,
    under the name IRIS gives it as the user who decided ($username)."""
    status, body = t.call("/api/holidayrush/morning/seats")
    if status == 200 and isinstance(body, dict) and body.get("seats"):
        return "SuperUser", "SYS"
    return sam_login(t)


def run(t):
    for label, rules in RULE_SETS:
        check_rule_set(t, label, rules, t.csv, full=not rules)


def read_dataset(folder):
    def rows(name):
        with open(os.path.join(folder, name), newline="", encoding="utf-8-sig") as f:
            return list(csv.DictReader(f))
    return rows


if __name__ == "__main__":
    folder = os.path.join(DATA, "dataset")
    rows = read_dataset(folder)
    started = time.time()
    for label, rules in RULE_SETS:
        res = compute(rows, **rules)
        print("=== {} {}".format(label, json.dumps(res["rules"])))
        print("week", json.dumps(res["week"]))
        for g in GROUPS:
            print("openOrders.{}: {}".format(g, json.dumps(res["openOrders"][g])))
        plan = res["plan"]
        print("plan: baskets {}, short {}, firstShortDay {}".format(plan["baskets"], plan["short"], plan["firstShortDay"]))
        print("plan.byProduct: " + json.dumps(plan["byProduct"], sort_keys=True))
        print("plan.byComponent: " + json.dumps(plan["byComponent"], sort_keys=True))
        print("stock: " + json.dumps(res["stock"]))
        print("suppliers: " + json.dumps(res["suppliers"]))
        by_order = defaultdict(int)
        for o in res["orders"].values():
            by_order[o["status"]] += 1
        by_lot = defaultdict(int)
        for lot in res["lots"].values():
            by_lot[lot["status"]] += 1
        print("orders by status: " + json.dumps(dict(sorted(by_order.items()))) + " (total {})".format(len(res["orders"])))
        print("lots by status: " + json.dumps(dict(sorted(by_lot.items()))) + " (total {})".format(len(res["lots"])))
        print("findings ({}):".format(len(res["findings"])))
        for key, f in sorted(res["findings"].items(), key=lambda kv: (kv[1]["deadline"], -kv[1]["baskets"], kv[0])):
            extra = "".join(", {} {}".format(k, f[k]) for k in ("orders", "stores", "lots", "units") if k in f)
            print("  {}: deadline {}, baskets {}{}".format(key, f["deadline"], f["baskets"], extra))
    print("elapsed: {:.2f} s".format(time.time() - started))
    sys.exit(0)
