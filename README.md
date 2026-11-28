# Holiday Rush: CrunchCo warehouse on Supply Chain Orchestrator

**TL;DR.** `./setup.sh` builds InterSystems Supply Chain Orchestrator (SCO) Community Edition with the CrunchCo data already loaded and starts it. Then open http://localhost:52773/api/holidayrush/dashboard.html (user `superuser`, password `SYS`). The four contest tasks are SCO Business KPIs on SCO analytics cubes, a REST API, a humidity feed in the SCO interoperability production that opens SCO issues, and one dashboard.

## Install

Requires Docker with Compose and `curl`.

```bash
git clone <this repository> holidayrush && cd holidayrush
./setup.sh
```

`setup.sh` runs `docker compose up -d --build` and waits until the API answers. The image is `intersystems/supplychainorchestrator-community:2026.1-1.7.3`; the build compiles the app into the `SC` namespace, loads the 17 CrunchCo CSV files, rebuilds the SCO cubes, deploys the KPIs, creates the web application and adds the humidity feed to the SCO production. Other ports: `WEB_PORT=52774 SUPERSERVER_PORT=1973 ./setup.sh`.

Stop: `docker compose stop` (data kept). Remove: `docker compose down`.

## The four tasks

| Task | What it is | Check |
|---|---|---|
| 1. Supplier Performance KPI | A delivered supply shipment is on time when it arrives no more than 8 hours after its committed time of arrival (the SCO rule of the cube `SupplyShipmentCube`; early counts as on time), and the KPIs `SupplierOnTimeDelivery` (share on time) and `SupplierLateDeliveries` (number of late deliveries) split this by supplier and by purchase order, the one each shipment delivers according to its lines (cube `SupplierDeliveryCube`, built on `SupplyShipmentCube`) | `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scbi/v1/kpi/values/SupplierOnTimeDelivery?expandDimension=supplier"`; `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scbi/v1/kpi/values/SupplierLateDeliveries?expandDimension=supplier"` (`expandDimension=purchaseOrder` for orders) |
| 2. Next-Expiring Lot API | `GET /api/holidayrush/lots/next?item=PART003` returns the lot in stock (quantity above 0) that expires next, skipping lots that expire before `asOf` (expired) or before `asOf` + 21 days, 00:00 (too soon to ship), with the number skipped for each reason; equal expiration dates go to the smaller lot id. `asOf` defaults to the data snapshot date, 2026-12-11 (optional: `minDays`, default 21, and `location`); a missing or bad parameter gives 400, an unknown item 404 `unknownItem`, an item with no lot to ship 404 `noLotToShip` | `curl -s -u superuser:SYS "http://localhost:52773/api/holidayrush/lots/next?item=PART003"` |
| 3. Humidity Alerts | Data Integration: the business service `HolidayRush.Humidity.Service` in the SCO interoperability production pulls hourly humidity for the warehouse coordinates (`SC_Data.Location`) from [Open-Meteo](https://open-meteo.com) (no key) every hour into two custom objects of the SCO data model, `HumidityReading` (each hour) and `HumidityDay` (forecast hours at 90% or more for each day). Business KPI: `WarehouseDampHours` adds up those hours on the cube `HumidityDayCube` and raises issues for its base object `HumidityDay`. Issue Management: the SCO KPI issue step opens one issue for each very damp day (category `Humidity`, the hours and the peak of the day in the text) and closes it as no longer valid when the forecast clears; a repeated run updates the open issue and opens no second one | `curl -s -u superuser:SYS -X POST "http://localhost:52773/api/holidayrush/humidity/run?replay=sample"` (without `?replay=sample` it uses the live forecast); `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scdata/v1/issues?triggerObjectId=WarehouseDampHours&status=open"` |
| 4. Warehouse Dashboard | One page: expiring stock, late store orders, revenue by product, supplier on-time delivery, humidity alerts and the next good lot of every item, all read from SCO KPIs | `curl -s -u superuser:SYS "http://localhost:52773/api/holidayrush/dashboard"`; page: `/api/holidayrush/dashboard.html` |

`./test.sh` checks the running app: it computes the expected numbers from `dataset/*.csv` and compares them with the answers of the checks above, one `ok` or `FAIL` line per check, exit code 0 only when all are `ok`; it needs only Docker.

## Code

- `src/HolidayRush/Data/Loader.cls` — loads the CSV files into the SCO data model (`SC_Data`) with an explicit column map: the CSV headers differ from the SCO column names (`LocationId` → `siteLocationId`, `DeliveryDate` → `actualTimeOfArrival`, …).
- `src/kpi/*.json` — Business KPI definitions, deployed through the SCO KPI API (`HolidayRush.Setup.LoadKpis`).
- `src/HolidayRush/Api/Rest.cls` — REST API and the dashboard page.
- `src/HolidayRush/Humidity/` — humidity feed and the production service; `data/weather/open-meteo-sample.json` — a saved Open-Meteo answer for runs without network.
- `src/dashboard/workbench-layout.json` — the same KPIs as tiles for the SCO Workbench dashboard page.

Weather data: Open-Meteo, CC BY 4.0. Dataset and contest description: the `sc-developer-contest-setup` template by InterSystems (MIT).
