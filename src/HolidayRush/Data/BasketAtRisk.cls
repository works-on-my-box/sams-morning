/// One row of the cube BasketsAtRiskCube, written by HolidayRush.BI.MondaySheet from the usable stock count and from the
/// decisions of Sam's page. Count rows: an open store order, the plan of a product to 31 Jan, a stock lot that will not
/// ship, is past its ship-by day or has expired. Decision rows: a decision of Sam's page with its state.
Class HolidayRush.Data.BasketAtRisk Extends %Persistent
{

/// IRIS BI keeps the cube in step with the rows (%SynchronizeCube).
Parameter DSTIME = "AUTO";

/// Count or Decision.
Property rowKind As %String;

/// Store orders, Plan or Stock (a decision row: the tier of its baskets).
Property tier As %String;

/// Store orders: Past due, Before this week, This week, Later; plan: Plan to 31 Jan; lots: Will not ship, Past ship-by
/// day, Expired.
Property grp As %String;

/// Store orders: From stock, Waiting (for shipments in transit or purchase orders) or Short.
Property supply As %String;

/// Store orders: Yes when the order takes from a shipment in transit.
Property inTransit As %String;

/// Store orders: Yes when the order takes from an open purchase order.
Property purchases As %String;

/// Store orders: Partly shipped or Not started.
Property partly As %String;

Property store As %String(MAXLEN = 200);

Property product As %String(MAXLEN = 200);

/// Plan rows: the component that limits the product; lots: the lot's component.
Property component As %String(MAXLEN = 200);

/// Store orders: committed ship day; plan: first day short; lots: ship-by day; decisions: deadline.
Property day As %Date;

/// Plan rows: the day the component that limits the product runs out.
Property componentRunsOut As %Date;

/// uid of the decision of Sam's page the row is behind (MorningDecision), and its type in words.
Property decision As %String(MAXLEN = 200);

Property decisionType As %String(MAXLEN = 200);

/// Decision rows: Open, Decided or Closed.
Property decisionState As %String;

/// Decision rows: who decided (the resolution user of its SCO issue).
Property decidedBy As %String;

Property baskets As %Double;

Property planBaskets As %Double;

Property orders As %Integer;

Property lots As %Integer;

Property units As %Double;

Property usd As %Double;

Property decisions As %Integer;

/// Decision rows: baskets the chosen option closes in the week the order protects.
Property closes As %Double;

/// Decision rows: plan baskets no decision of today can save (the days before the earliest arrival).
Property tooLate As %Double;

}
