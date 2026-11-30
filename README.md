# Holiday Rush: CrunchCo warehouse on Supply Chain Orchestrator

**TL;DR.** On a Monday morning in December, Sam, the CrunchCo warehouse manager, opens one page and sees which suppliers deliver late, which lot of each item to pack next, the damp days ahead and how much stock can no longer ship, all computed by InterSystems Supply Chain Orchestrator (SCO): Business KPIs on SCO cubes, a REST API, a humidity feed in the SCO production and SCO issues. Install with Docker only, no keys or logins: `git clone <this repository> holidayrush && cd holidayrush && ./setup.sh` (about 3 minutes once the SCO image is downloaded). Then open http://localhost:52773/holidayrush/ (no login window) and run `./test.sh`, which recomputes every number from the data files and compares it with the app.

## Install

Requires Docker with Compose, nothing else: no keys, no logins, no local InterSystems installation (the check commands in the table below use `curl`; `./setup.sh` and `./test.sh` do not).

```bash
git clone <this repository> holidayrush && cd holidayrush
./setup.sh
```

`./setup.sh` takes about 3 minutes once the images are downloaded and ends with `Ready.` and the address of Sam's page. The first run also downloads `intersystems/supplychainorchestrator-community:2026.1-1.7.3` (3.9 GB) and the InterSystems Web Gateway (0.3 GB) from containers.intersystems.com without a login: about 3 minutes more on a fast connection.

`setup.sh` runs `docker compose up -d --build` and waits until the API answers. The build adds three custom objects to the SCO data model (`src/model/`), compiles the app into the `SC` namespace, loads the 17 CrunchCo CSV files, rebuilds the SCO cubes and the app cubes, deploys the KPIs, creates Sam's user, the web applications of his page, the API and IRIS BI, loads the IRIS BI dashboard, adds the humidity feed and the analysis of Sam's decisions to the SCO production and opens today's decisions as SCO issues. Other ports: `WEB_PORT=52774 SUPERSERVER_PORT=1973 ./setup.sh`.

Stop: `docker compose stop` (data kept). Remove: `docker compose down`.

## The four tasks

