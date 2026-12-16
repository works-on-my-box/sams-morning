"""C2, Sam's decisions as SCO issues: each decision of the usable stock count is an ordinary SCO issue, opened by the
SCO KPI issue step for the KPI MorningDecisions; the KPI's analysis service puts the options with their effects into
the issue analysis and waits for Sam's choice through SCO workflow; Sam's "Decide" closes the issue.

The expected decisions and the effect of each option are built here from the CSV files of the loaded dataset by the count of
test_morning_numbers (compute), with no code shared with the app: an option's effect is the same count with the
option's order added on its arrival day. Type 1, order now (a component the plan runs out of): the week an
order placed today protects starts on its arrival (asOf + the lead time and cautious delay of the supplier with the
most deliveries of the item) and lasts 7 days; option 1 orders the units the plan lacks in that week, option 2 orders
up to the upper threshold, option 3 waits. Four numbers in plan baskets: closed in the week, still short in it, too
late for any order today (before the arrival), short after the week before any order (with the last day of the next
order); they add up to the decision's baskets. For waiting, the baskets of the week lost by each later order day and
the last day free of losses; for an order that makes another component run short sooner, that component.
The recommended option under each value of the rule priority (customer first, cheapest) is computed here from the
effects; a change of the rule marks it at once, with no new analysis. Decide takes only an option of the analysis; while
SCO takes the choice (about 5 s) the list shows the row as deciding and a second Decide gets 409.
Sam's "Start over" is a request to the keeper of the state in the SCO production: what Sam decided is deleted and
opened again by the SCO KPI issue step, open issues waiting for Sam stay, the rules go back to their defaults.
The run begins with the full reset (superuser) and Sam's start over, decides as Sam, starts over 30 times in a row,
starts over at the end, then runs the count again with the same decisions, the last time sent for its KPI issue step to
begin at second 59, next to SCO's own step at second 0 of each minute: the app's step waits until second 5.
With demo seats (DEMO_SLOTS above 0) Sam's own page changes only for a user who may run the app: the superuser decides,
sets the rule and starts over in Sam's place (test_morning_numbers.page_login).
"""
import json
import math
import os
import sys
import threading
import time
import urllib.parse
from datetime import date, datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_morning_numbers import compute, page_login, sam_login  # noqa: E402
from test_task3_humidity import dataset_source, kpi_step_faults, second_of_minute  # noqa: E402

KPI = "MorningDecisions"
PROCESS = "HolidayRush.Morning.DecisionAnalysis"
WINDOW = 7
# the app's own KPI issue step waits outside the moment of SCO's own step, at second 0 of each minute, and SCO's task
# (HolidayRush.ScoMinute): up to 7 s more for a run or a start over by the clock (2 s before, 5 s after), 9 s for a run of
# the humidity feed (4 s before), and up to 3 s more after the end of SCO's task
STEP_WAIT_S = 10
FEED_WAIT_S = 12
READY_S = 5.0 + STEP_WAIT_S
NAME = "C2 decisions: "
# how long a check waits for the result before it fails: three times and more what the steps take on a machine with two
# cores (the times themselves are budgets for two cores, checked apart: t.timing); a Decide SCO closes late is decided
# by the keeper up to 60 s after it
READY_LIMIT_S = 90
CONFIRM_LIMIT_S = 90


def rnd(x):
    """Plan baskets are fractions of a day's demand: half up after 6 decimals."""
    return int(math.floor(round(x, 6) + 0.5))


def expected_options(rows, key, f, as_of):
    """The options of a type 1 finding (its key, e.g. 1-PART008) with their effects, from the CSV files."""
    comp, lead, total = key[2:], f["leadDays"], f["baskets"]
    a0 = date.fromisoformat(as_of)
    arrival = a0 + timedelta(days=lead)
    end = arrival + timedelta(days=WINDOW)

    def short_on(days):
        return {date.fromisoformat(d): sum(v["short"].values()) for d, v in days.items()}

    def split(days):
        before = inside = after = units = 0.0
        for d, v in days.items():
            t, s = date.fromisoformat(d), sum(v["short"].values())
            if t < arrival:
                before += s
            elif t < end:
                inside, units = inside + s, units + v["shortUnits"]
            else:
                after += s
        return before, inside, after, units

    def with_order(qty):
        extra = [(comp, qty, arrival.isoformat())] if qty > 0 else []
        return compute(rows, as_of=as_of, daily=comp, extra=extra)

    base = with_order(0)
    before, inside, after, gap = split(base["planDays"])
    cant, in_week, after_week = rnd(before), rnd(inside), rnd(after)

    def effect(qty):
        r = with_order(qty)
        _, w2, _, _ = split(r["planDays"])
        later = sorted(t for t, s in short_on(r["planDays"]).items() if t >= end and s > 1e-6)
        e = {"units": qty, "usd": round(qty * f["unitPrice"], 2), "arrival": arrival.isoformat() if qty else None,
             "closes": in_week - rnd(w2), "remains": rnd(w2), "cantSave": cant, "beyond": after_week,
             "nextOrderBy": max(a0, later[0] - timedelta(days=lead)).isoformat() if later else None, "otherComponent": None}
        # another component runs short sooner after the order: the whole plan to the horizon gains fewer baskets than it closes
        closes, net = inside - w2, base["plan"]["shortExact"] - r["plan"]["shortExact"]
        if qty and rnd(closes) - rnd(net) >= 1:
            was = base["plan"]["byComponent"]
            sooner = sorted((v["firstShortDay"], c) for c, v in r["plan"]["byComponent"].items()
                            if c != comp and (c not in was or v["firstShortDay"] < was[c]["firstShortDay"]))
            if sooner:
                day, c = sooner[0]
                name = {p["ID"]: p["Name"] for p in rows("products.csv")}.get(c, "")
                e["otherComponent"] = {"id": c, "name": name, "runsOutOn": day, "orderBy": r["findings"].get("1-" + c, {}).get("orderBy"),
                                       "baskets": rnd(closes - net)}
        return e

    options = {}
    q1 = math.ceil(gap - 1e-6)
    if q1 > 0:
        options["1"] = effect(q1)
    q2 = int(f["orderQtyToUpper"] or 0)
    if q2 > 0:
        options["2"] = effect(q2)
    wait = effect(0)
    # an order placed k days later closes none of the week's days before its arrival
    short = short_on(base["planDays"])
    lost = {}
    for k in range(1, WINDOW + 1):
        t = a0 + timedelta(days=k)
        lost[t.isoformat()] = rnd(sum(s for d, s in short.items() if arrival <= d < min(t + timedelta(days=lead), end)))
    free = as_of
    for d in sorted(lost):
        if lost[d]:
            break
        free = d
    wait["freeUntil"], wait["lossByOrderDay"] = free, lost
    options["3"] = wait
    return options


ROW_KEYS = ("3-boundaryThisWeek", "3-boundaryLater", "3-pastBoundary", "3-expired")
OPTION_KINDS = {"3-boundaryThisWeek": ("keep", "offer"), "3-boundaryLater": ("keep", "offer"), "3-pastBoundary": ("writeOff", "offer"),
                "3-expired": ("writeOff", "keep")}
OFFER_DAYS = 21 - 7


