# Holiday Rush: CrunchCo warehouse on Supply Chain Orchestrator

**TL;DR.** On a Monday morning in December, Sam, the CrunchCo warehouse manager, opens one page and sees which suppliers deliver late, which lot of each item to pack next, the damp days ahead and how much stock can no longer ship, all computed by InterSystems Supply Chain Orchestrator (SCO): Business KPIs on SCO cubes, a REST API, a humidity feed in the SCO production and SCO issues. Install with Docker only, no keys or logins: `git clone <this repository> holidayrush && cd holidayrush && ./setup.sh` (about 3 minutes once the SCO image is downloaded). Then open http://localhost:52773/holidayrush/ (no login window) and run `./test.sh`, which recomputes every number from the data files and compares it with the app.

## Install

Requires Docker with Compose, nothing else: no keys, no logins, no local InterSystems installation (the check commands in the table below use `curl`; `./setup.sh` and `./test.sh` do not).

```bash
git clone <this repository> holidayrush && cd holidayrush
./setup.sh
```

`./setup.sh` takes about 3 minutes once the images are downloaded and ends with `Ready.` and the address of Sam's page. The first run also downloads `intersystems/supplychainorchestrator-community:2026.1-1.7.3` (3.9 GB) and the InterSystems Web Gateway (0.3 GB) from containers.intersystems.com without a login: about 3 minutes more on a fast connection.

