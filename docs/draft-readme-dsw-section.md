### Monday sheet as a PDF from DeepSeeWeb

Sam walks the warehouse on Monday morning with his sheet on paper: the three tiers on one page, today's decisions on the other. He prints it from DeepSeeWeb (DSW), where he reads the same numbers, with no right to edit a dashboard. This is the idea [DPI-I-282](https://ideas.intersystems.com/ideas/DPI-I-282), done inside DSW: put the widgets of a dashboard on one or several sheets, then print this view to a PDF file.

DSW can already export one chart (it sends the chart to the Highcharts export server, so without internet nothing comes) and print one chart through the browser's print window. A sheet of several widgets in one PDF it did not have. The app adds it as a DSW addon, `dsw/pdfReport.js` (the portlet `DSW.Addons.pdfReport`): DSW's own addon mechanism, so it works on any dashboard that has the widget, and the PDF is made in the browser by DSW, with no call to the app's REST API and no other address.

1. `./setup.sh` (or the IPM install) installs DSW from the IPM registry with the addon. Open http://localhost:52773/dsw/index.html: user `sam`, password `holidayrush`, namespace `SC`, then the folder "Holiday Rush" and the dashboard "Monday sheet in DSW".
2. The widget "PDF report" lists the other widgets of the dashboard. Put each on "Sheet 1", "Sheet 2" or "Not printed", and order them with the arrows. DSW keeps the arrangement with the other settings of the dashboard's widgets (in the browser), so it is there the next morning.
3. Press "PDF". The browser saves the file: a page per sheet, the dashboard title and the sheet at the top, each widget with its title, pivot tables as text (what DSW shows), charts as pictures, the date and the page number at the bottom. Sample: [docs/monday-sheet-dsw.pdf](docs/monday-sheet-dsw.pdf).

![The Monday sheet in DSW with the PDF report](docs/dsw-monday-sheet.png)

- **Any dashboard.** The addon is not tied to the app's data: the dashboard "Warehouse in DSW" has it too, with a bar chart, which comes out as a picture. To put it on another dashboard, add a widget of type portlet `DSW.Addons.pdfReport`.
- **Rights.** Sam views the dashboards in DSW, as in IRIS BI. The two MDX2JSON calls that save a dashboard (`/saveWidget`, `/deleteWidget`) are open only to a user with the IRIS BI right to edit dashboards (`%DeepSee_PortalEdit`); without that, MDX2JSON would let anyone who reads a dashboard change it.
- **Check.** `node tests/dsw_pdf.js` (Playwright, as `tests/judge_path.js`): Sam in DSW, the sheets arranged and kept after a reload, the PDF of 2 pages with the numbers of his first screen, no request to the REST API or to another host while it is made, the same addon on "Warehouse in DSW" with the chart as a picture. `./test.sh test_dsw.py`: DSW and the addon installed, Sam's two DSW dashboards, his rights.
- **On the online demo** DSW is closed; it runs in Docker and with the IPM install.
- **Upstream.** The same addon is offered to DeepSeeWeb: [pull request](TODO).
- **Source.** `dsw/pdfReport.ts` (built in a DeepSeeWeb clone with `npm run build:addons`, packed with jsPDF by `dsw/pack.js`), the setup `src/HolidayRush/BI/Dsw.cls` and `DswRest.cls`.

For "Acknowledgements and licenses": jsPDF 2.5.2 (MIT license, `dsw/jspdf-LICENSE.txt`), packed into `dsw/pdfReport.js`; DeepSeeWeb (MIT license) and MDX2JSON are installed from the IPM registry, not copied into this repository.