def lot_rows(res, as_of):
    """Type 3 in four rows, from the lots of the count: will not ship before the ship-by day, the day by the Sunday of the
    screen's week or later; already past the ship-by day; expired. Lots, units, dollars at the purchase price."""
    a0 = date.fromisoformat(as_of)
    sunday = (a0 + timedelta(days=(-a0.weekday()) % 7 + 6)).isoformat()
    lots, price = res["lotsExact"], res["price"]
    picks = {"3-boundaryThisWeek": lambda x: x["status"] == "wontMakeIt" and x["boundary"] <= sunday,
             "3-boundaryLater": lambda x: x["status"] == "wontMakeIt" and x["boundary"] > sunday,
             "3-pastBoundary": lambda x: x["status"] == "pastBoundary", "3-expired": lambda x: x["status"] == "expired"}
    out = {}
    for key in ROW_KEYS:
        ids = sorted(i for i, x in lots.items() if picks[key](x))
        if ids:
            first = min(lots[i]["boundary"] for i in ids)
            out[key] = {"type": 3, "baskets": 0, "ids": ids, "lots": len(ids), "units": round(sum(lots[i]["left"] for i in ids)),
                        "usd": round(sum(lots[i]["left"] * price.get(lots[i]["comp"], 0.0) for i in ids), 2), "firstBoundary": first,
                        "deadline": max(as_of, first) if key in ROW_KEYS[:2] else as_of}
    return out


def expected_lot_options(rows, key, row, res, as_of):
    """The options of a type 3 row with their effects: keep, write off, or offer to stores that take 14 days of shelf
    life - the count with the row's lots usable 7 days longer; what more leaves the whole warehouse, from the row's own lots."""
    zero, whole = {"units": 0, "usd": 0.0}, {"units": row["units"], "usd": row["usd"]}
    lots, price = res["lotsExact"], res["price"]

    def gain(ids, w):
        u = sum(lots[i]["left"] - w[i]["left"] for i in ids)
        d = sum((lots[i]["left"] - w[i]["left"]) * price.get(lots[i]["comp"], 0.0) for i in ids)
        return zero if u < 0.5 else {"units": round(u), "usd": round(d, 2)}

    def effect(kind):
        if kind == "keep":
            return {"kind": "keep", "ships": zero, "writtenOff": zero, "stays": whole, "planBaskets": 0, "lossUsd": row["usd"],
                    "dueBy": None if key == "3-expired" else row["firstBoundary"]}
        if kind == "writeOff":
            return {"kind": "writeOff", "ships": zero, "writtenOff": whole, "stays": zero, "planBaskets": 0, "lossUsd": row["usd"], "dueBy": as_of}
        w = compute(rows, as_of=as_of, relax=(OFFER_DAYS, row["ids"]))
        ships = gain(list(lots), w["lotsExact"])
        return {"kind": "offer", "ships": ships, "writtenOff": zero, "stays": {"units": row["units"] - ships["units"], "usd": round(row["usd"] - ships["usd"], 2)},
                "planBaskets": rnd(res["plan"]["shortExact"] - w["plan"]["shortExact"]), "lossUsd": round(row["usd"] - ships["usd"], 2),
                "rowShips": gain(row["ids"], w["lotsExact"]), "shelfLifeDays": OFFER_DAYS, "dueBy": row["deadline"]}
    return {str(n): effect(k) for n, k in enumerate(OPTION_KINDS[key], 1)}


def expected_past_due_options(res, as_of):
    """Ship today first (the orders that assemble from the shelf today) or tell the stores (none ships)."""
    f, orders = res["findings"]["4-pastDue"], res["pastDueOrders"]

    def grp(us):
        return {"orders": len(us), "baskets": round(sum(orders[u]["baskets"] for u in us)), "stores": len({orders[u]["store"] for u in us}),
                "usd": round(sum(orders[u]["usd"] for u in us), 2)}
    ship = [u for u in f["ids"] if orders[u]["status"] == "fromStock"]
    rest = [u for u in f["ids"] if orders[u]["status"] != "fromStock"]
    return {"1": {"kind": "shipToday", "ships": grp(ship), "staysLate": grp(rest), "dueBy": as_of},
            "2": {"kind": "warn", "ships": grp([]), "staysLate": grp(f["ids"]), "dueBy": as_of}}


DAMP_NUMBERS = {"2026-12-14": ((62, 43124, 224278.00), (46, 20108, 107800.25), "2026-12-17", "2026-12-16"),
                "2026-12-11": ((38, 35872, 184117.25), (23, 12923, 67941.00), "2026-12-14", "2026-12-13")}


def damp_row(rows, as_of):
    """The damp-air row (type 5): the first very damp day of the forecast of the dataset replayed on asOf, from asOf to
    asOf + 7, and the goods sensitive to damp air on the shelf (tests/monday_numbers.py, damp_goods). The deadline: the
    day of the first damp hour, the day before when it is before 07:00, not before asOf."""
    from test_task3_humidity import damp_days, dataset_forecast, REPLAY_HOUR
    import monday_numbers
    a0 = date.fromisoformat(as_of)
    forecast = damp_days(as_of, dataset_forecast(as_of))
    days = sorted(d for d in forecast if a0 <= date.fromisoformat(d) <= a0 + timedelta(days=7))
    goods = monday_numbers.damp_goods(rows, as_of)
    if not days or not goods["exposed"]["lots"]:
        return {}
    first = forecast[days[0]]
    hour = datetime.fromisoformat(first["first"])
    deadline = max(a0, hour.date() - timedelta(days=1) if hour.hour < REPLAY_HOUR else hour.date())
    return {"5-" + days[0]: dict(goods, type=5, baskets=0, usd=goods["exposed"]["usd"], deadline=deadline.isoformat(), day=days[0],
                                 hours=first["hours"], firstDampHour=first["first"], peak=first["peak"], otherDampDays=days[1:])}


def expected_damp_options(f):
    zero = {"lots": 0, "units": 0, "usd": 0.0}
    return {"1": {"kind": "cover", "covered": f["exposed"], "leftOpen": zero, "dueBy": f["deadline"], "byItem": f["byItem"]},
            "2": {"kind": "leave", "covered": zero, "leftOpen": f["exposed"], "dueBy": None}}


def recommended_by(key, want):
    """The recommended option under each value of the rule priority, from the effects. Type 1: customer first closes the
    most baskets in the week (the cheaper one on a tie), cheapest is the order with the fewest dollars (the one that
    closes more on a tie; waiting is not an order). Type 3: customer first - more plan baskets, then fewer dollars that
    do not leave; cheapest - fewer such dollars, then more baskets; option 1 on a full tie. Type 4: ship today first if
    any order ships, else tell the stores."""
    if key.startswith("1-"):
        by = {"customer first": min(want, key=lambda n: (-want[n]["closes"], want[n]["usd"], int(n)))}
        orders = [n for n in want if want[n]["units"] > 0]
        by["cheapest"] = min(orders, key=lambda n: (want[n]["usd"], -want[n]["closes"], int(n))) if orders else by["customer first"]
        return by
    if key.startswith("3-"):
        return {"customer first": min(want, key=lambda n: (-want[n]["planBaskets"], want[n]["lossUsd"], int(n))),
                "cheapest": min(want, key=lambda n: (want[n]["lossUsd"], -want[n]["planBaskets"], int(n)))}
    if key.startswith("5-"):
        # damp air: more dollars covered; no dollars to pay in either option
        return {"customer first": min(want, key=lambda n: (-want[n]["covered"]["usd"], int(n))),
                "cheapest": min(want, key=lambda n: (0, -want[n]["covered"]["usd"], int(n)))}
    pick = "1" if want["1"]["ships"]["orders"] > 0 else "2"
    return {"customer first": pick, "cheapest": pick}


