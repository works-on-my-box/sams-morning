/// The SCO API calls of Sam's decisions. Each method makes one call of the SCO API implementation (Delete: two, the
/// purchase order of the issue first), the same code as its REST route, with the SCO class and method written here: no
/// method takes a class or method name. This class is the
/// only routine of the privileged routine application HolidayRushSCO (HolidayRush.Setup.CreateScoCaller): a call adds
/// the roles SCO gives its REST API for that call only, and only for a user with the resource HolidayRush_Decide. Sam
/// himself has none of these roles: he cannot use the SCO REST API. The arguments are an issue uid checked here and an
/// option number checked by the caller against the options of the issue's analysis; the texts are written here.
Class HolidayRush.Morning.ScoCalls
{

/// The SCO answer for an issue (GET /api/SC/scdata/v1/issues/{uid}).
ClassMethod Issue(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = ""
    try { set result = ##class(SC.Core.API.Data.IssueApiImpl).GetIssueById(uid) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// Sam's choice to SCO workflow (POST /api/SC/scbi/v1/completeissueworkflow/{uid}).
ClassMethod Complete(uid As %String, option As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = ""
    try { set result = ##class(SC.Core.API.KPI.IssueApiImpl).CompleteWorkflow(uid, {"comment": ("Decided on Sam's morning page by "_$username), "selectedOption": (option)}) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// The user who decided as the resolution user of the issue (PATCH /api/SC/scdata/v1/issues/{uid}): the user of the
/// issue's deciding mark, which Decide writes with its $username (the keeper finishes a Decide SCO closed late for
/// that user), else the user of this process.
ClassMethod SetResolutionUser(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = ""
    set mark = $get(^HolidayRush("deciding", uid)), user = $select(mark '= "": $list(mark, 2), 1: $username)
    try { set result = ##class(SC.Core.API.Data.IssueApiImpl).UpdateIssue(uid, {"resolutionUser": (user)}) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// SCO closes the issue (POST /api/SC/scbi/v1/closeissue/{uid}); its workflow task is cancelled.
ClassMethod Close(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = ""
    try { set result = ##class(SC.Core.API.KPI.IssueApiImpl).CloseIssue(uid, {"comment": "Start over on Sam's morning page"}) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// SCO deletes the issue (DELETE /api/SC/scdata/v1/issues/{uid}); the purchase order of Sam's choice on the issue, when
/// there is one (HolidayRush.Morning.Order), first (DELETE /api/SC/scdata/v1/purchaseorders/{uid}).
ClassMethod Delete(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = "", order = ##class(HolidayRush.Morning.Order).#PREFIX_uid
    try {
        &sql(SELECT ID FROM SC_Data.PurchaseOrder WHERE uid = :order)
        if SQLCODE = 0 do ##class(SC.Core.API.Data.PurchaseOrderApiImpl).DeletePurchaseOrder(order)
        set result = ##class(SC.Core.API.Data.IssueApiImpl).DeleteIssue(uid)
    } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// The SCO answer for the purchase order of Sam's choice on the issue (GET /api/SC/scdata/v1/purchaseorders/{uid}, the
/// uid HolidayRush.Morning.Order writes), or "" when there is none.
ClassMethod Order(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = "", order = ##class(HolidayRush.Morning.Order).#PREFIX_uid
    try {
        &sql(SELECT ID FROM SC_Data.PurchaseOrder WHERE uid = :order)
        if SQLCODE = 0 set result = ##class(SC.Core.API.Data.PurchaseOrderApiImpl).GetPurchaseOrderById(order)
    } catch ex { set err = ex }
    set result = ..Leave(io, err, result)
    if '$isobject(result) && ($extract(result) = "{") set result = {}.%FromJSON(result)
    quit result
}

/// A demo seat's copy of the SCO issue of a decision (POST /api/SC/scdata/v1/issues): trigger BPL, trigger object the
/// seat (HolidayRush.Morning.Seats), the decision as its impacted object, the text, severity and urgency of Sam's issue
/// of the decision. The seat is a number, the decision one of the page. Returns the new issue's uid.
ClassMethod CreateSeatIssue(seat As %Integer, decision As %String) As %String
{
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid FROM SC_Data.MorningDecision WHERE uid = ?", decision)
    if (seat '? 1.3N) || 'rs.%Next() $$$ThrowStatus($$$ERROR($$$GeneralError, "not a seat and a decision"))
    set body = {"uid": ($system.Util.CreateGUID()), "triggerType": "BPL", "triggerObjectId": (##class(HolidayRush.Morning.Seats).TriggerObject(seat)),
        "impactedObjectType": "MorningDecision", "impactedObjectId": (decision), "status": "open"}
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT TOP 1 description, severity, urgency FROM SC_Data.Issue WHERE triggerType = 'KPI' AND triggerObjectId = ? AND impactedObjectId = ? ORDER BY ID DESC",
        ##class(HolidayRush.Morning.Decisions).#KPI, decision)
    if rs.%Next() {
        set body.description = rs.description
        if rs.severity '= "" do body.%Set("severity", +rs.severity, "number")
        if rs.urgency '= "" do body.%Set("urgency", +rs.urgency, "number")
    }
    new $roles, %request, %response
    set io = ..Enter(), err = "", result = ""
    try { set result = ##class(SC.Core.API.Data.IssueApiImpl).CreateIssue(body) } catch ex { set err = ex }
    set result = ..Leave(io, err, result)
    // SCO answers with the issue as JSON text
    set issue = $select($isobject(result): result, $extract(result) = "{": {}.%FromJSON(result), 1: {})
    if issue.uid '= body.uid $$$ThrowStatus($$$ERROR($$$GeneralError, "SCO did not create the seat issue: "_$select($isobject(result): result.%ToJSON(), 1: result)))
    quit issue.uid
}

/// SCO runs the issue analysis of the KPI's analysis service for the issue (POST /api/SC/scbi/v1/runissueanalysis/{uid}).
ClassMethod RunAnalysis(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = ""
    try { set result = ##class(SC.Core.API.KPI.IssueApiImpl).RunIssueAnalysis(uid, {"processName": (##class(HolidayRush.Morning.Decisions).#PROCESS)}) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// The SCO KPI issue step for the KPI MorningDecisions (POST /api/SC/scbi/v1/kpiissues). SCO also runs it every minute,
/// at second 0: this step waits outside that moment and SCO's task (HolidayRush.ScoMinute). <var>step</var>: {at,
/// waited, task, afterTask, taskWaited}, the time the step began (UTC), the seconds it waited and how it found SCO's task.
ClassMethod KpiStep(Output step As %DynamicObject) As %DynamicObject
{
    new $roles, %request, %response
    set step = ##class(HolidayRush.ScoMinute).Step(2)
    set io = ..Enter(), err = "", result = ""
    try { set result = ##class(SC.Core.API.KPI.IssueApiImpl).UpdateKpiIssues({"kpi": (##class(HolidayRush.Morning.Decisions).#KPI)}) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// Updates the facts of the decision records <var>ids</var> (a $list of their IDs) in the cube of the KPI
/// MorningDecisions, one by one; the other facts stay as they are (the cube is not built again). A fact being updated is
/// out of the cube for a moment: the updates wait outside the moment of SCO's own KPI issue step and its task
/// (HolidayRush.ScoMinute).
/// Returns a status; <var>waited</var>: the seconds waited.
ClassMethod UpdateFacts(ids As %List, Output waited As %Numeric) As %Status
{
    new $roles, %request, %response
    set waited = $select($listlength(ids): ##class(HolidayRush.ScoMinute).Wait(2), 1: 0)
    set io = ..Enter(), err = "", result = $$$OK
    try {
        for i = 1:1:$listlength(ids) {
            set result = ##class(%DeepSee.Utils).%ProcessFact("MorningDecisionCube", $list(ids, i))
            quit:$$$ISERR(result)
        }
    } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// The start of each call: the issue uid (when the call has one) checked, the roles of the SCO REST API added (they
/// last until the calling method returns: it news $roles), its own %request and %response, and the output a REST
/// answer would write sent nowhere. Returns the device to go back to.
ClassMethod Enter(uid As %String) As %String [ Private ]
{
    if $data(uid), '##class(HolidayRush.Morning.Decisions).IsIssueUid(uid) $$$ThrowStatus($$$ERROR($$$GeneralError, "not an issue uid"))
    $$$ThrowOnError($system.Security.AddRoles("HolidayRushSCO"))
    set %request = ##class(%CSP.Request).%New()
    set %response = ##class(%CSP.Response).%New()
    set io = $io
    open "/dev/null":"W":1
    use "/dev/null"
    quit io
}

/// The end of each call: back to the device, the error of the SCO call thrown again, or its result.
ClassMethod Leave(io As %String, err, result) [ Private ]
{
    use io
    close "/dev/null"
    if $isobject(err) throw err
    quit result
}

}
