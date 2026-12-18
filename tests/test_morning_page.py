"""Sam's page: what it shows next to today's numbers, and how it is built.

GET /api/holidayrush/dashboard carries, besides tasks 1-4:
- "data": the files, records and rejected rows of the dataset the app loaded (from its CSV files here);
- "safety": this week's store orders that cannot be made if every shipment in transit arrives a week later
  (the count of tests/monday_numbers.py with those shipments moved);
- on Monday 14 Dec only: "snapshot", the three tiers of the contest snapshot of Friday 11 Dec (the count of
  tests/test_morning_numbers.py on dataset/), and "weekend", what changed since: shipments in transit on Friday that
  have arrived, new store orders, store orders with a new shipment (compared by id, dataset/ against dataset-monday/).
GET /api/holidayrush/morning/decisions carries "watch", the components below their lower threshold that limit no plan
basket (the "watch" rows of tests/monday_numbers.py), and the texts of the analyses say what the data says: the
orders past due on Monday are those of Friday's snapshot (by id), how many lots past their ship-by day can ship today
at 14 days of shelf life, the lots of an offer take the place of other lots only when more of them ship than leave
the warehouse; the humidity issues of task 3 say to cover the goods sensitive to damp air.
The page (/holidayrush/): its script and styles are files, the HTML has no script or style in it and no event
attributes, nothing is loaded from another site, the script puts data in the page as text only (no innerHTML and
the like), and the only inputs are the user name and password of the login form.
"""
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import monday_numbers  # noqa: E402
from test_morning_numbers import DATA, GROUPS, STOCK_GROUPS, compute, read_dataset  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SNAPSHOT_DIR, MONDAY_DIR = os.path.join(DATA, "dataset"), os.path.join(DATA, "dataset-monday")
NAME = "C4 page: "
GROUP_KEYS = ("orders", "baskets", "stores", "usd")


def week_short_if_later(rows, as_of, screen=None):
    """this week's orders short if every shipment in transit is a week later, and the shipments moved (the model)."""
    safe = (screen or monday_numbers.screen(rows, as_of))["tier1"]["ifAllShipmentsWeekLater"]["weekShort"]
    moved = sum(1 for r in rows("supplyShipments.csv") if r["Status"].lower() == "shipped")
    return {k: safe[k] for k in GROUP_KEYS}, moved


def past_due_ids(rows, as_of):
    res = monday_numbers.count(rows, as_of, **monday_numbers.SCREEN)
    return {o["id"] for o in res["orders"] if o["csd"] < res["a0"]}


