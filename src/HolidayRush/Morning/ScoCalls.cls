/// The SCO API calls of Sam's decisions. Each method makes one call of the SCO API implementation, the same code as its
/// REST route, with the SCO class and method written here: no method takes a class or method name. This class is the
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

/// The user of this process as the resolution user of the issue (PATCH /api/SC/scdata/v1/issues/{uid}).
ClassMethod SetResolutionUser(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = ""
    try { set result = ##class(SC.Core.API.Data.IssueApiImpl).UpdateIssue(uid, {"resolutionUser": ($username)}) } catch ex { set err = ex }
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

/// SCO deletes the issue (DELETE /api/SC/scdata/v1/issues/{uid}).
ClassMethod Delete(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = ""
    try { set result = ##class(SC.Core.API.Data.IssueApiImpl).DeleteIssue(uid) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// SCO runs the issue analysis of the KPI's analysis service for the issue (POST /api/SC/scbi/v1/runissueanalysis/{uid}).
ClassMethod RunAnalysis(uid As %String) As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(uid), err = "", result = ""
    try { set result = ##class(SC.Core.API.KPI.IssueApiImpl).RunIssueAnalysis(uid, {"processName": (##class(HolidayRush.Morning.Decisions).#PROCESS)}) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// The SCO KPI issue step for the KPI MorningDecisions (POST /api/SC/scbi/v1/kpiissues; SCO also runs it every minute).
ClassMethod KpiStep() As %DynamicObject
{
    new $roles, %request, %response
    set io = ..Enter(), err = "", result = ""
    try { set result = ##class(SC.Core.API.KPI.IssueApiImpl).UpdateKpiIssues({"kpi": (##class(HolidayRush.Morning.Decisions).#KPI)}) } catch ex { set err = ex }
    quit ..Leave(io, err, result)
}

/// Rebuilds the cube of the KPI MorningDecisions. Returns a status.
ClassMethod BuildCube() As %Status
{
    new $roles, %request, %response
    set io = ..Enter(), err = "", result = ""
    try { set result = ##class(%DeepSee.Utils).%BuildCube("MorningDecisionCube", 0, 0) } catch ex { set err = ex }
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
