/// Usable stock by date: one count over the SCO tables (SQL) that gives the three tiers of Sam's morning screen
/// and the findings behind them. What comes in: stock lots from asOf (a lot is usable on a day when it expires
/// at least minDays days later, the Next-Expiring Lot rule), supply shipments in transit on their ETA plus the
/// supplier's delay (from its delivered shipments, as in the supplier KPI; by default the cautious one), the rest of the open purchase
/// orders on their requested delivery date plus the same delay (not the app's own orders of Sam's choices,
/// HolidayRush.Morning.Order). What goes out: the open store orders by ship
/// date, whole or not at all, before the plan; then the demand plan day by day (DemandPlan.DailyDemand, net of
/// the open orders of the same plan period), both through the bill of materials. First used first: stock lots by
/// expiration, then shipments by arrival, then purchase orders.
/// Out: "openOrders" (this week's store orders: from stock, waiting for shipments in transit, short; past-due orders;
/// each group with the orders not started and the partly shipped ones apart), "plan" (plan
/// baskets that cannot be assembled on their day), "stock" (lots that will not ship before their ship-by day,
/// expired lots), "findings" (decisions of types 1-4: order now, shipments that hold orders, lots that will not
/// ship, past-due orders). Usage: write ##class(HolidayRush.Morning.UsableStock).Count()
/// Rules: asOf (default: the app's asOf), delay "cautious" (default: the supplier's 80th percentile delay) or "normal"
/// (its median), partial 1 (default: the rest of partly shipped store orders counts; each order group also gives the
/// partly shipped orders apart) or 0 (orders not started only), netting "consume" (the open orders of a plan period
/// are part of its plan) or "add" (orders on top of the plan).
/// What if: extra, a JSON list of new orders [{"comp", "qty", "arrival"}], adds them as purchases arriving on their day;
/// daily, a component, adds "planDays": for each day the plan baskets short by product of the products made with it,
/// the component's units they lack ("shortUnits") and the plan's need of it ("need"); relax, JSON {"days": 14, "lots":
/// [lot ids]}, lets those lots ship with that many days of shelf life left instead of minDays (an offer to stores that
/// take less; the statuses and ship-by days of the lots stay those of minDays); shift, JSON {shipment uid: days}, moves
/// the arrival of those shipments in transit by that many days (10000: they do not come).
/// detail 2: detail 1 and, exactly, what is left of each stock lot with its component, ship-by day and status
/// ("lotsExact"), the purchase price of each component ("price"), each store order past due ("pastDueOrders") and the
/// baskets of each store order ("orderBaskets"), the plan of each product unrounded with the components that limit it
/// ("planExact").
Class HolidayRush.Morning.UsableStock
{

/// Days of shelf life a lot must still have on the day it ships (the Next-Expiring Lot rule).
Parameter MINDAYS = 21;

/// Last day of the demand plan the count looks at.
Parameter HORIZON = "2027-01-31";

ClassMethod Count(asOf As %String = "", delay As %String = "cautious", partial As %Integer = 1, netting As %String = "consume", detail As %Integer = 0, extra As %String = "", daily As %String = "", relax As %String = "", shift As %String = "") As %String [ Language = python ]
{
import collections, datetime, json, time, iris

started = time.perf_counter()
D = datetime
if not asOf:
    asOf = iris.cls("HolidayRush.AsOf").Date()
as_of = D.date.fromisoformat(asOf)
min_days = int(iris.cls("HolidayRush.Morning.UsableStock")._GetParameter("MINDAYS"))
horizon = D.date.fromisoformat(iris.cls("HolidayRush.Morning.UsableStock")._GetParameter("HORIZON"))
md = D.timedelta(days=min_days)
pct = {"normal": (1, 2), "cautious": (4, 5)}[delay]
partial = int(partial or 0)
daily_comp = daily or ""
EPS = 1e-9


def rows(sql):
    stmt = iris.sql.prepare(sql)
    out = []
    rs = stmt.execute()
    cols = [c.strip() for c in sql.split(" FROM ")[0][len("SELECT "):].split(",")]
    for r in rs:
        out.append(dict(zip(cols, r)))
    return out


def day(v):
    return D.date.fromisoformat(str(v)[:10])


def num(v):
    return float(v) if v not in (None, "") else 0.0


def rank(values, p):
    # nearest rank: the ceil(p * n)-th smallest value, p a fraction (numerator, denominator), in whole numbers
    v = sorted(values)
    return v[max(0, -(-p[0] * len(v) // p[1]) - 1)] if v else 0


product = {r["uid"]: r for r in rows("SELECT uid, name, productFamily FROM SC_Data.Product")}
supplier_name = {r["uid"]: r["name"] for r in rows("SELECT uid, name FROM SC_Data.Supplier")}
store_name = {r["uid"]: r["name"] for r in rows("SELECT uid, name FROM SC_Data.Customer")}
bom = collections.defaultdict(list)
for b in rows("SELECT productId, itemId, quantity, isAlternate FROM SC_Data.BOM"):
    if not int(b["isAlternate"] or 0):
        bom[b["productId"]].append((b["itemId"], num(b["quantity"])))
for p in bom:
    bom[p].sort()
threshold = {r["productId"]: r for r in rows("SELECT uid, productId, quantityLowerThreshold, quantityUpperThreshold FROM SC_Data.InventoryThreshold")}
po = {r["uid"]: r for r in rows("SELECT uid, supplierId, orderStatus, orderPlacedDate, requestedDeliveryDate FROM SC_Data.PurchaseOrder")}
# the lines of the app's own purchase orders (Sam's choices, HolidayRush.Morning.Order) are left out of the supply pool
# and of the purchase price: the demo seats share one SCO, and an order of one seat must not change the numbers of another
mine = iris.cls("HolidayRush.Morning.Order")._GetParameter("PREFIX")
pol = [l for l in rows("SELECT uid, purchaseOrderId, productId, quantity, value FROM SC_Data.PurchaseOrderLine")
       if not str(l["purchaseOrderId"] or "").startswith(mine)]
sup = {r["uid"]: r for r in rows("SELECT uid, supplierId, status, estimatedTimeOfArrival, committedTimeOfArrival, actualTimeOfArrival, purchaseOrder FROM SC_Data.SupplyShipment")}
supl = rows("SELECT uid, supplyShipmentId, productId, quantityShipped, purchaseOrderLineId FROM SC_Data.SupplyShipmentLine")

# --- suppliers: usual delay (days late against the committed date, delivered shipments) and lead time
late = collections.defaultdict(list)
lead = collections.defaultdict(list)
for s in sup.values():
    if s["actualTimeOfArrival"]:
        late[s["supplierId"]].append((day(s["actualTimeOfArrival"]) - day(s["committedTimeOfArrival"])).days)
    p = po.get(s["purchaseOrder"])
    if p and s["committedTimeOfArrival"]:
        lead[s["supplierId"]].append((day(s["committedTimeOfArrival"]) - day(p["orderPlacedDate"])).days)
allow = {k: max(0, rank(v, pct)) for k, v in late.items()}
lead_days = {k: rank(v, (1, 2)) for k, v in lead.items()}
lines_by = collections.defaultdict(collections.Counter)
for l in supl:
    s = sup.get(l["supplyShipmentId"])
    if s:
        lines_by[l["productId"]][s["supplierId"]] += 1
usual = {c: sorted(n.items(), key=lambda kv: (-kv[1], kv[0])) for c, n in lines_by.items()}
price_sum, price_qty = collections.Counter(), collections.Counter()
for l in pol:
    price_sum[l["productId"]] += num(l["value"])
    price_qty[l["productId"]] += num(l["quantity"])
price = {c: price_sum[c] / price_qty[c] for c in price_qty if price_qty[c]}

shifted = {k: int(v) for k, v in json.loads(shift).items()} if shift else {}

# --- the supply pool of each component: stock lots, shipments in transit, open purchase order lines
pool = collections.defaultdict(list)
lots = []
for r in rows("SELECT uid, productId, quantity, expirationDate FROM SC_Data.ProductInventory WHERE quantity > 0"):
    q = num(r["quantity"])
    x = {"kind": "stock", "comp": r["productId"], "id": r["uid"], "qty": q, "left": q, "from": as_of,
         "exp": str(r["expirationDate"]), "expd": day(r["expirationDate"])}
    lots.append(x)
    pool[x["comp"]].append(x)
shipped_po_line = collections.Counter()
transit = []
for l in supl:
    shipped_po_line[l["purchaseOrderLineId"]] += num(l["quantityShipped"])
    s = sup.get(l["supplyShipmentId"])
    if s and str(s["status"]).upper() == "SHIPPED":
        q = num(l["quantityShipped"])
        t = max(as_of, day(s["estimatedTimeOfArrival"]) + D.timedelta(days=allow.get(s["supplierId"], 0) + shifted.get(s["uid"], 0)))
        x = {"kind": "shipment", "comp": l["productId"], "id": s["uid"], "line": l["uid"], "qty": q, "left": q, "from": t,
             "exp": None, "supplier": s["supplierId"], "eta": str(s["estimatedTimeOfArrival"])[:10], "committed": str(s["committedTimeOfArrival"])[:10]}
        transit.append(x)
        pool[x["comp"]].append(x)
purchases = []
for l in pol:
    p = po.get(l["purchaseOrderId"])
    if not p or str(p["orderStatus"]).upper() not in ("OPEN", "PARTIALSHIP"):
        continue
    q = num(l["quantity"]) - shipped_po_line[l["uid"]]
    if q > 0:
        t = max(as_of, day(p["requestedDeliveryDate"]) + D.timedelta(days=allow.get(p["supplierId"], 0)))
        x = {"kind": "po", "comp": l["productId"], "id": p["uid"], "line": l["uid"], "qty": q, "left": q, "from": t,
             "exp": None, "supplier": p["supplierId"], "eta": str(p["requestedDeliveryDate"])[:10], "committed": None}
        purchases.append(x)
        pool[x["comp"]].append(x)
for n, e in enumerate(json.loads(extra) if extra else []):
    q = float(e["qty"])
    x = {"kind": "po", "comp": e["comp"], "id": "new-order-%d" % (n + 1), "line": "", "qty": q, "left": q,
         "from": max(as_of, D.date.fromisoformat(e["arrival"])), "exp": None, "supplier": None, "eta": e["arrival"], "committed": None}
    pool[x["comp"]].append(x)
order_of_use = {"stock": 0, "shipment": 1, "po": 2}
for c in pool:
    pool[c].sort(key=lambda x: (order_of_use[x["kind"]], x["exp"] or "", x["from"], x["id"], x.get("line", "")))


relaxed = json.loads(relax) if relax else {"days": min_days, "lots": []}
relaxed_md, relaxed_lots = D.timedelta(days=int(relaxed["days"])), set(relaxed["lots"])


def usable(x, t):
    return x["left"] > EPS and x["from"] <= t and (x["exp"] is None or x["expd"] >= t + (relaxed_md if x["id"] in relaxed_lots else md))


# --- demand 1: open store orders, whole or not at all, by ship date (before the plan)
so = {r["uid"]: r for r in rows("SELECT uid, customerId, orderStatus, orderValue, orderPlacedDate, committedShipDate FROM SC_Data.SalesOrder")}
statuses = {"OPEN"} | ({"PARTIALSHIP"} if partial else set())
shipped_line = collections.Counter()
for l in rows("SELECT salesOrderLineId, quantityShipped FROM SC_Data.SalesShipmentLine"):
    shipped_line[l["salesOrderLineId"]] += num(l["quantityShipped"])
baskets = collections.defaultdict(collections.Counter)
for l in rows("SELECT uid, salesOrderId, productId, quantity FROM SC_Data.SalesOrderLine"):
    o = so.get(l["salesOrderId"])
    if not o or str(o["orderStatus"]).upper() not in statuses:
        continue
    rest = num(l["quantity"]) - shipped_line[l["uid"]]
    if rest > 0:
        baskets[o["uid"]][l["productId"]] += rest
orders = {}
for u in sorted(baskets, key=lambda u: (max(day(so[u]["committedShipDate"]), as_of), str(so[u]["committedShipDate"]), str(so[u]["orderPlacedDate"]), u)):
    o = so[u]
    t = max(day(o["committedShipDate"]), as_of)
    need = collections.Counter()
    for p, q in baskets[u].items():
        for c, k in bom[p]:
            need[c] += q * k
    takes, short = [], {}
    for c in sorted(need):
        left = need[c]
        for x in pool[c]:
            if left <= EPS:
                break
            if not usable(x, t):
                continue
            q = min(x["left"], left)
            takes.append((x, q))
            left -= q
        if left > EPS:
            short[c] = left
    if not short:
        for x, q in takes:
            x["left"] -= q
    orders[u] = {"day": t, "committed": day(o["committedShipDate"]), "store": o["customerId"], "usd": num(o["orderValue"]),
                 "partly": str(o["orderStatus"]).upper() == "PARTIALSHIP",
                 "baskets": sum(baskets[u].values()), "short": short, "takes": [] if short else [(x, q) for x, q in takes if x["kind"] != "stock"]}
    orders[u]["status"] = "short" if short else ("waiting" if orders[u]["takes"] else "fromStock")

# --- demand 2: the demand plan by day, net of the open orders of the same plan period
ordered = collections.defaultdict(float)  # (product, committed day) -> baskets of open orders
for u, x in orders.items():
    for p, q in baskets[u].items():
        ordered[(p, x["committed"])] += q
daily = collections.defaultdict(float)
for r in rows("SELECT productId, startDate, timeFrameDays, DailyDemand FROM SC_Data.DemandPlan"):
    start = day(r["startDate"])
    days = [start + D.timedelta(days=k) for k in range(int(num(r["timeFrameDays"])))]
    days = [t for t in days if as_of <= t <= horizon]
    if not days:
        continue
    dd = num(r["DailyDemand"])
    total = dd * len(days)
    k = 1.0
    if netting == "consume" and total > 0:
        k = max(0.0, total - sum(ordered[(r["productId"], t)] for t in days)) / total
    for t in days:
        daily[(t, r["productId"])] += dd * k
plan_total, plan_short, plan_first = collections.defaultdict(float), collections.defaultdict(float), {}
limit, limit_first, limit_by = collections.defaultdict(float), {}, collections.defaultdict(collections.Counter)
by_day = collections.defaultdict(list)
for (t, p), w in daily.items():
    by_day[t].append(p)
made_with = {p for p in bom if any(c == daily_comp for c, _ in bom[p])}
plan_days = {}
t = as_of
while t <= horizon:
    for p in sorted(by_day.get(t, [])):
        w = daily[(t, p)]
        if w <= 0:
            continue
        plan_total[p] += w
        avail = {c: sum(x["left"] for x in pool[c] if usable(x, t)) for c, _ in bom[p]}
        can = min([w] + [avail[c] / k for c, k in bom[p]])
        for c, k in bom[p]:
            left = can * k
            for x in pool[c]:
                if left <= EPS:
                    break
                if not usable(x, t):
                    continue
                q = min(x["left"], left)
                x["left"] -= q
                left -= q
        if p in made_with:
            dd = plan_days.setdefault(t.isoformat(), {"short": {}, "need": 0.0})
            dd["need"] += w * dict(bom[p])[daily_comp]
            if w - can > 1e-6:
                dd["short"][p] = w - can
                dd["shortUnits"] = dd.get("shortUnits", 0.0) + (w - can) * dict(bom[p])[daily_comp]
        if w - can > 1e-6:
            plan_short[p] += w - can
            plan_first.setdefault(p, t)
            for c, k in bom[p]:
                if avail[c] / k < w - 1e-6:
                    limit[c] += w - can
                    limit_first.setdefault(c, t)
                    limit_by[c][p] += w - can
    t += D.timedelta(days=1)

# --- the lots after both demands
asof_ts, cut_ts = as_of.isoformat() + " 00:00:00", (as_of + md).isoformat() + " 00:00:00"
for x in lots:
    b = x["expd"] - md
    if x["exp"] < asof_ts:
        x["status"] = "expired"
    elif x["exp"] < cut_ts:
        x["status"] = "pastBoundary"
    elif b <= horizon:
        x["status"] = "wontMakeIt" if x["left"] >= 0.5 else "used"
    else:
        x["status"] = "later"
    x["boundary"] = b


def lot_group(xs):
    return {"lots": len(xs), "units": round(sum(x["left"] for x in xs)), "usd": round(sum(x["left"] * price.get(x["comp"], 0) for x in xs), 2)}


# --- the three tiers
monday = as_of + D.timedelta(days=(7 - as_of.weekday()) % 7)
sunday = monday + D.timedelta(days=6)


def group(us):
    partly = [u for u in us if orders[u]["partly"]]
    started = [u for u in us if not orders[u]["partly"]]
    return {"orders": len(us), "baskets": round(sum(orders[u]["baskets"] for u in us)), "stores": len({orders[u]["store"] for u in us}),
            "usd": round(sum(orders[u]["usd"] for u in us), 2),
            "notStarted": {"orders": len(started), "baskets": round(sum(orders[u]["baskets"] for u in started))},
            "partlyShipped": {"orders": len(partly), "baskets": round(sum(orders[u]["baskets"] for u in partly))}}


week = [u for u, x in orders.items() if monday <= x["committed"] <= sunday]
before = [u for u, x in orders.items() if as_of <= x["committed"] < monday]
past = [u for u, x in orders.items() if x["committed"] < as_of]
out = {"asOf": as_of.isoformat(),
       "rules": {"minDays": min_days, "delay": delay, "partial": partial, "netting": netting, "horizon": horizon.isoformat()},
       "week": {"from": monday.isoformat(), "to": sunday.isoformat()}}
out["openOrders"] = {
    "week": group(week),
    "fromStock": group([u for u in week if orders[u]["status"] == "fromStock"]),
    "waiting": group([u for u in week if orders[u]["status"] != "fromStock"]),
    "waitingShipments": group([u for u in week if any(x["kind"] == "shipment" for x, _ in orders[u]["takes"])]),
    "waitingPurchases": group([u for u in week if any(x["kind"] == "po" for x, _ in orders[u]["takes"])]),
    "short": group([u for u in week if orders[u]["status"] == "short"]),
    "beforeWeek": group(before),
    "beforeWeekWaiting": group([u for u in before if orders[u]["status"] != "fromStock"]),
    "pastDue": group(past),
    "pastDueShort": group([u for u in past if orders[u]["status"] == "short"])}
iso = lambda v: v.isoformat() if v else None
out["plan"] = {"from": as_of.isoformat(), "to": horizon.isoformat(), "baskets": round(sum(plan_total.values())), "short": round(sum(plan_short.values())),
               "shortExact": round(sum(plan_short.values()), 6),
               "firstShortDay": iso(min(plan_first.values()) if plan_first else None),
               "byProduct": {p: {"baskets": round(plan_total[p]), "short": round(plan_short[p]), "firstShortDay": iso(plan_first.get(p))} for p in sorted(plan_total)},
               "byComponent": {c: {"short": round(limit[c]), "firstShortDay": iso(limit_first[c])} for c in sorted(limit)}}
out["stock"] = {k: lot_group([x for x in lots if x["status"] == k]) for k in ("wontMakeIt", "expired", "pastBoundary")}
out["suppliers"] = {k: {"allowanceDays": allow.get(k, 0), "leadDays": lead_days.get(k, 0)} for k in sorted(set(allow) | set(lead_days))}

# --- findings, types 1-4 (decision types 1.2 of Sam's screen; type 5, damp air, comes from the humidity issues)
findings = []


def finding(f):
    f["deadlineToday"] = f["deadline"] <= as_of.isoformat()
    f["deadlineByMonday"] = f["deadline"] <= monday.isoformat()
    findings.append(f)


# type 1: order now - a component the plan runs out of, or usable stock below the lower threshold
for c in sorted(set(limit) | {c for c in threshold if c in pool}):
    th = threshold.get(c)
    on_hand = sum(x["qty"] for x in pool.get(c, []) if x["kind"] == "stock" and x["expd"] >= as_of + md)
    lower = num(th["quantityLowerThreshold"]) if th else None
    below = th is not None and on_hand < lower
    if not below and c not in limit:
        continue
    sups = usual.get(c, [])
    first_sup = sups[0][0] if sups else None
    lead_c = lead_days.get(first_sup, 0) + allow.get(first_sup, 0)
    order_by = (limit_first[c] - D.timedelta(days=lead_c)) if c in limit else None
    deadline = as_of if below else max(as_of, order_by)
    in_transit = sum(x["qty"] for x in pool.get(c, []) if x["kind"] == "shipment")
    finding({"type": 1, "kind": "orderNow", "key": "1-" + c, "object": "Product", "id": c, "name": product[c]["name"],
             "thresholdId": th["uid"] if th else None, "usableOnHand": round(on_hand), "lowerThreshold": lower,
             "upperThreshold": num(th["quantityUpperThreshold"]) if th else None, "belowLower": below,
             "inTransit": round(in_transit), "openPurchases": round(sum(x["qty"] for x in pool.get(c, []) if x["kind"] == "po")),
             "baskets": round(limit.get(c, 0)), "planShortByProduct": {p: round(v) for p, v in sorted(limit_by[c].items())},
             "firstShortDay": iso(limit_first.get(c)), "supplier": first_sup, "supplierName": supplier_name.get(first_sup),
             "secondSupplier": sups[1][0] if len(sups) > 1 else None, "leadDays": lead_c, "orderBy": iso(order_by),
             "lateByDays": max(0, (as_of - order_by).days) if order_by else 0,
             "orderQtyToUpper": max(0, round(num(th["quantityUpperThreshold"]) - on_hand - in_transit)) if th else None,
             "unitPrice": round(price.get(c, 0), 4), "deadline": deadline.isoformat()})

# type 2: shipments that hold store orders due by the end of the week - one finding per supplier
held = collections.defaultdict(lambda: {"orders": set(), "ship": collections.Counter(), "po": set(), "comps": set()})
for u, x in orders.items():
    if x["committed"] > sunday:
        continue
    for s, q in x["takes"]:
        h = held[s["supplier"]]
        h["orders"].add(u)
        h["comps"].add(s["comp"])
        if s["kind"] == "shipment":
            h["ship"][(s["id"], s["comp"], s["from"].isoformat(), s["eta"], s["committed"])] += q
        else:
            h["po"].add(s["id"])
for k, h in held.items():
    us = sorted(h["orders"], key=lambda u: (orders[u]["day"], u))
    g = group(us)
    finding({"type": 2, "kind": "heldByShipments", "key": "2-" + k, "object": "SupplyShipment", "supplier": k, "supplierName": supplier_name.get(k),
             "allowanceDays": allow.get(k, 0), "ids": sorted({a[0] for a in h["ship"]}), "purchaseOrders": sorted(h["po"]),
             "components": sorted(h["comps"]), "orders": g["orders"], "baskets": g["baskets"], "stores": g["stores"], "usd": g["usd"],
             "orderIds": us, "arrivals": [{"shipment": a[0], "component": a[1], "arrivalDay": a[2], "eta": a[3], "committed": a[4],
                                          "overdue": a[3] < as_of.isoformat(), "units": round(q)} for a, q in sorted(h["ship"].items(), key=lambda kv: (kv[0][2], kv[0][0], kv[0][1]))],
             "deadline": orders[us[0]]["day"].isoformat()})

# type 3: lots that will not ship before their ship-by day (one finding per component), lots past it, expired lots
for kind in ("wontMakeIt", "pastBoundary", "expired"):
    by_comp = collections.defaultdict(list)
    for x in lots:
        if x["status"] == kind:
            by_comp[x["comp"]].append(x)
    for c, xs in sorted(by_comp.items()):
        xs.sort(key=lambda x: (x["exp"], x["id"]))
        g = lot_group(xs)
        finding({"type": 3, "kind": kind, "key": "3-" + kind + "-" + c, "object": "ProductInventory", "id": c, "name": product.get(c, {}).get("name"),
                 "family": product.get(c, {}).get("productFamily"), "ids": [x["id"] for x in xs], "lots": g["lots"], "units": g["units"], "usd": g["usd"],
                 "baskets": 0, "shipByDays": [x["boundary"].isoformat() for x in xs],
                 "deadline": (xs[0]["boundary"] if kind == "wontMakeIt" else as_of).isoformat()})

# type 4: store orders past their ship date - one finding for the group
if past:
    us = sorted(past, key=lambda u: (orders[u]["committed"], u))
    g = group(us)
    finding({"type": 4, "kind": "pastDue", "key": "4-pastDue", "object": "SalesOrder", "ids": us, "orders": g["orders"], "baskets": g["baskets"],
             "stores": g["stores"], "usd": g["usd"], "storeNames": sorted({store_name.get(orders[u]["store"], orders[u]["store"]) for u in us}),
             "fromStock": sum(1 for u in us if orders[u]["status"] == "fromStock"), "short": sum(1 for u in us if orders[u]["status"] == "short"),
             "deadline": as_of.isoformat()})

findings.sort(key=lambda f: (f["deadline"], -f.get("baskets", 0), f["type"], f["key"]))
out["findings"] = findings
if int(detail or 0):
    out["orders"] = {u: {"shipDay": x["day"].isoformat(), "status": x["status"], "shipments": sorted({s["id"] for s, _ in x["takes"] if s["kind"] == "shipment"}),
                         "purchases": sorted({s["id"] for s, _ in x["takes"] if s["kind"] == "po"})} for u, x in orders.items()}
    out["lots"] = {x["id"]: {"left": round(x["left"], 2), "status": x["status"]} for x in lots}
if int(detail or 0) == 2:
    out["lotsExact"] = {x["id"]: {"left": x["left"], "comp": x["comp"], "boundary": x["boundary"].isoformat(), "status": x["status"]} for x in lots}
    out["price"] = price
    out["pastDueOrders"] = {u: {"baskets": orders[u]["baskets"], "usd": orders[u]["usd"], "store": orders[u]["store"], "status": orders[u]["status"]} for u in past}
    out["orderBaskets"] = {u: x["baskets"] for u, x in orders.items()}
    # the plan of each product unrounded, with the components that limit it (for the cube of the baskets at risk)
    out["planExact"] = {p: {"baskets": plan_total[p], "short": plan_short[p], "firstShortDay": iso(plan_first.get(p)),
                            "components": sorted(c for c in limit_by if limit_by[c][p] > 0)} for p in sorted(plan_total)}
if daily_comp:
    out["planDays"] = plan_days
out["elapsedMs"] = round((time.perf_counter() - started) * 1000)
return json.dumps(out)
}

}