def check_texts(t, rows, screen):
    """The texts of the analyses and the watch rows against the model."""
    dec = t.get("/api/holidayrush/morning/decisions")
    rows_by = {d["decision"]: d for d in dec["decisions"]}
    t.check(NAME + "watch: components below their lower threshold that limit no plan basket",
            [{"item": w["item"], "usableOnHand": w["usableOnHand"], "lowerThreshold": w["lowerThreshold"]} for w in screen["watch"]],
            [{"item": w.get("item"), "usableOnHand": w.get("usableOnHand"), "lowerThreshold": w.get("lowerThreshold")} for w in dec.get("watch", [])])
    t.check(NAME + "lastActionSecondsAgo: a number or null", True,
            "lastActionSecondsAgo" in dec and (dec["lastActionSecondsAgo"] is None or dec["lastActionSecondsAgo"] >= 0))
    # type 4: the same orders as Friday's snapshot, on Monday only
    why = ((rows_by.get("4-pastDue") or {}).get("analysis") or {}).get("why", "")
    if t.as_of == "2026-12-11":
        want = None
    else:
        friday, monday = past_due_ids(read_dataset(SNAPSHOT_DIR), "2026-12-11"), past_due_ids(rows, t.as_of)
        want = ("These are the same {:,} orders that were past due on Friday's snapshot.".format(len(monday)) if friday == monday
                else "{:,} of these {:,} orders were already past due on Friday's snapshot.".format(len(friday & monday), len(monday)))
    got = re.search(r"(These are the same [\d,]+ orders that were past due on Friday's snapshot\.|[\d,]+ of these [\d,]+ orders were already past due on Friday's snapshot\.)", why)
    t.check(NAME + "type 4 why: the orders past due on Friday's snapshot", want, got and got.group(0))
    t.check(NAME + "type 4 why: no word that these orders take nothing from the week and the plan", [], re.findall(r"take nothing|nothing from", why))
    # type 3, past the ship-by day: lots that ship today at 14 days of shelf life (ship-by day a week ago or later)
    res = monday_numbers.count(rows, t.as_of, **monday_numbers.SCREEN)
    past = [x for x in res["lots"] if x["status"] == "pastBoundary"]
    ships = sum(1 for x in past if x["boundary"] >= res["a0"] - 7)
    why = ((rows_by.get("3-pastBoundary") or {}).get("analysis") or {}).get("why", "")
    t.check(NAME + "type 3 why: lots past their ship-by day that ship today at 14 days",
            "At 14 days of shelf life, {:,} of these {:,} lots can ship today.".format(ships, len(past)),
            (re.search(r"At 14 days of shelf life, [\d,]+ of these [\d,]+ lots can ship today\.", why) or [None])[0])
    # type 3, offer: "take the place of other lots" only when more of the row's lots ship than leave the warehouse
    want, got = {}, {}
    for d in dec["decisions"]:
        for o in d.get("options", []):
            e = o.get("effect") or {}
            if e.get("kind") == "offer":
                want[d["decision"]] = e["rowShips"]["units"] - e["ships"]["units"] >= 1
                got[d["decision"]] = "take the place of other lots" in (o.get("description") or "")
    t.check_map(NAME + "type 3 offer: the lots take the place of other lots only when they do", want, got)
    # task 3: the humidity issues say to cover the goods sensitive to damp air
    issues = t.get("/api/holidayrush/dashboard")["humidityIssues"]
    t.check(NAME + "humidity issues: cover the cookies and candy canes, nothing about zones",
            [True] * len(issues), [i["description"].endswith("Cover the cookies and candy canes before the first damp hour.")
                                   and "zone" not in i["description"] for i in issues])


def files_text(t, path):
    status, text = t.call(path, auth=False)
    return status, text if isinstance(text, str) else repr(text)


