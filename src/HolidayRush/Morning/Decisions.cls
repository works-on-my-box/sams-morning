/// Sam's morning decisions as SCO issues. Refresh writes each decision the usable stock count finds into the SCO data
/// model object MorningDecision, updates the facts of the decisions that changed in its cube and runs the SCO KPI issue
/// step for the KPI MorningDecisions: SCO
/// opens one issue for each decision, and SCO's issue analysis runs the KPI's analysis service, the business process
/// HolidayRush.Morning.DecisionAnalysis, which puts the options with their effects into the issue analysis and waits
/// for Sam's choice through SCO workflow. Decide sends Sam's choice to SCO (the same call as
/// POST /api/SC/scbi/v1/completeissueworkflow); the process then closes the issue, and Decide writes Sam as its
/// resolution user (SCO workflow does not record who completed the task). Every SCO call goes through the named calls
/// of HolidayRush.Morning.ScoCalls.
/// Decision types: 1, order now (a component the plan runs out of); 3, lots that will not ship (four rows: ship-by day
/// this week, later, already past it, expired); 4, store orders past their ship date (one row); 5, damp air (one row for
/// the first very damp day of the forecast in the week from asOf); type 2, shipments that hold orders, only with a stake.
Class HolidayRush.Morning.Decisions
{

Parameter KPI = "MorningDecisions";

/// The business process of the issue analysis (the KPI's analysisService) and its item in the SCO production.
Parameter PROCESS = "HolidayRush.Morning.DecisionAnalysis";

/// The SCO workflow role whose task Sam completes (an EnsLib.Workflow.Operation item of the same name).
Parameter WORKFLOWROLE = "HolidayRush.Decisions";

/// Days of the week an order placed today protects, from its arrival.
Parameter WINDOWDAYS = 7;

/// Seconds a Decide waits for SCO to close the issue (SCO takes about 5 s, longer when Decides come together on a small
/// machine). Then it answers 202 deciding, and the keeper of the state finishes the decision when SCO closes the issue.
/// The numbers that go with it: DECIDESECONDS below MARKSECONDS below 60 s, the answer time of the web gateway
/// (webgateway/CSP.ini) and of a proxy in front of it; the keeper waits for the deciding marks before a start over
/// (HolidayRush.Morning.Keeper.Run, HolidayRush.Morning.Seats.Rebuild) up to CLOSESECONDS.
Parameter DECIDESECONDS = 25;

/// Seconds the deciding mark of a Decide that waits for SCO counts (the row is deciding, the strip counts it as decided);
/// a mark older than that whose process is gone without handing it to the keeper does not count.
Parameter MARKSECONDS = 40;

/// Seconds from Sam's choice within which SCO must close the issue: a Decide that has handed its mark to the keeper
/// counts as deciding until then; after it the decision was not taken, its row shows the reason.
Parameter CLOSESECONDS = 60;

/// CrunchCo rule of damp air: the goods that go stale or sticky in damp air (the contest: "soft goods like cookies",
/// "before the candy canes get sticky") - the product category Cookies and the items named here.
Parameter DAMPCATEGORY = "Cookies";

Parameter DAMPITEMS = "PART001";

/// CrunchCo rule "priority": customer first (default) or cheapest; it picks the recommended option of each decision
/// from the choices its analysis holds for both values (recommendedBy), so a change needs no new analysis. Each demo
/// seat (HolidayRush.Morning.Seats) has its own.
ClassMethod Priority(seat As %String = "") As %String
{
    quit:(seat '= "") $get(^HolidayRush("seats", seat, "priority"), "customer first")
    quit $get(^HolidayRush("rules", "priority"), "customer first")
}

/// Sets the rule "priority" for Sam's page: customer first or cheapest, anything else 400. SCO is not called and no
/// analysis runs again: the list marks the option the analysis holds for the value. Needs the resource
/// HolidayRush_Decide. Returns [HTTP code, answer]. <var>seat</var>: the visitor's demo seat, "" for Sam's own page.
ClassMethod SetPriority(value As %String, seat As %String = "") As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Decide", "USE") quit [403, {"error": "Setting the rules needs the resource HolidayRush_Decide"}]
    if $isobject(value) || '$listfind($lb("customer first", "cheapest"), value) quit [400, {"reason": "badRequest", "error": "priority is customer first or cheapest"}]
    if seat '= "" {
        set ^HolidayRush("seats", seat, "priority") = value
        do ##class(HolidayRush.Morning.Seats).Touch(seat)
    } else {
        set ^HolidayRush("rules", "priority") = value
        do ##class(HolidayRush.Morning.Keeper).Touch()
    }
    quit [200, {"priority": (value)}]
}

/// Finds the decisions on the count and runs the SCO KPI issue step: an issue for each new decision, the issue of a
/// decision that is gone closed by SCO as no longer valid. An open issue without an analysis gets one.
/// Returns {decisions, factsUpdated, kpiIssues, kpiStep, analyses}: factsUpdated, the decisions whose fact in the cube
/// changed; kpiStep, when the KPI issue step began and the seconds this run waited outside the moment of SCO's own step
/// and its task (waited: the update of the facts and the step together; task, afterTask, taskWaited: of the step).
ClassMethod Refresh() As %DynamicObject
{
    // type 2 by the rule of the stake, for the first tier and the list: it depends on the data only, counted once a day
    set asOf = ##class(HolidayRush.AsOf).Date(), stakes = '$data(^HolidayRush("shipmentStakes", asOf))
    set all = {}.%FromJSON(..Records(stakes)), records = all.records
    if stakes set ^HolidayRush("shipmentStakes", asOf) = all.shipmentStakes.%ToJSON()
    set ^HolidayRush("watch", asOf) = all.watch.%ToJSON()
    // the records are written by this code only (embedded SQL): Sam himself has no SQL writes; the IDs of the records
    // that changed (new, other values, gone) go to the cube
    set keys = "", error = "", changed = ""
    set iter = records.%GetIterator()
    while iter.%GetNext(, .f) {
        set uid = f.uid, type = f.type, object = f.objectType, id = f.objectId, label = f.label, baskets = f.baskets, basis = f.basis,
            deadline = $zdateh(f.deadline, 3), usd = f.usd
        set was = ..Record(uid)
        &sql(INSERT OR UPDATE INTO SC_Data.MorningDecision (uid, decisionType, objectType, objectId, label, baskets, basis, deadline, usd, state)
            VALUES (:uid, :type, :object, :id, :label, :baskets, :basis, :deadline, :usd, 'decide'))
        if SQLCODE < 0 set error = "MorningDecision "_uid_": SQLCODE "_SQLCODE_" "_$get(%msg) quit
        set keys = keys_$lb(f.uid), now = ..Record(uid)
        if now '= was set changed = changed_$lb($list(now))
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
        set changed = changed_$lb($list(..Record(uid)))
    }
    // the cube of the KPI: the facts of these records only, one by one, never a build. SCO's task of every minute runs the
    // KPI issue step on this cube, and a build empties the cube until it ends: the step then closes an open issue whose
    // decision it does not find as no longer valid, and the next run deletes that issue and opens a new one
    set sc = ##class(HolidayRush.Morning.ScoCalls).UpdateFacts(changed, .waited)
    if $$$ISERR(sc) quit {"error": ("cube MorningDecisionCube: "_$system.Status.GetErrorText(sc))}
    set out = ..OpenIssues()
    set out.decisions = $listlength(keys), out.factsUpdated = $listlength(changed), out.kpiStep.waited = out.kpiStep.waited + waited
    quit out
}

/// A decision record as it is stored, $lb(ID, the fields Refresh writes), or "" when there is none.
ClassMethod Record(uid As %String) As %List [ Private ]
{
    &sql(SELECT ID, decisionType, objectType, objectId, label, baskets, basis, deadline, usd, state
        INTO :id, :type, :object, :objectId, :label, :baskets, :basis, :deadline, :usd, :state
        FROM SC_Data.MorningDecision WHERE uid = :uid)
    quit $select(SQLCODE = 0: $lb(id, type, object, objectId, label, baskets, basis, deadline, usd, state), 1: "")
}

