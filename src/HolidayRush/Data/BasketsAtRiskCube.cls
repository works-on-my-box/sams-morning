/// Baskets at risk on asOf: the three tiers of Sam's morning screen and the strip of his decisions, from the rows
/// HolidayRush.BI.MondaySheet writes from the usable stock count and from the decisions of his page
/// (HolidayRush.Data.BasketAtRisk). The IRIS BI dashboard "Holiday Rush / Monday sheet" reads it.
Class HolidayRush.Data.BasketsAtRiskCube Extends %DeepSee.CubeDefinition [ DependsOn = HolidayRush.Data.BasketAtRisk ]
{

XData Cube [ XMLNamespace = "http://www.intersystems.com/deepsee" ]
{
<cube name="BasketsAtRiskCube" displayName="Baskets at risk" description="The tiers of Sam's morning screen and the strip of his decisions: store orders, the plan to 31 Jan, stock lots, the decisions of the day" sourceClass="HolidayRush.Data.BasketAtRisk" countMeasureName="Rows" countMeasureCaption="Rows" defaultListing="Rows">
  <dimension name="row" displayName="Row" hasAll="false">
    <hierarchy name="H1"><level name="kind" displayName="Row" sourceProperty="rowKind"/></hierarchy>
  </dimension>
  <dimension name="tier" displayName="Tier" hasAll="false">
    <hierarchy name="H1"><level name="tier" displayName="Tier" sourceProperty="tier"/></hierarchy>
  </dimension>
  <dimension name="group" displayName="Group" hasAll="false">
    <hierarchy name="H1"><level name="group" displayName="Group" sourceProperty="grp" nullReplacement="None"/></hierarchy>
  </dimension>
  <dimension name="supply" displayName="Store order supply" hasAll="false">
    <hierarchy name="H1"><level name="supply" displayName="Supply" sourceProperty="supply" nullReplacement="None"/></hierarchy>
  </dimension>
  <dimension name="inTransit" displayName="Takes from a shipment in transit" hasAll="false">
    <hierarchy name="H1"><level name="inTransit" displayName="In transit" sourceProperty="inTransit" nullReplacement="No"/></hierarchy>
  </dimension>
  <dimension name="purchases" displayName="Takes from an open purchase order" hasAll="false">
    <hierarchy name="H1"><level name="purchases" displayName="Purchase order" sourceProperty="purchases" nullReplacement="No"/></hierarchy>
  </dimension>
  <dimension name="partly" displayName="Partly shipped" hasAll="false">
    <hierarchy name="H1"><level name="partly" displayName="Partly shipped" sourceProperty="partly" nullReplacement="None"/></hierarchy>
  </dimension>
  <dimension name="store" displayName="Store" hasAll="false">
    <hierarchy name="H1"><level name="store" displayName="Store" sourceProperty="store"/></hierarchy>
  </dimension>
  <dimension name="product" displayName="Product" hasAll="false">
    <hierarchy name="H1"><level name="product" displayName="Product" sourceProperty="product"/></hierarchy>
  </dimension>
  <dimension name="component" displayName="Component" hasAll="false">
    <hierarchy name="H1"><level name="component" displayName="Component" sourceProperty="component" nullReplacement="None"/></hierarchy>
  </dimension>
  <dimension name="day" displayName="Day" type="time" sourceProperty="day" hasAll="false">
    <hierarchy name="H1"><level name="day" displayName="Day" timeFunction="DayMonthYear"/></hierarchy>
  </dimension>
  <dimension name="runsOut" displayName="Component runs out" type="time" sourceProperty="componentRunsOut" hasAll="false">
    <hierarchy name="H1"><level name="day" displayName="Runs out" timeFunction="DayMonthYear"/></hierarchy>
  </dimension>
  <dimension name="decision" displayName="Decision" hasAll="false">
    <hierarchy name="H1">
      <level name="type" displayName="Decision type" sourceProperty="decisionType" nullReplacement="No decision"/>
      <level name="decision" displayName="Decision" sourceProperty="decision" nullReplacement="No decision"/>
    </hierarchy>
  </dimension>
  <dimension name="state" displayName="Decision state" hasAll="false">
    <hierarchy name="H1"><level name="state" displayName="State" sourceProperty="decisionState" nullReplacement="None"/></hierarchy>
  </dimension>
  <dimension name="decidedBy" displayName="Decided by" hasAll="false">
    <hierarchy name="H1"><level name="user" displayName="Decided by" sourceProperty="decidedBy" nullReplacement="Nobody"/></hierarchy>
  </dimension>
  <measure name="Baskets" displayName="Baskets" sourceProperty="baskets" aggregate="SUM" scale="6"/>
  <measure name="PlanBaskets" displayName="Plan baskets" sourceProperty="planBaskets" aggregate="SUM" scale="6"/>
  <measure name="Orders" displayName="Store orders" sourceProperty="orders" aggregate="SUM"/>
  <measure name="Lots" displayName="Lots" sourceProperty="lots" aggregate="SUM"/>
  <measure name="Units" displayName="Units" sourceProperty="units" aggregate="SUM" scale="6"/>
  <measure name="USD" displayName="Dollars" sourceProperty="usd" aggregate="SUM" scale="6"/>
  <measure name="Decisions" displayName="Decisions" sourceProperty="decisions" aggregate="SUM"/>
  <measure name="Closes" displayName="Baskets closed by the choice" sourceProperty="closes" aggregate="SUM" scale="6"/>
  <measure name="TooLate" displayName="Baskets too late for any decision today" sourceProperty="tooLate" aggregate="SUM" scale="6"/>
  <!-- scale 6: the facts keep fractions of a basket, unit and dollar, so that the sums round as the count rounds them -->
  <listing name="Rows" fieldList="rowKind,tier,grp,supply,store,product,component,day,decision,decisionState,decidedBy,baskets,planBaskets,orders,lots,units,usd"/>
</cube>
}

}
