/// Power BI report, "Who to call first": one row per supplier. CallOrder 1 is the supplier with the most shipments in
/// transit past their committed time of arrival on asOf (OverdueInTransit), then the most late deliveries, then by
/// name. Delivered, OnTime and Late are the SCO rule of SupplyShipmentCube, the numbers of the KPIs
/// SupplierOnTimeDelivery (OnTime of Delivered) and SupplierLateDeliveries (Late) by supplier.
Class HolidayRush.BI.SupplierCalls [ ClassType = view, CompileAfter = HolidayRush.BI.Report, DdlAllowed, Not ProcedureBlock, Owner = {_SYSTEM}, SqlTableName = SupplierCalls, ViewQuery = {
SELECT ROW_NUMBER() OVER (ORDER BY x.OverdueInTransit DESC, x.Late DESC, x.Supplier) AS CallOrder,
    x.SupplierId, x.Supplier, x.OverdueInTransit, x.InTransit, x.Late, x.OnTime, x.Delivered
FROM (SELECT s.uid AS SupplierId, %EXACT(s.name) AS Supplier,
    (SELECT COUNT(*) FROM SC_Data.SupplyShipment d WHERE d.supplierId = s.uid AND d.actualTimeOfArrival IS NULL
        AND d.committedTimeOfArrival < HolidayRush_BI.AsOf()) AS OverdueInTransit,
    (SELECT COUNT(*) FROM SC_Data.SupplyShipment d WHERE d.supplierId = s.uid AND d.actualTimeOfArrival IS NULL) AS InTransit,
    (SELECT COUNT(*) FROM SC_Data.SupplyShipment d WHERE d.supplierId = s.uid AND d.actualTimeOfArrival IS NOT NULL
        AND DATEDIFF('s', d.committedTimeOfArrival, d.actualTimeOfArrival) > 28800) AS Late,
    (SELECT COUNT(*) FROM SC_Data.SupplyShipment d WHERE d.supplierId = s.uid AND d.actualTimeOfArrival IS NOT NULL
        AND DATEDIFF('s', d.committedTimeOfArrival, d.actualTimeOfArrival) <= 28800) AS OnTime,
    (SELECT COUNT(*) FROM SC_Data.SupplyShipment d WHERE d.supplierId = s.uid AND d.actualTimeOfArrival IS NOT NULL) AS Delivered
    FROM SC_Data.Supplier s) x
} ]
{

}
