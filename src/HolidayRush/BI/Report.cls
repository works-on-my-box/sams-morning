/// The Power BI report (bi/sams-morning/, bi/sams-morning.pbix): Sam picks a supplier, sees its late deliveries and
/// its shipments in transit past the promised time, and decides whom to call. Power BI reads three SQL views of the
/// schema HolidayRush_BI over ODBC (superserver port 1972, namespace SC), import mode:
/// SupplierCalls (one row per supplier: whom to call first), LateShipments (one row per late or overdue shipment) and
/// SupplierDecisions (Sam's decisions that wait for a supplier, with the state of their SCO issue).
/// "On time" and "late" are the SCO rule of SupplyShipmentCube (actual time of arrival against the committed one,
/// late above 8 hours), so the numbers by supplier are those of the KPIs SupplierOnTimeDelivery and
/// SupplierLateDeliveries. The report signs in as the user report (CreateUser): SQL over ODBC and SELECT on the three
/// views only. ./test.sh test_bi_report.py checks the views, the user and its rights.
Class HolidayRush.BI.Report [ Abstract ]
{

Parameter USER = "report";

Parameter PASSWORD = "holidayrush";

/// asOf, 00:00, as a timestamp: "today" of the report views (SQL: HolidayRush_BI.AsOf()).
ClassMethod AsOf() As %TimeStamp [ SqlName = AsOf, SqlProc ]
{
    quit ##class(HolidayRush.AsOf).Date()_" 00:00:00"
}

/// User report with the role HolidayRushReport: SQL through the superserver (the service %Service_Bindings, ODBC
/// and JDBC, with its resource %Service_SQL), read access to the SC database and SQL SELECT on the three report
/// views; no SQL on the tables themselves, no web application, no portal, no writes.
ClassMethod CreateUser(password As %String = {..#PASSWORD})
{
    new $namespace
    set $namespace = "%SYS"
    set role = "HolidayRushReport"
    if ##class(Security.Roles).Exists(role) do ##class(Security.Roles).Delete(role)
    set sc = ##class(Security.Roles).Create(role, "Holiday Rush: the Power BI report, SQL over ODBC on the report views only", "%Service_SQL:U,%DB_SC:R")
    write "Role ", role, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
    if ##class(Security.Users).Exists(..#USER) do ##class(Security.Users).Delete(..#USER)
    set sc = ##class(Security.Users).Create(..#USER, role, password, "Power BI report of Sam's Morning", "SC", "", "", 0, 1)
    write "User ", ..#USER, ": ", $select($$$ISOK(sc): "created", 1: $system.Status.GetErrorText(sc)), !
    set $namespace = "SC"
    set rs = ##class(%SQL.Statement).%ExecDirect(, "GRANT SELECT ON HolidayRush_BI.SupplierCalls, HolidayRush_BI.LateShipments, HolidayRush_BI.SupplierDecisions TO "_role)
    write "SQL SELECT for ", role, ": ", $select(rs.%SQLCODE >= 0: "granted", 1: rs.%SQLCODE_" "_rs.%Message), !
}

}
