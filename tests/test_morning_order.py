"""C12, the purchase order of Sam's choice in SCO: after a Decide on an order (a decision of type 1, an option with units)
the analysis process writes one purchase order into the SCO data model before it closes the issue: uid HolidayRush- and
the issue uid, the supplier of the decision (the supplier with the most deliveries of the item), the item, the units,
dollars and arrival of the option (computed here from the CSV files, test_morning_decisions.expected_options), placed on
asOf. Sam's list shows SCO's answer for it. The count leaves the app's own orders out: GET /morning/numbers of a day and
rules no check has asked for gives the same numbers before and after the Decide, and the purchase price of each item is
that of the CSV files. Waiting writes no order; Start over deletes the order with its issue; an order SCO does not take
(its uid taken by an order made here first) leaves the issue open and the row says why, and Start over opens it again.
With demo seats (DEMO_SLOTS above 0) the order of one seat is not seen on another, and Start over of the seat deletes it.
Starts and ends with Sam's start over: every decision open.
"""
import os
import random
import sys
import time
from datetime import date, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_morning_numbers import compute, page_login, sam_login  # noqa: E402
from test_morning_decisions import CONFIRM_LIMIT_S, decisions, expected_options, sco_issue, start_over, wait_decided  # noqa: E402
from test_seats import Visitor, wait_seat  # noqa: E402

NAME = "C12 order in SCO: "
DECIDE = "/api/holidayrush/morning/decide"
PREFIX = "HolidayRush-"
NUMBERS = "/api/holidayrush/morning/numbers?asOf={}&delay={}&partial={}&netting={}&detail={}"


def sco_order(t, issue):
    """(status, SCO's answer) of GET /api/SC/scdata/v1/purchaseorders/HolidayRush-<issue>."""
    return t.call("/api/SC/scdata/v1/purchaseorders/" + PREFIX + issue)


def fields(o):
    """The fields of a purchase order the checks compare: uid, supplier, status, the days, the dollars and its lines."""
    o = o if isinstance(o, dict) else {}
    return (o.get("uid"), o.get("supplierId"), o.get("orderStatus"), str(o.get("orderPlacedDate"))[:10], str(o.get("requestedDeliveryDate"))[:10],
            o.get("orderValue"), [(x.get("productId"), x.get("quantity"), x.get("value"), str(x.get("requestedDeliveryDate"))[:10])
                                  for x in o.get("lineItems") or []])


def wanted(issue, key, f, e, as_of):
    """The purchase order of an option of the decision <key>: its effect e, the supplier of the finding f."""
    return (PREFIX + issue, f["supplier"], "Open", as_of, e["arrival"], e["usd"], [(key[2:], e["units"], e["usd"], e["arrival"])])


def type1(d):
    return next((r for r in d["decisions"] if r.get("type") == 1), None)


def fresh_numbers(t, rng):
    """A day and rules no check has asked for: (path without detail, the answer of detail 1). The day is within 60 days
    before asOf (the app's orders arrive after it); an answer kept from before comes in under 50 ms: another day then."""
    for _ in range(5):
        day = (date.fromisoformat(t.as_of) - timedelta(days=rng.randint(1, 60))).isoformat()
        rules = (rng.choice(["normal", "cautious"]), rng.choice([0, 1]), rng.choice(["consume", "add"]))
        path = NUMBERS.format(day, *rules, "{}")
        asked = time.time()
        status, body = t.call(path.format(1))
        if status == 200 and time.time() - asked >= 0.05:
            return path, body
    return path, body