/// The SCO KPI issue step for the decisions as they are (the same code as POST /api/SC/scbi/v1/kpiissues; SCO also runs
/// it every minute, at second 0: the step waits outside that moment and SCO's task, HolidayRush.ScoMinute): an issue for
/// each decision without an open one; then an analysis for each open issue without one. Returns {kpiIssues, kpiStep,
/// analyses}: kpiStep {at, waited, task, afterTask, taskWaited}, the time the step began (UTC), the seconds it waited and
/// how it found SCO's task.
ClassMethod OpenIssues() As %DynamicObject
{
    // a decision found again after it was gone (the damp day of a forecast that came back): the issue SCO closed as no
    // longer valid is deleted first, so that the KPI issue step opens it again
    set kpi = ..#KPI
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT i.uid FROM SC_Data.Issue i JOIN SC_Data.MorningDecision d ON d.uid = i.impactedObjectId"
        _" WHERE i.triggerType = 'KPI' AND i.triggerObjectId = ? AND i.status = 'closed' AND i.resolutionType = 'noLongerValid' AND d.state = 'decide'", kpi)
    while rs.%Next() { do ##class(HolidayRush.Morning.ScoCalls).Delete(rs.uid) }
    set update = ##class(HolidayRush.Morning.ScoCalls).KpiStep(.step)
    set out = {"kpiIssues": (update), "kpiStep": (step), "analyses": []}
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
/// Decide waits for SCO, decided, closed), the options of its analysis with their effects, the purchase order of an order
/// Sam chose as SCO answers for it (order); and the strip: baskets
/// without a decision and decided, waiting. <var>seat</var>: the decisions of a demo seat (its issues, state and rule,
/// with the seat's number at the end), "" for Sam's own page.
ClassMethod List(seat As %String = "") As %DynamicObject
{
    set out = {"state": ($select(seat = "": ##class(HolidayRush.Morning.Keeper).State(), 1: ##class(HolidayRush.Morning.Seats).State(seat))),
        "lastStartOverSeconds": ($select(seat = "": ##class(HolidayRush.Morning.Keeper).LastResetSeconds(), 1: ##class(HolidayRush.Morning.Seats).LastResetSeconds(seat))),
        "priority": (..Priority(seat)), "decisions": [],
        "strip": {"decisions": 0, "made": 0, "withoutDecision": {"baskets": 0, "orders": 0, "plan": 0}, "decidedWaiting": {"baskets": 0, "coveredToday": 0, "nextOrderBy": null}, "tooLateToday": {"baskets": 0}}}
    // the list: the biggest decision due by the Sunday of the screen's week first (baskets, then dollars), then the rest by
    // their last day (the deadline, or today when it is past), baskets, then dollars; the order does not follow the state
    set a0 = $zdateh(##class(HolidayRush.AsOf).Date(), 3), weekday = ($zdate(a0, 10) + 6) # 7
    set sunday = a0 + ((7 - weekday) # 7) + 6, day = $zdate(sunday, 2)
    set out.shipmentStakes = {}.%FromJSON($get(^HolidayRush("shipmentStakes", ##class(HolidayRush.AsOf).Date()), "{}"))
    // watched, not decided: components below their lower threshold that limit no plan basket
    set out.watch = [].%FromJSON($get(^HolidayRush("watch", ##class(HolidayRush.AsOf).Date()), "[]"))
    // seconds since a visitor's last action (Decide, a rule, Start over) when there was one since the last start over
    set clock = $select(seat = "": $name(^HolidayRush("keeper")), 1: $name(^HolidayRush("seats", seat)))
    do out.%Set("lastActionSecondsAgo", $select($get(@clock@("dirty")): ..Now() - $get(@clock@("lastAction"), ..Now()), 1: ""), $select($get(@clock@("dirty")): "number", 1: "null"))
    set out.sortRule = "Sorted: the biggest decision due by "_$zdate(sunday, 11)_" "_(+$piece(day, " "))_" "_$piece(day, " ", 2)_" first (baskets, then dollars), then the rest by last day"
    // the issues of the KPI, or of the seat
    set trigger = $select(seat = "": "KPI", 1: "BPL"), object = $select(seat = "": ..#KPI, 1: ##class(HolidayRush.Morning.Seats).TriggerObject(seat))
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT i.ID, i.uid,"
        _" d.uid AS decision, d.decisionType, d.objectType, d.objectId, d.label, d.baskets, d.basis, %ODBCOUT(d.deadline) AS deadline, d.usd"
        _" FROM SC_Data.MorningDecision d JOIN SC_Data.Issue i ON i.impactedObjectId = d.uid AND i.triggerType = ? AND i.triggerObjectId = ?"
        _" WHERE d.state = 'decide' ORDER BY d.deadline, d.baskets DESC, d.uid, i.ID DESC", trigger, object)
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
            "baskets": (+rs.baskets), "usd": (+rs.usd), "basis": (rs.basis), "deadline": (rs.deadline), "group": "rest",
            "deadlineToday": ($zdateh(rs.deadline, 3) <= a0), "issue": (rs.uid), "issueStatus": (status),
            "state": ($select(decided: "decided", mark '= "": "deciding", status = "closed": "closed", 1: "open")), "options": []}
        if mark '= "" set row.deciding = {"option": ($list(mark, 1)), "user": ($list(mark, 2)), "seconds": (+$fnumber(..Now() - $list(mark, 3), "", 1))}
        // a Decide SCO did not close in CLOSESECONDS: the reason stays in the row until the next Decide of the issue
        set failed = $select(mark = "": $get(^HolidayRush("decideFailed", rs.uid)), 1: "")
        if (failed '= "") && 'decided set row.failed = {"option": ($list(failed, 1)), "reason": ($list(failed, 2))}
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
        // the purchase order of an order Sam chose, as SCO answers for it (HolidayRush.Morning.Order: written before the close)
        if (row.type = 1) && (decided || (mark '= "")) {
            set order = ##class(HolidayRush.Morning.ScoCalls).Order(rs.uid)
            if $isobject(order) set row.order = order
        }
        set n = $get(n) + 1, rows(n) = row, key = row.type_" "_rs.decision, deadline = $zdateh(rs.deadline, 3)
        if deadline <= sunday set biggest(-row.baskets, -row.usd, key) = n
        set byDay($select(deadline > a0: deadline, 1: a0), -row.baskets, -row.usd, key) = n
        set out.strip.decisions = out.strip.decisions + 1
        if decided || (mark '= "") {
            set out.strip.made = out.strip.made + 1
            set out.strip.decidedWaiting.baskets = out.strip.decidedWaiting.baskets + rs.baskets
            // the caption of decided, waiting: what today's choices close and the earliest next order they leave
            set chosen = $select(decided: row.decided.option, 1: row.deciding.option), iter = row.options.%GetIterator()
            while iter.%GetNext(, .o) {
                continue:((o.option '= chosen) || '$isobject(o.effect))
                set out.strip.decidedWaiting.coveredToday = out.strip.decidedWaiting.coveredToday + o.effect.closes
                set next = o.effect.nextOrderBy, was = out.strip.decidedWaiting.nextOrderBy
                if (next '= "") && ((was = "") || (was ] next)) set out.strip.decidedWaiting.nextOrderBy = next
            }
        } elseif status '= "closed" {
            set out.strip.withoutDecision.baskets = out.strip.withoutDecision.baskets + rs.baskets
            do out.strip.withoutDecision.%Set(rs.basis, out.strip.withoutDecision.%Get(rs.basis) + rs.baskets)
        }
        if $isobject(row.analysis) && $isobject(row.analysis.data) set out.strip.tooLateToday.baskets = out.strip.tooLateToday.baskets + row.analysis.data.cantSave
    }
    // the top row: the first of the decisions due by Sunday by baskets, then dollars
    set top = "", k1 = $order(biggest(""))
    if k1 '= "" {
        set k2 = $order(biggest(k1, "")), k3 = $order(biggest(k1, k2, "")), top = biggest(k1, k2, k3)
        set rows(top).group = "top"
        do out.decisions.%Push(rows(top))
    }
    set k1 = ""
    for {
        set k1 = $order(byDay(k1))
        quit:(k1 = "")
        set k2 = ""
        for {
            set k2 = $order(byDay(k1, k2))
            quit:(k2 = "")
            set k3 = ""
            for {
                set k3 = $order(byDay(k1, k2, k3))
                quit:(k3 = "")
                set k4 = ""
                for {
                    set k4 = $order(byDay(k1, k2, k3, k4), 1, n)
                    quit:(k4 = "")
                    continue:(n = top)
                    do out.decisions.%Push(rows(n))
                }
            }
        }
    }
    if seat '= "" set out.seat = +seat, out.seats = ##class(HolidayRush.Morning.Seats).Count()
    quit out
}

/// Sam's choice: sends <var>option</var> (the option number) for the issue <var>issueUid</var> to SCO workflow, the
/// same call as POST /api/SC/scbi/v1/completeissueworkflow, waits until the analysis process has closed the issue
/// and writes the user ($username, Sam) as its resolution user through the SCO data API (the same as
/// PATCH /api/SC/scdata/v1/issues/{uid}). SCO takes about 5 s; meanwhile the decision is marked deciding (one Decide
/// per issue at a time, a second one gets 409; the list shows the row as deciding to every reader). When SCO has not
/// closed the issue in DECIDESECONDS, the answer is 202 deciding: the mark stays and the keeper of the state finishes the
/// decision (FinishLate) once SCO closes the issue. When SCO does not take the purchase order of the choice
/// (HolidayRush.Morning.Order) the issue stays open, its workflow action failed in SCO: 400 with the reason, which the
/// row keeps until Start over opens the issue again. Needs the resource HolidayRush_Decide. Returns [HTTP code, answer];
/// seconds: from the request to SCO's confirmation (to the 202). <var>seat</var>: the visitor's demo seat, whose issues
/// alone he decides (another one: 403); "" for Sam's own page.
ClassMethod Decide(issueUid As %String, option As %String, seat As %String = "") As %DynamicArray
{
    set begin = $zh
    if '$system.Security.Check("HolidayRush_Decide", "USE") quit [403, {"error": "Deciding needs the resource HolidayRush_Decide"}]
    if '..IsIssueUid(issueUid) quit [400, {"reason": "badRequest", "error": "issue is the uid of a decision issue: letters, digits and dashes, up to 64 characters"}]
    set id = "", kpi = ..#KPI
    if seat '= "" {
        set refused = ##class(HolidayRush.Morning.Seats).Owns(seat, issueUid, .id)
        if $isobject(refused) quit refused
        if ##class(HolidayRush.Morning.Seats).State(seat) = "resetting" quit [409, {"error": "Start over is running", "state": "resetting"}]
    } else {
        &sql(SELECT ID INTO :id FROM SC_Data.Issue WHERE uid = :issueUid AND triggerType = 'KPI' AND triggerObjectId = :kpi)
        if id = "" quit [404, {"error": ("No decision issue "_issueUid)}]
        if ##class(HolidayRush.Morning.Keeper).State() = "resetting" quit [409, {"error": "Start over is running", "state": "resetting"}]
    }
    // one Decide per issue at a time: the lock is held until SCO has confirmed
    lock +^HolidayRush("deciding", issueUid):0
    if '$test quit [409, {"error": ("Issue "_issueUid_" is being decided"), "state": "deciding"}]
    set keep = 1
    try {
        // a Decide that answered 202 leaves its mark to the keeper: finished here when it can be (SCO has closed the
        // issue, or the mark no longer counts), else the issue is still being decided
        if $data(^HolidayRush("deciding", issueUid)) do ..FinishLate(issueUid)
        if ..Deciding(issueUid) '= "" {
            set answer = [409, {"error": ("Issue "_issueUid_" is being decided"), "state": "deciding"}]
        } else {
            set keep = 0, answer = ..DecideHeld(issueUid, id, option, begin, seat), keep = (answer.%Get(0) = 202)
        }
    } catch ex {
        set answer = [500, {"error": (##class(HolidayRush.Api.Rest).Internal("Decide", ex.DisplayString()))}]
    }
    // the mark of this Decide goes on every way out but 202, where the keeper finishes the decision; the mark of an
    // earlier Decide stays with the keeper
    kill:'keep ^HolidayRush("deciding", issueUid)
    lock -^HolidayRush("deciding", issueUid)
    quit answer
}

/// Decide with the lock of the issue held: the checks against SCO's answer for the issue, the deciding mark, the SCO
/// call and the wait for the issue to close. The page (<var>seat</var>, "" for Sam's own) counts as changed (Touch) only
/// once the choice is an option of the issue's analysis.
ClassMethod DecideHeld(issueUid As %String, id As %Integer, option As %String, begin As %Numeric, seat As %String) As %DynamicArray [ Private ]
{
    set sco = ##class(HolidayRush.Morning.ScoCalls).Issue(issueUid)
    if (sco.status = "closed") || (..AnalysisStatus(sco) '= "workflow") quit [409, {"error": ("Issue "_issueUid_" does not wait for a decision"), "issueStatus": (sco.status), "analysisStatus": (..AnalysisStatus(sco))}]
    // SCO gets only the number of an option of the issue's latest analysis
    set options = [], iter = $select($isobject(sco.latestAnalysis.scenarios): sco.latestAnalysis.scenarios, 1: []).%GetIterator()
    while iter.%GetNext(, .s) { do options.%Push(s.optionNumber_"") }
    set found = 0, iter = options.%GetIterator()
    while iter.%GetNext(, .n) { if n = option set found = 1 }
    if 'found quit [400, {"reason": "notAnOption", "error": "option is the number of an option of the issue's analysis", "options": (options)}]
    if seat '= "" {
        do ##class(HolidayRush.Morning.Seats).Touch(seat)
    } else {
        do ##class(HolidayRush.Morning.Keeper).Touch()
    }
    // the mark: until SCO confirms, every reader of the list sees the row as deciding and the strip counts it as decided
    // (with SCO's answer for the issue as it is now: SCO holds that answer until it has closed the issue)
    kill ^HolidayRush("decideFailed", issueUid)
    set ^HolidayRush("deciding", issueUid) = $lb(option, $username, ..Now(), sco.%ToJSON())
    set start = $zh
    set result = ##class(HolidayRush.Morning.ScoCalls).Complete(issueUid, option)
    // SCO's answer stays in the event log on the open demo (HolidayRush.Api.Rest.Internal)
    if '$isobject(result) || (result.Status = "Error") {
        if ##class(HolidayRush.Api.Rest).Demo() quit [400, {"error": (##class(HolidayRush.Api.Rest).Internal("Decide", "SCO did not take the choice: "_$select($isobject(result): result.%ToJSON(), 1: result)))}]
        quit [400, {"error": "SCO did not take the choice", "sco": (result)}]
    }
    set taken = $zh - start
    // the analysis process closes the issue (SCO workflow action); the row is read again each time. A purchase order SCO
    // did not take leaves the issue open with the reason (the analysis process, step close)
    for {
        set status = ""
        &sql(SELECT status INTO :status FROM SC_Data.Issue WHERE ID = :id)
        quit:(status = "closed")
        quit:($data(^HolidayRush("decideFailed", issueUid)))
        quit:($zh - start > ..#DECIDESECONDS)
        hang 0.02
    }
    if (status '= "closed") && $data(^HolidayRush("decideFailed", issueUid)) {
        quit [400, {"error": ($list(^HolidayRush("decideFailed", issueUid), 2))}]
    }
    if status '= "closed" {
        // SCO took the choice and closes the issue later: the mark goes to the keeper (its fifth piece), which writes
        // the resolution user when SCO has closed the issue, or the reason after CLOSESECONDS
        set $list(^HolidayRush("deciding", issueUid), 5) = 1
        quit [202, {"issue": (issueUid), "state": "deciding", "option": (option), "issueStatus": (status),
            "note": ("SCO has taken the choice and has not closed the issue in "_..#DECIDESECONDS_" s: the row is decided when SCO closes it"),
            "seconds": (+$fnumber($zh - begin, "", 2)), "scoSeconds": (+$fnumber(taken, "", 2))}]
    }
    set result = ##class(HolidayRush.Morning.ScoCalls).SetResolutionUser(issueUid)
    set sco = ##class(HolidayRush.Morning.ScoCalls).Issue(issueUid)
    quit [200, {"issue": (issueUid), "status": (sco.status), "resolutionType": (sco.resolutionType), "resolutionUser": (sco.resolutionUser),
        "option": ($select($isobject(sco.latestAnalysis): sco.latestAnalysis.actionTaken, 1: "")), "seconds": (+$fnumber($zh - begin, "", 2)), "scoSeconds": (+$fnumber(taken, "", 2))}]
}

/// The deciding mark of an issue while a Decide waits for SCO: $lb(option, user, since, SCO's answer for the issue
/// when Sam decided[, 1 when the Decide has answered 202 and the keeper finishes it]), or "". A mark counts for
/// MARKSECONDS (older, its process is gone), a mark handed to the keeper for CLOSESECONDS.
ClassMethod Deciding(issueUid As %String) As %List
{
    set mark = $get(^HolidayRush("deciding", issueUid))
    quit:(mark = "") ""
    quit:(..Now() - $list(mark, 3) > $select($listget(mark, 5): ..#CLOSESECONDS, 1: ..#MARKSECONDS)) ""
    quit mark
}

/// The keeper's part of a Decide whose process no longer waits for SCO (it answered 202, or it is gone): called every
/// second with the lock of the issue's mark held. SCO has closed the issue: the user who decided (the mark's) becomes
/// its resolution user, the row is decided; the mark still counts: nothing yet; the mark no longer counts: the decision
/// was not taken, the row gets the reason. The mark goes in both ends, and when the issue is gone.
ClassMethod FinishLate(issueUid As %String)
{
    set mark = $get(^HolidayRush("deciding", issueUid))
    quit:(mark = "")
    set status = ""
    &sql(SELECT status INTO :status FROM SC_Data.Issue WHERE uid = :issueUid)
    if SQLCODE = 100 kill ^HolidayRush("deciding", issueUid) quit
    if status = "closed" {
        do ##class(HolidayRush.Morning.ScoCalls).SetResolutionUser(issueUid)
        kill ^HolidayRush("deciding", issueUid)
        quit
    }
    // a purchase order SCO did not take: the reason the analysis process wrote stays (step close)
    if $data(^HolidayRush("decideFailed", issueUid)) kill ^HolidayRush("deciding", issueUid) quit
    quit:(..Deciding(issueUid) '= "")
    set ^HolidayRush("decideFailed", issueUid) = $lb($list(mark, 1), "SCO has not closed issue "_issueUid_" in "_$select($listget(mark, 5): ..#CLOSESECONDS, 1: ..#MARKSECONDS)_" s")
    kill ^HolidayRush("deciding", issueUid)
}

/// For the checks only (POST /morning/close-delay, HolidayRush_Run): the seconds the analysis process waits before it
/// closes the next decided issue, then 0 again; a delay not used in 2 minutes is dropped.
ClassMethod CloseDelay() As %Integer
{
    set delay = $get(^HolidayRush("closeDelay"))
    kill ^HolidayRush("closeDelay")
    quit:(delay = "") 0
    quit:(..Now() - $list(delay, 2) > 120) 0
    quit +$list(delay, 1)
}

/// POST /morning/close-delay {"seconds": n}: for the checks of a Decide that SCO closes late, the next close of a
/// decided issue waits n seconds (0 to 90). Needs the resource HolidayRush_Run (not Sam's).
ClassMethod SetCloseDelay(seconds) As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Run", "USE") quit [403, {"error": "The close delay is for the checks: it needs the resource HolidayRush_Run"}]
    if $isobject(seconds) || (seconds '? 1.2N) || (seconds > 90) quit [400, {"reason": "badRequest", "error": "seconds is a whole number from 0 to 90"}]
    set ^HolidayRush("closeDelay") = $lb(+seconds, ..Now())
    quit [200, {"closeDelay": (+seconds)}]
}

/// Seconds since 1840-12-31 UTC.
ClassMethod Now() As %Numeric
{
    set ts = $ztimestamp
    quit $piece(ts, ",") * 86400 + $piece(ts, ",", 2)
}

/// Start over for Sam: a request to the keeper of the state (HolidayRush.Morning.Keeper), which alone runs the SCO KPI
/// issue step; this call does not call SCO. Requests while a start over runs are one. Needs the resource
/// HolidayRush_Decide. Returns [202, {"state": "resetting"}].
ClassMethod StartOver() As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Decide", "USE") quit [403, {"error": "Start over needs the resource HolidayRush_Decide"}]
    do ##class(HolidayRush.Morning.Keeper).Request()
    quit [202, {"state": "resetting"}]
}

/// Full reset: SCO closes every issue of the KPI that is not closed (its workflow task is cancelled, about 5 s each) and
/// deletes the issues of the KPI; the rules go back to their defaults; then Refresh opens the issues again with new
/// analyses. For the install and the checks: it needs the resource HolidayRush_Run (the SCO KPI issue step does not run
/// for Sam, even with the roles of the SCO REST API).
ClassMethod FullReset() As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Run", "USE") quit [403, {"error": "The full reset needs the resource HolidayRush_Run (superuser has it; Sam starts over through the keeper)"}]
    set kpi = ..#KPI, uids = ""
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, status FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = ?", kpi)
    while rs.%Next() {
        if rs.status '= "closed" do ##class(HolidayRush.Morning.ScoCalls).Close(rs.uid)
        set uids = uids_$lb(rs.uid)
    }
    for i = 1:1:$listlength(uids) do ##class(HolidayRush.Morning.ScoCalls).Delete($list(uids, i))
    // the rules back to their defaults, the page's state with them
    kill ^HolidayRush("rules"), ^HolidayRush("decideFailed")
    do ##class(HolidayRush.Morning.Keeper).Clear()
    quit [200, {"deleted": ($listlength(uids)), "refresh": (..Refresh())}]
}

/// An issue uid as a visitor may send it: Latin letters, digits and dashes, 1 to 64 characters (SCO writes GUIDs).
ClassMethod IsIssueUid(uid As %String) As %Boolean
{
    quit '$isobject(uid) && (uid '= "") && ($length(uid) <= 64) && ($translate(uid, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-") = "")
}

/// The answer of the SCO data API for one issue of the KPI (the same as GET /api/SC/scdata/v1/issues/{uid}).
/// <var>seat</var>: the visitor's demo seat, whose issues alone he reads (another one: 403); "" for Sam's own page.
ClassMethod Issue(issueUid As %String, seat As %String = "") As %DynamicArray
{
    if '..IsIssueUid(issueUid) quit [400, {"reason": "badRequest", "error": "the uid of a decision issue: letters, digits and dashes, up to 64 characters"}]
    set id = "", kpi = ..#KPI
    if seat '= "" {
        set refused = ##class(HolidayRush.Morning.Seats).Owns(seat, issueUid, .id)
        if $isobject(refused) quit refused
    } else {
        &sql(SELECT ID INTO :id FROM SC_Data.Issue WHERE uid = :issueUid AND triggerType = 'KPI' AND triggerObjectId = :kpi)
        if id = "" quit [404, {"error": ("No decision issue "_issueUid)}]
    }
    // while a Decide waits for SCO, SCO answers for the issue only once it has closed it: the answer SCO gave when Sam
    // decided, with the deciding mark
    set mark = ..Deciding(issueUid)
    quit:(mark = "") [200, (##class(HolidayRush.Morning.ScoCalls).Issue(issueUid))]
    set answer = {}.%FromJSON($list(mark, 4))
    set answer.deciding = {"option": ($list(mark, 1)), "user": ($list(mark, 2)), "seconds": (+$fnumber(..Now() - $list(mark, 3), "", 1))}
    quit [200, (answer)]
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
/// recommended flag of the SCO options is the one for customer first, the default. The supplier of the orders
/// (supplier in the analysis data) is the one of the purchase order Sam's choice writes to SCO. Returns JSON.
ClassMethod Options(key As %String) As %String [ Language = python ]
{
import datetime as D, json, math, iris

me = iris.cls("HolidayRush.Morning.Decisions")
count = iris.cls("HolidayRush.Morning.UsableStock")
window = int(me._GetParameter("WINDOWDAYS"))
kind, _, comp = key.partition("-")
if kind == "5":
    return me.DampOptions(key)
if kind == "3":
    return me.LotOptions(key)
if kind == "4":
    return me.PastDueOptions(key)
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
    options.append({"number": "2", "name": "Order only up to the SCO upper threshold: {} units".format(num(q2))[:64], "effect": e,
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
       "open purchases {} (counted on requested delivery dates + cautious delay). Chain: plan {} {} -> {} -> {} ({}, the supplier with "
       "the most deliveries of this item), lead {} days + {} days cautious delay (80th percentile of its deliveries; {:.0f}% on time, task 1 KPI).").format(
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
# the supplier of an order: the purchase order of Sam's choice (HolidayRush.Morning.Order) takes it from here
data = {"key": key, "baskets": total, "basis": "plan", "cantSave": cant, "window": [arrival.isoformat(), last.isoformat()],
        "inWindow": in_week, "afterWindow": after_week, "recommendedBy": by, "recommendedFlagFor": "customer first", "delay": "cautious",
        "supplier": f["supplier"]}
title = "Order now: {} {}, {} plan baskets short, decide by {}".format(comp, f["name"], num(total), fmt(iso(f["deadline"])))
# the fields of the SCO analysis hold 512 characters (option name 64, issue description 128): a longer text is an error
long = [n for n, v in [("rootCause", why), ("impact", impact), ("supportingData", json.dumps(data, separators=(",", ":")))]
        + [("option " + o["number"], o["description"]) for o in options] if len(v) > 512]
long += ["recommendation"] if len(recommendation) > 128 else []
long += ["option name " + o["number"] for o in options if len(o["name"]) > 64]
long += ["supportingData of option " + o["number"] for o in options if len(json.dumps(o["effect"], separators=(",", ":"))) > 512]
if long:
    return json.dumps({"error": "too long for the SCO analysis: " + ", ".join(long)})
return json.dumps({"key": key, "issueDescription": title[:128], "severity": 3 if f["deadlineToday"] else 2, "urgency": 3 if f["deadlineToday"] else 1,
                   "rootCause": why, "impact": impact, "recommendation": recommendation, "supportingData": data, "options": options})
}

/// The decision records of the count for Refresh: type 1 with baskets at stake (a component below its threshold that the
/// plan still covers is only watched); type 3 in four rows (LotRows); type 4 in one row; and the stakes of type 2
/// (ShipmentStakes, when <var>stakes</var> is 1). Returns {records, shipmentStakes, watch}: watch, the components below
/// their lower threshold that limit no plan basket (not decisions: no issue, not in the strip).
ClassMethod Records(stakes As %Boolean = 1) As %String [ Language = python ]
{
import json, iris

me = iris.cls("HolidayRush.Morning.Decisions")
c = json.loads(iris.cls("HolidayRush.Morning.UsableStock").Count("", "cautious", 1, "consume", 2))
out, watch = [], []
for f in c["findings"]:
    if f["type"] == 1 and f["baskets"] == 0:
        # below its lower threshold, but the plan is covered: watched, not a decision
        watch.append({"item": f["id"], "name": f["name"], "usableOnHand": f["usableOnHand"], "lowerThreshold": f["lowerThreshold"],
                      "upperThreshold": f["upperThreshold"], "inTransit": f["inTransit"], "openPurchases": f["openPurchases"]})
    if f["type"] == 1 and f["baskets"] > 0:
        out.append({"uid": f["key"], "type": 1, "objectType": "Product", "objectId": f["id"], "label": f["id"] + " " + f["name"],
                    "baskets": f["baskets"], "basis": "plan", "deadline": f["deadline"], "usd": 0})
    elif f["type"] == 4:
        out.append({"uid": f["key"], "type": 4, "objectType": "SalesOrder", "objectId": "pastDue",
                    "label": "{} store orders past their ship date".format(f["orders"]), "baskets": f["baskets"], "basis": "orders",
                    "deadline": f["deadline"], "usd": f["usd"]})
rows = json.loads(me.LotRows(json.dumps({"asOf": c["asOf"], "lotsExact": c["lotsExact"], "price": c["price"]})))
for key, r in rows.items():
    out.append({"uid": key, "type": 3, "objectType": "ProductInventory", "objectId": key[2:], "label": r["name"], "baskets": 0,
                "basis": "stock", "deadline": r["deadline"], "usd": r["usd"]})
# type 5: the first very damp day of the forecast in the week from asOf, with goods sensitive to damp air on the shelf
damp = json.loads(me.DampDay(c["asOf"]))
if damp.get("day") and damp["exposed"]["lots"] > 0:
    out.append({"uid": "5-" + damp["day"], "type": 5, "objectType": "HumidityDay", "objectId": damp["humidityDay"],
                "label": "Damp air on {}: {} h at {}%+".format(damp["dayText"], damp["veryDampHours"], damp["threshold"]), "baskets": 0,
                "basis": "stock", "deadline": damp["deadline"], "usd": damp["exposed"]["usd"]})
# type 2 only with a stake: the shipments in transit of each supplier and what they hold (ShipmentStakes)
held = json.loads(me.ShipmentStakes(json.dumps({"asOf": c["asOf"], "orders": c["orders"], "orderBaskets": c["orderBaskets"],
                                                "plan": c["plan"], "suppliers": c["suppliers"]}))) if int(stakes) else {}
return json.dumps({"records": out, "shipmentStakes": held, "watch": watch})
}

/// Type 2, shipments that hold orders, by the rule of the stake: for each supplier with shipments in transit, (a) what
/// its cautious delay costs - store orders and plan baskets that assemble with its shipments on their ETA and not with
/// the delay; (b) when some of its shipments are later than any delivery of the data, what does not assemble without
/// them. A supplier is a decision only when (a) or (b) loses an order or a plan basket; otherwise the dependency is a
/// line of the first tier. Returns {supplier: {inTransit, stakeOfCautiousDelay {orders, baskets, planBaskets},
/// laterThanAnyDelivery, stakeWithoutThose, stake}}.
ClassMethod ShipmentStakes(count As %String) As %String [ Language = python ]
{
import datetime as D, json, iris

c = json.loads(count)
cnt = iris.cls("HolidayRush.Morning.UsableStock")
as_of = D.date.fromisoformat(c["asOf"])
day = lambda v: D.date.fromisoformat(str(v)[:10])
transit, beyond = {}, 0
for r in iris.sql.exec("SELECT uid, supplierId, status, estimatedTimeOfArrival, actualTimeOfArrival FROM SC_Data.SupplyShipment"):
    uid, sup, status, eta, actual = r
    if actual:
        beyond = max(beyond, (day(actual) - day(eta)).days)
    if str(status).upper() == "SHIPPED":
        transit.setdefault(sup, []).append((uid, day(eta)))


def stake(worse, better):
    """Store orders short in worse and not in better, their baskets, and the plan baskets worse lacks more."""
    us = [u for u, o in worse["orders"].items() if o["status"] == "short" and better["orders"].get(u, {}).get("status") != "short"]
    return {"orders": len(us), "baskets": round(sum(c["orderBaskets"].get(u, 0) for u in us)),
            "planBaskets": round(worse["plan"]["shortExact"] - better["plan"]["shortExact"], 1)}


def what_if(shifts):
    return json.loads(cnt.Count("", "cautious", 1, "consume", 1, "", "", "", json.dumps(shifts)))


out = {}
for sup in sorted(transit):
    allow = c["suppliers"].get(sup, {}).get("allowanceDays", 0)
    a = stake(c, what_if({u: -allow for u, _ in transit[sup]}))
    late = [u for u, eta in transit[sup] if eta <= as_of - D.timedelta(days=beyond)]
    b = stake(what_if({u: 10000 for u in late}), c) if late else None
    hit = any(x and (x["orders"] or x["planBaskets"] > 0) for x in (a, b))
    out[sup] = {"inTransit": len(transit[sup]), "stakeOfCautiousDelay": a, "laterThanAnyDelivery": len(late), "stakeWithoutThose": b, "stake": hit}
return json.dumps(out)
}

/// The four rows of type 3 from the lots of the count (JSON {asOf, lotsExact, price}): lots that will not ship before
/// their ship-by day, the day this week (to the Sunday of the screen's week) or later; lots already past it; expired
/// lots. Each row: its lots, units and dollars at the purchase price, its first ship-by day and its deadline.
ClassMethod LotRows(count As %String) As %String [ Language = python ]
{
import datetime as D, json

c = json.loads(count)
as_of = D.date.fromisoformat(c["asOf"])
sunday = (as_of + D.timedelta(days=(7 - as_of.weekday()) % 7 + 6)).isoformat()
lots, price = c["lotsExact"], c["price"]
rows = [("3-boundaryThisWeek", "Lots that will not ship, ship-by day this week", lambda x: x["status"] == "wontMakeIt" and x["boundary"] <= sunday),
        ("3-boundaryLater", "Lots that will not ship, ship-by day later", lambda x: x["status"] == "wontMakeIt" and x["boundary"] > sunday),
        ("3-pastBoundary", "Lots past their ship-by day", lambda x: x["status"] == "pastBoundary"),
        ("3-expired", "Expired lots", lambda x: x["status"] == "expired")]
out = {}
for key, name, pick in rows:
    ids = sorted(i for i, x in lots.items() if pick(x))
    if not ids:
        continue
    first = min(lots[i]["boundary"] for i in ids)
    out[key] = {"name": name, "ids": ids, "lots": len(ids), "units": round(sum(lots[i]["left"] for i in ids)),
                "usd": round(sum(lots[i]["left"] * price.get(lots[i]["comp"], 0) for i in ids), 2),
                "items": sorted({lots[i]["comp"] for i in ids}), "firstBoundary": first,
                "deadline": max(as_of.isoformat(), first) if key in ("3-boundaryThisWeek", "3-boundaryLater") else as_of.isoformat()}
return json.dumps(out)
}

/// The options of a type 3 row with their effects, in units and dollars at the purchase price: keep (nothing ships, the
/// row stays), write off (the row goes today), offer to stores that take 14 days of shelf life (the rule's 21 minus a
/// week) - a what-if of the count with those lots usable 7 days longer: what more leaves the whole warehouse (they take
/// the place of other lots), what leaves from the row's own lots, the plan baskets it closes. Two options a row: before
/// the ship-by day keep / offer; past it write off / offer; expired write off / keep. Recommended: customer first - more
/// plan baskets, then fewer dollars that do not leave; cheapest - fewer such dollars, then more baskets; else option 1.
ClassMethod LotOptions(key As %String) As %String [ Language = python ]
{
import datetime as D, json, math, iris

me = iris.cls("HolidayRush.Morning.Decisions")
count = iris.cls("HolidayRush.Morning.UsableStock")
base = json.loads(count.Count("", "cautious", 1, "consume", 2))
rows = json.loads(me.LotRows(json.dumps({"asOf": base["asOf"], "lotsExact": base["lotsExact"], "price": base["price"]})))
r = rows.get(key)
if not r:
    return json.dumps({"error": "the count finds no decision " + key})
as_of = D.date.fromisoformat(base["asOf"])
lots, price = base["lotsExact"], base["price"]
offer_days = int(count._GetParameter("MINDAYS")) - 7
rnd = lambda x: int(math.floor(round(x, 6) + 0.5))
num = lambda v: "{:,}".format(v)
fmt = lambda t: D.date.fromisoformat(t).strftime("%a %d %b").replace(" 0", " ")
row = {"units": r["units"], "usd": r["usd"]}
zero = {"units": 0, "usd": 0.0}
notes = []


def gain(ids, w):
    u = sum(lots[i]["left"] - w[i]["left"] for i in ids)
    d = sum((lots[i]["left"] - w[i]["left"]) * price.get(lots[i]["comp"], 0) for i in ids)
    if u < -0.5:
        notes.append("negative")
    return zero if u < 0.5 else {"units": round(u), "usd": round(d, 2)}


def offer():
    w = json.loads(count.Count("", "cautious", 1, "consume", 2, "", "", json.dumps({"days": offer_days, "lots": r["ids"]})))
    ships, own = gain(list(lots), w["lotsExact"]), gain(r["ids"], w["lotsExact"])
    return {"kind": "offer", "ships": ships, "writtenOff": zero, "stays": {"units": row["units"] - ships["units"], "usd": round(row["usd"] - ships["usd"], 2)},
            "planBaskets": rnd(base["plan"]["shortExact"] - w["plan"]["shortExact"]), "lossUsd": round(row["usd"] - ships["usd"], 2),
            "rowShips": own, "shelfLifeDays": offer_days, "dueBy": r["deadline"]}


keep = {"kind": "keep", "ships": zero, "writtenOff": zero, "stays": row, "planBaskets": 0, "lossUsd": row["usd"],
        "dueBy": None if key == "3-expired" else r["firstBoundary"]}
write_off = {"kind": "writeOff", "ships": zero, "writtenOff": row, "stays": zero, "planBaskets": 0, "lossUsd": row["usd"], "dueBy": as_of.isoformat()}
kinds = {"3-boundaryThisWeek": ("keep", "offer"), "3-boundaryLater": ("keep", "offer"), "3-pastBoundary": ("writeOff", "offer"),
         "3-expired": ("writeOff", "keep")}[key]
what = {"3-boundaryThisWeek": "they reach their ship-by day this week", "3-boundaryLater": "they reach their ship-by day later",
        "3-pastBoundary": "they are already past their ship-by day", "3-expired": "they are expired"}[key]
lot_text = "{} lots, {} units, ${:,.2f}".format(r["lots"], num(r["units"]), r["usd"])
options = []
for n, k in enumerate(kinds, 1):
    if k == "keep":
        e = keep
        name = "Keep them in the count" if key == "3-expired" else "Keep them for orders until {}".format(fmt(r["firstBoundary"]))
        text = ("Keep the {}: nothing more ships and none are written off today; {} units (${:,.2f}) stay without an order{}.").format(
            lot_text, num(row["units"]), row["usd"], "" if key == "3-expired" else ", and they can still go to orders until " + fmt(r["firstBoundary"]))
    elif k == "writeOff":
        e = write_off
        name = "Write them off today"
        text = "Write off the {} today: ${:,.2f} at the purchase price; nothing more ships.".format(lot_text, row["usd"])
    else:
        e = offer()
        name = "Offer them to stores that accept {} days of shelf life".format(offer_days)
        # the lots of the row that ship take the place of other lots only when they are at least one unit more than what leaves
        displaced = ", the rest of them take the place of other lots" if e["rowShips"]["units"] - e["ships"]["units"] >= 1 else ""
        text = ("Offer the {} to stores that take {} days of shelf life instead of 21. In all {} more units leave the warehouse (${:,.2f}); "
                "{} units of these lots ship{}; {} units (${:,.2f}) stay; plan baskets closed: {}.").format(
            lot_text, offer_days, num(e["ships"]["units"]), e["ships"]["usd"], num(e["rowShips"]["units"]), displaced, num(e["stays"]["units"]), e["stays"]["usd"],
            num(e["planBaskets"]))
    options.append({"number": str(n), "name": name[:64], "effect": e, "description": text,
                    "costImpact": e["writtenOff"]["usd"], "timeImpact": 0, "feasibility": 1})
by = {"customer first": min(options, key=lambda o: (-o["effect"]["planBaskets"], o["effect"]["lossUsd"], int(o["number"])))["number"],
      "cheapest": min(options, key=lambda o: (o["effect"]["lossUsd"], -o["effect"]["planBaskets"], int(o["number"])))["number"]}
for o in options:
    o["recommended"] = 1 if o["number"] == by["customer first"] else 0
recommendation = "Customer first: option {}. Cheapest: option {}.".format(by["customer first"], by["cheapest"])
why = ("KPI MorningDecisions: {} - {}. Stock ships by expiration date, the earliest lots first, and store orders past due go first: these lots "
       "are already first in line for every order and plan day before their ship-by day (21 days of shelf life left), so there is nothing to "
       "reserve them for. Dollars at the average purchase price.").format(lot_text, what)
if key == "3-pastBoundary":
    # a lot ships today at 14 days of shelf life when it expires 14 days from now or later: its ship-by day is a week ago or later
    edge = (as_of - D.timedelta(days=int(count._GetParameter("MINDAYS")) - offer_days)).isoformat()
    why += " At {} days of shelf life, {} of these {} lots can ship today.".format(offer_days, sum(1 for i in r["ids"] if lots[i]["boundary"] >= edge), r["lots"])
impact = "{} items: {}. First ship-by day {}.".format(len(r["items"]), ", ".join(r["items"]), fmt(r["firstBoundary"]))
# the lots that will not ship that came on the weekend's deliveries, by supplier: the table WeekendReceipt (the delivery
# records of Monday; empty on the contest snapshot, and then nothing is said)
came = {lot: sup for lot, sup in iris.sql.exec("SELECT lotId, supplierId FROM SC_Data.WeekendReceipt")}
if came and key in ("3-boundaryThisWeek", "3-boundaryLater"):
    by_sup = {}
    for i in r["ids"]:
        if i in came:
            by_sup[came[i]] = by_sup.get(came[i], 0) + 1
    if by_sup:
        sup_name = {uid: n for uid, n in iris.sql.exec("SELECT uid, %EXACT(name) FROM SC_Data.Supplier")}
        parts = ["{} ({})".format(sup_name.get(s, s), k) for s, k in sorted(by_sup.items(), key=lambda x: (-x[1], x[0]))]
        impact += " {} of these {} lots came on the weekend's deliveries, from {}.".format(
            num(sum(by_sup.values())), num(r["lots"]), parts[0] if len(parts) == 1 else ", ".join(parts[:-1]) + " and " + parts[-1])
    else:
        impact += " None of these {} lots came on the weekend's deliveries.".format(num(r["lots"]))
data = {"key": key, "baskets": 0, "basis": "stock", "row": {"lots": r["lots"], "units": r["units"], "usd": r["usd"], "firstBoundary": r["firstBoundary"]},
        "recommendedBy": by, "recommendedFlagFor": "customer first"}
if notes:
    data["negativeShipsShownAsZero"] = True
title = "{}: {}, ${:,.2f}".format(r["name"], "{} lots".format(r["lots"]), r["usd"])
long = [n for n, v in [("rootCause", why), ("impact", impact), ("supportingData", json.dumps(data, separators=(",", ":")))]
        + [("option " + o["number"], o["description"]) for o in options] if len(v) > 512]
long += ["recommendation"] if len(recommendation) > 128 else []
long += ["option name " + o["number"] for o in options if len(o["name"]) > 64]
long += ["supportingData of option " + o["number"] for o in options if len(json.dumps(o["effect"], separators=(",", ":"))) > 512]
if long:
    return json.dumps({"error": "too long for the SCO analysis: " + ", ".join(long)})
return json.dumps({"key": key, "issueDescription": title[:128], "severity": 2, "urgency": 3 if r["deadline"] <= as_of.isoformat() else 1,
                   "rootCause": why, "impact": impact, "recommendation": recommendation, "supportingData": data, "options": options})
}

/// The options of the store orders past their ship date: ship today first - the orders that assemble from the shelf
/// today ship, the others stay late; tell the stores - none ships, all stay late. Effects in orders, baskets, stores
/// and dollars; no dollars to pay in either. Recommended under both rules: ship today first if any order ships, else
/// tell the stores. The count serves these orders first: the other numbers of the screen are counted after them.
ClassMethod PastDueOptions(key As %String) As %String [ Language = python ]
{
import json, iris

count = iris.cls("HolidayRush.Morning.UsableStock")
base = json.loads(count.Count("", "cautious", 1, "consume", 2))
f = next((x for x in base["findings"] if x["key"] == key), None)
if not f:
    return json.dumps({"error": "the count finds no decision " + key})
orders = base["pastDueOrders"]
num = lambda v: "{:,}".format(v)


def grp(us):
    return {"orders": len(us), "baskets": round(sum(orders[u]["baskets"] for u in us)), "stores": len({orders[u]["store"] for u in us}),
            "usd": round(sum(orders[u]["usd"] for u in us), 2)}


ship = [u for u in f["ids"] if orders[u]["status"] == "fromStock"]
rest = [u for u in f["ids"] if orders[u]["status"] != "fromStock"]
e1 = {"kind": "shipToday", "ships": grp(ship), "staysLate": grp(rest), "dueBy": base["asOf"]}
e2 = {"kind": "warn", "ships": grp([]), "staysLate": grp(f["ids"]), "dueBy": base["asOf"]}
options = [{"number": "1", "name": "Ship them today, first", "effect": e1, "costImpact": 0, "timeImpact": 0, "feasibility": 1,
            "description": ("Ship today, before any other order: {} orders, {} baskets to {} stores (${:,.2f}) assemble from the shelf; "
                            "{} orders stay late.").format(num(e1["ships"]["orders"]), num(e1["ships"]["baskets"]), e1["ships"]["stores"],
                                                          e1["ships"]["usd"], num(e1["staysLate"]["orders"]))},
           {"number": "2", "name": "Tell the stores a new date", "effect": e2, "costImpact": 0, "timeImpact": 0, "feasibility": 1,
            "description": "Tell the {} stores a new date: none of the {} orders ships today; {} baskets stay late.".format(
                e2["staysLate"]["stores"], num(e2["staysLate"]["orders"]), num(e2["staysLate"]["baskets"]))}]
pick = "1" if e1["ships"]["orders"] > 0 else "2"
by = {"customer first": pick, "cheapest": pick}
for o in options:
    o["recommended"] = 1 if o["number"] == pick else 0
recommendation = "Customer first: option {}. Cheapest: option {}.".format(pick, pick)
pd = base["openOrders"]["pastDue"]
why = ("KPI MorningDecisions: {} store orders are past their ship date ({} not started, {} the rest of partly shipped orders), {} baskets, "
       "{} stores, ${:,.2f}. The count serves them first: this week's orders and the plan on this screen are counted after them.").format(
    num(f["orders"]), num(f["orders"] - pd["partlyShipped"]["orders"]), num(pd["partlyShipped"]["orders"]), num(f["baskets"]), f["stores"], f["usd"])
# Monday: the orders past due on Friday's snapshot (HolidayRush.Morning.Baseline)
friday = set(json.loads(iris.cls("HolidayRush.Morning.Baseline").FridayPastDue() or "[]"))
if friday and set(f["ids"]) == friday:
    why += " These are the same {} orders that were past due on Friday's snapshot.".format(num(f["orders"]))
elif friday & set(f["ids"]):
    why += " {} of these {} orders were already past due on Friday's snapshot.".format(num(len(friday & set(f["ids"]))), num(f["orders"]))
impact = "{} of the {} orders assemble from the shelf today; {} lack an item.".format(num(len(ship)), num(f["orders"]), num(len(rest)))
data = {"key": key, "baskets": f["baskets"], "basis": "orders", "orders": f["orders"], "stores": f["stores"], "usd": f["usd"],
        "recommendedBy": by, "recommendedFlagFor": "customer first"}
title = "{} store orders past their ship date: {} baskets, {} stores".format(num(f["orders"]), num(f["baskets"]), f["stores"])
long = [n for n, v in [("rootCause", why), ("impact", impact), ("supportingData", json.dumps(data, separators=(",", ":")))]
        + [("option " + o["number"], o["description"]) for o in options] if len(v) > 512]
long += ["supportingData of option " + o["number"] for o in options if len(json.dumps(o["effect"], separators=(",", ":"))) > 512]
if long:
    return json.dumps({"error": "too long for the SCO analysis: " + ", ".join(long)})
return json.dumps({"key": key, "issueDescription": title[:128], "severity": 2, "urgency": 3, "rootCause": why, "impact": impact,
                   "recommendation": recommendation, "supportingData": data, "options": options})
}

/// The damp-air row of the screen: the first day of the humidity feed's forecast from asOf to asOf + 7 with very damp
/// hours (SC_Data.HumidityDay of the warehouse), the other damp days of that week, the open SCO issue of task 3 for the
/// day, the source of the forecast, and the goods sensitive to damp air on the shelf on asOf (lots with units left,
/// not expired; dollars at the average purchase price; those that can ship by the 21-day rule apart). The deadline: the
/// day of the first damp hour, the day before when that hour is before 07:00, not before asOf. Returns JSON ({} without
/// a damp day).
ClassMethod DampDay(asOf As %String) As %String [ Language = python ]
{
import collections, datetime as D, json, iris

me = iris.cls("HolidayRush.Morning.Decisions")
feed = iris.cls("HolidayRush.Humidity.Feed")
location, threshold = feed._GetParameter("LOCATION"), int(feed._GetParameter("THRESHOLD"))
a0 = D.date.fromisoformat(asOf)
days = []
for r in iris.sql.exec("SELECT uid, %ODBCOUT(forecastDay), veryDampHours, %ODBCOUT(firstDampHour), peakHumidity FROM SC_Data.HumidityDay WHERE locationId = ? AND veryDampHours > 0 ORDER BY forecastDay", location):
    t = D.date.fromisoformat(str(r[1])[:10])
    if a0 <= t <= a0 + D.timedelta(days=7):
        days.append({"uid": r[0], "day": t.isoformat(), "hours": int(r[2]), "first": str(r[3])[:19], "peak": int(r[4])})
if not days:
    return json.dumps({})
d = days[0]
first = D.datetime.fromisoformat(d["first"])
deadline = max(a0, first.date() - D.timedelta(days=1) if first.hour < int(feed._GetParameter("REPLAYHOUR")) else first.date())
sources = sorted({str(r[0]) for r in iris.sql.exec("SELECT DISTINCT %EXACT(source) FROM SC_Data.HumidityReading WHERE locationId = ?", location)})
issue = [r[0] for r in iris.sql.exec("SELECT uid FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = 'WarehouseDampHours' AND impactedObjectId = ? AND status <> 'closed'", d["uid"])]
# the goods sensitive to damp air and what of them is on the shelf
items = set(str(me._GetParameter("DAMPITEMS")).split(","))
names = {}
for r in iris.sql.exec("SELECT uid, name, productCategory FROM SC_Data.Product"):
    if r[2] == me._GetParameter("DAMPCATEGORY") or r[0] in items:
        names[r[0]] = r[1]
value, qty = collections.Counter(), collections.Counter()
# the purchase price of the data: the app's own orders (Sam's choices, HolidayRush.Morning.Order) are left out
mine = iris.cls("HolidayRush.Morning.Order")._GetParameter("PREFIX")
for r in iris.sql.exec("SELECT productId, quantity, value, purchaseOrderId FROM SC_Data.PurchaseOrderLine"):
    if str(r[3] or "").startswith(mine):
        continue
    value[r[0]] += float(r[2] or 0)
    qty[r[0]] += float(r[1] or 0)
price = {c: value[c] / qty[c] for c in qty if qty[c]}
start = a0.isoformat() + " 00:00:00"
edge = (a0 + D.timedelta(days=int(iris.cls("HolidayRush.Morning.UsableStock")._GetParameter("MINDAYS")))).isoformat() + " 00:00:00"
by = {}
total = {"lots": 0, "units": 0.0, "usd": 0.0}
ship = {"lots": 0, "units": 0.0, "usd": 0.0}
for r in iris.sql.exec("SELECT productId, quantity, expirationDate FROM SC_Data.ProductInventory WHERE siteLocationId = ? AND quantity > 0", location):
    p, q, exp = r[0], float(r[1]), str(r[2] or "")[:19]
    if p not in names or (exp and exp < start):
        continue
    v = q * price.get(p, 0.0)
    b = by.setdefault(p, [0, 0.0, 0.0])
    b[0], b[1], b[2] = b[0] + 1, b[1] + q, b[2] + v
    total["lots"], total["units"], total["usd"] = total["lots"] + 1, total["units"] + q, total["usd"] + v
    if not exp or exp >= edge:
        ship["lots"], ship["units"], ship["usd"] = ship["lots"] + 1, ship["units"] + q, ship["usd"] + v
fix = lambda x: {"lots": x["lots"], "units": round(x["units"]), "usd": round(x["usd"], 2)}
return json.dumps({"day": d["day"], "dayText": D.date.fromisoformat(d["day"]).strftime("%a %d %b").replace(" 0", " "), "humidityDay": d["uid"],
                   "veryDampHours": d["hours"], "firstDampHour": d["first"], "peakHumidity": d["peak"], "threshold": threshold,
                   "deadline": deadline.isoformat(), "otherDampDays": [x["day"] for x in days[1:]], "humidityIssue": issue[0] if issue else None,
                   "weatherSource": ",".join(sources), "exposed": fix(total), "canShip": fix(ship),
                   "byItem": {p: [b[0], round(b[1]), round(b[2], 2)] for p, b in sorted(by.items())}, "names": {p: names[p] for p in sorted(by)}})
}

/// The options of the damp-air row: cover the goods sensitive to damp air before the first damp hour, or leave them.
/// The numbers are what lies on the shelf today, not a loss saved: the data has no measure of spoilage by damp air
/// and the count does not change with it. No dollars to pay in either. Recommended under both rules: cover (more
/// dollars covered; option 1 on a tie).
ClassMethod DampOptions(key As %String) As %String [ Language = python ]
{
import datetime as D, json, iris

me = iris.cls("HolidayRush.Morning.Decisions")
as_of = iris.cls("HolidayRush.AsOf").Date()
d = json.loads(me.DampDay(as_of))
if not d.get("day") or "5-" + d["day"] != key:
    return json.dumps({"error": "the forecast has no damp day " + key})
num = lambda v: "{:,}".format(v)
fmt = lambda t: D.date.fromisoformat(t).strftime("%a %d %b").replace(" 0", " ")
x, zero = d["exposed"], {"lots": 0, "units": 0, "usd": 0.0}
goods = "{} lots, {} units, ${:,.2f}".format(x["lots"], num(x["units"]), x["usd"])
hour = d["firstDampHour"][11:16]
e1 = {"kind": "cover", "covered": x, "leftOpen": zero, "dueBy": d["deadline"], "byItem": d["byItem"]}
e2 = {"kind": "leave", "covered": zero, "leftOpen": x, "dueBy": None}
options = [{"number": "1", "name": "Cover the goods sensitive to damp air by {}".format(fmt(d["deadline"]))[:64], "effect": e1, "costImpact": 0,
            "timeImpact": 0, "feasibility": 1,
            "description": "Cover {} of cookies and candy canes before {} on {}: {} of them can still ship by the 21-day rule.".format(
                goods, hour, fmt(d["day"]), "{} lots, {} units".format(d["canShip"]["lots"], num(d["canShip"]["units"])))},
           {"number": "2", "name": "Leave them as they are", "effect": e2, "costImpact": 0, "timeImpact": 0, "feasibility": 1,
            "description": "Leave the {} as they are through the damp hours of {}.".format(goods, fmt(d["day"]))}]
by = {"customer first": min(options, key=lambda o: (-o["effect"]["covered"]["usd"], int(o["number"])))["number"],
      "cheapest": min(options, key=lambda o: (o["costImpact"], -o["effect"]["covered"]["usd"], int(o["number"])))["number"]}
for o in options:
    o["recommended"] = 1 if o["number"] == by["customer first"] else 0
recommendation = "Customer first: option {}. Cheapest: option {}.".format(by["customer first"], by["cheapest"])
src = {"sample": "sample weather data", "saved": "saved forecast, Open-Meteo", "open-meteo": "live forecast, Open-Meteo"}.get(d["weatherSource"], d["weatherSource"])
why = ("KPI MorningDecisions: very damp air ({}%+ humidity) on {}: {} h from {}, peak {}% ({}){}. Goods sensitive to damp air (CrunchCo rule: "
       "category Cookies and Candy Canes) on the shelf: {}. The number is what lies on the shelf, not a loss: the data has no measure of "
       "spoilage by damp air. Shipping them first is no option: stock already ships by expiration date, the earliest lots first.").format(
    d["threshold"], fmt(d["day"]), d["veryDampHours"], hour, d["peakHumidity"], src,
    "; damp too on " + ", ".join(fmt(t) for t in d["otherDampDays"]) if d["otherDampDays"] else "", goods)
impact = "; ".join("{} {}: {} lots, {} units".format(p, d["names"][p], v[0], num(v[1])) for p, v in d["byItem"].items()) + "."
data = {"key": key, "exposed": x, "canShip": d["canShip"], "veryDampHours": d["veryDampHours"], "firstDampHour": d["firstDampHour"],
        "peakHumidity": d["peakHumidity"], "threshold": d["threshold"], "weatherSource": d["weatherSource"], "otherDampDays": d["otherDampDays"],
        "humidityIssue": d["humidityIssue"], "humidityDay": d["humidityDay"], "recommendedBy": by, "recommendedFlagFor": "customer first"}
title = "Damp air on {}: goods sensitive to it on the shelf, {}".format(fmt(d["day"]), goods)
long = [n for n, v, m in [("rootCause", why, 512), ("impact", impact, 512), ("recommendation", recommendation, 128),
                          ("supportingData", json.dumps(data, separators=(",", ":")), 512)] + [("option " + o["number"], o["description"], 512) for o in options] if len(v) > m]
long += ["recommendation"] if len(recommendation) > 128 else []
long += ["option name " + o["number"] for o in options if len(o["name"]) > 64]
long += ["supportingData of option " + o["number"] for o in options if len(json.dumps(o["effect"], separators=(",", ":"))) > 512]
if long:
    return json.dumps({"error": "too long for the SCO analysis: " + ", ".join(long)})
return json.dumps({"key": key, "issueDescription": title[:128], "severity": 2, "urgency": 3 if d["deadline"] <= as_of else 1, "rootCause": why,
                   "impact": impact, "recommendation": recommendation, "supportingData": data, "options": options})
}

}
