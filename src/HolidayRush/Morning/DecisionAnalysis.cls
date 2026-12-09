/// Issue analysis of Sam's morning decisions: the analysis service of the KPI MorningDecisions in the SCO
/// production. It puts the options of the decision with their effects (HolidayRush.Morning.Decisions.Options) into
/// the analysis SCO runs for the issue, saves the analysis to the issue as waiting for workflow and sends a task to
/// the workflow role HolidayRush.Decisions. Sam completes the task with his choice on his page (Decide), which also
/// writes him as the resolution user; the process then writes the purchase order of an order he chose into the SCO
/// data model (step act, HolidayRush.Morning.Order) and closes the issue through SCO; for an order SCO does not take it
/// reports the workflow action to SCO as failed instead: the issue stays open, with the reason in the row.
Class HolidayRush.Morning.DecisionAnalysis Extends Ens.BusinessProcessBPL
{

XData BPL [ XMLNamespace = "http://www.intersystems.com/bpl" ]
{
<process language='objectscript' request='SC.Core.BP.Message.IssueAnalysisRequest' response='Ens.Response' contextsuperclass='SC.Core.BP.IssueContext' height='2000' width='2000' >
<context>
<property name='choice' type='%String' instantiate='0' />
<property name='orderError' type='%String' instantiate='0' >
<parameters>
<parameter name='MAXLEN' value='1000' />
</parameters>
</property>
<property name='actions' type='%String' instantiate='0' >
<parameters>
<parameter name='MAXLEN' value='200' />
</parameters>
</property>
</context>
<sequence xend='200' yend='1200' >
<assign name='issueId' property='context.issueId' value='request.issueId' action='set' />
<code name='options' xpos='200' ypos='350' ><![CDATA[
 // the analysis SCO opened for this run (assigning context.issueId starts another one)
 set context.analysis = ##class(SC.Core.Data.Internal.IssueAnalysis).%OpenId(request.issueAnalysisId)
 set context.analysis.processName = request.targetProcess
 // the options of the decision with their effects (for a demo seat's issue, counted once for every seat)
 set result = {}.%FromJSON(##class(HolidayRush.Morning.Seats).AnalysisOptions(context.issue))
 if result.error '= "" $$$ThrowStatus($$$ERROR($$$GeneralError, result.error))
 // the text of the issue; saveWorkflowAnalysisToIssue saves it with the analysis (SC.Data.Issue.description holds 128 characters)
 set context.issue.description = result.issueDescription
 set context.issue.issueCategory = "Morning decision"
 set context.issue.source = "HolidayRush"
 set context.issue.processName = request.targetProcess
 set context.analysis.severity = result.severity
 set context.analysis.urgency = result.urgency
 set context.analysis.rootCauseAnalysis = result.rootCause
 set context.analysis.impactAnalysis = result.impact
 set context.analysis.recommendation = result.recommendation
 set context.analysis.supportingData = result.supportingData.%ToJSON()
 set context.actions = ""
 set iter = result.options.%GetIterator()
 while iter.%GetNext(, .o) {
   do context.createNewScenario()
   set context.newScenario.optionNumber = o.number
   set context.newScenario.optionName = o.name
   set context.newScenario.description = o.description
   set context.newScenario.costImpact = o.costImpact
   set context.newScenario.timeImpact = o.timeImpact
   set context.newScenario.feasibility = o.feasibility
   set context.newScenario.recommended = o.recommended
   set context.newScenario.supportingData = o.effect.%ToJSON()
   do context.addScenarioToAnalysis()
   set context.actions = context.actions_$select(context.actions = "": "", 1: ",")_o.number
 }
 $$$ThrowOnError(context.saveWorkflowAnalysisToIssue())
]]></code>
<call name='askSam' target='HolidayRush.Decisions' async='1' xpos='200' ypos='500' >
<request type='EnsLib.Workflow.TaskRequest' >
<assign property='callrequest.%Subject' value='$extract(context.issue.description, 1, 128)' action='set' />
<assign property='callrequest.%Actions' value='context.actions' action='set' />
</request>
<response type='EnsLib.Workflow.TaskResponse' >
<assign property='context.choice' value='callresponse.%Action' action='set' />
</response>
</call>
<sync name='waitSam' calls='askSam' type='all' xpos='200' ypos='650' />
<code name='act' xpos='200' ypos='725' ><![CDATA[
 // Sam's choice of an order becomes a purchase order in SCO (decisions of type 1, options with units); "" or the
 // reason SCO did not take it (HolidayRush.Morning.Order.Act)
 if context.choice '= "Cancelled" {
   set context.orderError = ##class(HolidayRush.Morning.Order).Act(request.issueId, request.issueAnalysisId, context.choice)
 }
]]></code>
<code name='close' xpos='200' ypos='800' ><![CDATA[
 // SCO closes the issue with the workflow action; a task cancelled by SCO (closing the issue cancels it) ends here
 if (context.choice '= "Cancelled") && (context.orderError '= "") {
   // a purchase order SCO did not take: SCO records the workflow action as failed (the issue stays open, its status
   // workflow action error), then the row gets the reason; the Decide waiting for SCO answers with it
   set sc = ##class(SC.Core.Util.IssueUtil).WorkflowActionStatus(request.issueId, $$$ERROR($$$GeneralError, context.orderError))
   set ^HolidayRush("decideFailed", request.issueId) = $lb(context.choice, context.orderError)
   $$$ThrowOnError(sc)
 } elseif context.choice '= "Cancelled" {
   // for the checks of a Decide SCO closes late only (POST /morning/close-delay, not Sam's): 0 otherwise
   hang ##class(HolidayRush.Morning.Decisions).CloseDelay()
   $$$ThrowOnError(##class(SC.Core.Util.IssueUtil).WorkflowActionStatus(request.issueId, 1))
 }
]]></code>
</sequence>
</process>
}

}
