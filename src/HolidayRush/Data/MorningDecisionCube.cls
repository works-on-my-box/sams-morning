/// Analytics cube over the decisions of Sam's morning page (SCO data model object MorningDecision). The
/// MorningDecisions KPI reads it, and SCO raises one issue for each decision the KPI picks (the listing gives SCO
/// the decision's uid).
Class HolidayRush.Data.MorningDecisionCube Extends %DeepSee.CubeDefinition [ DependsOn = SC.Data.MorningDecision ]
{

XData Cube [ XMLNamespace = "http://www.intersystems.com/deepsee" ]
{
<cube name="MorningDecisionCube" displayName="Sam's morning decisions" sourceClass="SC.Data.MorningDecision" countMeasureName="Decisions" countMeasureCaption="Decisions">
  <dimension name="state" displayName="State" hasAll="false">
    <hierarchy name="H1"><level name="state" displayName="State" sourceProperty="state"/></hierarchy>
  </dimension>
  <dimension name="decisionType" displayName="Decision type" hasAll="false">
    <hierarchy name="H1"><level name="type" displayName="Decision type" sourceProperty="decisionType"/></hierarchy>
  </dimension>
  <dimension name="basis" displayName="Basis" hasAll="false">
    <hierarchy name="H1"><level name="basis" displayName="Basis" sourceProperty="basis"/></hierarchy>
  </dimension>
  <dimension name="object" displayName="SCO object" hasAll="false">
    <hierarchy name="H1"><level name="id" displayName="SCO object" sourceProperty="objectId"/></hierarchy>
  </dimension>
  <measure name="Baskets" displayName="Baskets" sourceProperty="baskets" aggregate="SUM"/>
  <listing name="Decisions" fieldList="uid,decisionType,objectType,objectId,label,baskets,basis,deadline,state"/>
</cube>
}

}
