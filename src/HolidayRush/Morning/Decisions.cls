/// Sam's morning decisions as SCO issues. Refresh writes each decision the usable stock count finds into the SCO data
/// model object MorningDecision, rebuilds its cube and runs the SCO KPI issue step for the KPI MorningDecisions: SCO
/// opens one issue for each decision, and SCO's issue analysis runs the KPI's analysis service, the business process
/// HolidayRush.Morning.DecisionAnalysis, which puts the options with their effects into the issue analysis and waits
/// for Sam's choice through SCO workflow. Decide sends Sam's choice to SCO (the same call as
/// POST /api/SC/scbi/v1/completeissueworkflow); the process then closes the issue, and Decide writes Sam as its
/// resolution user (SCO workflow does not record who completed the task). Every SCO call goes through the named calls
/// of HolidayRush.Morning.ScoCalls.
/// Decision type 1, order now: a component the plan runs out of.
Class HolidayRush.Morning.Decisions
{

Parameter KPI = "MorningDecisions";

/// The business process of the issue analysis (the KPI's analysisService) and its item in the SCO production.
Parameter PROCESS = "HolidayRush.Morning.DecisionAnalysis";

/// The SCO workflow role whose task Sam completes (an EnsLib.Workflow.Operation item of the same name).
Parameter WORKFLOWROLE = "HolidayRush.Decisions";

/// Days of the week an order placed today protects, from its arrival.
Parameter WINDOWDAYS = 7;

/// CrunchCo rule "priority": customer first (default) or cheapest; it picks the recommended option of each decision
/// from the choices its analysis holds for both values (recommendedBy), so a change needs no new analysis.
ClassMethod Priority() As %String
{
    quit $get(^HolidayRush("rules", "priority"), "customer first")
}

/// Sets the rule "priority" for Sam's page: customer first or cheapest, anything else 400. SCO is not called and no
/// analysis runs again: the list marks the option the analysis holds for the value. Needs the resource
/// HolidayRush_Decide. Returns [HTTP code, answer].
ClassMethod SetPriority(value As %String) As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Decide", "USE") quit [403, {"error": "Setting the rules needs the resource HolidayRush_Decide"}]
    if $isobject(value) || '$listfind($lb("customer first", "cheapest"), value) quit [400, {"reason": "badRequest", "error": "priority is customer first or cheapest"}]
    set ^HolidayRush("rules", "priority") = value
    quit [200, {"priority": (value)}]
}

