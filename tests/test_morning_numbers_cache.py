"""C8, the count of GET /api/holidayrush/morning/numbers under many visitors: the answer of each set of rules and asOf is
kept until the data is loaded again, so a second request with the same parameters reads it (under 50 ms); one count runs
at a time, and a request for another count waits for it up to 5 s, then gets 429. The check of the 429 holds the lock of
the counts with POST /morning/count-hold (for the checks, superuser), so it does not depend on how fast the machine
counts. A date outside 2000-2100 is a bad parameter (400), on /lots/next too, and so is a detail other than 0, 1 or 2.
"""
import os
import random
import sys
import threading
import time
from datetime import date, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_morning_numbers import sam_login  # noqa: E402

NAME = "C8 numbers: "
URL = "/api/holidayrush/morning/numbers?asOf={}&delay={}&partial={}&netting={}&detail={}"
HOLD = "/api/holidayrush/morning/count-hold"


def timed(t, path, **kw):
    started = time.time()
    status, body = t.call(path, **kw)
    return status, body, time.time() - started


def fresh(t, rng):
    """A set of parameters the checks before have most likely not asked for (a day within a year of asOf, random rules)."""
    day = date.fromisoformat(t.as_of) + timedelta(days=rng.randint(-365, 365))
    return URL.format(day.isoformat(), rng.choice(["normal", "cautious"]), rng.choice([0, 1]), rng.choice(["consume", "add"]), rng.choice([0, 1, 2]))


def at_once(calls):
    """Runs the calls (functions) at the same time; their answers in the same order."""
    answers = {}
    threads = [threading.Thread(target=lambda k=k, c=c: answers.__setitem__(k, c())) for k, c in enumerate(calls)]
    for th in threads:
        th.start()
    for th in threads:
        th.join(120)
    return [answers.get(k, (None, None, None)) for k in range(len(calls))]


def run(t):
    rng = random.Random(time.time())
    # the same parameters twice: the second answer is the kept one
    path = fresh(t, rng)
    first_status, first, first_s = timed(t, path)
    second_status, second, second_s = timed(t, path)
    t.check(NAME + "the same parameters twice: the same answer, the second one kept (under 50 ms; the first {:.2f} s, the second {:.3f} s)".format(first_s, second_s),
            (200, 200, True, True), (first_status, second_status, first == second, second_s < 0.05))

    # while a count holds the lock for 8 s: two new counts sent 0.5 s later wait 5 s and get 429 busy; the kept answer
    # comes at once
    hold = {}
    holder = threading.Thread(target=lambda: hold.__setitem__("r", timed(t, HOLD, method="POST", body={"seconds": 8})))
    holder.start()
    time.sleep(0.5)
    a, b, kept = at_once([lambda: timed(t, fresh(t, rng)), lambda: timed(t, fresh(t, rng)), lambda: timed(t, path)])
    holder.join(60)
    held = hold.get("r", (None, None, None))
    t.check(NAME + "while a count runs (held 8 s): two new counts at once wait 5 s and get 429 busy ({:.1f} s, {:.1f} s); the kept answer at once ({:.3f} s)".format(
                a[2] or 0, b[2] or 0, kept[2] or 0),
            (200, (429, "busy", True), (429, "busy", True), (200, True, True)),
            (held[0], (a[0], (a[1] or {}).get("reason") if isinstance(a[1], dict) else None, 4.5 <= (a[2] or 0) <= 7),
             (b[0], (b[1] or {}).get("reason") if isinstance(b[1], dict) else None, 4.5 <= (b[2] or 0) <= 7),
             (kept[0], kept[1] == first, (kept[2] or 9) < 1)))

    # many counts with new parameters at once: each 200 or 429, and a 429 only after a wait of 5 s (how many there are
    # depends on how fast the machine counts)
    n = 20
    got = at_once([lambda: timed(t, fresh(t, rng)) for _ in range(n)])
    busy = [(b.get("reason") if isinstance(b, dict) else None, w) for s, b, w in got if s == 429]
    t.check(NAME + "{} counts with new parameters at once: each 200 or 429, a 429 busy only after 5 s ({} of {})".format(n, len(busy), n),
            (True, True, True),
            (all(s in (200, 429) for s, _, _ in got), any(s == 200 for s, _, _ in got), all(reason == "busy" and w >= 4.5 for reason, w in busy)))

    # holding the count is for the checks: Sam 403, seconds outside 1-10 400
    sam = sam_login(t)
    t.check(NAME + "count-hold is for the checks: Sam 403; seconds 0, 11, x: 400", [403, 400, 400, 400],
            [t.call(HOLD, auth=sam, method="POST", body={"seconds": 1})[0]] + [t.call(HOLD, method="POST", body={"seconds": s})[0] for s in (0, 11, "x")])

    # a date outside 2000-2100, or a detail other than 0, 1 or 2: 400
    bad = {"numbers asOf 9999-12-31": URL.format("9999-12-31", "cautious", 1, "consume", 0), "numbers asOf 1999-12-31": URL.format("1999-12-31", "cautious", 1, "consume", 0),
           "numbers detail 3": URL.format(t.as_of, "cautious", 1, "consume", 3),
           "lots/next asOf 9999-12-31, minDays 9999": "/api/holidayrush/lots/next?item=PART003&asOf=9999-12-31&minDays=9999"}
    t.check_map(NAME + "a date outside 2000-2100 or another detail: 400", {k: 400 for k in bad}, {k: t.call(p)[0] for k, p in bad.items()})
