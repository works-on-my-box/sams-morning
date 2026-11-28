"""Task 3, Humidity Alerts: the feed in the SCO production loads the saved Open-Meteo answer
(?replay=sample, moved to today), the KPI WarehouseDampHours counts the forecast hours at 90% or more,
and the SCO KPI issue step keeps exactly one open issue for each very damp day of the warehouse.
The expected numbers come from data/weather/open-meteo-sample.json, moved to today the same way.
The live Open-Meteo run is tried once; without network it is reported as skipped, not as a failure."""
import datetime
import json
import os
from collections import Counter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SAMPLE = os.path.join(ROOT, "data", "weather", "open-meteo-sample.json")
LOCATION = "LOC-WARE-001"
KPI = "WarehouseDampHours"
THRESHOLD = 90
RUN = "/api/holidayrush/humidity/run"


def damp_hours_by_day():
    """Forecast hours at THRESHOLD% or more per local day, from the sample moved to today (as the feed does)."""
    with open(SAMPLE) as f:
        data = json.load(f)
    now = datetime.datetime.utcnow() + datetime.timedelta(seconds=data.get("utc_offset_seconds", 0))
    now_local = now.strftime("%Y-%m-%dT%H:00")
    times = data["hourly"]["time"]
    shift = now.date() - (datetime.date.fromisoformat(times[0][:10]) + datetime.timedelta(days=1))
    days = Counter()
    for t, rh in zip(times, data["hourly"]["relative_humidity_2m"]):
        t = (datetime.datetime.fromisoformat(t) + shift).strftime("%Y-%m-%dT%H:%M")
        if rh is not None and t > now_local and rh >= THRESHOLD:
            days[t[:10]] += 1
    return dict(days)


def run_sample(t):
    # a run that crosses the hour sees other forecast hours than the expectation: repeat it
    for _ in range(3):
        before = damp_hours_by_day()
        status, body = t.call(RUN + "?replay=sample", method="POST")
        if damp_hours_by_day() == before:
            break
    return status, body, before


def open_issues(t):
    status, issues = t.call("/api/SC/scdata/v1/issues?triggerObjectId={}&status=open".format(KPI))
    return issues if status == 200 else []


def day_uid(day):
    return "HUMIDITY-{}-{}".format(LOCATION, day)


def run(t):
    # live Open-Meteo, one request
    status, body = t.call(RUN, method="POST")
    result = body.get("result", "") if isinstance(body, dict) else str(body)
    if status == 200 and result.startswith("failed") and any(s in result for s in ("URLError", "timed out", "TimeoutError")):
        print("skipped: task 3: live Open-Meteo run (no network)")
    else:
        t.check("task 3: live Open-Meteo run answers without an error",
                (200, True), (status, "readings from open-meteo" in result and not result.startswith("failed")))

    status, body, expected = run_sample(t)
    t.check("task 3: sample run answers without an error", (200, False), (status, str(body.get("result", "failed")).startswith("failed")))
    t.check("task 3: KPI {} = forecast hours at {}%+ in the sample moved to today".format(KPI, THRESHOLD),
            sum(expected.values()), t.get("/api/SC/scbi/v1/kpi/values/" + KPI)["values"][0]["value"])
    by_day = t.get("/api/SC/scbi/v1/kpi/values/{}?expandDimension=day".format(KPI))["values"]
    label = lambda d: "{:%b} {} {}".format(d, d.day, d.year)
    t.check_map("task 3: KPI by day",
                {label(datetime.date.fromisoformat(d)): h for d, h in expected.items()},
                {v["label"]: v["value"] for v in by_day if v["value"]})

    issues = open_issues(t)
    t.check_map("task 3: one open issue for each very damp day, raised by the KPI",
                {day_uid(d): 1 for d in expected}, Counter(i.get("impactedObjectId") for i in issues))
    got = {}
    for i in issues:
        _, day = t.call("/api/SC/scdata/v1/humiditydays/" + i.get("impactedObjectId", ""))
        got[i.get("impactedObjectId")] = (i.get("issueCategory"), i.get("impactedObjectType"), len(i.get("description", "")) <= 128,
                                          day.get("locationId") if isinstance(day, dict) else None,
                                          day.get("veryDampHours") if isinstance(day, dict) else None)
    t.check_map("task 3: issue category Humidity, impacted day of {}, description of 128 characters at most".format(LOCATION),
                {day_uid(d): ("Humidity", "HumidityDay", True, LOCATION, h) for d, h in expected.items()}, got)
    service = body.get("service", {}) if isinstance(body, dict) else {}
    t.check("task 3: feed host HolidayRush.Humidity.Service runs in the SCO production",
            (1, 1, "OK"), (service.get("productionRunning"), service.get("enabled"), service.get("status")))

    first = {i.get("impactedObjectId"): i.get("uid") for i in issues}
    status, body, expected = run_sample(t)
    issues = open_issues(t)
    t.check_map("task 3: repeated run: still one open issue for each very damp day",
                {day_uid(d): 1 for d in expected}, Counter(i.get("impactedObjectId") for i in issues))
    again = {i.get("impactedObjectId"): i.get("uid") for i in issues}
    both = set(first) & set(again)  # the same days unless the hour turned between the runs
    t.check_map("task 3: repeated run keeps the issue of each day", {d: first[d] for d in both}, {d: again[d] for d in both})
