/// Interoperability business service in the SCO production: runs the humidity feed
/// every CallInterval seconds (default one hour).
Class HolidayRush.Humidity.Service Extends Ens.BusinessService
{

Parameter ADAPTER = "Ens.InboundAdapter";

Property LocationId As %String [ InitialExpression = "LOC-WARE-001" ];

Parameter SETTINGS = "LocationId:Basic";

Method OnProcessInput(pInput As %RegisteredObject, Output pOutput As %RegisteredObject) As %Status
{
    try {
        $$$LOGINFO(##class(HolidayRush.Humidity.Feed).Run(..LocationId))
    } catch ex {
        $$$LOGERROR("Humidity feed failed: "_ex.DisplayString())
    }
    quit $$$OK
}

}