def run(t):
    dash = t.get("/api/holidayrush/dashboard")
    folder = os.path.join(DATA, t.loaded()[0])

    # the data loaded: 17 files, their records, none rejected
    names = sorted(f for f in os.listdir(folder) if f.endswith(".csv"))
    records = sum(len(t.csv(f)) for f in names)
    t.check(NAME + "data: files, records, rejected", {"files": len(names), "records": records, "rejected": 0}, dash.get("data"))

    # the safety margin of this week's orders on the day of the app
    rows = lambda name: t.csv(name)
    screen = monday_numbers.screen(rows, t.as_of)
    want, moved = week_short_if_later(rows, t.as_of, screen)
    safety = dash.get("safety") or {}
    t.check(NAME + "safety: week orders short if every shipment in transit is a week later",
            (want, moved, 7), ({k: (safety.get("weekShort") or {}).get(k) for k in GROUP_KEYS}, safety.get("shipmentsMoved"), safety.get("shiftDays")))

    # the rules of damp air: the items named as the product master names them
    product = {r["ID"]: r["Name"] for r in t.csv("products.csv")}
    items = (dash.get("rules") or {}).get("dampItems") or []
    t.check(NAME + "rules: damp-air items named", [{"id": i["id"], "name": product.get(i["id"])} for i in items], items)

    if dash["dataset"] != "monday":
        t.check(NAME + "snapshot day: no Friday numbers and no weekend next to its own", (None, None),
                (dash.get("snapshot"), dash.get("weekend")))
    else:
        friday_rows = read_dataset(SNAPSHOT_DIR)
        snap = dash.get("snapshot") or {}
        exp = compute(friday_rows, as_of="2026-12-11")
        t.check(NAME + "snapshot: asOf and week", ("2026-12-11", exp["week"]), (snap.get("asOf"), snap.get("week")))
        for g in GROUPS:
            t.check(NAME + "snapshot: open orders: " + g, exp["openOrders"][g], (snap.get("openOrders") or {}).get(g))
        plan = snap.get("plan") or {}
        t.check(NAME + "snapshot: plan", {k: exp["plan"][k] for k in ("baskets", "short", "firstShortDay", "byComponent")},
                {k: plan.get(k) for k in ("baskets", "short", "firstShortDay", "byComponent")})
        for g in STOCK_GROUPS:
            t.check(NAME + "snapshot: stock: " + g, exp["stock"][g], (snap.get("stock") or {}).get(g))
        want, moved = week_short_if_later(friday_rows, "2026-12-11")
        s = snap.get("safety") or {}
        t.check(NAME + "snapshot: safety", (want, moved), ({k: (s.get("weekShort") or {}).get(k) for k in GROUP_KEYS}, s.get("shipmentsMoved")))

        # the weekend, by id: dataset/ against dataset-monday/
        monday_rows = read_dataset(MONDAY_DIR)
        transit = {r["ID"] for r in friday_rows("supplyShipments.csv") if r["Status"].lower() == "shipped"}
        status = {r["ID"]: r["Status"].lower() for r in monday_rows("supplyShipments.csv")}
        orders = {r["ID"] for r in friday_rows("salesOrders.csv")}
        shipments = {r["ID"] for r in friday_rows("salesShipments.csv")}
        weekend = {"since": "2026-12-11",
                   "shipmentsArrived": sum(1 for s_id in transit if status.get(s_id, "shipped") != "shipped"),
                   "newStoreOrders": sum(1 for r in monday_rows("salesOrders.csv") if r["ID"] not in orders),
                   "ordersShipped": len({r["OrderId"] for r in monday_rows("salesShipmentLines.csv") if r["ShipmentId"] not in shipments})}
        # its section "receipts", from the table WeekendReceipt: tests/test_weekend_receipts.py
        t.check(NAME + "weekend: shipments arrived, new store orders, orders shipped", weekend,
                {k: v for k, v in (dash.get("weekend") or {}).items() if k != "receipts"})

    check_texts(t, rows, screen)

    # the page files: served as they are in the repository
    sources = {}
    for name in ("index.html", "page.js", "page.css"):
        with open(os.path.join(ROOT, "src", "web", name), encoding="utf-8") as f:
            sources[name] = f.read()
        status, text = files_text(t, "/holidayrush/" + name)
        t.check(NAME + name + " served as in src/web", (200, sources[name].strip()), (status, text.strip()))
    html, js, css = sources["index.html"], sources["page.js"], sources["page.css"]
    scripts = re.findall(r"<script\b([^>]*)>(.*?)</script>", html, re.S | re.I)
    t.check(NAME + "index.html: every script is a file, none inline",
            [], [attrs for attrs, body in scripts if "src=" not in attrs or body.strip()])
    t.check(NAME + "index.html: no style element, no style or event attributes",
            [], re.findall(r"<style\b|\sstyle\s*=|\son[a-z]+\s*=", html, re.I))
    t.check(NAME + "no address of another site in the page files",
            [], [m for text in (html, js, css) for m in re.findall(r"(?:https?:)?//[a-z0-9.-]+\.[a-z]{2,}", text, re.I)])
    t.check(NAME + "page.js puts data in the page as text only",
            [], re.findall(r"innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function", js))
    t.check(NAME + "the only inputs: user name and password of the login form",
            ['id="user"', 'id="password"'], re.findall(r'id="[a-z]+"', " ".join(re.findall(r"<input\b[^>]*>", html, re.I)))
            + re.findall(r"<textarea\b|<select\b|contenteditable", html, re.I))
