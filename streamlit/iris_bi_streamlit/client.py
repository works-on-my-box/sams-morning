"""A client of the IRIS BI REST API (version 3, the classes %Api.DeepSee and %DeepSee.REST.v3 of InterSystems IRIS), on
the Python standard library only.

The API answers at <server><root>/v3/<namespace>/...; the root is /api/deepsee, where IRIS mounts it, unless another
web application mounts the same classes. The client calls only Info (lists, filters) and Data (definitions, pivot
tables, MDX, KPIs): it reads, it never builds a cube or saves an item. It runs as the IRIS user it signs in with, with
that user's rights in IRIS BI.

Settings come from the arguments or from the environment: IRIS_BI_SERVER (http://localhost:52773), IRIS_BI_ROOT
(/api/deepsee), IRIS_BI_NAMESPACE (USER), IRIS_BI_USER, IRIS_BI_PASSWORD.
"""
import base64
import json
import os
import urllib.error
import urllib.parse
import urllib.request

DEFAULTS = {"server": "http://localhost:52773", "root": "/api/deepsee", "namespace": "USER"}


class IrisBIError(Exception):
    """An error of IRIS BI or of the HTTP call: <status> (HTTP status, 0 without an answer) and the message of IRIS."""

    def __init__(self, message, status=0):
        super().__init__(message)
        self.status = status


def _number(v):
    """A cell value as a number: '' and None are None, '12' is 12, '1.5' is 1.5; anything else stays as it is."""
    if v is None or v == "":
        return None
    if isinstance(v, (int, float)):
        return v
    try:
        f = float(v)
    except (TypeError, ValueError):
        return v
    return int(f) if f.is_integer() and "." not in str(v) else f


class Table:
    """The answer of a pivot table, an MDX query or a KPI as a table: <columns> and <rows> (labels, the members of a
    tuple joined with " / ", as IRIS BI writes them), <values> (numbers, None for an empty cell) and <formatted> (the
    cells as IRIS BI formats them), row by row; <mdx>, the query IRIS ran."""

    def __init__(self, columns, rows, values, formatted, mdx=""):
        self.columns, self.rows, self.values, self.formatted, self.mdx = columns, rows, values, formatted, mdx

    @classmethod
    def from_mdx_result(cls, answer):
        """From the answer of Data/PivotExecute or Data/MDXExecute: Axes[0] are the columns, Axes[1] the rows."""
        result = answer.get("Result") or {}
        axes = result.get("Axes") or []

        def labels(axis):
            return [" / ".join(m.get("Name", "") for m in t.get("Members", [])) for t in axis.get("Tuples", [])]

        columns = labels(axes[0]) if axes else [""]
        rows = labels(axes[1]) if len(axes) > 1 else [""]
        cells = result.get("CellData") or []
        n = len(columns)
        values, formatted = [], []
        for r in range(len(rows)):
            row = cells[r * n:(r + 1) * n]
            values.append([_number(c.get("ValueLogical")) for c in row])
            formatted.append([str(c.get("ValueFormatted", c.get("ValueLogical", ""))) for c in row])
        return cls(columns, rows, values, formatted, (answer.get("Info") or {}).get("MDXText", ""))

    @classmethod
    def from_kpi_result(cls, answer):
        """From the answer of Data/KPIExecute: a row for each series, a column for each property."""
        result = answer.get("Result") or {}
        props = [p.get("name") for p in result.get("Properties", [])]
        captions = [p.get("caption") or p.get("name") for p in result.get("Properties", [])]
        series = result.get("Series") or []
        values = [[_number(s.get(p)) for p in props] for s in series]
        formatted = [["" if s.get(p) is None else str(s.get(p)) for p in props] for s in series]
        return cls(captions, [str(s.get("seriesName", i + 1)) for i, s in enumerate(series)], values, formatted)

    def to_pandas(self, formatted=False):
        """A pandas DataFrame: the row labels as its index, the column labels as its columns; numbers, or the cells as
        IRIS BI formats them with formatted=True. Needs pandas (Streamlit brings it)."""
        import pandas as pd
        return pd.DataFrame(self.formatted if formatted else self.values, index=self.rows, columns=self.columns)


