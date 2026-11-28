/// Reads Business KPI values through the SCO KPI API class, the same code as
/// GET /api/SC/scbi/v1/kpi/values/{name}[?expandDimension=...].
Class HolidayRush.KpiReader
{

ClassMethod Read(name As %String, expandDimension As %String = "") As %DynamicObject
{
    new %request, %response
    set %request = ##class(%CSP.Request).%New()
    set %response = ##class(%CSP.Response).%New()
    if expandDimension '= "" set %request.Data("expandDimension", 1) = expandDimension
    // outside a REST request the SCO KPI API writes a dump of %request to the current device
    set io = $io, result = "", err = ""
    open "/dev/null":"W":1
    use "/dev/null"
    try {
        set result = ##class(SC.Core.API.KPI.KpiApiImpl).GetKpiValue(name)
    } catch ex {
        set err = ex
    }
    use io
    close "/dev/null"
    if $isobject(err) throw err
    quit result
}

/// The single (not expanded) value of a KPI, or "" when SCO returned none.
ClassMethod Value(name As %String) As %Numeric
{
    set result = ..Read(name)
    quit:'$isobject(result) ""
    quit:'$isobject(result.values) ""
    quit result.values.%Get(0).value
}

}
