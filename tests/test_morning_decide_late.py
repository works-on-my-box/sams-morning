"""C11, a Decide SCO closes late and Decides that come together. SCO closes an issue about 5 s after Sam's choice; on a
machine with fewer cores, or with several Decides at once, later. A Decide waits for the close up to 25 s and answers 200
with Sam as the resolution user; after that it answers 202 deciding: the row stays deciding (no error) and the keeper of
the state decides it when SCO closes the issue (Sam as the resolution user, the strip counts it). The close is made late
here with POST /morning/close-delay (for the checks, superuser): the analysis process waits that long before it closes the
next decided issue. Four Decides of different issues at once: all taken, all decided. Starts and ends with Sam's start
over: every decision open.
"""
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_morning_numbers import page_login, sam_login  # noqa: E402
from test_morning_decisions import CONFIRM_LIMIT_S, decisions, sco_issue, start_over, wait_decided  # noqa: E402

NAME = "C11 a Decide SCO closes late: "
DECIDE = "/api/holidayrush/morning/decide"


def recommended(row):
    return next((o.get("option") for o in row.get("options", []) if o.get("recommended")), "1")


def run(t):
    sam = sam_login(t)
    # who decides and starts over on Sam's own page: Sam; with demo seats, the superuser in his place (page_login)
    page = page_login(t)
    n = len(decisions(t, page)["decisions"])
    status, _, took, d = start_over(t, page, n)
    t.check(NAME + "Sam's start over first: every decision open", (202, True), (status, took is not None))
    rows = d["decisions"]
    if len(rows) < 4:
        t.check(NAME + "four decisions to decide", True, False)
        return
    t.check(NAME + "the close delay is for the checks: Sam 403, a bad value 400",
            (403, 400, 400), (t.call("/api/holidayrush/morning/close-delay", auth=sam, method="POST", body={"seconds": 12})[0],
                              t.call("/api/holidayrush/morning/close-delay", method="POST", body={"seconds": 91})[0],
                              t.call("/api/holidayrush/morning/close-delay", method="POST", body={"seconds": "x"})[0]))

    # SCO closes 12 s after the choice (the old limit of the Decide was 10 s): the Decide waits and answers 200
    row = rows[0]
    status, _ = t.call("/api/holidayrush/morning/close-delay", method="POST", body={"seconds": 12})
    asked = time.time()
    status, answer = t.call(DECIDE, auth=page, method="POST", body={"issue": row["issue"], "option": recommended(row)})
    took = time.time() - asked
    answer = answer if isinstance(answer, dict) else {}
    listed = {r["decision"]: r for r in decisions(t, page)["decisions"]}.get(row["decision"], {})
    t.check(NAME + "SCO closes 12 s late: Decide answers 200 after more than 12 s, closed, Sam the resolution user, the row decided",
            (200, True, "closed", page[0], "decided", page[0], None),
            (status, took > 12, answer.get("status"), answer.get("resolutionUser"), listed.get("state"), (listed.get("decided") or {}).get("user"),
             listed.get("failed")))

    # SCO closes 28 s after the choice: the Decide answers 202 deciding at 25 s, the row stays deciding without an error,
    # a second Decide of the issue gets 409; the keeper decides it when SCO closes the issue
    row, before = rows[1], decisions(t, page)["strip"]
    status, _ = t.call("/api/holidayrush/morning/close-delay", method="POST", body={"seconds": 28})
    asked = time.time()
    status, answer = t.call(DECIDE, auth=page, method="POST", body={"issue": row["issue"], "option": recommended(row)})
    took = time.time() - asked
    answer = answer if isinstance(answer, dict) else {}
    mid = {r["decision"]: r for r in decisions(t, page)["decisions"]}.get(row["decision"], {})
    again = t.call(DECIDE, auth=page, method="POST", body={"issue": row["issue"], "option": recommended(row)})[0]
    issue_status, issue = t.call("/api/holidayrush/morning/issue/" + row["issue"], auth=page)
    t.check(NAME + "SCO closes 28 s late: Decide answers 202 deciding after 25 s; the row is deciding with the option, no error; a second Decide 409; the issue route shows the mark",
            (202, "deciding", True, "deciding", recommended(row), None, 409, 200, recommended(row)),
            (status, answer.get("state"), 25 <= took < 40, mid.get("state"), (mid.get("deciding") or {}).get("option"), mid.get("failed"), again,
             issue_status, ((issue if isinstance(issue, dict) else {}).get("deciding") or {}).get("option")))
    confirmed, done = wait_decided(t, page, [row["decision"]], asked)
    late = done.get(row["decision"], {})
    sco = sco_issue(t, row["issue"])
    strip = decisions(t, page)["strip"]
    t.check(NAME + "SCO closes 28 s late: the keeper decides the row, Sam the resolution user, closed by the workflow action, the strip counts it, no error",
            (True, "decided", recommended(row), page[0], ("closed", "bpl", page[0]), 1, None),
            (confirmed is not None and confirmed > 28, late.get("state"), (late.get("decided") or {}).get("option"), (late.get("decided") or {}).get("user"),
             (sco.get("status"), sco.get("resolutionType"), sco.get("resolutionUser")), strip.get("made", 0) - before.get("made", 0), late.get("failed")))
    t.timing(NAME + "SCO closes 28 s late: the row decided after the close (seconds from Decide)", confirmed, 40)

    # four Decides of different issues at once: all taken (200, or 202 when SCO closes later than 25 s), all decided by sam
    status, _, took, d = start_over(t, page, n)
    four = d["decisions"][:4]
    done = {}
    go = [threading.Thread(target=lambda r=r: done.setdefault(r["decision"], t.call(DECIDE, auth=page, method="POST",
                                                                                     body={"issue": r["issue"], "option": recommended(r)}))) for r in four]
    asked = time.time()
    for g in go:
        g.start()
    for g in go:
        g.join(CONFIRM_LIMIT_S)
    all_s, got = wait_decided(t, page, [r["decision"] for r in four], asked)
    t.check(NAME + "four Decides of different issues at once: all taken (200 or 202), all decided by sam, no error",
            ([True] * 4, [("decided", page[0], None)] * 4),
            ([done.get(r["decision"], (None,))[0] in (200, 202) for r in four],
             [(got.get(r["decision"], {}).get("state"), (got.get(r["decision"], {}).get("decided") or {}).get("user"), got.get(r["decision"], {}).get("failed"))
              for r in four]))
    t.timing(NAME + "four Decides of different issues at once: all confirmed", all_s, 20)

    # leave the decisions open, as after the install
    status, _, took, d = start_over(t, page, n)
    t.check(NAME + "Sam's start over at the end: ready, every decision open", (202, True, 0), (status, took is not None, d.get("strip", {}).get("made")))