def run(t):
    sam = sam_login(t)
    # who decides and starts over on Sam's own page: Sam; with demo seats, the superuser in his place (page_login)
    page = page_login(t)
    as_of = t.as_of
    n = len(decisions(t, page)["decisions"])
    status, _, took, d = start_over(t, page, n)
    t.check(NAME + "Sam's start over first: every decision open", (202, True), (status, took is not None))
    row = type1(d)
    if not row:
        t.check(NAME + "a decision of type 1 to decide", True, False)
        return
    key = row["decision"]
    count = compute(t.csv, as_of=as_of)
    f = count["findings"][key]
    want = expected_options(t.csv, key, f, as_of)
    order = next((o["option"] for o in row["options"] if o.get("recommended") and (want.get(o["option"]) or {}).get("units", 0) > 0),
                 next(n for n in sorted(want) if want[n]["units"] > 0))
    wait = next(n for n in sorted(want) if want[n]["units"] == 0)

    # the numbers of a fresh count before the Decide
    rng = random.Random(time.time())
    path, before = fresh_numbers(t, rng)

    # Decide on an order: SCO's purchase order = the option, the list shows SCO's answer for it
    asked = time.time()
    status, answer = t.call(DECIDE, auth=page, method="POST", body={"issue": row["issue"], "option": order})
    confirmed, rows = wait_decided(t, page, [key], asked)
    done = rows.get(key, {})
    sco_status, sco = sco_order(t, row["issue"])
    t.check(NAME + key + " option " + order + ": Decide 200, decided; SCO's purchase order = the option (item, units, dollars, day), the supplier of the decision, placed on asOf",
            (200, "decided", 200, wanted(row["issue"], key, f, want[order], as_of)),
            (status, done.get("state"), sco_status, fields(sco)))
    t.timing(NAME + key + ": Decide with the purchase order: SCO's confirmation", confirmed, 12)
    t.check(NAME + key + ": the row shows SCO's answer for the purchase order", (True, fields(sco)), ("order" in done, fields(done.get("order"))))

    # the numbers of a fresh count after the Decide: the same day and rules, detail 2 (detail 1 and more)
    asked = time.time()
    status, after = t.call(path.format(2))
    after = after if isinstance(after, dict) else {}
    t.check_map(NAME + "/morning/numbers before and after the Decide: the same (a fresh count, {:.2f} s)".format(time.time() - asked),
                {k: v for k, v in before.items() if k != "elapsedMs"}, {k: after.get(k) for k in before if k != "elapsedMs"})

    # Start over deletes the order with the issue; waiting writes none
    status, _, took, d = start_over(t, page, n)
    row2 = type1(d)
    t.check(NAME + "Start over: the order of the issue is gone from SCO (404), the decision open again", (202, True, 404),
            (status, took is not None, sco_order(t, row["issue"])[0]))
    asked = time.time()
    status, answer = t.call(DECIDE, auth=page, method="POST", body={"issue": row2["issue"], "option": wait})
    _, rows = wait_decided(t, page, [key], asked)
    done = rows.get(key, {})
    t.check(NAME + key + " option " + wait + " (wait): decided, no purchase order in SCO, none in the row",
            (200, "decided", 404, False), (status, done.get("state"), sco_order(t, row2["issue"])[0], "order" in done))

    # an order SCO does not take: its uid is taken by an order made here first (one unit of the item at $1,000, far from
    # its purchase price); the issue stays open, the row says why
    status, _, took, d = start_over(t, page, n)
    row3 = type1(d)
    u = PREFIX + row3["issue"]
    made = t.call("/api/SC/scdata/v1/purchaseorders", method="POST",
                  body={"uid": u, "supplierId": f["supplier"], "orderStatus": "Open", "type": "check", "orderPlacedDate": as_of + "T00:00:00Z",
                        "requestedDeliveryDate": want[order]["arrival"] + "T00:00:00Z", "lineItems": [
                      {"uid": u + "-1", "lineNumber": "1", "productId": key[2:], "quantity": 1, "value": 1000, "status": "Active",
                       "requestedDeliveryDate": want[order]["arrival"] + "T00:00:00Z"}]})[0]
    # the count leaves the app's orders out of the purchase price too: with that order in SCO, the price of each item is
    # the one of the CSV files (a fresh count, detail 2)
    path, _ = fresh_numbers(t, rng)
    status, priced = t.call(path.format(2))
    t.check_map(NAME + "with an order of the app at another price in SCO: the purchase price of each item = the CSV files",
                dict({c: round(p, 6) for c, p in count["price"].items()}, answer=200),
                dict({c: round(p, 6) for c, p in ((priced if isinstance(priced, dict) else {}).get("price") or {}).items()}, answer=status))
    status, answer = t.call(DECIDE, auth=page, method="POST", body={"issue": row3["issue"], "option": order})
    listed = {r["decision"]: r for r in decisions(t, page)["decisions"]}.get(key, {})
    reason = "SCO did not take the purchase order"
    t.check(NAME + key + ": an order SCO does not take: Decide 400 with the reason, the issue not closed, the row not decided with the reason",
            (201, 400, True, True, "open", True),
            (made, status, str((answer if isinstance(answer, dict) else {}).get("error")).startswith(reason), sco_issue(t, row3["issue"]).get("status") != "closed",
             listed.get("state"), str((listed.get("failed") or {}).get("reason")).startswith(reason)))
    t.call("/api/SC/scdata/v1/purchaseorders/" + PREFIX + row3["issue"], method="DELETE")
    status, _, took, d = start_over(t, page, n)
    t.check(NAME + "after an order SCO did not take, Start over: every decision open, no reason left", (202, True, []),
            (status, took is not None, [r["decision"] for r in d["decisions"] if r.get("failed")]))

    # demo seats: the order of one seat is not seen on another; Start over of the seat deletes it
    a, b = Visitor(sam), Visitor(sam)
    if a.take()[1].get("mode") == "seat" and b.take()[1].get("mode") == "seat":
        da, db = wait_seat(a), wait_seat(b)
        ra = type1(da)
        asked = time.time()
        status, _ = a.call("/morning/decide", "POST", {"issue": ra["issue"], "option": order})
        done = {}
        while time.time() - asked < CONFIRM_LIMIT_S:
            done = next((r for r in a.decisions()["decisions"] if r["decision"] == key), {})
            if done.get("state") == "decided":
                break
            time.sleep(0.5)
        t.check(NAME + "seats: an order on one seat: decided, its purchase order in SCO and in its row",
                (200, "decided", 200, PREFIX + ra["issue"]), (status, done.get("state"), sco_order(t, ra["issue"])[0], (done.get("order") or {}).get("uid")))
        t.check(NAME + "seats: another seat sees no order: none in its rows, the issue of the first seat refused (403)",
                ([False] * len(db["decisions"]), 403), ([("order" in r) for r in b.decisions()["decisions"]], b.call("/morning/issue/" + ra["issue"])[0]))
        a.call("/morning/start-over", "POST")
        gone = None
        while time.time() - asked < CONFIRM_LIMIT_S + 90:
            if sco_order(t, ra["issue"])[0] == 404:
                gone = True
                break
            time.sleep(1)
        t.check(NAME + "seats: Start over of the seat deletes its purchase order", True, gone)

    # leave the decisions open, as after the install
    status, _, took, d = start_over(t, page, n)
    t.check(NAME + "Sam's start over at the end: ready, every decision open", (202, True, 0), (status, took is not None, d.get("strip", {}).get("made")))
