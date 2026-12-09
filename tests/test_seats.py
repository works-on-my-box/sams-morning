"""C6, demo seats: with DEMO_SLOTS above 0 (the open demo) each visitor of Sam's page takes a seat of his own
(POST /morning/seat, a cookie): a copy of Sam's open decisions as SCO issues with the same analyses and a rule of its
own. Two seats decide differently and each keeps its own numbers; an issue of another seat or of Sam's own page is
refused; Start over on one seat leaves the other as it was; with every seat taken a new visitor gets the seat of a
visitor gone for more than 10 minutes (started over first) or a read-only page. Without a seat cookie Sam's own page is
read only (Decide, the rule, Start over: 403 seatRequired), except for the superuser. Start over on a seat with nothing
of the visitor's own keeps him on it; one address (CF-Connecting-IP) holds up to 4 seats; a seat whose visitor sent no
request with its cookie goes to the next visitor after 20 s. Without seats (DEMO_SLOTS 0, the
default) the seat answer is "shared" and a seat cookie changes no answer. With seats, the run frees them at the start and
at the end (superuser) and waits until they are ready.
"""
import base64
import json
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_morning_numbers import sam_login  # noqa: E402

APP = os.environ.get("APP_URL", "http://webgateway")
API = "/api/holidayrush"
COOKIE = "HolidayRushSeat"
NAME = "C6 seats: "


