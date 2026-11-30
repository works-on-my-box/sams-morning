"""Sam's first screen on two datasets: the snapshot of Friday 11 Dec and Monday 14 Dec (the snapshot after
tools/weekend_replay.py), computed from the CSV files only, without the app.

The count is the one of tests/test_morning_numbers.py (the same rules, checked against its compute() by
tests/check_weekend_replay.py) with three additions the screen needs: the short baskets of every day, extra
supply (a purchase order placed today) and shipments moved by some days. Default rules of the screen: the rest
of partly shipped orders counts (partial=1), shipments in transit arrive on ETA plus the supplier's cautious
delay (delay=cautious), orders are taken out of the plan of their days (netting=consume).

On top of the count:
- three tiers: this week's store orders (all, from stock, waiting for shipments in transit, cannot be made,
  past due), the plan (baskets that cannot be made, the day the item runs out), stock lots (will not ship before
  their ship-by day, already past it, expired);
- the decisions of types 1-4 (type 5, damp weather, comes from the forecast, not from these files), in the
  order of the screen: the biggest decision due by the Sunday of the screen's week first (baskets, then dollars),
  then the rest by their last day (the deadline, or today when it is past), baskets, then dollars;
- for "order now": three options, each with units, dollars, arrival, baskets it saves, baskets still short in
  the window this order controls, baskets no order of today can save.

Run: python3 tests/monday_numbers.py [--monday] [--dataset DIR] [--key a.b.c]
(--monday: the weekend replay of DIR, in memory; --key: one number of the answer).
"""
import argparse
import json
import math
import os
import sys
from collections import defaultdict
from datetime import date
from fractions import Fraction

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "tools"))
from test_morning_numbers import Unit, day_no, day_str, nearest_rank, read_dataset, stamp  # noqa: E402

SNAPSHOT, MONDAY, HORIZON = "2026-12-11", "2026-12-14", "2027-01-31"
SCREEN = {"delay": "cautious", "partial": 1, "netting": "consume"}
SHORT_EPS = 1e-6
WINDOW_DAYS = 7          # today's order covers the days until next Monday's order arrives
SAFETY_SHIFT_DAYS = 7    # "orders are made even if every shipment in transit is a week later"


def monday_rows(folder):
    """rows(name) of the weekend replay of `folder`, in memory."""
    import weekend_replay
    tables, _ = weekend_replay.replay(folder)
    return lambda name: tables[name].rows