class Client:
    """The IRIS BI REST API of one IRIS namespace, as one IRIS user."""

    def __init__(self, server=None, namespace=None, user=None, password=None, root=None, timeout=60):
        env = os.environ.get
        self.server = (server or env("IRIS_BI_SERVER") or DEFAULTS["server"]).rstrip("/")
        self.root = "/" + (root or env("IRIS_BI_ROOT") or DEFAULTS["root"]).strip("/")
        self.namespace = namespace or env("IRIS_BI_NAMESPACE") or DEFAULTS["namespace"]
        self.user = user if user is not None else env("IRIS_BI_USER", "")
        password = password if password is not None else env("IRIS_BI_PASSWORD", "")
        self._auth = "Basic " + base64.b64encode("{}:{}".format(self.user, password).encode()).decode()
        self.timeout = timeout
        self.base = "{}{}/v3/{}".format(self.server, self.root, urllib.parse.quote(self.namespace))

    def call(self, path, body=None):
        """The JSON answer of GET (or POST <body>) <base>/<path>; IrisBIError for an HTTP error or an error of IRIS BI."""
        data = None if body is None else json.dumps(body).encode()
        headers = {"Authorization": self._auth, "Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(self.base + "/" + path, data=data, headers=headers, method="GET" if data is None else "POST")
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                raw = r.read()
        except urllib.error.HTTPError as e:
            text = e.read().decode(errors="replace")
            raise IrisBIError(_message(text) or "HTTP {} {}".format(e.code, e.reason), e.code) from None
        except (urllib.error.URLError, OSError) as e:
            raise IrisBIError("No answer from {}: {}".format(self.server, getattr(e, "reason", e))) from None
        try:
            answer = json.loads(raw)
        except ValueError:
            raise IrisBIError("Not a JSON answer from {}: {}".format(self.base + "/" + path, raw[:200].decode(errors="replace")), 200) from None
        error = (answer.get("Info") or {}).get("Error") if isinstance(answer, dict) else None
        if error:
            raise IrisBIError(error.get("ErrorMessage", str(error)) if isinstance(error, dict) else str(error), 200)
        return answer

    @staticmethod
    def _item(name, ext):
        """The name of a folder item with its extension (Folder/Name.dashboard), quoted for the path of a call."""
        if not name.lower().endswith("." + ext):
            name += "." + ext
        return urllib.parse.quote(name)

    def test(self):
        """Info/TestConnection: the namespace and the version of IRIS that answer."""
        return self.call("Info/TestConnection")

    def dashboards(self):
        """The full names of the dashboards the user may open (Folder/Name, without .dashboard)."""
        return [d["fullName"] for d in self.call("Info/Dashboards")["Result"].get("Dashboards", [])]

    def pivots(self):
        """The full names of the saved pivot tables the user may open (Folder/Name, without .pivot)."""
        return [p["fullName"] for p in self.call("Info/Pivots")["Result"].get("Pivots", [])]

    def cubes(self):
        """The names of the cubes and subject areas."""
        return [c["name"] for c in self.call("Info/Cubes")["Result"].get("Cubes", [])]

    def dashboard(self, name):
        """The definition of a dashboard (Data/GetDashboard): title, widgets with type, subtype, data source and
        controls, and their geometry."""
        return self.call("Data/GetDashboard/" + self._item(name, "dashboard"))["Result"]

    def pivot_definition(self, name):
        """The definition of a saved pivot table (Data/GetPivot): its cube, its MDX and the rest."""
        return self.call("Data/GetPivot/" + self._item(name, "pivot"))["Result"]

    def pivot(self, name, filters=None):
        """A saved pivot table as IRIS BI runs it (Data/PivotExecute). With <filters> (specs such as
        "[Store].[H1].[Store].&[S1]"), its MDX runs with the filters added (Data/MDXExecute, FILTERS), as a filter of a
        dashboard adds them: PivotExecute does not apply filters to a pivot table with its own MDX."""
        if filters:
            d = self.pivot_definition(name)
            return self.mdx(d.get("userMDX") or d.get("mdx") or d.get("baseMDX"), filters)
        return Table.from_mdx_result(self.call("Data/PivotExecute", {"PIVOT": name if name.lower().endswith(".pivot") else name + ".pivot"}))

    def mdx(self, query, filters=None):
        """An MDX query (Data/MDXExecute), with <filters> added as %FILTER."""
        body = {"MDX": query}
        if filters:
            body["FILTERS"] = list(filters)
        return Table.from_mdx_result(self.call("Data/MDXExecute", body))

    def kpi(self, name, filters=None):
        """A KPI (Data/KPIExecute); <filters>: [{"name": spec, "value": "&[key]"}]."""
        body = {"KPI": name[:-4] if name.lower().endswith(".kpi") else name}
        if filters:
            body["FILTERS"] = list(filters)
        return Table.from_kpi_result(self.call("Data/KPIExecute", body))

    def filters(self, cube):
        """The filters of a cube (Info/Filters): [(caption, spec)]."""
        return [(f["caption"], f["value"]) for f in self.call("Info/Filters/" + urllib.parse.quote(cube))["Result"].get("Filters", [])]

    def filter_members(self, cube, spec):
        """The values of a filter of a cube (Info/FilterMembers): [(text, key)], the key as &[...]."""
        path = "Info/FilterMembers/{}/{}".format(urllib.parse.quote(cube), urllib.parse.quote(spec))
        return [(m["text"], m["value"]) for m in self.call(path)["Result"].get("FilterMembers", [])]


def _message(text):
    """The message of an error answer of IRIS BI, if the text is one."""
    try:
        error = json.loads(text).get("Info", {}).get("Error")
    except (ValueError, AttributeError):
        return ""
    return error.get("ErrorMessage", "") if isinstance(error, dict) else str(error or "")