/// Finds the decisions on the count and runs the SCO KPI issue step: an issue for each new decision, the issue of a
/// decision that is gone closed by SCO as no longer valid. An open issue without an analysis gets one.
/// Returns {decisions, kpiIssues, analyses}.
ClassMethod Refresh() As %DynamicObject
{
    set count = {}.%FromJSON(##class(HolidayRush.Morning.UsableStock).Count())
    // the records are written by this code only (embedded SQL): Sam himself has no SQL writes
    set keys = "", error = ""
    set iter = count.findings.%GetIterator()
    while iter.%GetNext(, .f) {
        // type 1 with baskets at stake; a component below its threshold that the plan still covers is only watched
        continue:(f.type '= 1)||(f.baskets <= 0)
        set uid = f.key, type = f.type, object = f.object, id = f.id, label = f.id_" "_f.name, baskets = f.baskets, deadline = $zdateh(f.deadline, 3)
        &sql(INSERT OR UPDATE INTO SC_Data.MorningDecision (uid, decisionType, objectType, objectId, label, baskets, basis, deadline, state)
            VALUES (:uid, :type, :object, :id, :label, :baskets, 'plan', :deadline, 'decide'))
        if SQLCODE < 0 set error = "MorningDecision "_uid_": SQLCODE "_SQLCODE_" "_$get(%msg) quit
        set keys = keys_$lb(f.key)
    }
    if error '= "" quit {"error": (error)}
    &sql(DECLARE gone CURSOR FOR SELECT uid INTO :uid FROM SC_Data.MorningDecision WHERE state = 'decide')
    &sql(OPEN gone)
    set old = ""
    for {
        &sql(FETCH gone)
        quit:SQLCODE
        if '$listfind(keys, uid) set old = old_$lb(uid)
    }
    &sql(CLOSE gone)
    for i = 1:1:$listlength(old) {
        set uid = $list(old, i)
        &sql(UPDATE SC_Data.MorningDecision SET state = 'gone' WHERE uid = :uid)
    }
    set sc = ##class(HolidayRush.Morning.ScoCalls).BuildCube()
    if $$$ISERR(sc) quit {"error": ("cube MorningDecisionCube: "_$system.Status.GetErrorText(sc))}
    // the SCO KPI issue step, the same code as POST /api/SC/scbi/v1/kpiissues (SCO also runs it every minute)
    set update = ##class(HolidayRush.Morning.ScoCalls).KpiStep()
    set out = {"decisions": ($listlength(keys)), "kpiIssues": (update), "analyses": []}
    // the issue analysis: SCO's own task (every minute) runs the KPI's analysis service for the issues it opens itself;
    // an issue opened here, or one whose analysis failed, gets one now (the analysis process writes the text of the
    // issue: Refresh does not save issues, so it cannot undo what the process saved)
    set kpi = ..#KPI
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = ? AND status <> 'closed'", kpi)
    while rs.%Next() {
        // the status of its analysis as SCO answers for the issue (not read from SCO's internal tables)
        set status = ..AnalysisStatus(##class(HolidayRush.Morning.ScoCalls).Issue(rs.uid))
        if (status = "") || (status = "failed") {
            set result = ##class(HolidayRush.Morning.ScoCalls).RunAnalysis(rs.uid)
            do out.analyses.%Push({"issue": (rs.uid), "run": (result)})
        }
    }
    quit out
}

/// Waits until every open issue of the KPI has its analysis waiting for Sam (status workflow); returns the seconds
/// waited, or -1 after <var>timeout</var> seconds.
ClassMethod WaitForAnalyses(timeout As %Numeric = 20) As %Numeric
{
    set start = $zh, kpi = ..#KPI
    for {
        set waiting = 0
        set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = ? AND status <> 'closed'", kpi)
        while rs.%Next() {
            if ..AnalysisStatus(##class(HolidayRush.Morning.ScoCalls).Issue(rs.uid)) '= "workflow" set waiting = waiting + 1
        }
        quit:'waiting
        if $zh - start > timeout quit
        hang 0.2
    }
    quit $select(waiting: -1, 1: $fnumber($zh - start, "", 2))
}

/// The status of the latest analysis in the SCO answer for an issue (GET /api/SC/scdata/v1/issues/{uid}). SCO writes
/// "workflow" into the analysis when it answers for the issue (or in its task every minute), not when the analysis
/// process saves the analysis for workflow: the status is read from this answer, not from the table.
ClassMethod AnalysisStatus(sco As %DynamicObject) As %String
{
    quit:'$isobject(sco) ""
    quit:'$isobject(sco.latestAnalysis) ""
    quit sco.latestAnalysis.status
}

/// The decisions of Sam's page from the SCO issues of the KPI: for each one the issue, its state (open, deciding while a
/// Decide waits for SCO, decided, closed), the options of its analysis with their effects; and the strip: baskets
/// without a decision and decided, waiting.
ClassMethod List() As %DynamicObject
{
    set out = {"priority": (..Priority()), "decisions": [], "strip": {"decisions": 0, "made": 0, "withoutDecision": {"baskets": 0, "orders": 0, "plan": 0}, "decidedWaiting": {"baskets": 0}, "tooLateToday": {"baskets": 0}}}
    set kpi = ..#KPI
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT i.ID, i.uid,"
        _" d.uid AS decision, d.decisionType, d.objectType, d.objectId, d.label, d.baskets, d.basis, %ODBCOUT(d.deadline) AS deadline"
        _" FROM SC_Data.MorningDecision d JOIN SC_Data.Issue i ON i.impactedObjectId = d.uid AND i.triggerType = 'KPI' AND i.triggerObjectId = ?"
        _" WHERE d.state = 'decide' ORDER BY d.deadline, d.baskets DESC, d.uid, i.ID DESC", kpi)
    if rs.%SQLCODE < 0 quit {"error": (rs.%Message)}
    set seen = ""
    while rs.%Next() {
        // the latest issue of each decision
        continue:$listfind(seen, rs.decision)
        set seen = seen_$lb(rs.decision)
        // the issue and its analysis as SCO answers for them (GET /api/SC/scdata/v1/issues/{uid}). While a Decide waits
        // for SCO, SCO answers for that issue only once it has closed it (about 5 s): the row is deciding, from the
        // answer SCO gave when Sam decided, and counts as decided
        set mark = ..Deciding(rs.uid)
        set sco = $select(mark '= "": {}.%FromJSON($list(mark, 4)), 1: ##class(HolidayRush.Morning.ScoCalls).Issue(rs.uid))
        set status = sco.status
        set decided = (mark = "") && (status = "closed") && (sco.resolutionType = "bpl") && (sco.resolutionUser '= "")
        set row = {"decision": (rs.decision), "type": (+rs.decisionType), "object": (rs.objectType), "id": (rs.objectId), "label": (rs.label),
            "baskets": (+rs.baskets), "basis": (rs.basis), "deadline": (rs.deadline), "issue": (rs.uid), "issueStatus": (status),
            "state": ($select(decided: "decided", mark '= "": "deciding", status = "closed": "closed", 1: "open")), "options": []}
        if mark '= "" set row.deciding = {"option": ($list(mark, 1)), "user": ($list(mark, 2)), "seconds": (+$fnumber(..Now() - $list(mark, 3), "", 1))}
        set a = sco.latestAnalysis
        if $isobject(a) {
            set row.analysis = {"status": (a.status), "why": (a.rootCauseAnalysis), "impact": (a.impactAnalysis), "recommendation": (a.recommendation), "actionTaken": (a.actionTaken)}
            if a.supportingData '= "" set row.analysis.data = {}.%FromJSON(a.supportingData)
            // the recommended option under the rule now: the analysis holds the choice for both values of the rule
            set pick = $select($isobject(row.analysis.data) && $isobject(row.analysis.data.recommendedBy): row.analysis.data.recommendedBy.%Get(out.priority), 1: "")
            set iter = $select($isobject(a.scenarios): a.scenarios, 1: []).%GetIterator()
            while iter.%GetNext(, .sc) {
                set o = {"option": (sc.optionNumber), "name": (sc.optionName), "description": (sc.description), "costImpact": (+sc.costImpact), "timeImpact": (+sc.timeImpact),
                    "recommended": ($select(pick '= "": (sc.optionNumber = pick), 1: +sc.recommended))}
                if sc.supportingData '= "" set o.effect = {}.%FromJSON(sc.supportingData)
                do row.options.%Push(o)
            }
        }
        if decided set row.decided = {"option": ($select($isobject(a): a.actionTaken, 1: "")), "user": (sco.resolutionUser), "note": (sco.resolutionNote)}
        do out.decisions.%Push(row)
        set out.strip.decisions = out.strip.decisions + 1
        if decided || (mark '= "") {
            set out.strip.made = out.strip.made + 1
            set out.strip.decidedWaiting.baskets = out.strip.decidedWaiting.baskets + rs.baskets
        } elseif status '= "closed" {
            set out.strip.withoutDecision.baskets = out.strip.withoutDecision.baskets + rs.baskets
            do out.strip.withoutDecision.%Set(rs.basis, out.strip.withoutDecision.%Get(rs.basis) + rs.baskets)
        }
        if $isobject(row.analysis) && $isobject(row.analysis.data) set out.strip.tooLateToday.baskets = out.strip.tooLateToday.baskets + row.analysis.data.cantSave
    }
    quit out
}

/// Sam's choice: sends <var>option</var> (the option number) for the issue <var>issueUid</var> to SCO workflow, the
/// same call as POST /api/SC/scbi/v1/completeissueworkflow, waits until the analysis process has closed the issue
/// and writes the user ($username, Sam) as its resolution user through the SCO data API (the same as
/// PATCH /api/SC/scdata/v1/issues/{uid}). SCO takes about 5 s; meanwhile the decision is marked deciding (one Decide
/// per issue at a time, a second one gets 409; the list shows the row as deciding to every reader). Needs the resource
/// HolidayRush_Decide. Returns [HTTP code, answer]; seconds: from the request to SCO's confirmation.
ClassMethod Decide(issueUid As %String, option As %String) As %DynamicArray
{
    set begin = $zh
    if '$system.Security.Check("HolidayRush_Decide", "USE") quit [403, {"error": "Deciding needs the resource HolidayRush_Decide"}]
    if '..IsIssueUid(issueUid) quit [400, {"reason": "badRequest", "error": "issue is the uid of a decision issue: letters, digits and dashes, up to 64 characters"}]
    set id = "", kpi = ..#KPI
    &sql(SELECT ID INTO :id FROM SC_Data.Issue WHERE uid = :issueUid AND triggerType = 'KPI' AND triggerObjectId = :kpi)
    if id = "" quit [404, {"error": ("No decision issue "_issueUid)}]
    // one Decide per issue at a time: the lock is held until SCO has confirmed
    lock +^HolidayRush("deciding", issueUid):0
    if '$test quit [409, {"error": ("Issue "_issueUid_" is being decided"), "state": "deciding"}]
    try {
        set answer = ..DecideHeld(issueUid, id, option, begin)
    } catch ex {
        set answer = [500, {"error": (ex.DisplayString())}]
    }
    // the mark goes on every way out
    kill ^HolidayRush("deciding", issueUid)
    lock -^HolidayRush("deciding", issueUid)
    quit answer
}

/// Decide with the lock of the issue held: the checks against SCO's answer for the issue, the deciding mark, the SCO
/// call and the wait for the issue to close.
ClassMethod DecideHeld(issueUid As %String, id As %Integer, option As %String, begin As %Numeric) As %DynamicArray [ Private ]
{
    set sco = ##class(HolidayRush.Morning.ScoCalls).Issue(issueUid)
    if (sco.status = "closed") || (..AnalysisStatus(sco) '= "workflow") quit [409, {"error": ("Issue "_issueUid_" does not wait for a decision"), "issueStatus": (sco.status), "analysisStatus": (..AnalysisStatus(sco))}]
    // SCO gets only the number of an option of the issue's latest analysis
    set options = [], iter = $select($isobject(sco.latestAnalysis.scenarios): sco.latestAnalysis.scenarios, 1: []).%GetIterator()
    while iter.%GetNext(, .s) { do options.%Push(s.optionNumber_"") }
    set found = 0, iter = options.%GetIterator()
    while iter.%GetNext(, .n) { if n = option set found = 1 }
    if 'found quit [400, {"reason": "notAnOption", "error": "option is the number of an option of the issue's analysis", "options": (options)}]
    // the mark: until SCO confirms, every reader of the list sees the row as deciding and the strip counts it as decided
    // (with SCO's answer for the issue as it is now: SCO holds that answer until it has closed the issue)
    set ^HolidayRush("deciding", issueUid) = $lb(option, $username, ..Now(), sco.%ToJSON())
    set start = $zh
    set result = ##class(HolidayRush.Morning.ScoCalls).Complete(issueUid, option)
    if '$isobject(result) || (result.Status = "Error") quit [400, {"error": "SCO did not take the choice", "sco": (result)}]
    set taken = $zh - start
    // the analysis process closes the issue (SCO workflow action); the row is read again each time
    for {
        set status = ""
        &sql(SELECT status INTO :status FROM SC_Data.Issue WHERE ID = :id)
        quit:(status = "closed")
        quit:($zh - start > 10)
        hang 0.02
    }
    if status '= "closed" quit [504, {"error": ("SCO has not closed issue "_issueUid_" in 10 s"), "issueStatus": (status)}]
    set result = ##class(HolidayRush.Morning.ScoCalls).SetResolutionUser(issueUid)
    set sco = ##class(HolidayRush.Morning.ScoCalls).Issue(issueUid)
    quit [200, {"issue": (issueUid), "status": (sco.status), "resolutionType": (sco.resolutionType), "resolutionUser": (sco.resolutionUser),
        "option": ($select($isobject(sco.latestAnalysis): sco.latestAnalysis.actionTaken, 1: "")), "seconds": (+$fnumber($zh - begin, "", 2)), "scoSeconds": (+$fnumber(taken, "", 2))}]
}

/// The deciding mark of an issue while a Decide waits for SCO: $lb(option, user, since, SCO's answer for the issue
/// when Sam decided), or "". A mark older than 30 s is not counted (its process is gone).
ClassMethod Deciding(issueUid As %String) As %List
{
    set mark = $get(^HolidayRush("deciding", issueUid))
    quit:(mark = "") ""
    quit:(..Now() - $list(mark, 3) > 30) ""
    quit mark
}

/// Seconds since 1840-12-31 UTC.
ClassMethod Now() As %Numeric
{
    set ts = $ztimestamp
    quit $piece(ts, ",") * 86400 + $piece(ts, ",", 2)
}

/// Start over: SCO closes every issue of the KPI that is not closed (its workflow task is cancelled) and deletes the
/// issues of the KPI; the rules go back to their defaults; then Refresh opens the issues again with new analyses.
/// Needs the resource HolidayRush_Run (the SCO KPI issue step does not run for Sam, even with the roles of the SCO
/// REST API).
ClassMethod StartOver() As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Run", "USE") quit [403, {"error": "Start over needs the resource HolidayRush_Run (superuser has it; Sam decides only)"}]
    set kpi = ..#KPI, uids = ""
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, status FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = ?", kpi)
    while rs.%Next() {
        if rs.status '= "closed" do ##class(HolidayRush.Morning.ScoCalls).Close(rs.uid)
        set uids = uids_$lb(rs.uid)
    }
    for i = 1:1:$listlength(uids) do ##class(HolidayRush.Morning.ScoCalls).Delete($list(uids, i))
    // the rules back to their defaults
    kill ^HolidayRush("rules")
    quit [200, {"deleted": ($listlength(uids)), "refresh": (..Refresh())}]
}

/// An issue uid as a visitor may send it: Latin letters, digits and dashes, 1 to 64 characters (SCO writes GUIDs).
ClassMethod IsIssueUid(uid As %String) As %Boolean
{
    quit '$isobject(uid) && (uid '= "") && ($length(uid) <= 64) && ($translate(uid, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-") = "")
}

/// The answer of the SCO data API for one issue of the KPI (the same as GET /api/SC/scdata/v1/issues/{uid}).
ClassMethod Issue(issueUid As %String) As %DynamicArray
{
    if '..IsIssueUid(issueUid) quit [400, {"reason": "badRequest", "error": "the uid of a decision issue: letters, digits and dashes, up to 64 characters"}]
    set id = "", kpi = ..#KPI
    &sql(SELECT ID INTO :id FROM SC_Data.Issue WHERE uid = :issueUid AND triggerType = 'KPI' AND triggerObjectId = :kpi)
    if id = "" quit [404, {"error": ("No decision issue "_issueUid)}]
    quit [200, (##class(HolidayRush.Morning.ScoCalls).Issue(issueUid))]
}

/// The options of a decision (its key, e.g. 1-PART008) with their effects, for the issue analysis. Each effect is a
/// what-if of the usable stock count: the same count with the option's order added. Type 1, order now: the week an
/// order placed today protects starts on its arrival (today + the lead time and the cautious delay of the supplier
/// with the most deliveries of the item) and lasts 7 days; (1) order the units the plan lacks in that week; (2) order
/// up to the upper threshold of the component; (3) wait. Four numbers for each option, in plan baskets: closed in the
/// week, still short in the week, too late for any order today (before the arrival), short after the week before any
/// order (with the last day of the next order); they add up to the decision's baskets. The order's units, dollars and
/// arrival; for waiting, the baskets of the week lost by each day the order is placed later and the last day free of
/// losses; for an order that makes another component run short, that component (otherComponent). The recommended
/// option under each value of the rule "priority" comes from the effects (recommendedBy in the analysis data); the
/// recommended flag of the SCO options is the one for customer first, the default. Returns JSON.
ClassMethod Options(key As %String) As %String [ Language = python ]
{
import datetime as D, json, math, iris

me = iris.cls("HolidayRush.Morning.Decisions")
count = iris.cls("HolidayRush.Morning.UsableStock")
window = int(me._GetParameter("WINDOWDAYS"))
kind, _, comp = key.partition("-")
if kind != "1":
    return json.dumps({"error": "no options for decision " + key})
base = json.loads(count.Count("", "cautious", 1, "consume", 0, "", comp))
f = next((x for x in base["findings"] if x["key"] == key), None)
if not f or f["baskets"] <= 0:
    return json.dumps({"error": "the count finds no decision " + key})
as_of = D.date.fromisoformat(base["asOf"])
lead = f["leadDays"]
arrival = as_of + D.timedelta(days=lead)
end = arrival + D.timedelta(days=window)  # first day after the week the order protects
last = end - D.timedelta(days=1)
fmt = lambda t: t.strftime("%a %d %b").replace(" 0", " ")
day = lambda t: t.strftime("%d %b").lstrip("0")
iso = D.date.fromisoformat
# baskets of the plan are fractions of a day's demand: half up after 6 decimals, the same whatever order they add up in
rnd = lambda x: int(math.floor(round(x, 6) + 0.5))
num = lambda v: "{:,}".format(v)


def short_on(days):
    return {iso(d): sum(v["short"].values()) for d, v in days.items()}


def split(days):
    """Plan baskets short before the arrival, in the week, after it; units of the component short in the week."""
    before = inside = after = units = 0.0
    for d, v in days.items():
        t, s = iso(d), sum(v["short"].values())
        if t < arrival:
            before += s
        elif t < end:
            inside += s
            units += v.get("shortUnits", 0.0)
        else:
            after += s
    return before, inside, after, units


def what_if(qty):
    if qty <= 0:
        return base
    extra = json.dumps([{"comp": comp, "qty": qty, "arrival": arrival.isoformat()}])
    return json.loads(count.Count("", "cautious", 1, "consume", 0, extra, comp))


before, inside, after, gap_units = split(base["planDays"])
total = f["baskets"]
cant, in_week, after_week = rnd(before), rnd(inside), rnd(after)
supplier = f["supplierName"] or f["supplier"]
names = {r[0]: r[1] for r in iris.sql.exec("SELECT uid, name FROM SC_Data.Product")}


def effect(qty):
    r = what_if(qty)
    _, w2, _, _ = split(r["planDays"])
    remains = rnd(w2)
    nxt = sorted(t for t, s in short_on(r["planDays"]).items() if t >= end and s > 1e-6)
    e = {"units": qty, "usd": round(qty * f["unitPrice"], 2), "arrival": arrival.isoformat() if qty else None,
         "closes": in_week - remains, "remains": remains, "cantSave": cant, "beyond": after_week,
         "nextOrderBy": max(as_of, nxt[0] - D.timedelta(days=lead)).isoformat() if nxt else None, "otherComponent": None}
    # the order hands baskets to another component: the whole plan to the horizon gains fewer than it closes in the week
    closes, net = inside - w2, base["plan"]["shortExact"] - r["plan"]["shortExact"]
    if qty and rnd(closes) - rnd(net) >= 1:
        was = base["plan"]["byComponent"]
        now = sorted((iso(v["firstShortDay"]), c) for c, v in r["plan"]["byComponent"].items()
                     if c != comp and (c not in was or iso(v["firstShortDay"]) < iso(was[c]["firstShortDay"])))
        if now:
            t, c = now[0]
            g = next((x for x in r["findings"] if x["key"] == "1-" + c), {})
            e["otherComponent"] = {"id": c, "name": names.get(c, ""), "runsOutOn": t.isoformat(), "orderBy": g.get("orderBy"),
                                   "baskets": rnd(closes - net)}
    return e


def other_line(e):
    o = e["otherComponent"]
    if not o:
        return ""
    return (" These baskets also use {} ({}). With this order {} runs out on {}{}, or {} of the baskets are lost again.").format(
        o["name"], o["id"], o["id"], day(iso(o["runsOutOn"])), " - order it by " + day(iso(o["orderBy"])) if o["orderBy"] else "", num(o["baskets"]))


span = lambda a, b: "{}-{}".format(a.day, day(b)) if a.month == b.month else "{}-{}".format(day(a), day(b))
week = "the week this order protects ({})".format(span(arrival, last))
options = []
q1 = math.ceil(gap_units - 1e-6)
if q1 > 0:
    e = effect(q1)
    options.append({"number": "1", "name": "Order the plan gap of {}: {} units".format(span(arrival, last), num(q1))[:64], "effect": e,
                    "description": ("Order {} {} today from {}, the supplier with the most deliveries of this item, ${:,.2f}, arriving {}. "
                                    "In {}: closes {} baskets, {} stay short; {} before {} cannot be saved by any order; {} after the week, "
                                    "next order by {}.{}").format(
                        num(q1), comp, supplier, e["usd"], fmt(arrival), week, num(e["closes"]), num(e["remains"]), num(cant), fmt(arrival),
                        num(after_week), fmt(iso(e["nextOrderBy"])) if e["nextOrderBy"] else "-", other_line(e))})
q2 = int(f["orderQtyToUpper"] or 0)
if q2 > 0:
    e = effect(q2)
    options.append({"number": "2", "name": "Order up to the upper threshold: {} units".format(num(q2))[:64], "effect": e,
                    "description": ("Order {} {} today from {}, ${:,.2f}, arriving {}: stock and shipments reach the upper threshold of {}. "
                                    "In {}: closes {} baskets, {} stay short; {} before {} cannot be saved; {} after the week, next order by {}.{}").format(
                        num(q2), comp, supplier, e["usd"], fmt(arrival), num(round(f["upperThreshold"])), week, num(e["closes"]), num(e["remains"]),
                        num(cant), fmt(arrival), num(after_week), fmt(iso(e["nextOrderBy"])) if e["nextOrderBy"] else "-", other_line(e))})
# waiting: an order placed k days later arrives k days later and closes none of the week's days before its arrival
short = short_on(base["planDays"])
lost = {}
for k in range(1, window + 1):
    t = as_of + D.timedelta(days=k)
    lost[t.isoformat()] = rnd(sum(s for d, s in short.items() if arrival <= d < min(t + D.timedelta(days=lead), end)))
# the last day free of losses: today, or the last day of an unbroken run of zero losses from tomorrow on
free_until = as_of.isoformat()
for d in sorted(lost):
    if lost[d]:
        break
    free_until = d
e = effect(0)
e["freeUntil"] = free_until
e["lossByOrderDay"] = lost
below = "below the lower threshold ({} of {}); by the plan, ".format(num(f["usableOnHand"]), num(round(f["lowerThreshold"]))) if f["belowLower"] else ""
options.append({"number": "3", "name": "Wait - {}free until {}".format("by the plan, " if below else "", fmt(iso(free_until)))[:64], "effect": e,
                "description": ("Wait: {}free until {}. Baskets of {} lost if the order is placed on {}. Ordered a day later, it arrives a day "
                                "later and misses the plan days before it; the days of the week are short by different numbers ({}), so the steps "
                                "differ.").format(
                    below, fmt(iso(free_until)), week, ", ".join("{} {}".format(day(iso(d)), n) for d, n in sorted(lost.items())),
                    ", ".join("{} {}".format(day(d), rnd(s)) for d, s in sorted(short.items()) if arrival <= d < end))})
# the recommended option under each value of the rule "priority", from the effects: customer first closes the most
# baskets in the week (the cheaper one on a tie); cheapest is the order with the fewest dollars (the one that closes
# more on a tie). Waiting is the same order placed later, not a cheaper one: it is not an option under cheapest.
orders = [o for o in options if o["effect"]["units"] > 0]
by = {"customer first": min(options, key=lambda o: (-o["effect"]["closes"], o["effect"]["usd"], int(o["number"])))["number"]}
by["cheapest"] = min(orders, key=lambda o: (o["effect"]["usd"], -o["effect"]["closes"], int(o["number"])))["number"] if orders else by["customer first"]
recommendation = "Customer first: option {}. Cheapest: option {}.".format(by["customer first"], by["cheapest"])
for o in options:
    o["recommended"] = 1 if o["number"] == by["customer first"] else 0
    o["costImpact"] = o["effect"]["usd"]
    o["timeImpact"] = lead if o["effect"]["units"] else 0
    o["feasibility"] = 1

# why: the KPI, the numbers and one chain plan basket -> component -> supplier and its delay
on_time = {}
kpi = json.loads(iris.cls("HolidayRush.KpiReader").Read("SupplierOnTimeDelivery", "supplier")._ToJSON())
for v in kpi.get("values", []):
    if v.get("details", {}).get("baseValue"):
        on_time[v["label"]] = 100.0 * v["details"]["rawValue"] / v["details"]["baseValue"]
by_product = sorted(f["planShortByProduct"].items(), key=lambda kv: -kv[1])
allow = base["suppliers"].get(f["supplier"], {}).get("allowanceDays", 0)
why = ("KPI MorningDecisions: {} plan baskets to {} short of {} {}, the first on {}. Usable on hand {} (lower threshold {}), in transit {}, "
       "open purchases {}. Chain: plan {} {} -> {} -> {} ({}, the supplier with the most deliveries of this item), lead {} days + {} days "
       "cautious delay (80th percentile of its deliveries; {:.0f}% on time, task 1 KPI).").format(
    num(total), day(iso(base["plan"]["to"])), comp, f["name"], fmt(iso(f["firstShortDay"])), num(f["usableOnHand"]),
    num(round(f["lowerThreshold"] or 0)), num(f["inTransit"]), num(f["openPurchases"]), by_product[0][0] if by_product else "",
    names.get(by_product[0][0], "") if by_product else "", comp, supplier, f["supplier"], lead - allow, allow, on_time.get(supplier, 0))
# the upper threshold in days of the plan's need of the component in the week the order protects
need = [base["planDays"][d]["need"] for d in sorted(base["planDays"]) if arrival <= iso(d) < end and base["planDays"][d]["need"] > 0]
upper = f["upperThreshold"] or 0
to_upper = next((o for o in options if o["number"] == "2"), None)
first = next((o for o in options if o["number"] == "1"), None)
impact = ("{} plan baskets ({}). An order placed today arrives {}; {}: {} baskets short; {} before it cannot be saved by any order; {} after it, "
          "next order by {}. Upper threshold {} = {:.1f}-{:.1f} days of plan need in that week ({}-{} a day){}.").format(
    num(total), ", ".join("{} {}".format(p, num(v)) for p, v in by_product), fmt(arrival), week, num(in_week), num(cant), num(after_week),
    fmt(iso(first["effect"]["nextOrderBy"])) if first and first["effect"]["nextOrderBy"] else "-", num(round(upper)),
    upper / max(need) if need else 0, upper / min(need) if need else 0, num(round(min(need))) if need else 0, num(round(max(need))) if need else 0,
    ", so an order up to it leaves {} of them short".format(num(to_upper["effect"]["remains"])) if to_upper and to_upper["effect"]["remains"] else "")
data = {"key": key, "baskets": total, "basis": "plan", "cantSave": cant, "window": [arrival.isoformat(), last.isoformat()],
        "inWindow": in_week, "afterWindow": after_week, "recommendedBy": by, "recommendedFlagFor": "customer first", "delay": "cautious"}
title = "Order now: {} {}, {} plan baskets short, decide by {}".format(comp, f["name"], num(total), fmt(iso(f["deadline"])))
# the fields of the SCO analysis hold 512 characters (option name 64, issue description 128): a longer text is an error
long = [n for n, v in [("rootCause", why), ("impact", impact), ("recommendation", recommendation), ("supportingData", json.dumps(data, separators=(",", ":")))]
        + [("option " + o["number"], o["description"]) for o in options] if len(v) > 512]
long += ["option name " + o["number"] for o in options if len(o["name"]) > 64]
long += ["supportingData of option " + o["number"] for o in options if len(json.dumps(o["effect"], separators=(",", ":"))) > 512]
if long:
    return json.dumps({"error": "too long for the SCO analysis: " + ", ".join(long)})
return json.dumps({"key": key, "issueDescription": title[:128], "severity": 3 if f["deadlineToday"] else 2, "urgency": 3 if f["deadlineToday"] else 1,
                   "rootCause": why, "impact": impact, "recommendation": recommendation, "supportingData": data, "options": options})
}

}