def count(rows, as_of, min_days=21, delay="cautious", partial=1, netting="consume", horizon=HORIZON,
          extra=(), shift=None):
    """The count of tests/test_morning_numbers.py, plus the short baskets of every day.
    extra: [(item, quantity, arrival day "YYYY-MM-DD")] purchase lines placed today, used after the other supply;
    shift: {shipment id: days} added to the ETA of shipments in transit."""
    a0, hz = day_no(as_of), day_no(horizon)
    shift = shift or {}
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
        suppliers[sid] = {"allowanceDays": allowance[sid], "leadDays": nearest_rank(leads[sid], Fraction(1, 2)),
                          "name": r["Name"]}

    stock, ships, buys = defaultdict(list), defaultdict(list), defaultdict(list)
    lots = []
    for r in rows("productInventory.csv"):
        q = float(r["Quantity"])
        if q > 0:
            u = Unit("stock", q, None, r["ProductId"], lot_id=r["id"], expiry_day=day_no(r["ExpirationDate"]))
            stock[r["ProductId"]].append((stamp(r["ExpirationDate"]), r["id"], u))
            lots.append((r["id"], r["ProductId"], u, stamp(r["ExpirationDate"])))
    ship_row = {s["ID"]: s for s in rows("supplyShipments.csv")}
    arrival_of = {}
    taken_on_line = defaultdict(float)
    for r in rows("supplyShipmentLines.csv"):
        taken_on_line[r["OrderLineId"]] += float(r["Quantity"])
        s = ship_row[r["ShipmentId"]]
        if s["Status"].lower() == "shipped":
            arrival = max(a0, day_no(s["ETA"]) + allowance[s["SupplierId"]] + shift.get(s["ID"], 0))
            arrival_of[s["ID"]] = arrival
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
    for i, (item, qty, arrives) in enumerate(extra):
        if qty > 0:
            unit = Unit("buy", float(qty), "today-{}".format(i), item, supplier=None, from_day=day_no(arrives))
            buys[item].append((day_no(arrives), "~today", "~today-{}".format(i), unit))
    supply = {}
    for c in set(stock) | set(ships) | set(buys):
        supply[c] = ([x[2] for x in sorted(stock[c], key=lambda x: x[:2])]
                     + [x[3] for x in sorted(ships[c], key=lambda x: x[:3])]
                     + [x[3] for x in sorted(buys[c], key=lambda x: x[:3])])

    def usable(u, t):
        return u.expiry_day >= t + min_days if u.kind == "stock" else u.from_day <= t

    def grab(comp, need, t):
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
                           "fileStatus": r["Status"], "csd": csd, "ship": max(a0, csd),
                           "baskets": sum(by_product.values()), "by_product": by_product, "need": need,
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
            o["status"], o["took"] = "short", []
            continue
        o["took"] = got
        for u, n in got:
            u.left -= n
        o["status"] = "waiting" if any(u.kind != "stock" for u, _ in got) else "fromStock"

    ordered = defaultdict(float)
    for o in orders:
        for p, n in o["by_product"].items():
            ordered[(p, o["csd"])] += n
    demand = defaultdict(float)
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
    p_baskets, p_short, c_short, c_first = defaultdict(float), defaultdict(float), defaultdict(float), {}
    by_day = []  # (day, product, short baskets, limiting items)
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
            if w - can > SHORT_EPS:
                p_short[p] += w - can
                limits = sorted(c for c, q in bom[p].items() if avail[c] / q < w - SHORT_EPS)
                by_day.append((t, p, w - can, limits))
                for c in limits:
                    c_short[c] += w - can
                    c_first.setdefault(c, t)

    price = {}
    value, qty = defaultdict(float), defaultdict(float)
    for r in rows("purchaseOrderLines.csv"):
        value[r["ProductId"]] += float(r["Value"])
        qty[r["ProductId"]] += float(r["Quantity"])
    for c in qty:
        price[c] = value[c] / qty[c] if qty[c] else 0.0
    lot_state = []
    for lot_id, comp, u, exp in lots:
        if exp < stamp(as_of):
            status = "expired"
        elif exp < stamp(day_str(a0 + min_days)):
            status = "pastBoundary"
        elif u.expiry_day - min_days > hz:
            status = "later"
        else:
            status = "wontMakeIt" if u.left >= 0.5 else "used"
        lot_state.append({"id": lot_id, "item": comp, "status": status, "left": u.left, "orig": u.orig,
                          "boundary": u.expiry_day - min_days, "usd": u.left * price.get(comp, 0.0)})

    # the facts of "order now" the findings of test_morning_numbers.py use
    usual = defaultdict(lambda: defaultdict(int))
    for r in rows("supplyShipmentLines.csv"):
        usual[r["ProductId"]][ship_row[r["ShipmentId"]]["SupplierId"]] += 1
    thresholds = {r["ProductId"]: (float(r["UpperThreshold"]), float(r["LowerThreshold"]))
                  for r in rows("inventoryThresholds.csv")}
    items = {}
    for c in sorted(set(c_first) | set(thresholds)):
        pool = supply.get(c, [])
        on_hand = sum(u.orig for u in pool if u.kind == "stock" and u.expiry_day >= a0 + min_days)
        upper, lower = thresholds.get(c, (None, None))
        ranked = sorted(usual[c].items(), key=lambda kv: (-kv[1], kv[0]))
        supplier = ranked[0][0] if ranked else None
        items[c] = {"usableOnHand": on_hand, "upper": upper, "lower": lower,
                    "belowLower": lower is not None and on_hand < lower, "inPool": bool(pool),
                    "inTransit": sum(u.orig for u in pool if u.kind == "ship"),
                    "openPurchases": sum(u.orig for u in pool if u.kind == "buy"),
                    "supplier": supplier, "secondSupplier": ranked[1][0] if len(ranked) > 1 else None,
                    "leadDays": suppliers[supplier]["leadDays"] + allowance[supplier] if supplier else None}

    product_price = {}
    for r in rows("salesOrderLines.csv"):
        product_price.setdefault(r["ProductId"], float(r["Value"]))
    return {"asOf": as_of, "a0": a0, "hz": hz, "orders": orders, "planBaskets": sum(p_baskets.values()),
            "byProduct": {p: (p_baskets[p], p_short[p]) for p in plan_products}, "byDay": by_day,
            "itemShort": dict(c_short), "itemFirst": c_first, "lots": lot_state, "price": price,
            "productPrice": product_price, "suppliers": suppliers, "items": items, "arrivalOf": arrival_of,
            "shipRow": ship_row, "bom": bom, "demand": demand}


