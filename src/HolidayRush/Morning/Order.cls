/// Probe C12-0 (not the build): the purchase order of Sam's choice in the SCO data model. After Sam decides a
/// decision of type 1 (order now) on an option with units, the analysis process (step act, before close) writes one
/// purchase order with one line through the SCO data model API: uid PREFIX + the issue uid, the supplier with the most
/// deliveries of the item (the supplier of the count), the units, dollars and arrival of the chosen option, placed on
/// the app's asOf. The usable stock count leaves these orders out of the supply pool (UsableStock: one condition).
/// Delete of an issue (ScoCalls.Delete: start over, full reset, seat rebuild) deletes its order.
Class HolidayRush.Morning.Order
{

Parameter PREFIX = "HolidayRush-";

/// Step act of the analysis process: the order of the chosen option, when the decision is of type 1 and the option
/// orders units. Returns a status; the order uid in <var>uid</var> ("" when nothing is ordered).
ClassMethod Place(issueUid As %String, analysisId As %String, option As %String, Output uid As %String) As %Status
{
    set sc = $$$OK, uid = ""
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
        set supplier = ..Supplier(comp), asOf = ##class(HolidayRush.AsOf).Date(), u = ..#PREFIX_issueUid
        set line = {"uid": (u_"-1"), "lineNumber": "1", "productId": (comp), "quantity": (+effect.units), "unitOfMeasure": "Each",
            "status": "Active", "value": (+effect.usd), "valueCurrency": "USD", "requestedDeliveryDate": (effect.arrival_"T00:00:00Z")}
        set body = {"uid": (u), "supplierId": (supplier), "orderStatus": "Open", "orderPlacedDate": (asOf_"T00:00:00Z"),
            "requestedDeliveryDate": (effect.arrival_"T00:00:00Z"), "orderValue": (+effect.usd), "orderCurrency": "USD",
            "shipToLocationId": "LOC-WARE-001", "type": "HolidayRush"}
        set body.lineItems = [], x = body.lineItems.%Push(line)
        set result = ..Sco("CreatePO", "", body)
        if result.uid '= u set sc = $$$ERROR($$$GeneralError, "SCO did not take the order: "_result.%ToJSON()) quit
        set uid = u
    } catch ex {
        set sc = ex.AsStatus()
    }
    quit sc
}

/// The supplier with the most deliveries (supply shipment lines) of the item, the smaller uid on a tie: the supplier
/// of the usable stock count's decision.
ClassMethod Supplier(comp As %String) As %String
{
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT %EXACT(s.supplierId) sup, COUNT(*) n FROM SC_Data.SupplyShipmentLine l JOIN SC_Data.SupplyShipment s ON s.uid = l.supplyShipmentId WHERE l.productId = ? GROUP BY %EXACT(s.supplierId) ORDER BY n DESC, sup", comp)
    quit $select(rs.%Next(): rs.sup, 1: "")
}

/// One call of the SCO data model API implementation outside a REST request (as DockDoor.Gate.Receive.Sco).
ClassMethod Sco(call As %String, uid As %String = "", body As %DynamicObject = "") As %DynamicObject
{
    new %request, %response
    set %request = ##class(%CSP.Request).%New()
    set %response = ##class(%CSP.Response).%New()
    set io = $io, result = "", err = ""
    open "/dev/null":"W":1
    use "/dev/null"
    try {
        if call = "CreatePO" set result = ##class(SC.Core.API.Data.PurchaseOrderApiImpl).CreatePurchaseOrder(body)
        if call = "GetPO" set result = ##class(SC.Core.API.Data.PurchaseOrderApiImpl).GetPurchaseOrderById(uid)
        if call = "DeletePO" set result = ##class(SC.Core.API.Data.PurchaseOrderApiImpl).DeletePurchaseOrder(uid)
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
