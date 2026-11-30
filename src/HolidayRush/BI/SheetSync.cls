/// Interoperability business service in the SCO production: every CallInterval seconds (default 2) keeps the cubes of
/// the Monday sheet in step with Sam's decisions (HolidayRush.BI.MondaySheet.Sync): when a decision or its SCO issue
/// changes, the decision rows of BasketsAtRiskCube are written again and both cubes are synchronized.
Class HolidayRush.BI.SheetSync Extends Ens.BusinessService
{

Parameter ADAPTER = "Ens.InboundAdapter";

Method OnProcessInput(pInput As %RegisteredObject, Output pOutput As %RegisteredObject) As %Status
{
    try {
        set result = ##class(HolidayRush.BI.MondaySheet).Sync()
        if result '= "same" $$$LOGINFO("Monday sheet: "_result)
    } catch ex {
        $$$LOGERROR("Monday sheet: "_ex.DisplayString())
    }
    quit $$$OK
}

}