# ---------------------------------------------------------------------------------------------- the screen

def group(items):
    return {"orders": len(items), "baskets": round(sum(o["baskets"] for o in items)),
            "stores": len({o["customer"] for o in items}), "usd": round(sum(o["value"] for o in items), 2)}


def split(items):
    """The group, and the same numbers for orders not started and for partly shipped ones."""
    g = group(items)
    g["notStarted"] = group([o for o in items if o["fileStatus"].lower() == "open"])
    g["partlyShipped"] = group([o for o in items if o["fileStatus"].lower() != "open"])
    return g


def week_of(a0):
    monday = a0 + (-date.fromordinal(a0).weekday()) % 7
    return monday, monday + 6


def short_baskets(res, item=None, start=None, end=None):
    """Plan baskets short on days start <= t < end (limited by `item` when given)."""
    return sum(n for t, _, n, limits in res["byDay"]
               if (item is None or item in limits) and (start is None or t >= start) and (end is None or t < end))


def total_short(res):
    return sum(n for _, _, n, _ in res["byDay"])


def orders_short(res):
    return sum(o["status"] == "short" for o in res["orders"])


def tier_orders(res):
    a0 = res["a0"]
    monday, sunday = week_of(a0)
    week = [o for o in res["orders"] if monday <= o["csd"] <= sunday]
    past = [o for o in res["orders"] if o["csd"] < a0]
    waiting = [o for o in week if any(u.kind == "ship" for u, _ in o["took"])]
    shipments = sorted({u.ref for o in waiting for u, _ in o["took"] if u.kind == "ship"},
                       key=lambda s: (res["arrivalOf"][s], s))
    nearest = None
    if shipments:
        s = res["shipRow"][shipments[0]]
        nearest = {"shipment": s["ID"], "supplier": s["SupplierId"], "name": res["suppliers"][s["SupplierId"]]["name"],
                   "arrives": day_str(res["arrivalOf"][s["ID"]]), "eta": s["ETA"][:10]}
    return {"week": {"from": day_str(monday), "to": day_str(sunday)},
            "all": split(week),
            "fromStock": split([o for o in week if o["status"] == "fromStock"]),
            "waitingShipments": dict(split(waiting), shipments=len(shipments), nearest=nearest),
            "waitingPurchasesOnly": split([o for o in week if o["status"] == "waiting" and o not in waiting]),
            "short": split([o for o in week if o["status"] == "short"]),
            "beforeWeek": split([o for o in res["orders"] if a0 <= o["csd"] < monday]),
            "pastDue": dict(split(past), short=sum(o["status"] == "short" for o in past))}


def tier_stock(res):
    out = {}
    for status in ("wontMakeIt", "pastBoundary", "expired"):
        ls = [x for x in res["lots"] if x["status"] == status]
        out[status] = {"lots": len(ls), "units": round(sum(x["left"] for x in ls)), "usd": round(sum(x["usd"] for x in ls), 2)}
    whole = sum(x["orig"] for x in res["lots"])
    part = sum(x["orig"] for x in res["lots"] if x["status"] in ("pastBoundary", "expired"))
    out["task4ExpiringInventory"] = {"units": round(part), "of": round(whole), "pct": round(100 * part / whole, 1)}
    return out


def stake(worse, better):
    """What `worse` cannot make and `better` can: orders (short in worse only), plan baskets, first plan day."""
    ok = {o["id"] for o in better["orders"] if o["status"] != "short"}
    days_w, days_b = defaultdict(float), defaultdict(float)
    for t, _, n, _ in worse["byDay"]:
        days_w[t] += n
    for t, _, n, _ in better["byDay"]:
        days_b[t] += n
    diff = [t for t in sorted(set(days_w) | set(days_b)) if days_w[t] - days_b[t] > SHORT_EPS]
    return {"orders": [o for o in worse["orders"] if o["status"] == "short" and o["id"] in ok],
            "planBaskets": total_short(worse) - total_short(better), "firstPlanDay": diff[0] if diff else None}


