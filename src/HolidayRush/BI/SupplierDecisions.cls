/// Power BI report, Sam's decisions that wait for a supplier: each "order now" decision of Sam's page with the supplier
/// it orders from (the supplier with the most supply shipment lines of the item, as in the count,
/// HolidayRush.Morning.UsableStock) and the state of its latest SCO issue: "Waiting for Sam", "Decided by <user>" once
/// SCO has closed it through the workflow ("Decide" on the page), or "Closed in SCO".
Class HolidayRush.BI.SupplierDecisions [ ClassType = view, CompileAfter = HolidayRush.BI.Report, DdlAllowed, Not ProcedureBlock, Owner = {_SYSTEM}, SqlTableName = SupplierDecisions, ViewQuery = {
SELECT s.uid AS SupplierId, %EXACT(s.name) AS Supplier, d.uid AS Decision, i.description AS Description,
    d.deadline AS DecideBy, d.baskets AS Baskets,
    CASE WHEN i.status = 'closed' AND i.resolutionType = 'bpl' AND i.resolutionUser IS NOT NULL THEN 'Decided by ' || i.resolutionUser
        WHEN i.status = 'closed' THEN 'Closed in SCO' ELSE 'Waiting for Sam' END AS State
FROM SC_Data.MorningDecision d, SC_Data.Issue i, SC_Data.Supplier s
WHERE d.decisionType = 1 AND d.state = 'decide'
    AND i.ID = (SELECT MAX(i2.ID) FROM SC_Data.Issue i2 WHERE i2.impactedObjectId = d.uid AND i2.triggerType = 'KPI'
        AND i2.triggerObjectId = 'MorningDecisions')
    AND s.uid = (SELECT TOP 1 sh.supplierId FROM SC_Data.SupplyShipmentLine l JOIN SC_Data.SupplyShipment sh ON sh.uid = l.supplyShipmentId
        WHERE l.productId = d.objectId GROUP BY sh.supplierId ORDER BY COUNT(*) DESC, sh.supplierId)
} ]
{

}
