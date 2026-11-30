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
The run starts over (the issues of the KPI deleted and opened again), decides as Sam and starts over at the end.
"""
import json
import math
import os
import sys
import threading
import time
import urllib.parse
from datetime import date, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_morning_numbers import compute, sam_login  # noqa: E402

KPI = "MorningDecisions"
PROCESS = "HolidayRush.Morning.DecisionAnalysis"
WINDOW = 7
READY_S = 5.0
NAME = "C2 decisions: "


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


def sco_issue(t, uid):
    status, body = t.call("/api/SC/scdata/v1/issues/" + uid)
    return body if status == 200 and isinstance(body, dict) else {}


def kpi_issues(t):
    status, body = t.call("/api/SC/scdata/v1/issues?triggerObjectId=" + KPI)
    return body if status == 200 and isinstance(body, list) else []


def decisions(t, auth):
    status, body = t.call("/api/holidayrush/morning/decisions", auth=auth)
    return body if status == 200 and isinstance(body, dict) and "decisions" in body else {"decisions": [], "strip": {}}


def run(t):
    sam = sam_login(t)
    as_of = t.as_of
    count = compute(t.csv, as_of=as_of)
    wanted = {k: f for k, f in count["findings"].items() if f["type"] == 1 and f["baskets"] > 0}

    # start over: the issues of the KPI deleted, the KPI issue step opens them again with new analyses
    status, body = t.call("/api/holidayrush/morning/start-over", method="POST")
    t.check(NAME + "start over (superuser)", 200, status)
    started = time.time()
    while True:
        rows = {r["decision"]: r for r in decisions(t, sam)["decisions"]}
        ready = [k for k in wanted if rows.get(k, {}).get("analysis", {}).get("status") == "workflow"]
        if len(ready) == len(wanted) or time.time() - started > 30:
            break
        time.sleep(0.1)
    waited = time.time() - started
    t.check(NAME + "analysis of every decision waits for Sam within {:.0f} s of the issue step".format(READY_S),
            (sorted(wanted), True), (sorted(ready), waited <= READY_S))

    # the issues: opened by the SCO KPI issue step, one for each decision
    issues = [i for i in kpi_issues(t) if i.get("status") != "closed"]
    t.check(NAME + "one open SCO issue for each decision of the count",
            sorted(wanted), sorted(i.get("impactedObjectId") for i in issues))
    by_key = {i.get("impactedObjectId"): i for i in issues}
    for key, f in sorted(wanted.items()):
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

        # the effects equal the count with the option's order added
        want = expected_options(t.csv, key, f, as_of)
        got = {}
        for s in scenarios:
            try:
                got[s.get("optionNumber")] = json.loads(s.get("supportingData") or "{}")
            except ValueError:
                got[s.get("optionNumber")] = s.get("supportingData")
        t.check_map(NAME + key + ": effect of each option = the count with its order", want, got)
        t.check_map(NAME + key + ": cost of each option = its dollars",
                    {n: e["usd"] for n, e in want.items()}, {s.get("optionNumber"): s.get("costImpact") for s in scenarios})
        t.check_map(NAME + key + ": closed in the week + still short in it + too late + after the week = the decision's baskets, to one basket",
                    {n: True for n in want},
                    {n: abs(sum(e.get(k, 0) for k in ("closes", "remains", "cantSave", "beyond")) - f["baskets"]) <= 1 if isinstance(e, dict) else None
                     for n, e in got.items()})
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
        texts = [(a.get("rootCauseAnalysis") or "", 512), (a.get("impactAnalysis") or "", 512)]
        texts += [(s.get("description") or "", 512) for s in scenarios] + [(s.get("optionName") or "", 64) for s in scenarios]
        t.check(NAME + key + ": the texts of the analysis fit the SCO fields and end whole",
                True, all(0 < len(x) <= n and (n == 64 or x.endswith(".")) for x, n in texts))

        # the recommended option under each value of the rule priority, from the effects: customer first closes the most
        # baskets in the week (the cheaper one on a tie); cheapest is the order with the fewest dollars (the one that closes
        # more on a tie; waiting is not an order)
        by_rule = {"customer first": min(want, key=lambda n: (-want[n]["closes"], want[n]["usd"], int(n)))}
        orders = [n for n in want if want[n]["units"] > 0]
        by_rule["cheapest"] = min(orders, key=lambda n: (want[n]["usd"], -want[n]["closes"], int(n))) if orders else by_rule["customer first"]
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
            status, _ = t.call("/api/holidayrush/morning/rules", auth=sam, method="POST", body={"priority": rule})
            took = time.time() - asked
            now = decisions(t, sam)
            r = {x["decision"]: x for x in now["decisions"]}.get(key, {})
            same = sco_issue(t, uid).get("latestAnalysis") or {}
            t.check(NAME + key + ": rule priority '{}': answer within 0.3 s, the list marks the option the analysis holds for it, the analysis is the same".format(rule),
                    (200, True, rule, [(data.get("recommendedBy") or {}).get(rule)], (a.get("recordCreatedTime"), "workflow")),
                    (status, took < 0.3, now.get("priority"), [o.get("option") for o in r.get("options", []) if o.get("recommended")],
                     (same.get("recordCreatedTime"), same.get("status"))))
        bad = {"another value": {"priority": "fastest"}, "another key": {"priority": "cheapest", "delay": "normal"}, "no body": None, "a list": ["cheapest"]}
        t.check_map(NAME + "rule priority: another value or another body: 400", {n: 400 for n in bad},
                    {n: t.call("/api/holidayrush/morning/rules", auth=sam, method="POST", body=b)[0] for n, b in bad.items()})

        # Sam's page shows what SCO holds
        row = {r["decision"]: r for r in decisions(t, sam)["decisions"]}.get(key, {})
        t.check(NAME + key + ": Sam's list = the SCO analysis (options, recommended, effects)",
                sorted((n, s.get("recommended"), str(sorted(got.get(n, {}).items()))) for n, s in ((s.get("optionNumber"), s) for s in scenarios)),
                sorted((o.get("option"), o.get("recommended"), str(sorted((o.get("effect") or {}).items()))) for o in row.get("options", [])))
        status, mine = t.call("/api/holidayrush/morning/issue/" + uid, auth=sam)
        t.check(NAME + key + ": Sam reads the SCO answer for the issue through the app", (200, uid, "workflow"),
                (status, mine.get("uid") if isinstance(mine, dict) else None, ((mine.get("latestAnalysis") or {}) if isinstance(mine, dict) else {}).get("status")))

        # a repeated run opens no second issue
        status, again = t.call("/api/holidayrush/morning/refresh", method="POST")
        kpi = again.get("kpiIssues", {}) if isinstance(again, dict) else {}
        t.check(NAME + key + ": repeated run: no new issue, the same one kept", (200, 0, [uid]),
                (status, kpi.get("newIssue"), [x.get("uid") for x in kpi_issues(t) if x.get("impactedObjectId") == key]))

        # Sam has no SCO REST API: the choice goes through the app only
        t.check(NAME + "Sam on the SCO REST API (issue): refused", 403, t.call("/api/SC/scdata/v1/issues/" + uid, auth=sam)[0])
        t.check(NAME + "Sam on the SCO REST API (complete workflow): refused", 403,
                t.call("/api/SC/scbi/v1/completeissueworkflow/" + uid, auth=sam, method="POST", body={"selectedOption": rec[0] if rec else "1"})[0])
        t.check(NAME + "Sam cannot start over or refresh: 403", (403, 403),
                (t.call("/api/holidayrush/morning/start-over", auth=sam, method="POST")[0], t.call("/api/holidayrush/morning/refresh", auth=sam, method="POST")[0]))
        t.check(NAME + "Decide without a login: 401", 401,
                t.call("/api/holidayrush/morning/decide", auth=False, method="POST", body={"issue": uid, "option": "1"})[0])

        # a choice that is not an option of the analysis is refused before SCO sees it; the issue still waits for Sam
        bad = {"Cancelled": "Cancelled", "9": "9", "empty": "", "300 characters": "1" * 300, "not a string": {"n": 1}}
        answers = {n: t.call("/api/holidayrush/morning/decide", auth=sam, method="POST", body={"issue": uid, "option": v}) for n, v in bad.items()}
        t.check_map(NAME + key + ": Decide with a choice that is not an option of the analysis: 400 from the app, not from SCO",
                    {n: (400, "badRequest" if n in ("empty", "not a string") else "notAnOption", False) for n in bad},
                    {n: (s, b.get("reason") if isinstance(b, dict) else None, isinstance(b, dict) and "sco" in b) for n, (s, b) in answers.items()})
        sco = sco_issue(t, uid)
        t.check(NAME + key + ": after the refused choices the issue still waits for Sam", (True, "workflow", None),
                (sco.get("status") in ("open", "workflow"), (sco.get("latestAnalysis") or {}).get("status"), (sco.get("latestAnalysis") or {}).get("actionTaken")))
        bad = {"65 characters": "A" * 65, "markup": "<b>x", "quote": "1' OR '1'='1", "unknown": "00000000-0000-0000-0000-000000000000"}
        t.check_map(NAME + "Decide and the issue route with an issue that is not a decision issue: 400, unknown 404",
                    {n: (404, 404) if n == "unknown" else (400, 400) for n in bad},
                    {n: (t.call("/api/holidayrush/morning/decide", auth=sam, method="POST", body={"issue": v, "option": "1"})[0],
                         t.call("/api/holidayrush/morning/issue/" + urllib.parse.quote(v, safe=""), auth=sam)[0]) for n, v in bad.items()})

        # Decide: the last button is Sam's; SCO takes about 5 s, the page does not wait for it
        before = decisions(t, sam)["strip"]
        option = rec[0] if rec else "1"
        done = {}
        first = threading.Thread(target=lambda: done.setdefault("answer", t.call("/api/holidayrush/morning/decide", auth=sam, method="POST",
                                                                                   body={"issue": uid, "option": option})))
        first.start()
        time.sleep(1.0)
        asked = time.time()
        mid = decisions(t, sam)
        list_s = time.time() - asked
        second = t.call("/api/holidayrush/morning/decide", auth=sam, method="POST", body={"issue": uid, "option": option})[0]
        first.join(30)
        status, answer = done.get("answer", (None, {}))
        row = {r["decision"]: r for r in mid["decisions"]}.get(key, {})
        strip = mid["strip"]
        t.check(NAME + key + ": 1 s into Decide the list answers at once, the row is deciding with the option, the strip counts it as decided",
                (True, "deciding", option, "sam", f["baskets"], f["baskets"], 1),
                (list_s < 1.0, row.get("state"), (row.get("deciding") or {}).get("option"), (row.get("deciding") or {}).get("user"),
                 before.get("withoutDecision", {}).get("baskets", 0) - strip.get("withoutDecision", {}).get("baskets", 0),
                 strip.get("decidedWaiting", {}).get("baskets", 0) - before.get("decidedWaiting", {}).get("baskets", 0),
                 strip.get("made", 0) - before.get("made", 0)))
        t.check(NAME + key + ": a second Decide of the same issue while SCO takes the first: 409", 409, second)
        t.check(NAME + key + ": Sam decides option " + option, 200, status)
        t.check(NAME + key + ": SCO confirms the choice within 8 s of Decide", True, isinstance(answer, dict) and 0 < answer.get("seconds", 99) <= 8)
        sco = sco_issue(t, uid)
        a = sco.get("latestAnalysis") or {}
        t.check(NAME + key + ": SCO issue closed by the workflow action, Sam as the resolution user",
                ("closed", "bpl", "sam", "completed", option),
                (sco.get("status"), sco.get("resolutionType"), sco.get("resolutionUser"), a.get("status"), a.get("actionTaken")))
        after = decisions(t, sam)
        strip = after["strip"]
        t.check(NAME + key + ": baskets without a decision fall by the decision's baskets, decided, waiting grow by them",
                (f["baskets"], f["baskets"], 1),
                (before.get("withoutDecision", {}).get("baskets", 0) - strip.get("withoutDecision", {}).get("baskets", 0),
                 strip.get("decidedWaiting", {}).get("baskets", 0) - before.get("decidedWaiting", {}).get("baskets", 0),
                 strip.get("made", 0) - before.get("made", 0)))
        row = {r["decision"]: r for r in after["decisions"]}.get(key, {})
        t.check(NAME + key + ": the row is decided by Sam", ("decided", option, "sam"),
                (row.get("state"), (row.get("decided") or {}).get("option"), (row.get("decided") or {}).get("user")))
        status, _ = t.call("/api/holidayrush/morning/decide", auth=sam, method="POST", body={"issue": uid, "option": option})
        t.check(NAME + key + ": a decided issue takes no second choice: 409", 409, status)
        status, again = t.call("/api/holidayrush/morning/refresh", method="POST")
        kpi = again.get("kpiIssues", {}) if isinstance(again, dict) else {}
        t.check(NAME + key + ": run after the decision: no new issue, the decided one stays closed", (0, [(uid, "closed")]),
                (kpi.get("newIssue"), [(x.get("uid"), x.get("status")) for x in kpi_issues(t) if x.get("impactedObjectId") == key]))

    # leave the decisions open, as after the install
    status, _ = t.call("/api/holidayrush/morning/start-over", method="POST")
    t.check(NAME + "start over at the end", 200, status)