def brief(x):
    return {"orders": len(x["orders"]), "baskets": round(sum(o["baskets"] for o in x["orders"])),
            "planBaskets": round(x["planBaskets"], 1),
            "firstPlanDay": day_str(x["firstPlanDay"]) if x["firstPlanDay"] is not None else None}


def order_decisions(out, a0):
    """The order of the list: the biggest decision due by the Sunday of the screen's week (baskets, then dollars) first,
    group "top"; then the rest, group "rest", by their last day (the deadline, or today when it is past), baskets,
    then dollars."""
    sunday = week_of(a0)[1]
    size = lambda d: (-round(d["baskets"]), -round(d["usd"], 2), d["type"], d["object"])
    due = sorted((d for d in out if d["deadline"] <= sunday), key=size)
    top = due[0] if due else None
    rest = sorted((d for d in out if d is not top), key=lambda d: (max(d["deadline"], a0),) + size(d))
    for d in out:
        d["group"] = "top" if d is top else "rest"
    return ([top] if top else []) + rest


def decisions(rows, res, rules):
    """The decisions of types 1-4 and the "watch" rows, each with its deadline, baskets and dollars."""
    a0, out, watch = res["a0"], [], []
    sunday = week_of(a0)[1]
    # type 1: order now; an item below its lower threshold that limits nothing is only watched
    for c, it in sorted(res["items"].items()):
        limits = c in res["itemFirst"]
        if not (limits or (it["inPool"] and it["belowLower"])):
            continue
        if not limits:
            watch.append({"item": c, "usableOnHand": round(it["usableOnHand"]), "lowerThreshold": it["lower"]})
            continue
        first = res["itemFirst"][c]
        order_by = first - it["leadDays"]
        deadline = a0 if it["belowLower"] else max(a0, order_by)
        baskets = res["itemShort"][c]
        usd = sum(n * res["productPrice"][p] for t, p, n, limits_ in res["byDay"] if c in limits_)
        out.append({"type": 1, "object": c, "deadline": deadline, "baskets": baskets, "usd": usd,
                    "firstShortDay": day_str(first), "orderBy": day_str(order_by), "belowLower": it["belowLower"],
                    "usableOnHand": round(it["usableOnHand"]), "lowerThreshold": it["lower"]})
    # type 2: shipments that hold orders, only with a stake (rule of the screen, P3)
    in_transit = defaultdict(list)
    for sid, s in res["shipRow"].items():
        if s["Status"].lower() == "shipped":
            in_transit[s["SupplierId"]].append(sid)
    beyond = max(day_no(s["DeliveryDate"]) - day_no(s["ETA"]) for s in res["shipRow"].values() if s["DeliveryDate"])
    took = defaultdict(set)  # shipment -> orders that took units from it
    for o in res["orders"]:
        for u, _ in o["took"]:
            if u.kind == "ship":
                took[u.ref].add(o["id"])
    type2 = {}
    for sid in sorted(in_transit):
        allow = res["suppliers"][sid]["allowanceDays"]
        # (a) what the supplier's cautious delay costs: the count with its shipments on their ETA
        stake_a = stake(res, count(rows, res["asOf"], **rules, shift={x: -allow for x in in_transit[sid]}))
        # (b) shipments later than any delivery of the data: what cannot be made without them
        late = [x for x in in_transit[sid] if day_no(res["shipRow"][x]["ETA"]) <= a0 - beyond]
        stake_b = stake(count(rows, res["asOf"], **rules, shift={x: 10 ** 4 for x in late}), res) if late else None
        more = stake(count(rows, res["asOf"], **rules, shift={x: allow for x in in_transit[sid]}), res)
        type2[sid] = {"inTransit": len(in_transit[sid]), "stakeOfCautiousDelay": brief(stake_a),
                      "laterThanAnyDelivery": len(late), "ordersTakingFromThose": len({o for x in late for o in took[x]}),
                      "stakeWithoutThose": brief(stake_b) if stake_b else None, "stakeOfOneMoreCautiousDelay": brief(more)}
        hit = [x for x in (stake_a, stake_b) if x and (x["orders"] or x["planBaskets"] > SHORT_EPS)]
        if hit:
            ords = {o["id"]: o for x in hit for o in x["orders"]}.values()
            plan = max(x["planBaskets"] for x in hit)
            first = min([o["ship"] for o in ords] + [x["firstPlanDay"] for x in hit if x["firstPlanDay"] is not None])
            out.append({"type": 2, "object": sid, "deadline": max(a0, first),
                        "baskets": sum(o["baskets"] for o in ords) + plan, "usd": sum(o["value"] for o in ords),
                        "detail": type2[sid]})
    # type 3: lots that will not ship, at most four rows
    rows3 = [("will not ship, boundary this week", lambda x: x["status"] == "wontMakeIt" and x["boundary"] <= sunday),
             ("will not ship, boundary later", lambda x: x["status"] == "wontMakeIt" and x["boundary"] > sunday),
             ("already past the ship-by day", lambda x: x["status"] == "pastBoundary"),
             ("expired", lambda x: x["status"] == "expired")]
    for name, pick in rows3:
        ls = [x for x in res["lots"] if pick(x)]
        if ls:
            deadline = max(a0, min(x["boundary"] for x in ls)) if "boundary" in name else a0
            out.append({"type": 3, "object": name, "deadline": deadline, "baskets": 0,
                        "usd": sum(x["usd"] for x in ls), "lots": len(ls), "units": round(sum(x["left"] for x in ls)),
                        "items": sorted({x["item"] for x in ls})})
    # type 4: orders past due
    past = [o for o in res["orders"] if o["csd"] < a0]
    if past:
        g = split(past)
        out.append({"type": 4, "object": "orders past due", "deadline": a0, "baskets": g["baskets"], "usd": g["usd"],
                    "orders": g["orders"], "stores": g["stores"], "notStarted": g["notStarted"]["orders"],
                    "partlyShipped": g["partlyShipped"]["orders"]})
    for d in out:
        d["deadlineToday"] = d["deadline"] <= a0
    out = order_decisions(out, a0)
    return out, watch, type2