# the numbers of types 3 and 4 on both data sets (decision s209c, its probe on the CSV files): the row, what the offer
# ships in all and from the row, the recommended option
LOT_NUMBERS = {
    "2026-12-14": {"3-boundaryThisWeek": ((6, 3930, 32143.40), (0, 0.0), 838, "1"), "3-boundaryLater": ((90, 49267, 302903.55), (3037, 17838.16), 3636, "2"),
                   "3-pastBoundary": ((54, 65292, 353657.50), (67, 301.50), 1567, "2"), "3-expired": ((10, 7691, 34520.50), None, None, "1")},
    "2026-12-11": {"3-boundaryThisWeek": ((10, 10246, 75959.24), (27, 208.14), 1499, "2"), "3-boundaryLater": ((25, 30621, 189237.20), (2958, 16128.33), 3447, "2"),
                   "3-pastBoundary": ((51, 61189, 317033.50), (426, 1582.28), 2347, "2"), "3-expired": ((8, 5091, 24600.50), None, None, "1")}}


def sco_issue(t, uid):
    status, body = t.call("/api/SC/scdata/v1/issues/" + uid)
    return body if status == 200 and isinstance(body, dict) else {}


def kpi_issues(t):
    status, body = t.call("/api/SC/scdata/v1/issues?triggerObjectId=" + KPI)
    return body if status == 200 and isinstance(body, list) else []


def decisions(t, auth):
    status, body = t.call("/api/holidayrush/morning/decisions", auth=auth)
    return body if status == 200 and isinstance(body, dict) and "decisions" in body else {"decisions": [], "strip": {}}


def wait_ready(t, auth, since, n):
    """Seconds from <since> until the list is ready with n decisions, each open with its analysis waiting for Sam (None
    after READY_LIMIT_S), and the list then."""
    while True:
        d = decisions(t, auth)
        rows = d["decisions"]
        if d.get("state") == "ready" and len(rows) == n and all(r.get("state") == "open" and (r.get("analysis") or {}).get("status") == "workflow" for r in rows):
            return time.time() - since, d
        if time.time() - since > READY_LIMIT_S:
            return None, d
        time.sleep(0.1)


def wait_decided(t, auth, keys, since):
    """Seconds from <since> until every decision of <keys> is decided in the list (a Decide that answered 202 is decided
    by the keeper when SCO closes the issue; None after CONFIRM_LIMIT_S), and the rows of <keys> then."""
    while True:
        rows = {r["decision"]: r for r in decisions(t, auth)["decisions"] if r["decision"] in keys}
        if len(rows) == len(keys) and all(r.get("state") == "decided" for r in rows.values()):
            return time.time() - since, rows
        if time.time() - since > CONFIRM_LIMIT_S:
            return None, rows
        time.sleep(0.2)


def kpi_call(t, steps, path):
    """POST <path> as superuser (the refresh, the full reset, the humidity feed): (status, answer), kept in <steps> for
    the check of the app's own KPI issue steps."""
    status, body = t.call(path, method="POST")
    steps.append((path, status, body))
    return status, body


def start_over(t, auth, n):
    """Sam's start over through the keeper of the state: (status, answer, seconds until ready or None, the list)."""
    asked = time.time()
    status, body = t.call("/api/holidayrush/morning/start-over", auth=auth, method="POST")
    took, d = wait_ready(t, auth, asked, n)
    return status, body, took, d


