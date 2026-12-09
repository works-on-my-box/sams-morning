/// The purchase order of Sam's choice in the SCO data model. After Sam decides a decision of type 1 (order now) on an
/// option that orders units, the analysis process (step act, before close) writes one purchase order with one line
/// through the SCO data model API: uid PREFIX + the issue uid; the supplier from the issue analysis (the supplier of the
/// usable stock count's decision), the item from the decision record, the units, dollars and arrival of the chosen
/// option, placed on the app's asOf. Waiting and the other types of decisions write none: SCO keeps the choice on the
/// issue. The usable stock count leaves these orders out (UsableStock, Decisions.DampDay): the demo seats share one SCO.
/// Delete of an issue (ScoCalls.Delete: start over, full reset, seat rebuild) deletes its order. When SCO does not take
/// the order the process reports the workflow action to SCO as failed (the issue's status: workflow action error), the
/// issue stays open and the row says why (^HolidayRush("decideFailed"), as for a Decide SCO did not close); Start over
/// opens it again.
Class HolidayRush.Morning.Order
{

Parameter PREFIX = "HolidayRush-";

/// Step act of the analysis process: the order of the chosen option (Place). Returns "" when the process may close the
/// issue (the order is written, or none is due), else the reason for the row: SCO did not take the order (on the open
/// demo the error itself goes to the event log: HolidayRush.Api.Rest.Internal).
ClassMethod Act(issueUid As %String, analysisId As %String, option As %String) As %String
{
    set reason = ..Place(issueUid, analysisId, option)
    quit:(reason = "") ""
    quit "SCO did not take the purchase order: "_##class(HolidayRush.Api.Rest).Internal("Order", reason)
}

/// The order of the chosen option, when the decision is of type 1 and the option orders units. Returns "" when the
/// order is written or none is due, else why SCO did not take it.
ClassMethod Place(issueUid As %String, analysisId As %String, option As %String) As %String
{
    set reason = ""
    try {
        // the issue is read by SQL, not through the process context: the context saves the objects it holds
        set decision = "", type = "", comp = ""
        &sql(SELECT impactedObjectId INTO :decision FROM SC_Data.Issue WHERE uid = :issueUid)
        &sql(SELECT decisionType, objectId INTO :type, :comp FROM SC_Data.MorningDecision WHERE uid = :decision)
        quit:(type '= 1)
        set analysis = ##class(SC.Core.Data.Internal.IssueAnalysis).%OpenId(analysisId), effect = ""
        for i = 1:1:analysis.scenarios.Count() {
            set s = analysis.scenarios.GetAt(i)
            if s.optionNumber = option set effect = {}.%FromJSON(s.supportingData) quit
        }
        quit:('$isobject(effect))
        quit:(+effect.units <= 0)
        set supplier = {}.%FromJSON(analysis.supportingData).supplier
        if supplier = "" set reason = "the analysis names no supplier" quit
        set asOf = ##class(HolidayRush.AsOf).Date(), u = ..#PREFIX_issueUid
        set line = {"uid": (u_"-1"), "lineNumber": "1", "productId": (comp), "quantity": (+effect.units), "unitOfMeasure": "Each",
            "status": "Active", "value": (+effect.usd), "valueCurrency": "USD", "requestedDeliveryDate": (effect.arrival_"T00:00:00Z")}
        set body = {"uid": (u), "supplierId": (supplier), "orderStatus": "Open", "orderPlacedDate": (asOf_"T00:00:00Z"),
            "requestedDeliveryDate": (effect.arrival_"T00:00:00Z"), "orderValue": (+effect.usd), "orderCurrency": "USD",
            "shipToLocationId": "LOC-WARE-001", "type": "HolidayRush"}
        set body.lineItems = [], x = body.lineItems.%Push(line)
        set result = ..Create(body)
        if result.uid '= u set reason = $select(result.Message '= "": result.Message, 1: result.%ToJSON())
    } catch ex {
        set reason = ex.DisplayString()
    }
    quit reason
}

/// SCO creates the purchase order (POST /api/SC/scdata/v1/purchaseorders): the SCO data model API implementation called
/// in the process, outside a REST request (as DockDoor.Gate.Receive.Sco). Returns SCO's answer.
ClassMethod Create(body As %DynamicObject) As %DynamicObject [ Private ]
{
    new %request, %response
    set %request = ##class(%CSP.Request).%New()
    set %response = ##class(%CSP.Response).%New()
    set io = $io, result = "", err = ""
    open "/dev/null":"W":1
    use "/dev/null"
    try {
        set result = ##class(SC.Core.API.Data.PurchaseOrderApiImpl).CreatePurchaseOrder(body)
    } catch ex {
        set err = ex
    }
    use io
    close "/dev/null"
    if $isobject(err) quit {"Status": "Error", "Message": (err.DisplayString())}
    if '$isobject(result) && ($extract(result) = "{") try { set result = {}.%FromJSON(result) } catch {}
    quit $select($isobject(result): result, 1: {"result": (result)})
}

}
