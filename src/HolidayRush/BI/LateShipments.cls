/// Power BI report, the late shipments of a supplier: one row per supply shipment delivered late by the SCO rule of
/// SupplyShipmentCube (more than 8 hours after the committed time of arrival) or still in transit after its committed
/// time on asOf. Promised: the committed time of arrival; Arrived: the actual time; Expected: the ETA of a shipment in
/// transit as SCO has it; DaysLate: arrived minus promised, for a shipment in transit asOf minus promised (late so far).
Class HolidayRush.BI.LateShipments [ ClassType = view, CompileAfter = HolidayRush.BI.Report, DdlAllowed, Not ProcedureBlock, Owner = {_SYSTEM}, SqlTableName = LateShipments, ViewQuery = {
SELECT sh.supplierId AS SupplierId, %EXACT(s.name) AS Supplier, sh.uid AS Shipment, sh.purchaseOrder AS PurchaseOrder,
    CASE WHEN sh.actualTimeOfArrival IS NULL THEN 'In transit, overdue' ELSE 'Arrived late' END AS State,
    sh.committedTimeOfArrival AS Promised, sh.actualTimeOfArrival AS Arrived, sh.estimatedTimeOfArrival AS Expected,
    CAST(ROUND(DATEDIFF('s', sh.committedTimeOfArrival, COALESCE(sh.actualTimeOfArrival, HolidayRush_BI.AsOf())) / 86400.0, 1) AS NUMERIC(6, 1)) AS DaysLate
FROM SC_Data.SupplyShipment sh JOIN SC_Data.Supplier s ON s.uid = sh.supplierId
WHERE (sh.actualTimeOfArrival IS NOT NULL AND DATEDIFF('s', sh.committedTimeOfArrival, sh.actualTimeOfArrival) > 28800)
    OR (sh.actualTimeOfArrival IS NULL AND sh.committedTimeOfArrival < HolidayRush_BI.AsOf())
} ]
{

}