def run(t):
    sam = sam_login(t)
    # who decides, sets the rule and starts over on Sam's own page: Sam; with demo seats, the superuser (page_login)
    page = page_login(t)
    as_of = t.as_of
    # the answers of the refresh, the full reset and the humidity feed: each says when its KPI issue step began
    steps = []
    count = compute(t.csv, as_of=as_of)
    wanted = {k: dict(f, usd=0) for k, f in count["findings"].items() if f["type"] == 1 and f["baskets"] > 0}
    rows3 = lot_rows(count, as_of)
    wanted.update(rows3)
    if "4-pastDue" in count["findings"]:
        wanted["4-pastDue"] = count["findings"]["4-pastDue"]
    # the forecast of the dataset is the humidity feed's source (a test before may have left another one)
    kpi_call(t, steps, "/api/holidayrush/humidity/run?replay=dataset")
    wanted.update(damp_row(t.csv, as_of))

    # the full reset (superuser; for the install and this one check): every issue of the KPI closed, deleted and opened
    # again with new analyses. SCO closes an issue in about 5 s, and its own task of a minute runs until the close it
    # meets ends: the reset is sent so that its closes pass second 0 of a minute (seven open issues: from second 43 to
    # second 18; up to a minute of waiting for the moment to send it; fewer than four: at once), and its KPI issue step
    # waits for the end of SCO's task and 2 s after it (the check of every step, at the end)
    n_open = len([i for i in kpi_issues(t) if i.get("status") != "closed"])
    if n_open >= 4:
        time.sleep((18 - 5 * n_open - time.time()) % 60)
    status, body = kpi_call(t, steps, "/api/holidayrush/morning/full-reset")
    t.check(NAME + "full reset (superuser)", 200, status)
    reset_step = ((body.get("refresh") or {}).get("kpiStep") or {}) if isinstance(body, dict) else {}
    t.timing(NAME + "the full reset sent for SCO's closes of its {} issues to pass second 0: its KPI issue step waited for SCO's task".format(n_open),
             reset_step.get("taskWaited"), STEP_WAIT_S)
    started = time.time()
    while True:
        rows = {r["decision"]: r for r in decisions(t, sam)["decisions"]}
        ready = [k for k in wanted if rows.get(k, {}).get("analysis", {}).get("status") == "workflow"]
        if len(ready) == len(wanted) or time.time() - started > READY_LIMIT_S:
            break
        time.sleep(0.1)
    waited = time.time() - started
    # SCO's queue runs one issue analysis at a time (its "Run Issue Analysis"): N decisions opened together take about N s
    # on four cores (5.58-6.1 s measured for six), about 2 s each on two (11.28-13.05 s measured for seven); after Sam's
    # start over with one decision the budget is READY_S (below)
    t.check(NAME + "after the full reset of {} decisions every analysis waits for Sam".format(len(wanted)), sorted(wanted), sorted(ready))
    t.timing(NAME + "after the full reset of {} decisions every analysis waits for Sam (SCO's queue: one a second)".format(len(wanted)),
             waited if len(ready) == len(wanted) else None, 3 * len(wanted))

    # the issues: opened by the SCO KPI issue step, one for each decision
    issues = [i for i in kpi_issues(t) if i.get("status") != "closed"]
    t.check(NAME + "one open SCO issue for each decision of the count",
            sorted(wanted), sorted(i.get("impactedObjectId") for i in issues))
    by_key = {i.get("impactedObjectId"): i for i in issues}

    # Sam's start over is a request to the keeper of the state in the SCO production: 202 at once, and a Decide while the
    # keeper says resetting gets 409; open issues whose analysis waits for Sam stay as they are. The Decide goes only
    # while the list says resetting. With every decision open the keeper ends a start over in well under a second,
    # sometimes between the list and the Decide: the Decide then comes to a page that is ready and takes the issue (200),
    # Sam's start over opens that decision again and the scenario runs again, up to five times. A start over that lets a
    # Decide through lets it through every time: the check then fails
    for attempt in range(1, 6):
        open_uids = sorted(i.get("uid") for i in kpi_issues(t) if i.get("status") != "closed")
        asked = time.time()
        status, body = t.call("/api/holidayrush/morning/start-over", auth=page, method="POST")
        state = decisions(t, sam).get("state")
        meanwhile = None
        if state == "resetting":
            meanwhile = t.call("/api/holidayrush/morning/decide", auth=page, method="POST", body={"issue": open_uids[0] if open_uids else "x", "option": "1"})[0]
        if meanwhile not in (None, 200, 202) or attempt == 5:
            took, listed = wait_ready(t, sam, asked, len(wanted))
            break
        print("note: {}the keeper had ended Sam's start over before {} came; Sam starts over and the scenario runs again (attempt {} of 5)".format(
            NAME, "the list" if meanwhile is None else "the Decide (it took the issue: {})".format(meanwhile), attempt + 1))
        start_over(t, page, len(wanted))
    issues = [i for i in kpi_issues(t) if i.get("status") != "closed"]
    by_key = {i.get("impactedObjectId"): i for i in issues}
    t.check(NAME + "Sam's start over: 202 resetting, Decide meanwhile 409, ready, the open issues waiting for Sam kept",
            (202, "resetting", "resetting", 409, True, open_uids),
            (status, body.get("state") if isinstance(body, dict) else None, state, meanwhile, took is not None,
             sorted(r.get("issue") for r in listed["decisions"])))
    t.timing(NAME + "Sam's start over with every decision open: ready", took, 10 + STEP_WAIT_S)

    # the list: the biggest decision due by the Sunday of the screen's week first (baskets, then dollars), then the rest by
    # their last day (the deadline, or today when it is past), baskets, then dollars (none for the plan)
    a0 = date.fromisoformat(as_of)
    sunday = a0 + timedelta(days=(-a0.weekday()) % 7 + 6)
    size = lambda k: (-wanted[k]["baskets"], -wanted[k]["usd"], wanted[k]["type"], k)
    due = sorted((k for k, f in wanted.items() if f["deadline"] <= sunday.isoformat()), key=size)
    top = due[:1]
    order = top + sorted((k for k in wanted if k not in top), key=lambda k: (max(wanted[k]["deadline"], a0.isoformat()),) + size(k))
    t.check(NAME + "the list: the biggest decision due by the Sunday of the screen's week first, then the rest by last day; the rule above the list",
            (order, ["top" if k in top else "rest" for k in order],
             "Sorted: the biggest decision due by {} {} {} first (baskets, then dollars), then the rest by last day".format(
                 sunday.strftime("%a"), sunday.day, sunday.strftime("%b"))),
            ([r.get("decision") for r in listed["decisions"]], [r.get("group") for r in listed["decisions"]], listed.get("sortRule")))
    # the order of decision s210b, on both datasets with the sample storm (FORECAST=saved moves the damp-air row)
    expected_order = {"2026-12-14": ["1-PART008", "4-pastDue", "3-pastBoundary", "3-expired", "3-boundaryThisWeek", "5-2026-12-17", "3-boundaryLater"],
                      "2026-12-11": ["1-PART008", "4-pastDue", "3-pastBoundary", "3-boundaryThisWeek", "3-expired", "5-2026-12-14", "3-boundaryLater"]}
    if as_of in expected_order and dataset_source(as_of) == "sample":
        t.check(NAME + "the list: the order expected for " + as_of, expected_order[as_of], [r.get("decision") for r in listed["decisions"]])
    # type 2, shipments that hold orders, only with a stake (rule P3): the stake of each supplier's cautious delay and of
    # its shipments later than any delivery of the data, against the count of tests/monday_numbers.py
    import monday_numbers
    res = monday_numbers.count(t.csv, as_of, **monday_numbers.SCREEN)
    found, _, model2 = monday_numbers.decisions(t.csv, res, monday_numbers.SCREEN)
    pick = lambda x: None if x is None else tuple(x.get(k) for k in ("orders", "baskets", "planBaskets"))
    stakes = listed.get("shipmentStakes") or {}
    t.check_map(NAME + "type 2 by the rule of the stake: each supplier's stake of its cautious delay and of the shipments later than any delivery",
                {sid: (v["inTransit"], pick(v["stakeOfCautiousDelay"]), v["laterThanAnyDelivery"], pick(v["stakeWithoutThose"])) for sid, v in model2.items()},
                {sid: (v.get("inTransit"), pick(v.get("stakeOfCautiousDelay")), v.get("laterThanAnyDelivery"), pick(v.get("stakeWithoutThose"))) for sid, v in stakes.items()})
    t.check(NAME + "type 2: a supplier is a decision only with a stake (none on this data set), no type 2 row in the list",
            (sorted(d["object"] for d in found if d["type"] == 2), []),
            (sorted(sid for sid, v in stakes.items() if v.get("stake")), [r.get("decision") for r in listed["decisions"] if r.get("type") == 2]))

    covered, next_by, decided = 0, None, {}
    for key in order:
        f = wanted[key]
        i = by_key.get(key, {})
        t.check(NAME + key + ": issue raised by the KPI issue step",
                ("KPI", KPI, "MorningDecision", key, "Morning decision"),
                (i.get("triggerType"), i.get("triggerObjectId"), i.get("impactedObjectType"), i.get("impactedObjectId"), i.get("issueCategory")))
        uid = i.get("uid", "")
        sco = sco_issue(t, uid)
        a = sco.get("latestAnalysis") or {}
        scenarios = a.get("scenarios") or []
        rec = [s.get("optionNumber") for s in scenarios if s.get("recommended")]
        t.check(NAME + key + ": SCO analysis by the KPI's analysis service, waiting for workflow, 2 options or more, one recommended",
                (PROCESS, "workflow", True, 1), (a.get("processName"), a.get("status"), len(scenarios) >= 2, len(rec)))

        # the effects equal the count: type 1 with the option's order added, type 3 with the row's lots offered for 14 days
        if key.startswith("1-"):
            want = expected_options(t.csv, key, f, as_of)
        elif key.startswith("3-"):
            want = expected_lot_options(t.csv, key, f, count, as_of)
        elif key.startswith("5-"):
            want = expected_damp_options(f)
        else:
            want = expected_past_due_options(count, as_of)
        got = {}
        for s in scenarios:
            try:
                got[s.get("optionNumber")] = json.loads(s.get("supportingData") or "{}")
            except ValueError:
                got[s.get("optionNumber")] = s.get("supportingData")
        t.check_map(NAME + key + ": effect of each option = the count with its order", want, got)
        cost = {n: e["usd"] if key.startswith("1-") else e["writtenOff"]["usd"] if key.startswith("3-") else 0 for n, e in want.items()}
        if key.startswith("5-"):
            d = json.loads(a.get("supportingData") or "{}")
            _, damp_issues = t.call("/api/SC/scdata/v1/issues?triggerObjectId=WarehouseDampHours")
            day_issue = [x.get("uid") for x in (damp_issues if isinstance(damp_issues, list) else []) if x.get("status") != "closed"
                         and x.get("impactedObjectId") == "HUMIDITY-LOC-WARE-001-" + f["day"]]
            t.check(NAME + key + ": damp air: the day, its hours, the other damp days, the source, the open issue of task 3 for the day, can ship",
                    (f["hours"], f["firstDampHour"], f["peak"], f["otherDampDays"], dataset_source(as_of), day_issue, f["canShip"]),
                    (d.get("veryDampHours"), d.get("firstDampHour"), d.get("peakHumidity"), d.get("otherDampDays"), d.get("weatherSource"),
                     [d.get("humidityIssue")], d.get("canShip")))
            t.check_map(NAME + key + ": covered + left open = the goods sensitive to damp air on the shelf, to the unit and the cent",
                        {n: (f["exposed"]["lots"], f["exposed"]["units"], f["exposed"]["usd"]) for n in want},
                        {n: tuple(round(e["covered"][k] + e["leftOpen"][k], 2) for k in ("lots", "units", "usd")) if isinstance(e, dict) and "covered" in e else None
                         for n, e in got.items()})
            # with the sample storm (the day and the deadline are its own)
            numbers = DAMP_NUMBERS.get(as_of) if dataset_source(as_of) == "sample" else None
            if numbers:
                t.check(NAME + key + ": numbers of decision s209d on this data set (on the shelf; can ship; the day; the deadline)",
                        numbers, (tuple(d.get("exposed", {}).get(k) for k in ("lots", "units", "usd")), tuple(d.get("canShip", {}).get(k) for k in ("lots", "units", "usd")),
                                  f["day"], f["deadline"]))
        t.check_map(NAME + key + ": cost of each option = its dollars to pay or write off", cost, {s.get("optionNumber"): s.get("costImpact") for s in scenarios})
        if key.startswith("1-"):
            t.check_map(NAME + key + ": closed in the week + still short in it + too late + after the week = the decision's baskets, to one basket",
                        {n: True for n in want},
                        {n: abs(sum(e.get(k, 0) for k in ("closes", "remains", "cantSave", "beyond")) - f["baskets"]) <= 1 if isinstance(e, dict) else None
                         for n, e in got.items()})
        elif key.startswith("3-"):
            t.check_map(NAME + key + ": ships + written off + stays = the row, to the unit and the cent",
                        {n: (f["units"], f["usd"]) for n in want},
                        {n: (sum(e[k]["units"] for k in ("ships", "writtenOff", "stays")), round(sum(e[k]["usd"] for k in ("ships", "writtenOff", "stays")), 2))
                         if isinstance(e, dict) and all(k in e for k in ("ships", "writtenOff", "stays")) else None for n, e in got.items()})
            lot = LOT_NUMBERS.get(as_of, {}).get(key)
            if lot:
                offer = next((e for e in got.values() if isinstance(e, dict) and e.get("kind") == "offer"), None)
                d = json.loads(a.get("supportingData") or "{}")
                t.check(NAME + key + ": numbers of decision s209c on this data set (the row; the offer in all and from the row; the recommended option)",
                        lot, ((d.get("row", {}).get("lots"), d.get("row", {}).get("units"), d.get("row", {}).get("usd")),
                              (offer["ships"]["units"], offer["ships"]["usd"]) if offer else None, offer["rowShips"]["units"] if offer else None,
                              rec[0] if rec else None))
        elif key.startswith("4-"):
            t.check_map(NAME + key + ": ships + stays late = the orders past due (orders, baskets)",
                        {n: (f["orders"], f["baskets"]) for n in want},
                        {n: (e["ships"]["orders"] + e["staysLate"]["orders"], e["ships"]["baskets"] + e["staysLate"]["baskets"])
                         if isinstance(e, dict) and "ships" in e else None for n, e in got.items()})
            if as_of in ("2026-12-14", "2026-12-11"):
                t.check(NAME + key + ": numbers of decision s209c (ship today: orders, baskets, stores, dollars; stay late; recommended)",
                        ((82, 96, 10, 8133.38), 0, "1"),
                        (tuple(got.get("1", {}).get("ships", {}).get(k) for k in ("orders", "baskets", "stores", "usd")),
                         got.get("1", {}).get("staysLate", {}).get("orders"), rec[0] if rec else None))
        if as_of == "2026-12-11" and key == "1-PART008":
            # the same numbers from the count of the Monday data set (C3a, order_now_options), on the snapshot
            t.check(NAME + key + ": snapshot numbers of the options",
                    {"baskets": 2929, "parts": (150, 229, 2550), "1": (829, 2694.25, "2026-12-18", 229, 0, "2026-12-19"), "2": (792, 2574.0, 220, 9),
                     "wait": ({"2026-12-12": 0, "2026-12-13": 24, "2026-12-14": 24, "2026-12-15": 24, "2026-12-16": 38, "2026-12-17": 133,
                               "2026-12-18": 229}, "2026-12-12")},
                    {"baskets": f["baskets"], "parts": tuple(got.get("3", {}).get(k) for k in ("cantSave", "remains", "beyond")),
                     "1": tuple(got.get("1", {}).get(k) for k in ("units", "usd", "arrival", "closes", "remains", "nextOrderBy")),
                     "2": tuple(got.get("2", {}).get(k) for k in ("units", "usd", "closes", "remains")),
                     "wait": (got.get("3", {}).get("lossByOrderDay"), got.get("3", {}).get("freeUntil"))})
            t.check(NAME + key + ": snapshot: no other component runs out sooner after either order", (None, None),
                    (got.get("1", {}).get("otherComponent"), got.get("2", {}).get("otherComponent")))
        if as_of == "2026-12-14" and key == "1-PART008":
            # the same numbers from the count of the Monday data set (C3b, monday_numbers.py, order_now_options)
            other = lambda o: tuple((got.get(o, {}).get("otherComponent") or {}).get(k) for k in ("id", "runsOutOn", "orderBy", "baskets"))
            t.check(NAME + key + ": Monday numbers of the options, the other component that runs out sooner after each order",
                    {"baskets": 2688, "parts": (0, 277, 2411), "1": (1024, 3328.0, "2026-12-21", 277, 0, "2026-12-21"), "2": (950, 3087.5, 259, 18),
                     "other": (("PART004", "2027-01-24", "2027-01-17", 54), ("PART004", "2027-01-28", "2027-01-21", 60)),
                     "wait": ({"2026-12-15": 0, "2026-12-16": 0, "2026-12-17": 43, "2026-12-18": 138, "2026-12-19": 138, "2026-12-20": 182,
                               "2026-12-21": 277}, "2026-12-16", "Wait - free until Wed 16 Dec")},
                    {"baskets": f["baskets"], "parts": tuple(got.get("3", {}).get(k) for k in ("cantSave", "remains", "beyond")),
                     "1": tuple(got.get("1", {}).get(k) for k in ("units", "usd", "arrival", "closes", "remains", "nextOrderBy")),
                     "2": tuple(got.get("2", {}).get(k) for k in ("units", "usd", "closes", "remains")),
                     "other": (other("1"), other("2")),
                     "wait": (got.get("3", {}).get("lossByOrderDay"), got.get("3", {}).get("freeUntil"),
                              next((s.get("optionName") for s in scenarios if s.get("optionNumber") == "3"), None))})
        texts = [(a.get("rootCauseAnalysis") or "", 512), (a.get("impactAnalysis") or "", 512)]
        texts += [(s.get("description") or "", 512) for s in scenarios] + [(s.get("optionName") or "", 64) for s in scenarios]
        t.check(NAME + key + ": the texts of the analysis fit the SCO fields and end whole",
                True, all(0 < len(x) <= n and (n == 64 or x.endswith(".")) for x, n in texts))

        # the recommended option under each value of the rule priority, from the effects
        by_rule = recommended_by(key, want)
        try:
            data = json.loads(a.get("supportingData") or "{}")
        except ValueError:
            data = {}
        t.check(NAME + key + ": the analysis holds the recommended option under both values of the rule priority, from the effects; SCO's flag is the one for customer first",
                (by_rule, "customer first", "Customer first: option {}. Cheapest: option {}.".format(by_rule["customer first"], by_rule["cheapest"]),
                 [by_rule["customer first"]]),
                (data.get("recommendedBy"), data.get("recommendedFlagFor"), a.get("recommendation"), rec))
        # the rule changes the recommended option at once: SCO is not called, no new analysis
        for rule in ("cheapest", "customer first"):
            asked = time.time()
            status, _ = t.call("/api/holidayrush/morning/rules", auth=page, method="POST", body={"priority": rule})
            took = time.time() - asked
            now = decisions(t, sam)
            r = {x["decision"]: x for x in now["decisions"]}.get(key, {})
            same = sco_issue(t, uid).get("latestAnalysis") or {}
            t.check(NAME + key + ": rule priority '{}': the list marks the option the analysis holds for it, the analysis is the same".format(rule),
                    (200, rule, [(data.get("recommendedBy") or {}).get(rule)], (a.get("recordCreatedTime"), "workflow")),
                    (status, now.get("priority"), [o.get("option") for o in r.get("options", []) if o.get("recommended")],
                     (same.get("recordCreatedTime"), same.get("status"))))
            t.timing(NAME + key + ": rule priority '{}': the answer (SCO is not called)".format(rule), took, 0.3)
        bad = {"another value": {"priority": "fastest"}, "another key": {"priority": "cheapest", "delay": "normal"}, "no body": None, "a list": ["cheapest"]}
        t.check_map(NAME + "rule priority: another value or another body: 400", {n: 400 for n in bad},
                    {n: t.call("/api/holidayrush/morning/rules", auth=page, method="POST", body=b)[0] for n, b in bad.items()})

        # Sam's page shows what SCO holds
        row = {r["decision"]: r for r in decisions(t, sam)["decisions"]}.get(key, {})
        t.check(NAME + key + ": Sam's list = the SCO analysis (options, recommended, effects)",
                sorted((n, s.get("recommended"), str(sorted(got.get(n, {}).items()))) for n, s in ((s.get("optionNumber"), s) for s in scenarios)),
                sorted((o.get("option"), o.get("recommended"), str(sorted((o.get("effect") or {}).items()))) for o in row.get("options", [])))
        status, mine = t.call("/api/holidayrush/morning/issue/" + uid, auth=sam)
        t.check(NAME + key + ": Sam reads the SCO answer for the issue through the app", (200, uid, "workflow"),
                (status, mine.get("uid") if isinstance(mine, dict) else None, ((mine.get("latestAnalysis") or {}) if isinstance(mine, dict) else {}).get("status")))

        # a repeated run opens no second issue
        status, again = kpi_call(t, steps, "/api/holidayrush/morning/refresh")
        kpi = again.get("kpiIssues", {}) if isinstance(again, dict) else {}
        t.check(NAME + key + ": repeated run: no new issue, the same one kept", (200, 0, [uid]),
                (status, kpi.get("newIssue"), [x.get("uid") for x in kpi_issues(t) if x.get("impactedObjectId") == key]))

        # Sam has no SCO REST API: the choice goes through the app only
        t.check(NAME + "Sam on the SCO REST API (issue): refused", 403, t.call("/api/SC/scdata/v1/issues/" + uid, auth=sam)[0])
        t.check(NAME + "Sam on the SCO REST API (complete workflow): refused", 403,
                t.call("/api/SC/scbi/v1/completeissueworkflow/" + uid, auth=sam, method="POST", body={"selectedOption": rec[0] if rec else "1"})[0])
        t.check(NAME + "Sam cannot run the full reset or refresh: 403", (403, 403),
                (t.call("/api/holidayrush/morning/full-reset", auth=sam, method="POST")[0], t.call("/api/holidayrush/morning/refresh", auth=sam, method="POST")[0]))
        t.check(NAME + "Decide without a login: 401", 401,
                t.call("/api/holidayrush/morning/decide", auth=False, method="POST", body={"issue": uid, "option": "1"})[0])

        # a choice that is not an option of the analysis is refused before SCO sees it; the issue still waits for Sam
        bad = {"Cancelled": "Cancelled", "9": "9", "empty": "", "300 characters": "1" * 300, "not a string": {"n": 1}}
        answers = {n: t.call("/api/holidayrush/morning/decide", auth=page, method="POST", body={"issue": uid, "option": v}) for n, v in bad.items()}
        t.check_map(NAME + key + ": Decide with a choice that is not an option of the analysis: 400 from the app, not from SCO",
                    {n: (400, "badRequest" if n in ("empty", "not a string") else "notAnOption", False) for n in bad},
                    {n: (s, b.get("reason") if isinstance(b, dict) else None, isinstance(b, dict) and "sco" in b) for n, (s, b) in answers.items()})
        sco = sco_issue(t, uid)
        t.check(NAME + key + ": after the refused choices the issue still waits for Sam", (True, "workflow", None),
                (sco.get("status") in ("open", "workflow"), (sco.get("latestAnalysis") or {}).get("status"), (sco.get("latestAnalysis") or {}).get("actionTaken")))
        bad = {"65 characters": "A" * 65, "markup": "<b>x", "quote": "1' OR '1'='1", "unknown": "00000000-0000-0000-0000-000000000000"}
        t.check_map(NAME + "Decide and the issue route with an issue that is not a decision issue: 400, unknown 404",
                    {n: (404, 404) if n == "unknown" else (400, 400) for n in bad},
                    {n: (t.call("/api/holidayrush/morning/decide", auth=page, method="POST", body={"issue": v, "option": "1"})[0],
                         t.call("/api/holidayrush/morning/issue/" + urllib.parse.quote(v, safe=""), auth=sam)[0]) for n, v in bad.items()})

        # Decide: the last button is Sam's; SCO takes about 5 s, the page does not wait for it
        before = decisions(t, sam)["strip"]
        option = rec[0] if rec else "1"
        done = {}
        first = threading.Thread(target=lambda: done.setdefault("answer", t.call("/api/holidayrush/morning/decide", auth=page, method="POST",
                                                                                   body={"issue": uid, "option": option})))
        began = time.time()
        first.start()
        time.sleep(1.0)
        asked = time.time()
        mid = decisions(t, sam)
        list_s = time.time() - asked
        asked = time.time()
        mine_status, mine = t.call("/api/holidayrush/morning/issue/" + uid, auth=sam)
        issue_s = time.time() - asked
        second = t.call("/api/holidayrush/morning/decide", auth=page, method="POST", body={"issue": uid, "option": option})[0]
        first.join(CONFIRM_LIMIT_S)
        status, answer = done.get("answer", (None, {}))
        row = {r["decision"]: r for r in mid["decisions"]}.get(key, {})
        strip = mid["strip"]
        t.check(NAME + key + ": 1 s into Decide the list answers, the row is deciding with the option, the strip counts it as decided",
                ("deciding", option, page[0], f["baskets"], f["baskets"], 1),
                (row.get("state"), (row.get("deciding") or {}).get("option"), (row.get("deciding") or {}).get("user"),
                 before.get("withoutDecision", {}).get("baskets", 0) - strip.get("withoutDecision", {}).get("baskets", 0),
                 strip.get("decidedWaiting", {}).get("baskets", 0) - before.get("decidedWaiting", {}).get("baskets", 0),
                 strip.get("made", 0) - before.get("made", 0)))
        t.timing(NAME + key + ": 1 s into Decide the list answers at once (not after SCO)", list_s, 1.0)
        mine = mine if isinstance(mine, dict) else {}
        t.check(NAME + key + ": 1 s into Decide the issue route answers with SCO's answer from the moment Sam decided and the deciding mark",
                (200, uid, True, option), (mine_status, mine.get("uid"), mine.get("status") != "closed", (mine.get("deciding") or {}).get("option")))
        t.timing(NAME + key + ": 1 s into Decide the issue route answers at once (not after SCO)", issue_s, 1.0)
        t.check(NAME + key + ": a second Decide of the same issue while SCO takes the first: 409", 409, second)
        # 200 once SCO has closed the issue; 202 when SCO closes it later than 25 s, then the keeper finishes the decision
        confirmed, _ = wait_decided(t, sam, [key], began)
        t.check(NAME + key + ": Sam decides option {}: 200 (or 202, SCO closing late), then the row is decided".format(option),
                (True, True), (status in (200, 202), confirmed is not None))
        # SCO closes an issue in steps of 5 s: 5.03 s, now and then 10.04 s
        t.timing(NAME + key + ": SCO confirms the choice (Decide's answer, seconds)",
                 answer.get("seconds") if status == 200 and isinstance(answer, dict) else confirmed, 12)
        sco = sco_issue(t, uid)
        a = sco.get("latestAnalysis") or {}
        t.check(NAME + key + ": SCO issue closed by the workflow action, Sam as the resolution user",
                ("closed", "bpl", page[0], "completed", option),
                (sco.get("status"), sco.get("resolutionType"), sco.get("resolutionUser"), a.get("status"), a.get("actionTaken")))
        after = decisions(t, sam)
        strip = after["strip"]
        t.check(NAME + key + ": baskets without a decision fall by the decision's baskets, decided, waiting grow by them",
                (f["baskets"], f["baskets"], 1),
                (before.get("withoutDecision", {}).get("baskets", 0) - strip.get("withoutDecision", {}).get("baskets", 0),
                 strip.get("decidedWaiting", {}).get("baskets", 0) - before.get("decidedWaiting", {}).get("baskets", 0),
                 strip.get("made", 0) - before.get("made", 0)))
        covered += got.get(option, {}).get("closes", 0)
        if got.get(option, {}).get("nextOrderBy") and (next_by is None or got[option]["nextOrderBy"] < next_by):
            next_by = got[option]["nextOrderBy"]
        t.check(NAME + key + ": decided, waiting carries what today's choices close and the earliest next order they leave",
                (covered, next_by), (strip.get("decidedWaiting", {}).get("coveredToday"), strip.get("decidedWaiting", {}).get("nextOrderBy")))
        row = {r["decision"]: r for r in after["decisions"]}.get(key, {})
        t.check(NAME + key + ": the row is decided by Sam", ("decided", option, page[0]),
                (row.get("state"), (row.get("decided") or {}).get("option"), (row.get("decided") or {}).get("user")))
        status, _ = t.call("/api/holidayrush/morning/decide", auth=page, method="POST", body={"issue": uid, "option": option})
        t.check(NAME + key + ": a decided issue takes no second choice: 409", 409, status)
        status, again = kpi_call(t, steps, "/api/holidayrush/morning/refresh")
        kpi = again.get("kpiIssues", {}) if isinstance(again, dict) else {}
        t.check(NAME + key + ": run after the decision: no new issue, the decided one stays closed", (0, [(uid, "closed")]),
                (kpi.get("newIssue"), [(x.get("uid"), x.get("status")) for x in kpi_issues(t) if x.get("impactedObjectId") == key]))

        decided[key] = uid

    # Sam starts over: every decided decision opens again with a new issue and analysis, the rules go back to their
    # defaults; Sam's process does not run the SCO KPI issue step (the keeper runs it)
    t.call("/api/holidayrush/morning/rules", auth=page, method="POST", body={"priority": "cheapest"})
    status, _, took, d = start_over(t, page, len(wanted))
    now = {r["decision"]: r.get("issue") for r in d["decisions"]}
    t.check(NAME + "Sam's start over after deciding every decision: ready, a new issue for each, the decided ones deleted, the rules back to customer first",
            (202, True, sorted(decided), [], "customer first", 0),
            (status, took is not None, sorted(k for k in decided if now.get(k) not in (None, decided[k])),
             [x.get("uid") for x in kpi_issues(t) if x.get("uid") in decided.values()], d.get("priority"), d.get("strip", {}).get("made")))
    # every decision opens again with its analysis: the same queue as after the full reset (12.09-13.98 s measured on two
    # cores for seven)
    t.timing(NAME + "Sam's start over after deciding every decision: ready", took, 3 * len(wanted) + STEP_WAIT_S)

    # two Decides of different issues at once: both taken (200, or 202 when SCO closes later than 25 s) and both decided
    # (the time says whether SCO takes them side by side)
    two = d["decisions"][:2]
    if len(two) == 2:
        done = {}
        go = [threading.Thread(target=lambda r=r: done.setdefault(r["decision"], t.call("/api/holidayrush/morning/decide", auth=page, method="POST",
              body={"issue": r["issue"], "option": [o.get("option") for o in r["options"] if o.get("recommended")][0]}))) for r in two]
        asked = time.time()
        for g in go:
            g.start()
        for g in go:
            g.join(CONFIRM_LIMIT_S)
        both_s, rows = wait_decided(t, sam, [r["decision"] for r in two], asked)
        t.check(NAME + "two Decides of different issues at once: both taken (200 or 202), both decided by sam",
                ([True, True], [("decided", page[0]), ("decided", page[0])]),
                ([done.get(r["decision"], (None,))[0] in (200, 202) for r in two],
                 [(rows.get(r["decision"], {}).get("state"), (rows.get(r["decision"], {}).get("decided") or {}).get("user")) for r in two]))
        t.timing(NAME + "two Decides of different issues at once: both confirmed", both_s, 16)
        start_over(t, page, len(wanted))

    # 30 start overs in a row, Sam deciding the top decision before every tenth: each ready within 10 s (and the wait for
    # SCO's own KPI issue step), never two open issues for one decision
    took_all, after_one, doubles = [], [], []
    for k in range(30):
        if k % 10 == 0 and wanted:
            top = (decisions(t, sam)["decisions"] or [{}])[0]
            pick = [o.get("option") for o in top.get("options", []) if o.get("recommended")]
            t.call("/api/holidayrush/morning/decide", auth=page, method="POST", body={"issue": top.get("issue"), "option": pick[0] if pick else "1"})
        status, _, took, d = start_over(t, page, len(wanted))
        took_all.append(took)
        if k % 10 == 0:
            after_one.append(took)
        open_now = [i.get("impactedObjectId") for i in kpi_issues(t) if i.get("status") != "closed"]
        if len(open_now) != len(set(open_now)) or sorted(open_now) != sorted(wanted):
            doubles.append(k)
    t.check(NAME + "30 start overs in a row (a decision before every tenth): all ready, one open issue for each decision every time",
            (30, []), (sum(1 for x in took_all if x is not None), doubles))
    t.timing(NAME + "30 start overs in a row: the slowest ready", None if None in took_all else max(took_all), 10 + STEP_WAIT_S)
    t.timing(NAME + "Sam's start over after one decision: its new analysis waits for Sam (the slowest of three)",
             None if None in after_one or not after_one else max(after_one), READY_S)

    # the damp-air row comes and goes with the forecast: dry - no row, SCO closes its issue as no longer valid, no open
    # issue of task 3; the forecast of the dataset again - the row is back with one open issue; a live run - the list does
    # not change
    damp = [k for k in wanted if k.startswith("5-")]
    if damp:
        uid5 = {r["decision"]: r.get("issue") for r in decisions(t, sam)["decisions"]}.get(damp[0])
        status, _ = kpi_call(t, steps, "/api/holidayrush/humidity/run?replay=dry")
        rows_now =[r["decision"] for r in decisions(t, sam)["decisions"]]
        closed = [(x.get("status"), x.get("resolutionType")) for x in kpi_issues(t) if x.get("uid") == uid5]
        _, damp_issues = t.call("/api/SC/scdata/v1/issues?triggerObjectId=WarehouseDampHours")
        t.check(NAME + damp[0] + ": dry forecast: the damp-air row goes, SCO closes its issue as no longer valid, no open issue of task 3",
                (200, False, [("closed", "noLongerValid")], []),
                (status, damp[0] in rows_now, closed, [x.get("uid") for x in (damp_issues if isinstance(damp_issues, list) else []) if x.get("status") != "closed"]))
        asked = time.time()
        status, _ = kpi_call(t, steps, "/api/holidayrush/humidity/run?replay=dataset")
        took, d = wait_ready(t, sam, asked, len(wanted))
        open5 = [x.get("uid") for x in kpi_issues(t) if x.get("impactedObjectId") == damp[0] and x.get("status") != "closed"]
        t.check(NAME + damp[0] + ": the forecast of the dataset again: the row is back, one open issue for it, its analysis waits for Sam",
                (200, True, 1, True), (status, damp[0] in [r["decision"] for r in d["decisions"]], len(open5), took is not None))
        t.timing(NAME + damp[0] + ": the forecast of the dataset again: its analysis waits for Sam", took, 10 + FEED_WAIT_S)
        before = sorted((r["decision"], r.get("issue"), r.get("state")) for r in d["decisions"])
        kpi_call(t, steps, "/api/holidayrush/humidity/run")
        after = sorted((r["decision"], r.get("issue"), r.get("state")) for r in decisions(t, sam)["decisions"])
        t.check(NAME + "a live run of the humidity feed does not change the list", before, after)
        kpi_call(t, steps, "/api/holidayrush/humidity/run?replay=dataset")
    t.check(NAME + "Sam cannot run the humidity feed: 403", 403, t.call("/api/holidayrush/humidity/run?replay=sample", auth=sam, method="POST")[0])

    # leave the decisions open, as after the install
    status, _, took, d = start_over(t, page, len(wanted))
    t.check(NAME + "Sam's start over at the end: ready, every decision open", (202, True, 0), (status, took is not None, d.get("strip", {}).get("made")))

    # a run with the same decisions leaves their facts in the cube of the KPI as they are: SCO's task of every minute runs
    # the KPI issue step on that cube, and a cube built again is empty until the build ends - the step then closes an open
    # issue whose decision it misses as no longer valid, and the next run deletes that issue and opens a new one
    before = sorted((i.get("impactedObjectId"), i.get("uid")) for i in kpi_issues(t) if i.get("status") != "closed")
    runs, delays = [], []
    for _ in range(3):
        sent = time.time()
        status, again = kpi_call(t, steps, "/api/holidayrush/morning/refresh")
        again = again if isinstance(again, dict) else {}
        runs.append((status, again.get("factsUpdated"), (again.get("kpiIssues") or {}).get("newIssue")))
        step = again.get("kpiStep") or {}
        if step.get("at") and step.get("waited") == 0:
            # the delay from sending a run to its KPI issue step, when the step did not wait
            delays.append((second_of_minute(step["at"]) - sent) % 60)
    after = sorted((i.get("impactedObjectId"), i.get("uid")) for i in kpi_issues(t) if i.get("status") != "closed")
    t.check(NAME + "three runs with the same decisions: no fact of the cube updated, no new issue, the same open issues",
            ([(200, 0, 0)] * 3, before), (runs, after))

    # SCO's own task runs the KPI issue step every minute at second 0; two KPI issue steps at the same moment close valid
    # issues as no longer valid. A run sent so that its KPI issue step would begin at second 59 waits until second 5 of
    # the next minute (up to a minute of waiting for the moment to send it)
    delay = sorted(delays)[len(delays) // 2]
    aim = (time.time() + delay) // 60 * 60 + 59.0 - delay
    if aim < time.time() + 1:
        aim += 60
    time.sleep(aim - time.time())
    status, again = kpi_call(t, steps, "/api/holidayrush/morning/refresh")
    again = again if isinstance(again, dict) else {}
    step = again.get("kpiStep") or {}
    s = second_of_minute(step["at"]) if step.get("at") else None
    now = sorted((i.get("impactedObjectId"), i.get("uid")) for i in kpi_issues(t) if i.get("status") != "closed")
    t.check(NAME + "a run sent for its KPI issue step to begin at second 59: the step begins after second 5 of the next minute, "
            "no fact of the cube updated, no new issue, the same open issues",
            (200, 0, 0, "after second 5", after),
            (status, again.get("factsUpdated"), (again.get("kpiIssues") or {}).get("newIssue"),
             "after second 5" if s is not None and 5 <= s < 58 else "at second {}".format(s), now))
    t.timing(NAME + "a run sent for its KPI issue step to begin at second 59: the step waited", step.get("waited"), STEP_WAIT_S)

    # every refresh, full reset and run of the humidity feed of this file: its KPI issue step began outside SCO's minute,
    # and not while SCO's task ran or 2 s after it ended
    t.check(NAME + "every refresh, full reset and run of the humidity feed: the app's KPI issue step began outside SCO's minute "
            "(not from 58 s to 5 s; the cube builds of the feed not from 56 s), and not while SCO's task ran or 2 s after it",
            [], kpi_step_faults(steps))