def rnd(x):
    """Baskets on the screen: half up after 6 decimals (sums of day fractions in another order give x.5 and x.4999...)."""
    return int(math.floor(round(x, 6) + 0.5))


def order_now_options(rows, res, rules, item):
    """The three options of "order now" for one item (rule of the screen, P3 with s208, sections 2 and 3).
    The baskets of the finding (the plan baskets the item limits, before any order) = can't save (days before the
    earliest arrival of an order of today) + short in the window (the week the order protects: from its arrival, 7
    days) + after the window. Each option: closes in the window = short in the window before the order minus what
    is still short there after it (remains); can't save and after the window are the numbers before the order; next
    order by = the first day after the window the item still limits, minus its lead time. Wait: the last day an
    order loses no basket of the window, and the baskets lost by the order day."""
    a0, it = res["a0"], res["items"][item]
    arrive = a0 + it["leadDays"]
    end = arrive + WINDOW_DAYS
    base_total = total_short(res)
    cant, inside, beyond = (short_baskets(res, item, a0, arrive), short_baskets(res, item, arrive, end),
                            short_baskets(res, item, end))

    def with_order(qty, when=arrive):
        return count(rows, res["asOf"], **rules, extra=[(item, qty, day_str(when))])

    def effect(r, qty):
        remains = short_baskets(r, None, arrive, end)
        later = [t for t, _, _, limits in r["byDay"] if item in limits and t >= end]
        e = {"closes": rnd(inside) - rnd(remains), "remains": rnd(remains), "cantSave": rnd(cant), "beyond": rnd(beyond),
             "nextOrderBy": day_str(max(a0, later[0] - it["leadDays"])) if later and qty else None,
             "netTo31Jan": rnd(base_total - total_short(r)), "otherComponent": None}
        # another component runs short sooner after the order: the plan to the horizon gains fewer baskets than the
        # order closes in the window
        closes, net = inside - remains, base_total - total_short(r)
        sooner = sorted((t, c) for c, t in r["itemFirst"].items() if c != item and t < res["itemFirst"].get(c, r["hz"] + 1))
        if qty and rnd(closes) - rnd(net) >= 1 and sooner:
            t, c = sooner[0]
            e["otherComponent"] = {"item": c, "runsOutOn": day_str(t), "orderBy": day_str(max(a0, t - r["items"][c]["leadDays"])),
                                   "baskets": rnd(closes - net)}
        return e

    # option 1: the shortage of the plan in the window, found as the smallest order that leaves the item limiting
    # no day of the window
    hi = sum(n * res["bom"][p][item] for (t, p), n in res["demand"].items() if arrive <= t < end and item in res["bom"][p])
    hi = math.ceil(hi) + 1
    while short_baskets(with_order(hi), item, arrive, end) > SHORT_EPS:
        hi *= 2  # store orders of the window can take the new units first
    lo = 0
    while lo < hi:
        mid = (lo + hi) // 2
        if short_baskets(with_order(mid), item, arrive, end) > SHORT_EPS:
            lo = mid + 1
        else:
            hi = mid
    q1 = lo
    r1 = with_order(q1)
    q2 = max(0, round(it["upper"] - it["usableOnHand"] - it["inTransit"])) if it["upper"] is not None else 0
    r2 = with_order(q2)
    in_window = short_baskets(r1, None, arrive, end)
    lost = {day_str(a0 + k): rnd(short_baskets(with_order(q1, arrive + k), None, arrive, end) - in_window)
            for k in range(1, WINDOW_DAYS + 1)}  # the same order placed k days later
    free = a0  # the last day an order loses no basket of the window
    for k in range(1, WINDOW_DAYS + 1):
        if lost[day_str(a0 + k)]:
            break
        free = a0 + k
    need = defaultdict(float)
    for (t, p), n in res["demand"].items():
        if item in res["bom"][p]:
            need[t] += n * res["bom"][p][item]
    window_need = [need[t] for t in range(arrive, end)]
    price = res["price"][item]
    return {
        "arrives": day_str(arrive), "window": {"from": day_str(arrive), "to": day_str(end - 1)},
        "finding": {"baskets": rnd(cant + inside + beyond), "cantSave": rnd(cant), "inWindow": rnd(inside), "beyond": rnd(beyond)},
        "order the window": dict(effect(r1, q1), units=q1, usd=round(q1 * price, 2), arrives=day_str(arrive),
                                 shortAfterWindowAfterOrder=rnd(short_baskets(r1, item, end))),
        "order to the upper threshold": dict(effect(r2, q2), units=q2, usd=round(q2 * price, 2), arrives=day_str(arrive)),
        "wait": dict(effect(res, 0), units=0, usd=0, freeUntil=day_str(free), lostIfOrderedOn=lost),
        "why": {"upperThreshold": it["upper"], "planNeedPerDayInWindow": [round(min(window_need)), round(max(window_need))],
                "upperThresholdIsDaysOfPlan": [round(it["upper"] / max(window_need), 1), round(it["upper"] / min(window_need), 1)]
                if it["upper"] and min(window_need) > 0 else None,
                "unitPrice": round(price, 4)},
    }