| Task | What it is | Check |
|---|---|---|
| 1. Supplier Performance KPI | A delivered supply shipment is on time when it arrives no more than 8 hours after its committed time of arrival (the SCO rule of the cube `SupplyShipmentCube`; early counts as on time), and the KPIs `SupplierOnTimeDelivery` (share on time) and `SupplierLateDeliveries` (number of late deliveries) split this by supplier and by purchase order, the one each shipment delivers according to its lines (cube `SupplierDeliveryCube`, built on `SupplyShipmentCube`) | `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scbi/v1/kpi/values/SupplierOnTimeDelivery?expandDimension=supplier"`; `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scbi/v1/kpi/values/SupplierLateDeliveries?expandDimension=supplier"` (`expandDimension=purchaseOrder` for orders) |
| 2. Next-Expiring Lot API | `GET /api/holidayrush/lots/next?item=PART003` returns the lot in stock (quantity above 0) that expires next, skipping lots that expire before `asOf` (expired) or before `asOf` + 21 days, 00:00 (too soon to ship), with the number skipped for each reason; equal expiration dates go to the smaller lot id. `asOf` defaults to the data snapshot date, 2026-12-11 (optional: `minDays`, default 21, and `location`); a missing or bad parameter gives 400, an unknown item 404 `unknownItem`, an item with no lot to ship 404 `noLotToShip` | `curl -s -u superuser:SYS "http://localhost:52773/api/holidayrush/lots/next?item=PART003"` |
| 3. Humidity Alerts | Data Integration: the business service `HolidayRush.Humidity.Service` in the SCO interoperability production pulls hourly humidity for the warehouse coordinates (`SC_Data.Location`) from [Open-Meteo](https://open-meteo.com) (no key) every hour into two custom objects of the SCO data model, `HumidityReading` (each hour) and `HumidityDay` (forecast hours at 90% or more for each day). Business KPI: `WarehouseDampHours` adds up those hours on the cube `HumidityDayCube` and raises issues for its base object `HumidityDay`. Issue Management: the SCO KPI issue step opens one issue for each very damp day (category `Humidity`, the hours and the peak of the day in the text) and closes it as no longer valid when the forecast clears; a repeated run updates the open issue and opens no second one | `curl -s -u superuser:SYS -X POST "http://localhost:52773/api/holidayrush/humidity/run?replay=sample"` (without `?replay=sample` it uses the live forecast); `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scdata/v1/issues?triggerObjectId=WarehouseDampHours&status=open"` |
| 4. Warehouse Dashboard | All numbers are for today = `asOf`, the data snapshot date 2026-12-11 (not the day the cubes were built; another day: `do ##class(HolidayRush.AsOf).Set("2026-12-14")`). **% expiring inventory** (KPI `ExpiringInventoryShare`, with `ExpiringInventoryUnits` for its two parts): units in stock in lots that cannot ship by the task 2 rule, expired or expiring within 3 weeks — 66,280 of 122,783 units, 54.0% (5,091 expired, 61,189 too soon to ship). **# of late sales orders** (KPI `LateSalesOrders`): store orders delivered more than 24 hours after the committed delivery date, the SCO rule, or expected so on `asOf` (ETA of a shipment in transit; what has not arrived by `asOf` arrives no earlier than `asOf`) — 1,042. **Total revenue by product** (KPI `RevenueByProduct`): the value of active sales order lines, every order status, open orders included — $361,968.39. Analytics Cube: the SCO cube `SalesOrderLineCube` and four app cubes on SCO cubes or the SCO data model, `WarehouseStockCube` (on `ProductInventoryCube`), `StoreOrderCube` (on `SalesOrderCube`), `SupplierDeliveryCube` (on `SupplyShipmentCube`) and `HumidityDayCube` (on the object `HumidityDay`). Business KPI: `ExpiringInventoryShare`, `ExpiringInventoryUnits`, `LateSalesOrders`, `RevenueByProduct`, `SupplierOnTimeDelivery`, `SupplierLateDeliveries`, `WarehouseDampHours`. Dashboard: Sam's page http://localhost:52773/holidayrush/ (the KPIs, humidity alerts, the next good lot of every item; it reads `/api/holidayrush/dashboard` as `sam`) and the IRIS BI dashboard "Holiday Rush / Warehouse" with the same numbers, http://localhost:52773/csp/holidayrush/_DeepSee.UserPortal.DashboardViewer.zen?DASHBOARD=Holiday%20Rush/Warehouse.dashboard (IRIS login form: `sam` / `holidayrush`; each IRIS BI login takes one of the 8 connections of the Community Edition license until you log out or the session ends after 15 minutes). SCO Workbench tiles, optional: `src/dashboard/workbench-layout.json` | `curl -s -u superuser:SYS "http://localhost:52773/api/holidayrush/dashboard"`; page: http://localhost:52773/holidayrush/ |

Sam's user: `sam`, password `holidayrush` (another one: `SAM_PASSWORD=... ./setup.sh`). He reads the page, its API and the IRIS BI dashboards and makes his decisions through the page's API; he cannot use the Management Portal, `/api/atelier` or the SCO REST API and has no SQL writes. `DEMO_LOGIN=0 ./setup.sh` makes the page start with a login form instead of signing in by itself.

## Check everything: `./test.sh`

```bash
./test.sh
```

`./test.sh` checks the running app: it computes the expected numbers itself, from `dataset/*.csv` for tasks 1, 2 and 4, for the usable stock count and for the effects of Sam's options, and from the saved Open-Meteo answer `data/weather/open-meteo-sample.json` for task 3, and compares them with the answers of the checks above: one `ok` or `FAIL` line per check (192 checks), exit code 0 only when all are `ok`. It needs only Docker: it runs with the Python of the SCO image in a one-off container next to the app. One file: `./test.sh test_task2_next_lot.py`. With `DEMO_LOGIN=0` and another password for Sam: `SAM_PASSWORD=... ./test.sh`.

## Bonus table

| Bonus | Points | Where to see it |
|---|---|---|
| Docker Container Usage | 2 | The app runs on InterSystems IRIS in the SCO Community Edition container: `Dockerfile`, `docker-compose.yml`, `./setup.sh` |

## Code

- `Dockerfile`, `iris.script`, `docker-compose.yml`, `setup.sh` — the build and the one-step install; `webgateway/` — the web gateway configuration.
- `src/HolidayRush/Setup.cls` — the install steps inside SCO: data model objects, data, cubes, KPIs, Sam's user and roles, web applications, the humidity service in the production.
- `src/HolidayRush/Data/Loader.cls` — loads the CSV files into the SCO data model (`SC_Data`) with an explicit column map: the CSV headers differ from the SCO column names (`LocationId` → `siteLocationId`, `DeliveryDate` → `actualTimeOfArrival`, …).
- `src/model/*.json` — the custom objects `HumidityReading`, `HumidityDay` and `MorningDecision` of the SCO data model, added through the SCO data model API.
- `src/HolidayRush/Data/*Cube.cls` — the app cubes, each on an SCO cube or SCO data model object: `SupplierDeliveryCube` (task 1), `WarehouseStockCube` and `StoreOrderCube` (task 4), `HumidityCube` and `HumidityDayCube` (task 3), `MorningDecisionCube` (Sam's decisions).
- `src/HolidayRush/AsOf.cls` — "today" of the app (`asOf`) and the rules that depend on it: the status of a lot by the next-expiring lot rule and the lateness of a store order.
- `src/kpi/*.json` — Business KPI definitions, deployed through the SCO KPI API (`HolidayRush.Setup.LoadKpis`); `src/HolidayRush/KpiReader.cls` — reads KPI values and runs the SCO KPI issue step through the SCO KPI API.
- `src/HolidayRush/Morning/UsableStock.cls` — the usable stock count by date, in Embedded Python over the SCO tables: stock lots by the next-expiring lot rule, shipments in transit on their ETA plus the supplier's cautious delay (the 80th percentile of its deliveries), open purchase orders; store orders first (partly shipped ones with what is left), then the demand plan, through the bill of materials. It gives this week's store orders that wait for shipments in transit, plan baskets that cannot be assembled on their day, lots that will not ship before their ship-by day, and the findings behind them (`GET /api/holidayrush/morning/numbers`).
- `src/HolidayRush/Morning/Decisions.cls`, `DecisionAnalysis.cls`, `ScoCalls.cls` — Sam's decisions as SCO issues: each decision of the count is a `MorningDecision` record; the KPI `MorningDecisions` (`src/kpi/`) raises an SCO issue for it through the SCO KPI issue step; its analysis service, the business process `HolidayRush.Morning.DecisionAnalysis` in the SCO production, puts the options into the SCO issue analysis, each with its effect (the same count with the option's order added: plan baskets closed and still short in the week the order protects, too late for any order today, short after that week with the last day of the next order; for waiting, the baskets lost by each later order day), and waits for Sam's choice through SCO workflow; "Decide" sends the choice to SCO (`completeissueworkflow`), and the issue closes with Sam as its resolution user (`GET /api/holidayrush/morning/decisions`, `POST /api/holidayrush/morning/decide`); the analysis holds the recommended option under both values of the rule priority, customer first or cheapest, so changing the rule needs no new analysis (`POST /api/holidayrush/morning/rules`); every SCO call of the decisions is one named call of `ScoCalls.cls`, the only routine allowed the roles of the SCO REST API, and only for that call.
- `src/HolidayRush/Api/Rest.cls` — REST API: `/lots/next`, `/humidity/run`, `/dashboard`, `/morning/numbers`, `/morning/decisions`, `/morning/decide`, `/morning/rules`, `/morning/issue/{uid}`, `/morning/start-over`, `/morning/refresh`.
- `src/HolidayRush/Humidity/` — humidity feed and the production service; `data/weather/open-meteo-sample.json` — a saved Open-Meteo answer for runs without network.
- `src/web/index.html` — Sam's page; `src/bi/HolidayRushWarehouse.xml` — the IRIS BI dashboard and its pivot tables.
- `src/dashboard/workbench-layout.json` — the same KPIs as tiles for the SCO Workbench dashboard page.
- `test.sh`, `tests/run.py` (runner and helpers), `tests/test_task*.py` (one file per task), `tests/test_morning_numbers.py` (the usable stock count), `tests/test_morning_decisions.py` (Sam's decisions through SCO issues; it starts the decisions over at its beginning and end).

## Acknowledgements and licenses

- The app: MIT, see `LICENSE`.
- `dataset/` (the CrunchCo data) and `CONTEST_DESCRIPTION.md` come from the contest template [sc-developer-contest-setup](https://openexchange.intersystems.com/package/sc-developer-contest-setup) by InterSystems Corporation, MIT.
- `webgateway/` comes from [sco-community-setup-example](https://openexchange.intersystems.com/package/sco-community-setup-example) by InterSystems Developer Community, MIT; one redirect for Sam's page is added to `CSP.conf`.
- Weather data by [Open-Meteo.com](https://open-meteo.com), CC BY 4.0: the live feed and `data/weather/open-meteo-sample.json`.
- InterSystems Supply Chain Orchestrator Community Edition and the InterSystems Web Gateway are InterSystems container images under their own terms; `./setup.sh` downloads them, they are not part of this repository.
