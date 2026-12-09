/// The keeper of the state of Sam's page: a business service in the SCO production, polled every second, and the only
/// code that runs the SCO KPI issue step for a start over. Sam's "Start over" (POST /morning/start-over) only leaves a
/// request; each tick the keeper (1) starts over on a request, (2) starts over by itself when DEMO_RESET_MINUTES (an
/// environment variable of the container: 0 locally, 10 on the demo) is above 0 and the last action of a visitor
/// (Decide, a rule, Start over; reading does not count) is older than that, and (3) finishes the Decides whose process
/// no longer waits for SCO (HolidayRush.Morning.Decisions.FinishLate). A start over is selective: an issue Sam decided
/// is deleted and the KPI issue step opens it again with a new analysis; an open issue whose analysis waits for Sam
/// stays as it is; an open issue whose analysis failed or has not reached workflow in 60 s, or whose workflow action
/// failed (a purchase order SCO did not take), is closed and deleted. The
/// rules go back to their defaults.
/// The usable stock count is not run again: the data did not change. With demo seats (DEMO_SLOTS above 0) the keeper also
/// builds and starts over the seats, one at a time (HolidayRush.Morning.Seats).
Class HolidayRush.Morning.Keeper Extends Ens.BusinessService
{

Parameter ADAPTER = "Ens.InboundAdapter";

/// Seconds an open issue's analysis may take to reach workflow before a start over closes and deletes the issue.
Parameter STUCKSECONDS = 60;

Method OnProcessInput(pInput As %RegisteredObject, Output pOutput As %RegisteredObject) As %Status
{
    try {
        do ..FinishMarks()
        if $data(^HolidayRush("keeper", "request")) {
            do ..Run("request")
        } elseif ..IdleDue() {
            do ..Run("idle")
        } else {
            // the demo seats, when the app has them (DEMO_SLOTS): one seat built or started over per turn
            do ##class(HolidayRush.Morning.Seats).Tick()
        }
    } catch ex {
        // a failed start over leaves the page usable: the state goes back to ready, the error stays in the event log
        set ^HolidayRush("keeper", "state") = "ready"
        set ^HolidayRush("keeper", "lastError") = ex.DisplayString()
        $$$LOGERROR("Keeper: "_ex.DisplayString())
    }
    quit $$$OK
}

/// One start over: waits for the Decides that wait for SCO, finishing those SCO closes late (up to CLOSESECONDS of
/// HolidayRush.Morning.Decisions, the longest a mark counts), resets, stores how long it took.
Method Run(reason As %String)
{
    kill ^HolidayRush("keeper", "request"), ^HolidayRush("keeper", "dirty")
    set ^HolidayRush("keeper", "state") = "resetting"
    set start = $zh
    while ..AnyDeciding() && ($zh - start < ##class(HolidayRush.Morning.Decisions).#CLOSESECONDS) { do ..FinishMarks() hang 0.2 }
    set out = ..Reset()
    set out.reason = reason, out.seconds = +$fnumber($zh - start, "", 2)
    set ^HolidayRush("keeper", "last") = out.%ToJSON()
    set ^HolidayRush("keeper", "state") = "ready"
    $$$LOGINFO("Start over ("_reason_"): "_out.%ToJSON())
}

/// The selective start over. Returns {deleted, closed, kept, duplicates, open, waited}.
ClassMethod Reset() As %DynamicObject
{
    set kpi = ##class(HolidayRush.Morning.Decisions).#KPI, out = {"deleted": 0, "closed": 0, "kept": 0, "duplicates": 0}
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, status FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = ? ORDER BY ID", kpi)
    while rs.%Next() {
        if rs.status = "closed" {
            do ##class(HolidayRush.Morning.ScoCalls).Delete(rs.uid)
            set out.deleted = out.deleted + 1
            continue
        }
        set sco = ##class(HolidayRush.Morning.ScoCalls).Issue(rs.uid)
        set status = ##class(HolidayRush.Morning.Decisions).AnalysisStatus(sco)
        if status = "workflow" set out.kept = out.kept + 1 continue
        set since = $select($isobject(sco.latestAnalysis): sco.latestAnalysis.recordCreatedTime, 1: sco.recordCreatedTime)
        // an analysis that failed, a workflow action that failed (a purchase order SCO did not take), or stuck
        if (status = "failed") || (sco.status = "workflow action error") || (##class(HolidayRush.Morning.Decisions).Now() - ..Seconds(since) > ..#STUCKSECONDS) {
            do ##class(HolidayRush.Morning.ScoCalls).Close(rs.uid)
            do ##class(HolidayRush.Morning.ScoCalls).Delete(rs.uid)
            set out.closed = out.closed + 1
        } else {
            set out.kept = out.kept + 1
        }
    }
    kill ^HolidayRush("rules"), ^HolidayRush("decideFailed")
    set out.open = ##class(HolidayRush.Morning.Decisions).OpenIssues()
    set out.waited = ##class(HolidayRush.Morning.Decisions).WaitForAnalyses(20)
    // the SCO task of every minute may run the KPI issue step at the same moment: one open issue per decision, the newest
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT impactedObjectId AS decision FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = ? AND status <> 'closed'"
        _" GROUP BY impactedObjectId HAVING COUNT(*) > 1", kpi)
    while rs.%Next() {
        set more = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = ? AND impactedObjectId = ? AND status <> 'closed' ORDER BY ID DESC", kpi, rs.decision)
        do more.%Next()
        while more.%Next() {
            do ##class(HolidayRush.Morning.ScoCalls).Close(more.uid)
            do ##class(HolidayRush.Morning.ScoCalls).Delete(more.uid)
            set out.duplicates = out.duplicates + 1
        }
    }
    quit out
}

/// Sam's request to start over (Decisions.StartOver): the page shows resetting at once; requests while one waits or
/// runs are one.
ClassMethod Request()
{
    do ..Touch()
    quit:(..State() = "resetting")
    set ^HolidayRush("keeper", "state") = "resetting"
    set ^HolidayRush("keeper", "request") = ##class(HolidayRush.Morning.Decisions).Now()
}

/// The state of the page: ready, or resetting while a start over waits or runs.
ClassMethod State() As %String
{
    quit $select($data(^HolidayRush("keeper", "request")): "resetting", 1: $get(^HolidayRush("keeper", "state"), "ready"))
}

/// How long the last start over took, in seconds, or "".
ClassMethod LastResetSeconds() As %Numeric
{
    set last = $get(^HolidayRush("keeper", "last"))
    quit:(last = "") ""
    quit {}.%FromJSON(last).seconds
}

/// A visitor's action (Decide, a rule, Start over): the clock of the start over by idleness.
ClassMethod Touch()
{
    set ^HolidayRush("keeper", "lastAction") = ##class(HolidayRush.Morning.Decisions).Now()
    set ^HolidayRush("keeper", "dirty") = 1
}

/// The state after a full reset: ready, no request, nothing to start over.
ClassMethod Clear()
{
    kill ^HolidayRush("keeper", "request"), ^HolidayRush("keeper", "dirty")
    set ^HolidayRush("keeper", "state") = "ready"
}

/// True when the start over by idleness is due: DEMO_RESET_MINUTES above 0, an action since the last start over, the
/// last one older than that.
ClassMethod IdleDue() As %Boolean
{
    set minutes = +$system.Util.GetEnviron("DEMO_RESET_MINUTES")
    quit:(minutes <= 0) 0
    quit:'$get(^HolidayRush("keeper", "dirty")) 0
    quit (##class(HolidayRush.Morning.Decisions).Now() - $get(^HolidayRush("keeper", "lastAction"), 0) > (minutes * 60))
}

/// True while a Decide waits for SCO (a deciding mark that counts: HolidayRush.Morning.Decisions.Deciding).
ClassMethod AnyDeciding() As %Boolean
{
    set uid = "", any = 0
    for {
        set uid = $order(^HolidayRush("deciding", uid))
        quit:(uid = "")
        if ##class(HolidayRush.Morning.Decisions).Deciding(uid) '= "" set any = 1 quit
    }
    quit any
}

/// The deciding marks whose Decide no longer holds the lock (it answered 202, or its process is gone): each is finished
/// or dropped by HolidayRush.Morning.Decisions.FinishLate, with the lock held.
ClassMethod FinishMarks()
{
    set uid = ""
    for {
        set uid = $order(^HolidayRush("deciding", uid))
        quit:(uid = "")
        lock +^HolidayRush("deciding", uid):0
        continue:'$test
        try {
            do ##class(HolidayRush.Morning.Decisions).FinishLate(uid)
        } catch ex {
            $$$LOGERROR("Keeper, issue "_uid_": "_ex.DisplayString())
        }
        lock -^HolidayRush("deciding", uid)
    }
}

/// Seconds since 1840-12-31 UTC of an SCO time (2026-11-30T03:05:15.097Z).
ClassMethod Seconds(iso As %String) As %Numeric
{
    try {
        set h = $zdatetimeh($translate($extract(iso, 1, 19), "T", " "), 3)
    } catch {
        set h = "0,0"
    }
    quit $piece(h, ",") * 86400 + $piece(h, ",", 2)
}

}