def screen(rows, as_of, rules=None):
    rules = dict(SCREEN, **(rules or {}))
    res = count(rows, as_of, **rules)
    a0 = res["a0"]
    tier1 = tier_orders(res)
    moved = {sid: SAFETY_SHIFT_DAYS for sid, s in res["shipRow"].items() if s["Status"].lower() == "shipped"}
    safe = count(rows, as_of, **rules, shift=moved)
    monday, sunday = week_of(a0)
    week_short = [o for o in safe["orders"] if monday <= o["csd"] <= sunday and o["status"] == "short"]
    tier1["safetySentenceTrue"] = not week_short
    tier1["ifAllShipmentsWeekLater"] = {"weekShort": group(week_short),
                                        "anyOrderShort": orders_short(safe),
                                        "pastDueShort": sum(o["csd"] < a0 and o["status"] == "short" for o in safe["orders"])}
    by_item = {c: {"short": round(n), "firstShortDay": day_str(res["itemFirst"][c])} for c, n in sorted(res["itemShort"].items())}
    tier2 = {"short": round(total_short(res)), "baskets": round(res["planBaskets"]),
             "firstShortDay": day_str(min(t for t, _, _, _ in res["byDay"])) if res["byDay"] else None,
             "byItem": by_item,
             "byProduct": {p: {"baskets": round(b), "short": round(s)} for p, (b, s) in sorted(res["byProduct"].items()) if s > 0}}
    tier3 = tier_stock(res)
    found, watch, type2 = decisions(rows, res, rules)
    earliest = a0 + min(it["leadDays"] for it in res["items"].values() if it["leadDays"] is not None)
    plan_found = sum(d["baskets"] for d in found if d["type"] == 1)
    order_found = sum(d["baskets"] for d in found if d["type"] in (2, 4))
    strip = {"decisions": len(found), "made": 0, "withoutDecisionBaskets": round(plan_found + order_found),
             "orders": round(order_found), "plan": round(plan_found), "decidedWaiting": 0,
             "tooLateForAnyDecisionToday": round(short_baskets(res, None, a0, earliest)),
             "earliestArrivalOfTodaysOrder": day_str(earliest)}
    top = []
    for d in found[:5]:
        row = {k: (day_str(v) if k == "deadline" else round(v, 2) if isinstance(v, float) else v) for k, v in d.items()}
        if d["type"] == 1:
            row["options"] = order_now_options(rows, res, rules, d["object"])
        top.append(row)
    sun = date.fromordinal(sunday)
    return {"asOf": as_of, "rules": rules, "suppliers": res["suppliers"], "tier1": tier1, "tier2": tier2, "tier3": tier3,
            "strip": strip, "sortRule": "Sorted: the biggest decision due by {:%a} {} {:%b} first (baskets, then dollars), then the rest by last day".format(sun, sun.day, sun),
            "decisions": [{k: (day_str(v) if k == "deadline" else round(v, 2) if isinstance(v, float) else v)
                                           for k, v in d.items() if k != "detail"} for d in found],
            "firstFive": top, "watch": watch, "type2": type2,
            "top": {"type": found[0]["type"], "object": found[0]["object"]} if found else None}