`setup.sh` runs `docker compose up -d --build` and waits until the API answers. The build adds two custom objects to the SCO data model (`src/model/`), compiles the app into the `SC` namespace, loads the 17 CrunchCo CSV files of Monday 14 Dec (`dataset-monday/`, see [The data](#the-data-monday-14-dec-after-the-contest-snapshot)), rebuilds the SCO cubes and the app cubes, deploys the KPIs, creates Sam's user, the web applications of his page, the API and IRIS BI, loads the IRIS BI dashboard and adds the humidity feed to the SCO production. Other ports: `WEB_PORT=52774 SUPERSERVER_PORT=1973 ./setup.sh`. The contest snapshot of Friday 11 Dec (`dataset/`) instead of Monday: `DATASET=snapshot ./setup.sh`; back to Monday: `./setup.sh`.

Stop: `docker compose stop` (data kept). Remove: `docker compose down`.

## The four tasks

| Task | What it is | Check |
|---|---|---|
| 1. Supplier Performance KPI | A delivered supply shipment is on time when it arrives no more than 8 hours after its committed time of arrival (the SCO rule of the cube `SupplyShipmentCube`; early counts as on time), and the KPIs `SupplierOnTimeDelivery` (share on time) and `SupplierLateDeliveries` (number of late deliveries) split this by supplier and by purchase order, the one each shipment delivers according to its lines (cube `SupplierDeliveryCube`, built on `SupplyShipmentCube`) | `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scbi/v1/kpi/values/SupplierOnTimeDelivery?expandDimension=supplier"`; `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scbi/v1/kpi/values/SupplierLateDeliveries?expandDimension=supplier"` (`expandDimension=purchaseOrder` for orders) |
| 2. Next-Expiring Lot API | `GET /api/holidayrush/lots/next?item=PART003` returns the lot in stock (quantity above 0) that expires next, skipping lots that expire before `asOf` (expired) or before `asOf` + 21 days, 00:00 (too soon to ship), with the number skipped for each reason; equal expiration dates go to the smaller lot id. `asOf` defaults to the app's today: Monday 2026-12-14, or 2026-12-11 on the contest snapshot (optional: `minDays`, default 21, and `location`); a missing or bad parameter gives 400, an unknown item 404 `unknownItem`, an item with no lot to ship 404 `noLotToShip` | `curl -s -u superuser:SYS "http://localhost:52773/api/holidayrush/lots/next?item=PART003"` |
| 3. Humidity Alerts | Data Integration: the business service `HolidayRush.Humidity.Service` in the SCO interoperability production pulls hourly humidity for the warehouse coordinates (`SC_Data.Location`) from [Open-Meteo](https://open-meteo.com) (no key) every hour into two custom objects of the SCO data model, `HumidityReading` (each hour) and `HumidityDay` (forecast hours at 90% or more for each day). Business KPI: `WarehouseDampHours` adds up those hours on the cube `HumidityDayCube` and raises issues for its base object `HumidityDay`. Issue Management: the SCO KPI issue step opens one issue for each very damp day (category `Humidity`, the hours and the peak of the day in the text) and closes it as no longer valid when the forecast clears; a repeated run updates the open issue and opens no second one | `curl -s -u superuser:SYS -X POST "http://localhost:52773/api/holidayrush/humidity/run?replay=sample"` (without `?replay=sample` it uses the live forecast); `curl -s -u superuser:SYS "http://localhost:52773/api/SC/scdata/v1/issues?triggerObjectId=WarehouseDampHours&status=open"` |
| 4. Warehouse Dashboard | All numbers are for today = `asOf`: Monday 2026-12-14, or the contest snapshot date 2026-12-11 with `DATASET=snapshot` (not the day the cubes were built; another day: `do ##class(HolidayRush.AsOf).Set("2026-12-15")`). **% expiring inventory** (KPI `ExpiringInventoryShare`, with `ExpiringInventoryUnits` for its two parts): units in stock in lots that cannot ship by the task 2 rule, expired or expiring within 3 weeks — Monday 72,983 of 147,355 units, 49.5% (7,691 expired, 65,292 too soon to ship); snapshot 66,280 of 122,783 units, 54.0% (5,091 expired, 61,189 too soon to ship). **# of late sales orders** (KPI `LateSalesOrders`): store orders delivered more than 24 hours after the committed delivery date, the SCO rule, or expected so on `asOf` (ETA of a shipment in transit; what has not arrived by `asOf` arrives no earlier than `asOf`) — Monday 1,090, snapshot 1,042. **Total revenue by product** (KPI `RevenueByProduct`): the value of active sales order lines, every order status, open orders included — Monday $378,450.49, snapshot $361,968.39. Analytics Cube: the SCO cube `SalesOrderLineCube` and four app cubes on SCO cubes or the SCO data model, `WarehouseStockCube` (on `ProductInventoryCube`), `StoreOrderCube` (on `SalesOrderCube`), `SupplierDeliveryCube` (on `SupplyShipmentCube`) and `HumidityDayCube` (on the object `HumidityDay`). Business KPI: `ExpiringInventoryShare`, `ExpiringInventoryUnits`, `LateSalesOrders`, `RevenueByProduct`, `SupplierOnTimeDelivery`, `SupplierLateDeliveries`, `WarehouseDampHours`. Dashboard: Sam's page http://localhost:52773/holidayrush/ (the KPIs, humidity alerts, the next good lot of every item; it reads `/api/holidayrush/dashboard` as `sam`) and the IRIS BI dashboard "Holiday Rush / Warehouse" with the same numbers, http://localhost:52773/csp/holidayrush/_DeepSee.UserPortal.DashboardViewer.zen?DASHBOARD=Holiday%20Rush/Warehouse.dashboard (IRIS login form: `sam` / `holidayrush`; each IRIS BI login takes one of the 8 connections of the Community Edition license until you log out or the session ends after 15 minutes). SCO Workbench tiles, optional: `src/dashboard/workbench-layout.json` | `curl -s -u superuser:SYS "http://localhost:52773/api/holidayrush/dashboard"`; page: http://localhost:52773/holidayrush/ |

Sam's user: `sam`, password `holidayrush` (another one: `SAM_PASSWORD=... ./setup.sh`). He reads the page, its API and the IRIS BI dashboards; he cannot use the Management Portal or `/api/atelier` and has no SQL writes. `DEMO_LOGIN=0 ./setup.sh` makes the page start with a login form instead of signing in by itself.

## The data: Monday 14 Dec, after the contest snapshot

The contest data is a snapshot of Friday 11 Dec (`dataset/`). Sam's morning is Monday 14 Dec, so the app loads `dataset-monday/` by default: the same 17 files in the same format, carried over the weekend by `tools/weekend_replay.py` (`python3 tools/weekend_replay.py dataset dataset-monday`). The replay has five rules and no random draws: a second run gives the same files byte for byte, and `./test.sh` checks that `dataset-monday/` is exactly its output. The snapshot itself: `DATASET=snapshot ./setup.sh`.

**What the weekend replay changes**, rule by rule, Monday against Friday (since Friday's snapshot: 49 deliveries arrived, 147 new store orders, 67 orders shipped):

1. **Store orders placed on 12 and 13 Dec.** 147 new orders (73 and 74), 290 baskets, $16,482.10. The baskets of each product follow the demand plan of that day; the store, the ship date (1–4 days after the order) and the number of lines follow their shares in the snapshot. This week's store orders: 80 → 205.
2. **Supply shipments in transit.** 49 of 110 arrive, 27 on 11 Dec, 14 on 12 Dec and 8 on 13 Dec, on their ETA plus the supplier's cautious delay (the 80th percentile of its delivered shipments against the committed date: 2 days, 1 day for Cocoa Ridge Chocolatiers), not before 11 Dec. The 7 shipments with an ETA by 5 Dec, already later than any delivery in the data, stay in transit, and so do the 54 with an ETA from 12 Dec. This week's store orders that wait for a shipment: 54 → 0; all 205 ship from the shelf.
3. **An arrived shipment line becomes a stock lot.** 92 lots, 25,373 units of 16 items. The data has no production dates, so a new lot expires on its arrival day plus the longest shelf life left among the lots of that item in stock on 11 Dec.
4. **Store orders due 11–13 Dec ship on their day** when the lots usable that day cover them, the units taken by the task 2 rule: 67 orders, 108 baskets (15 open orders of the snapshot, 22 new orders due 13 Dec and what was left of 30 partly shipped orders, which get their second shipment); none is short. Orders already past due on 11 Dec stay as they are, so **past due on Monday are the same 82 orders as on Friday** (11 not started, 71 rests of partly shipped orders; 96 baskets, $8,133.38): the replay makes no order late.
5. **Nothing else changes.** 11 of the 17 files are byte for byte those of the snapshot; in the other six the rows of the snapshot change only where a rule above says so, and the new rows come after them.

Three consequences that are easy to miss:
- **The order of Dark Chocolate Santas (`PART008`) is due by Wed 16 Dec instead of today.** 1,128 units of it arrived (rules 2 and 3), so its usable stock is 1,350 instead of 380, above the lower threshold of 620. The plan still runs out of it, on 23 Dec instead of today: 2,688 of 8,720 plan baskets to 31 Jan cannot be built (Friday: 2,929 of 9,366). It stays the top decision on both days.
- **Lots that will not ship before their ship-by day: 35 → 96.** 63 of the 96 are the fresh lots of rule 3 that the plan does not use up before their ship-by day.
- **The cautious delay is 2 days for all six suppliers on Monday** (Cocoa Ridge Chocolatiers: 1 day on Friday): the 49 weekend deliveries enter the history. The three items that were below their lower threshold on Friday without holding anything up (`PART001`, `PART004`, `PART005`) are above it on Monday (rules 2 and 3).

`./test.sh` recomputes every rule from the snapshot with separate code and checks that the replay makes nothing up: the top decision is the same on both days, Monday has no finding that Friday does not have, the orders past due on Monday are those of Friday, and on Monday the top decision is due on the last day an order loses no basket.

## Check everything: `./test.sh`

```bash
./test.sh
```

`./test.sh` checks the running app: it computes the expected numbers itself, from the CSV files of the data the app loaded (`dataset-monday/` or, after `DATASET=snapshot ./setup.sh`, `dataset/`) for tasks 1, 2 and 4 and for the usable stock count, and from the saved Open-Meteo answer `data/weather/open-meteo-sample.json` for task 3, and compares them with the answers of the checks above. It also checks the weekend replay from the CSV files alone (`tests/check_weekend_replay.py`, below). One `ok` or `FAIL` line per check (226 checks on Monday, 219 on the snapshot), exit code 0 only when all are `ok`. It needs only Docker: it runs with the Python of the SCO image in a one-off container next to the app. One file: `./test.sh test_task2_next_lot.py`. With `DEMO_LOGIN=0` and another password for Sam: `SAM_PASSWORD=... ./test.sh`.

## Bonus table

| Bonus | Points | Where to see it |
|---|---|---|
| Docker Container Usage | 2 | The app runs on InterSystems IRIS in the SCO Community Edition container: `Dockerfile`, `docker-compose.yml`, `./setup.sh` |

## Code

- `Dockerfile`, `iris.script`, `docker-compose.yml`, `setup.sh` — the build and the one-step install; `webgateway/` — the web gateway configuration.
- `src/HolidayRush/Setup.cls` — the install steps inside SCO: data model objects, data, cubes, KPIs, Sam's user and roles, web applications, the humidity service in the production.
- `src/HolidayRush/Data/Loader.cls` — loads the CSV files into the SCO data model (`SC_Data`) with an explicit column map: the CSV headers differ from the SCO column names (`LocationId` → `siteLocationId`, `DeliveryDate` → `actualTimeOfArrival`, …).
- `src/model/*.json` — the custom objects `HumidityReading` and `HumidityDay` of the SCO data model, added through the SCO data model API.
- `src/HolidayRush/Data/*Cube.cls` — the app cubes, each on an SCO cube or SCO data model object: `SupplierDeliveryCube` (task 1), `WarehouseStockCube` and `StoreOrderCube` (task 4), `HumidityCube` and `HumidityDayCube` (task 3).
- `src/HolidayRush/AsOf.cls` — "today" of the app (`asOf`) and the rules that depend on it: the status of a lot by the next-expiring lot rule and the lateness of a store order.
- `src/kpi/*.json` — Business KPI definitions, deployed through the SCO KPI API (`HolidayRush.Setup.LoadKpis`); `src/HolidayRush/KpiReader.cls` — reads KPI values and runs the SCO KPI issue step through the SCO KPI API.
- `src/HolidayRush/Morning/UsableStock.cls` — the usable stock count by date, in Embedded Python over the SCO tables: stock lots by the next-expiring lot rule, shipments in transit on their ETA plus the supplier's usual delay, open purchase orders; store orders first, then the demand plan, through the bill of materials. It gives this week's store orders that wait for shipments in transit, plan baskets that cannot be assembled on their day, lots that will not ship before their ship-by day, and the findings behind them (`GET /api/holidayrush/morning/numbers`).
- `src/HolidayRush/Api/Rest.cls` — REST API: `/lots/next`, `/humidity/run`, `/dashboard`, `/morning/numbers`.
- `src/HolidayRush/Humidity/` — humidity feed and the production service; `data/weather/open-meteo-sample.json` — a saved Open-Meteo answer for runs without network.
- `src/web/index.html` — Sam's page; `src/bi/HolidayRushWarehouse.xml` — the IRIS BI dashboard and its pivot tables.
- `src/dashboard/workbench-layout.json` — the same KPIs as tiles for the SCO Workbench dashboard page.
- `dataset-monday/` — Monday 14 Dec, the data the app loads by default; `tools/weekend_replay.py` — the weekend replay that makes it from `dataset/`.
- `test.sh`, `tests/run.py` (runner and helpers), `tests/test_task*.py` (one file per task), `tests/test_morning_numbers.py` (the usable stock count), `tests/test_weekend_replay.py` and `tests/check_weekend_replay.py` (the weekend replay, rule by rule, and the honesty checks), `tests/monday_numbers.py` (the numbers of Sam's first screen on both days, from the CSV files only).

## Acknowledgements and licenses

- The app: MIT, see `LICENSE`.
- `dataset/` (the CrunchCo data) and `CONTEST_DESCRIPTION.md` come from the contest template [sc-developer-contest-setup](https://openexchange.intersystems.com/package/sc-developer-contest-setup) by InterSystems Corporation, MIT. `dataset-monday/` is that data carried forward by `tools/weekend_replay.py`.
- `webgateway/` comes from [sco-community-setup-example](https://openexchange.intersystems.com/package/sco-community-setup-example) by InterSystems Developer Community, MIT; one redirect for Sam's page is added to `CSP.conf`.
- Weather data by [Open-Meteo.com](https://open-meteo.com), CC BY 4.0: the live feed and `data/weather/open-meteo-sample.json`.
- InterSystems Supply Chain Orchestrator Community Edition and the InterSystems Web Gateway are InterSystems container images under their own terms; `./setup.sh` downloads them, they are not part of this repository.