class Visitor:
    """A browser of Sam's page: his login and the cookie of his seat."""

    def __init__(self, login, cookie=None, ip=None):
        self.auth = "Basic " + base64.b64encode(":".join(login).encode()).decode() if login else None
        self.cookie = cookie
        self.set_cookie = None
        # the visitor's address as the demo's proxy passes it on (CF-Connecting-IP), or none (a local install)
        self.ip = ip

    def call(self, path, method="GET", body=None):
        headers = {}
        if self.auth:
            headers["Authorization"] = self.auth
        if self.ip:
            headers["CF-Connecting-IP"] = self.ip
        if self.cookie:
            headers["Cookie"] = COOKIE + "=" + self.cookie
        data = None
        if body is not None:
            data, headers["Content-Type"] = json.dumps(body).encode(), "application/json"
        req = urllib.request.Request(APP + API + path, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                status, raw, cookies = r.status, r.read(), r.headers.get_all("Set-Cookie") or []
        except urllib.error.HTTPError as e:
            status, raw, cookies = e.code, e.read(), e.headers.get_all("Set-Cookie") or []
        self.set_cookie = next((c for c in cookies if c.startswith(COOKIE + "=")), None)
        if self.set_cookie:
            value = self.set_cookie.split(";", 1)[0].split("=", 1)[1]
            self.cookie = value or None
        try:
            return status, json.loads(raw)
        except ValueError:
            return status, raw.decode(errors="replace")

    def take(self):
        return self.call("/morning/seat", "POST")

    def decisions(self):
        return self.call("/morning/decisions")[1]


def seats(t):
    return t.call(API + "/morning/seats")[1]


def wait_ready(t, timeout=360):
    """Waits until every seat is ready and none waits for the keeper; seconds waited, or None."""
    start = time.time()
    while time.time() - start < timeout:
        s = seats(t)
        if s["list"] and all(x["state"] == "ready" and not x["queued"] for x in s["list"]):
            return round(time.time() - start, 1)
        time.sleep(1)
    return None


def wait_seat(visitor, timeout=60):
    start = time.time()
    while time.time() - start < timeout:
        d = visitor.decisions()
        if d.get("state") == "ready" and d["decisions"] and all((r.get("analysis") or {}).get("status") == "workflow" for r in d["decisions"]):
            return d
        time.sleep(0.5)
    return visitor.decisions()


def options(row):
    return [(o["option"], o["name"], json.dumps(o.get("effect"), sort_keys=True)) for o in row["options"]]


def shared(t, sam, status, answer, v):
    """No seats: the seat answer is "shared", no cookie is set, and a seat cookie changes no answer."""
    t.check(NAME + "no seats (DEMO_SLOTS 0): POST /morning/seat answers shared and sets no cookie", (200, {"mode": "shared"}, None),
            (status, answer, v.set_cookie))
    plain, marked = Visitor(sam), Visitor(sam, "0123456789abcdef0123456789abcdef")

    def strip(d):
        return {k: v for k, v in d.items() if k != "lastActionSecondsAgo"}
    t.check(NAME + "no seats: a seat cookie changes no answer of the list", strip(plain.decisions()), strip(marked.decisions()))
    top = plain.decisions()["decisions"][0]
    for path, body in (("/morning/decide", {"issue": top["issue"], "option": "9"}), ("/morning/issue/" + top["issue"], None),
                       ("/morning/rules", {"priority": "fast"})):
        method = "GET" if body is None else "POST"
        t.check(NAME + "no seats: a seat cookie changes no answer of " + path.split("/")[2], plain.call(path, method, body), marked.call(path, method, body))
    t.check(NAME + "no seats: GET /morning/seats lists none (superuser)", {"seats": 0, "list": []}, seats(t))


def run(t):
    sam = sam_login(t)
    a = Visitor(sam)
    status, answer = a.take()
    if answer.get("mode") == "shared":
        return shared(t, sam, status, answer, a)

    # the seats free and ready (superuser); Sam cannot see or manage them
    t.check(NAME + "free every seat (superuser)", 200, t.call(API + "/morning/seats", method="POST", body={"action": "free"})[0])
    waited = wait_ready(t)
    count = seats(t)["seats"]
    t.check(NAME + "every seat ready (waited {} s)".format(waited), True, waited is not None)
    t.check(NAME + "Sam cannot list or manage the seats: 403", [403, 403],
            [Visitor(sam).call("/morning/seats")[0], Visitor(sam).call("/morning/seats", "POST", {"action": "free"})[0]])

    # without a seat Sam's own page is read only: Decide, the rule and Start over get 403 seatRequired and change nothing;
    # the superuser (HolidayRush_Run: the install and the checks) still changes it
    plain, base = Visitor(sam), Visitor(sam).decisions()
    row0 = base["decisions"][0]
    rec0 = next(o for o in row0["options"] if o["recommended"])["option"]
    refused = [plain.call("/morning/decide", "POST", {"issue": row0["issue"], "option": rec0}), plain.call("/morning/rules", "POST", {"priority": "cheapest"}),
               plain.call("/morning/start-over", "POST")]
    after = Visitor(sam).decisions()
    t.check(NAME + "without a seat cookie Decide, the rule and Start over: 403 seatRequired, Sam's own page as it was",
            [(403, "seatRequired")] * 3 + [(row0["state"], base["priority"], base["state"], base["strip"]["made"])],
            [(s, b.get("reason") if isinstance(b, dict) else None) for s, b in refused]
            + [(after["decisions"][0]["state"], after["priority"], after["state"], after["strip"]["made"])])
    su = [t.call(API + "/morning/decide", method="POST", body={"issue": row0["issue"], "option": "9"}),
          t.call(API + "/morning/rules", method="POST", body={"priority": base["priority"]}), t.call(API + "/morning/start-over", method="POST")]
    t.check(NAME + "without a seat cookie the superuser changes Sam's own page: Decide checked (400 notAnOption), the rule 200, Start over 202",
            [(400, "notAnOption"), 200, 202], [(su[0][0], su[0][1].get("reason") if isinstance(su[0][1], dict) else None), su[1][0], su[2][0]])
    started = time.time()
    while Visitor(sam).decisions().get("state") != "ready" and time.time() - started < 90:
        time.sleep(0.5)

    # two visitors, two seats; the mark is a random cookie of 32 hexadecimal digits, HttpOnly, SameSite=Strict
    a, b = Visitor(sam), Visitor(sam)
    sa, sb = a.take()[1], b.take()[1]
    t.check(NAME + "two visitors get two seats, ready", [("seat", "ready"), ("seat", "ready"), True],
            [(sa["mode"], sa["state"]), (sb["mode"], sb["state"]), sa["seat"] != sb["seat"]])
    flags = [p.strip().lower() for p in (a.set_cookie or "").split(";")[1:]]
    t.check(NAME + "the seat cookie: 32 hexadecimal digits, HttpOnly, SameSite=Strict, Path=/api/holidayrush/",
            [True, True, True, True], [bool(re.fullmatch(r"[0-9a-f]{32}", a.cookie or "")), "httponly" in flags, "samesite=strict" in flags,
                                       "path=/api/holidayrush/" in flags])
    t.check(NAME + "the same cookie keeps the same seat", sa["seat"], a.take()[1]["seat"])

    # each seat: Sam's decisions in the same order, its own SCO issues, the same analyses (counted once for all seats)
    da, db, base = a.decisions(), b.decisions(), Visitor(sam).decisions()
    t.check(NAME + "a seat lists Sam's decisions in his order, all open", [[r["decision"] for r in base["decisions"]], ["open"] * len(base["decisions"])],
            [[r["decision"] for r in da["decisions"]], [r["state"] for r in da["decisions"]]])
    ia, ib, i0 = ({r["issue"] for r in d["decisions"]} for d in (da, db, base))
    t.check(NAME + "each seat has issues of its own", (len(ia), True, True), (len(base["decisions"]), not (ia & ib), not (ia & i0)))
    t.check(NAME + "a seat's analyses are Sam's: the same options and effects", [options(r) for r in base["decisions"]], [options(r) for r in da["decisions"]])
    t.check(NAME + "the seat in the list: number and count", (sa["seat"], count), (da.get("seat"), da.get("seats")))
    top = da["decisions"][0]
    status, issue = a.call("/morning/issue/" + top["issue"])
    t.check(NAME + "Issue in SCO of a seat: SCO's issue, trigger BPL, the seat as trigger object, the decision as impacted object",
            (200, "BPL", "MorningDecisions seat {}".format(sa["seat"]), top["decision"]),
            (status, issue.get("triggerType"), issue.get("triggerObjectId"), issue.get("impactedObjectId")))

    # two seats decide the same decision differently, at the same time: each keeps its own choice and numbers
    rec = next(o for o in top["options"] if o["recommended"])
    other = next(o for o in top["options"] if not o["recommended"])
    top_b = next(r for r in db["decisions"] if r["decision"] == top["decision"])
    answers = {}
    threads = [threading.Thread(target=lambda k, v, i, o: answers.__setitem__(k, v.call("/morning/decide", "POST", {"issue": i, "option": o})),
                                args=(k, v, i, o)) for k, v, i, o in (("a", a, top["issue"], rec["option"]), ("b", b, top_b["issue"], other["option"]))]
    for th in threads:
        th.start()
    for th in threads:
        th.join()
    # 200 once SCO has closed the issue; 202 when SCO closes it later than 25 s, then the keeper decides the row
    started = time.time()
    while time.time() - started < 90:
        da, db = a.decisions(), b.decisions()
        if all(next(r for r in d["decisions"] if r["decision"] == top["decision"])["state"] == "decided" for d in (da, db)):
            break
        time.sleep(0.5)
    t.check(NAME + "two seats decide one decision at the same time: both taken (200 or 202), both decided by sam",
            [(True, "decided", "sam"), (True, "decided", "sam")],
            [(answers[k][0] in (200, 202),) + (lambda r: (r["state"], (r.get("decided") or {}).get("user")))(next(r for r in d["decisions"] if r["decision"] == top["decision"]))
             for k, d in (("a", da), ("b", db))])
    da, db, base = a.decisions(), b.decisions(), Visitor(sam).decisions()
    row = {k: next(r for r in d["decisions"] if r["decision"] == top["decision"]) for k, d in (("a", da), ("b", db), ("sam", base))}
    t.check(NAME + "each seat shows its own choice, Sam's page none", [("decided", rec["option"]), ("decided", other["option"]), "open"],
            [(row["a"]["state"], row["a"]["decided"]["option"]), (row["b"]["state"], row["b"]["decided"]["option"]), row["sam"]["state"]])
    closes = {o["option"]: (o.get("effect") or {}).get("closes", 0) for o in top["options"]}
    t.check(NAME + "each seat's strip counts its own choice; Sam's strip nothing",
            [(1, closes[rec["option"]]), (1, closes[other["option"]]), 0],
            [(da["strip"]["made"], da["strip"]["decidedWaiting"]["coveredToday"]), (db["strip"]["made"], db["strip"]["decidedWaiting"]["coveredToday"]),
             base["strip"]["made"]])

    # another seat's issue, or Sam's own: refused
    second_b = db["decisions"][1]
    t.check(NAME + "another seat's issue: Decide 403 otherSeat, Issue in SCO 403; Sam's own issue: 403; no issue: 404",
            [(403, "otherSeat"), 403, (403, "otherSeat"), 404],
            [(lambda r: (r[0], r[1].get("reason")))(a.call("/morning/decide", "POST", {"issue": second_b["issue"], "option": "1"})),
             a.call("/morning/issue/" + second_b["issue"])[0],
             (lambda r: (r[0], r[1].get("reason")))(a.call("/morning/decide", "POST", {"issue": base["decisions"][1]["issue"], "option": "1"})),
             a.call("/morning/decide", "POST", {"issue": "00000000-0000-0000-0000-000000000000", "option": "1"})[0]])
    t.check(NAME + "after the refusals the other seat's row still waits", "open",
            next(r for r in b.decisions()["decisions"] if r["decision"] == second_b["decision"])["state"])

    # the rule is the seat's own
    a.call("/morning/rules", "POST", {"priority": "cheapest"})
    t.check(NAME + "the rule of one seat leaves the other seat and Sam's page as they were", ["cheapest", "customer first", "customer first"],
            [a.decisions()["priority"], b.decisions()["priority"], Visitor(sam).decisions()["priority"]])

    # Start over on seat A: A moves to a free seat that is ready (or waits for his own); B keeps what it decided
    old = Visitor(sam, a.cookie)
    status, answer = a.call("/morning/start-over", "POST")
    moved = status == 200
    t.check(NAME + "Start over: another seat that is ready at once (200), or the visitor's own seat starts over (202)",
            True, (status, answer.get("state")) in ((200, "ready"), (202, "resetting")))
    da = wait_seat(a)
    t.check(NAME + "after Start over: nothing decided, the rule back to customer first", (0, "customer first", "ready"),
            (da["strip"]["made"], da["priority"], da["state"]))
    db = b.decisions()
    t.check(NAME + "Start over on one seat leaves the other seat as it was", ("decided", other["option"], "customer first"),
            (lambda r: (r["state"], r["decided"]["option"], db["priority"]))(next(r for r in db["decisions"] if r["decision"] == top["decision"])))
    if moved:
        t.check(NAME + "the cookie of the seat left behind no longer holds it: 409 seatLost", (409, "seatLost"),
                (lambda r: (r[0], r[1].get("reason")))(old.call("/morning/decisions")))

    # every seat taken: the next visitor reads only; a visitor gone for more than 10 minutes leaves his seat to a new one
    others, mode = [], None
    for _ in range(count + 2):
        v = Visitor(sam)
        mode = v.take()[1]
        if mode["mode"] != "seat":
            break
        others.append(v)
    taken = {a.take()[1]["seat"], b.take()[1]["seat"]} | {v.take()[1]["seat"] for v in others}
    t.check(NAME + "{} visitors hold the {} seats; the next one reads only, without a cookie".format(len(taken), count),
            (count, "readOnly", None), (len(taken), mode["mode"], v.cookie))
    gone = sb["seat"]
    t.call(API + "/morning/seats", method="POST", body={"action": "idle", "seat": gone, "minutes": 11})
    late = Visitor(sam)
    got = late.take()[1]
    t.check(NAME + "with every seat taken, the seat of a visitor gone for 11 minutes goes to the new one, started over first (it had a decision)",
            ("seat", gone, "resetting"), (got["mode"], got.get("seat"), got.get("state")))
    dl = wait_seat(late)
    t.check(NAME + "the new visitor's seat: nothing decided", (0, "ready"), (dl["strip"]["made"], dl["state"]))
    t.check(NAME + "the gone visitor's cookie no longer holds the seat: 409 seatLost", (409, "seatLost"),
            (lambda r: (r[0], r[1].get("reason")))(b.call("/morning/decisions")))

    # Start over on a seat with nothing of the visitor's own (no decision, the rule as it was; a Decide refused as not an
    # option changes nothing): he stays, nothing is queued
    t.call(API + "/morning/seats", method="POST", body={"action": "free"})
    wait_ready(t)
    clean = Visitor(sam)
    got = clean.take()[1]
    top_c = clean.decisions()["decisions"][0]
    refused = clean.call("/morning/decide", "POST", {"issue": top_c["issue"], "option": "9"})
    status, answer = clean.call("/morning/start-over", "POST")
    row = next((x for x in seats(t)["list"] if x["seat"] == got.get("seat")), {})
    t.check(NAME + "Start over on a seat with no decision or rule of the visitor's (a Decide refused as not an option before it): 200, he stays on it, it is not started over",
            ((400, "notAnOption"), 200, "ready", got.get("seat"), "ready", False),
            ((refused[0], refused[1].get("reason") if isinstance(refused[1], dict) else None), status, answer.get("state"), answer.get("seat"), row.get("state"), row.get("queued")))

    # one address of the visitors (CF-Connecting-IP, set by the demo's proxy) holds up to 4 seats; another address and a
    # request without the header (a local install, the demo's own watch) get theirs
    same = [Visitor(sam, ip="203.0.113.7") for _ in range(5)]
    modes = [v.take()[1].get("mode") for v in same]
    t.check(NAME + "one address holds up to 4 seats: the fifth visitor from it reads only; another address and a request without the header get a seat",
            (["seat"] * 4 + ["readOnly"], "seat", "seat"),
            (modes, Visitor(sam, ip="198.51.100.9").take()[1].get("mode"), Visitor(sam).take()[1].get("mode")))

    # every seat taken: a seat whose visitor has sent no request with its cookie since he got it goes to the next visitor
    # 20 s later; a seat in use, only after 10 minutes
    t.call(API + "/morning/seats", method="POST", body={"action": "free"})
    wait_ready(t)
    holders = [Visitor(sam) for _ in range(count)]
    taken = [v.take()[1].get("seat") for v in holders]
    for v in holders[1:]:
        v.decisions()
    newcomer = Visitor(sam)
    first = newcomer.take()[1].get("mode")
    for n in taken[:2]:
        t.call(API + "/morning/seats", method="POST", body={"action": "idle", "seat": n, "minutes": 1})
    then = newcomer.take()[1]
    t.check(NAME + "every seat taken: the next visitor reads only; a minute later he gets the seat whose visitor sent no request with its cookie, not one in use",
            ("readOnly", "seat", taken[0], (409, "seatLost")),
            (first, then.get("mode"), then.get("seat"), (lambda r: (r[0], r[1].get("reason") if isinstance(r[1], dict) else None))(holders[0].call("/morning/decisions"))))

    # the seats free and ready again for the next checks
    t.call(API + "/morning/seats", method="POST", body={"action": "free"})
    t.check(NAME + "at the end every seat is ready again", True, wait_ready(t) is not None)
