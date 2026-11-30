/// Sam's decisions as SCO issues. It inherits the SCO cube IssueCube as is and adds what the decisions of his page need:
/// the decision of each issue of the KPI MorningDecisions and its type, whether the issue is the one on his page today,
/// the state of the issue (waiting for Sam, decided, no longer valid), who decided it (the issue's resolution user) and
/// the baskets behind it. SCO itself keeps IssueCube current every minute (its master task); this cube is kept current
/// by HolidayRush.BI.SheetSync, a service of the SCO production.
Class HolidayRush.Data.DecisionIssueCube Extends %DeepSee.CubeDefinition [ DependsOn = (SC.Data.Issue, SC.Core.Analytics.Cube.IssueCube, SC.Data.MorningDecision, HolidayRush.BI.MondaySheet) ]
{

XData Cube [ XMLNamespace = "http://www.intersystems.com/deepsee" ]
{
<cube name="DecisionIssueCube" displayName="Sam's decisions as SCO issues" description="SCO IssueCube with the decision, its type, its state and who decided it" inheritsFrom="IssueCube" sourceClass="SC.Data.Issue" countMeasureName="%COUNT">
  <dimension name="decision" displayName="Decision" hasAll="false">
    <hierarchy name="H1">
      <level name="type" displayName="Decision type" sourceExpression="##class(HolidayRush.BI.MondaySheet).IssueDecision(%source.triggerObjectId, %source.impactedObjectId, &quot;type&quot;)" nullReplacement="Not a decision"/>
      <level name="decision" displayName="Decision" sourceExpression="##class(HolidayRush.BI.MondaySheet).IssueDecision(%source.triggerObjectId, %source.impactedObjectId, &quot;label&quot;)" nullReplacement="Not a decision"/>
    </hierarchy>
  </dimension>
  <dimension name="onPage" displayName="On Sam's page today" hasAll="false">
    <hierarchy name="H1"><level name="onPage" displayName="On the page" sourceExpression="##class(HolidayRush.BI.MondaySheet).IssueOnPage(%source.%ID, %source.triggerObjectId, %source.impactedObjectId)"/></hierarchy>
  </dimension>
  <dimension name="issueState" displayName="Decision state" hasAll="false">
    <hierarchy name="H1"><level name="state" displayName="State" sourceExpression="##class(HolidayRush.BI.MondaySheet).IssueState(%source.status, %source.resolutionType, %source.resolutionUser)"/></hierarchy>
  </dimension>
  <dimension name="decidedBy" displayName="Decided by" hasAll="false">
    <hierarchy name="H1"><level name="user" displayName="Decided by (resolution user)" sourceProperty="resolutionUser" nullReplacement="nobody yet"/></hierarchy>
  </dimension>
  <measure name="Baskets" displayName="Baskets" sourceExpression="##class(HolidayRush.BI.MondaySheet).IssueDecision(%source.triggerObjectId, %source.impactedObjectId, &quot;baskets&quot;)" aggregate="SUM"/>
</cube>
}

}