DAMP_CATEGORY, DAMP_ITEMS = "Cookies", {"PART001"}


def damp_goods(rows, as_of, min_days=21, location="LOC-WARE-001"):
    """Goods sensitive to damp air on the shelf on asOf (CrunchCo rule: the product category Cookies and Candy Canes):
    lots of the warehouse with units left, not expired at asOf 00:00, dollars at the average purchase price; those that
    can ship by the 21-day rule apart, and the numbers of each item."""
    sens = {r["ID"] for r in rows("products.csv") if r["Category"] == DAMP_CATEGORY} | DAMP_ITEMS
    value, qty = defaultdict(float), defaultdict(float)
    for r in rows("purchaseOrderLines.csv"):
        value[r["ProductId"]] += float(r["Value"])
        qty[r["ProductId"]] += float(r["Quantity"])
    price = {c: value[c] / qty[c] for c in qty if qty[c]}
    start = as_of + " 00:00:00"
    edge = day_str(day_no(as_of) + min_days) + " 00:00:00"
    total, ship, by = [0, 0.0, 0.0], [0, 0.0, 0.0], defaultdict(lambda: [0, 0.0, 0.0])
    for r in rows("productInventory.csv"):
        p, q, exp = r["ProductId"], float(r["Quantity"]), r["ExpirationDate"]
        if p not in sens or q <= 0 or r["LocationId"] != location or (exp and exp < start):
            continue
        v = q * price.get(p, 0.0)
        for x in (total, by[p]) + ((ship,) if not exp or exp >= edge else ()):
            x[0], x[1], x[2] = x[0] + 1, x[1] + q, x[2] + v
    fix = lambda x: {"lots": x[0], "units": round(x[1]), "usd": round(x[2], 2)}
    return {"exposed": fix(total), "canShip": fix(ship), "byItem": {p: [x[0], round(x[1]), round(x[2], 2)] for p, x in sorted(by.items())}}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dataset", default=os.path.join(os.path.dirname(HERE), "dataset"))
    ap.add_argument("--monday", action="store_true")
    ap.add_argument("--key")
    a = ap.parse_args()
    rows = monday_rows(a.dataset) if a.monday else read_dataset(a.dataset)
    out = screen(rows, MONDAY if a.monday else SNAPSHOT)
    if a.key:
        for k in a.key.split("."):
            out = out[int(k)] if isinstance(out, list) else out[k]
    print(json.dumps(out, indent=1, default=str))


if __name__ == "__main__":
    main()
