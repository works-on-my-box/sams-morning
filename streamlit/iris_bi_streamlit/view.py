"""IRIS BI in Streamlit: a saved dashboard, a saved pivot table or an MDX query of IRIS BI on a Streamlit page, over the
IRIS BI REST API (client.py).

    import iris_bi_streamlit as bi
    bi.connect()                              # the IRIS_BI_* environment, or a sign-in form on the page
    bi.dashboard("Sales/Overview")            # any saved dashboard of the namespace

A dashboard is drawn from its definition in IRIS BI: its widgets in the order of their places on the dashboard, each
with its title. A pivot table widget is a table with the row and column labels and the cells as IRIS BI formats them;
a chart of IRIS BI (bars, columns, lines, areas, pie and donut, and their stacked, 3D and marker variants, drawn flat) is
a chart of the same data; a meter or a scorecard is a row of metrics; a widget of any other type is the table of the
data of its source, under a line that names its type. A filter control of the dashboard is a choice above it, and it
filters the widgets it targets. The data is read at every run of the page.
"""
import os

import streamlit as st

from .client import Client, IrisBIError

STATE = "iris_bi_client"
BARS = ("barchart",)
COLUMNS = ("columnchart",)
LINES = ("linechart", "linechartmarkers", "timechart")
AREAS = ("areachart",)
PIES = ("piechart", "piechart3d", "donutchart", "donutchart3d")
METRICS = ("meter", "scorecardwidget", "scorecard")
FILTER_ACTIONS = ("applyfilter", "setfilter")


def connected():
    """The connection this session signed in with, or one from the environment (IRIS_BI_USER and IRIS_BI_PASSWORD
    set), or None; no form."""
    if STATE not in st.session_state and os.environ.get("IRIS_BI_USER") and os.environ.get("IRIS_BI_PASSWORD") is not None:
        st.session_state[STATE] = Client()
    return st.session_state.get(STATE)


def connect(server=None, namespace=None, user=None, password=None, root=None):
    """The connection of this page: with arguments, a new one; without, the one this session signed in with, or one
    from the environment, or else a sign-in form (the page stops until the user signs in)."""
    if user is not None or server or namespace or root:
        st.session_state[STATE] = Client(server, namespace, user, password, root)
    elif connected() is None:
        login()
    return st.session_state[STATE]


def login(title="Sign in to IRIS BI"):
    """A sign-in form: IRIS user and password, and the connection under "Connection" (server, IRIS BI REST API root,
    namespace; the IRIS_BI_* environment fills them). The password stays in the memory of this session only."""
    defaults = Client()
    with st.form("iris-bi-login"):
        st.subheader(title)
        user = st.text_input("User", value=os.environ.get("IRIS_BI_USER", ""))
        password = st.text_input("Password", type="password")
        with st.expander("Connection"):
            server = st.text_input("IRIS server", value=defaults.server)
            root = st.text_input("IRIS BI REST API root", value=defaults.root)
            namespace = st.text_input("Namespace", value=defaults.namespace)
        if st.form_submit_button("Sign in"):
            client = Client(server, namespace, user, password, root)
            try:
                client.test()
            except IrisBIError as e:
                st.error("IRIS BI did not let {} in: {}".format(user or "this user", e))
            else:
                st.session_state[STATE] = client
                st.rerun()
    st.stop()


def sign_out():
    st.session_state.pop(STATE, None)


def _client(client):
    return client or connect()


def dashboards(client=None):
    """The dashboards of the namespace this user may open."""
    return _client(client).dashboards()


def pivots(client=None):
    """The saved pivot tables of the namespace this user may open."""
    return _client(client).pivots()


def kind(widget):
    """How a widget is drawn: "table", "bar", "column", "line", "area", "pie", "metric" or "other"."""
    wtype, sub = (widget.get("type") or "").lower(), (widget.get("subtype") or "").lower()
    if wtype in METRICS:
        return "metric"
    if wtype != "pivot":
        return "other"
    if sub in ("", "pivot", "pivottable"):
        return "table"
    for name, subtypes in (("bar", BARS), ("column", COLUMNS), ("line", LINES), ("area", AREAS), ("pie", PIES)):
        if sub in subtypes or sub.replace("stacked", "").replace("3d", "") in subtypes:
            return name
    return "other"


def show_table(table):
    """A table with the row and column labels and the cells as IRIS BI formats them."""
    df = table.to_pandas(formatted=True)
    if list(df.index) == [""]:
        df.index = [" "]
    st.table(df)


def show_chart(table, how, subtype=""):
    """A chart of the numbers of <table> (Altair, which Streamlit brings): categories are its rows in their order in
    IRIS BI, series its columns; <how> "bar" (horizontal), "column", "line", "area" or "pie" (the first column);
    <subtype>, the subtype of the widget in IRIS BI: stacked bars, a donut, a line with markers."""
    import altair as alt
    df = table.to_pandas().apply(lambda c: c.map(lambda v: v if isinstance(v, (int, float)) else None)).fillna(0)
    order = [str(r) for r in df.index]
    data = df.set_axis(order).reset_index(names="row").melt(id_vars="row", var_name="series", value_name="value")
    tip = [alt.Tooltip("row:N", title=""), alt.Tooltip("series:N", title=""), alt.Tooltip("value:Q", title="", format=",")]
    if how == "pie":
        data = data[data["series"] == df.columns[0]]
        chart = alt.Chart(data).mark_arc(innerRadius=50 if "donut" in subtype else 0).encode(
            theta="value:Q", color=alt.Color("row:N", sort=order, title=None), tooltip=tip)
    else:
        stacked = "stacked" in subtype
        cat, val = alt.X("row:N", sort=order, title=None), alt.Y("value:Q", title=None, stack="zero" if stacked else None)
        if how == "bar":
            cat, val = alt.Y("row:N", sort=order, title=None), alt.X("value:Q", title=None, stack="zero" if stacked else None)
        mark = {"bar": "mark_bar", "column": "mark_bar", "line": "mark_line", "area": "mark_area"}[how]
        chart = getattr(alt.Chart(data), mark)(**({"point": True} if "markers" in subtype else {"opacity": 0.6} if how == "area" else {}))
        chart = chart.encode(cat, val, color=alt.Color("series:N", title=None), tooltip=tip)
        if how in ("bar", "column") and not stacked and len(df.columns) > 1:
            chart = chart.encode(**({"yOffset": "series:N"} if how == "bar" else {"xOffset": "series:N"}))
    st.altair_chart(chart, width="stretch")


def show_metrics(table, widget):
    """A meter or a scorecard: a metric for each value it shows (its data properties, or every column), for the first
    row of its source (a meter) or for each row (a scorecard)."""
    columns = [c.lower() for c in table.columns]
    props = [p for p in widget.get("dataProperties") or [] if (p.get("dataValue") or "").lower() in columns]
    picks = [(p.get("label") or p.get("dataValue"), columns.index(p["dataValue"].lower())) for p in props] or \
            [(c, i) for i, c in enumerate(table.columns)]
    rows = range(len(table.rows)) if (widget.get("type") or "").lower() != "meter" else range(min(1, len(table.rows)))
    for r in rows:
        cells = st.columns(max(1, len(picks)))
        for cell, (label, i) in zip(cells, picks):
            name = label if len(rows) == 1 or not table.rows[r] else "{} - {}".format(table.rows[r], label)
            cell.metric(name, table.formatted[r][i] if table.formatted[r][i] != "" else "-")


def _source_table(client, widget, filters):
    """The data of the source of a widget, with the filters that target it ([(spec, value)]): a pivot table, a KPI, or
    None."""
    source = widget.get("dataSource") or ""
    if source.lower().endswith(".pivot"):
        # a pivot table takes a filter as one spec: [Dim].[H1].[Level].&[key]
        return client.pivot(source, ["{}.{}".format(spec, value) for spec, value in filters])
    if source.lower().endswith(".kpi"):
        # a KPI takes a filter as its name and its value
        return client.kpi(source, [{"name": spec, "value": value} for spec, value in filters])
    return None


def show_widget(client, widget, filters=()):
    """One widget of a dashboard, drawn by its type; an error of IRIS BI is shown as text in its place."""
    how = kind(widget)
    title = widget.get("title") or widget.get("name") or ""
    with st.container(border=True):
        if title:
            st.markdown("**{}**".format(title.replace("*", "\\*")))
        try:
            table = _source_table(client, widget, list(filters))
        except IrisBIError as e:
            st.error(str(e))
            return
        if table is None:
            st.caption("Widget of type {} without data to show (no pivot table or KPI as its source).".format(_type(widget)))
            return
        if how == "table":
            show_table(table)
        elif how == "metric":
            show_metrics(table, widget)
        elif how == "other":
            st.caption("Widget of type {}: the table of its data source.".format(_type(widget)))
            show_table(table)
        else:
            show_chart(table, how, (widget.get("subtype") or "").lower())


def _type(widget):
    return "/".join(x for x in (widget.get("type"), widget.get("subtype")) if x) or "unknown"


def _filter_source(client, widget, cache):
    """Where the values of a filter of a widget come from: the cube of its pivot table, or its KPI (name.kpi)."""
    source = widget.get("dataSource") or ""
    if source not in cache:
        try:
            cache[source] = client.pivot_definition(source).get("cubeName") if source.lower().endswith(".pivot") \
                else source if source.lower().endswith(".kpi") else None
        except IrisBIError:
            cache[source] = None
    return cache[source]


def _filter_controls(client, definition, key):
    """The filter controls of the dashboard as choices; {widget name: [(filter spec, value)]} of what is chosen."""
    widgets = definition.get("widgets") or []
    names = [w.get("name") for w in widgets]
    applied, sources = {n: [] for n in names}, {}
    controls = [(w, c) for w in widgets for c in (w.get("controls") or []) if (c.get("action") or "").lower() in FILTER_ACTIONS and c.get("targetProperty")]
    if not controls:
        return applied
    cells = st.columns(min(4, len(controls)))
    for i, (owner, c) in enumerate(controls):
        target = (c.get("target") or "").strip()
        targets = names if target == "*" else [t.strip() for t in target.split(",") if t.strip()] or [owner.get("name")]
        spec = c["targetProperty"]
        label = c.get("label") or c.get("title") or spec
        if c.get("valueList"):
            # the values listed in the control itself
            values = c["valueList"].split(",")
            members = list(zip((c.get("displayList") or c["valueList"]).split(","), values))
        else:
            source = next((s for s in (_filter_source(client, w, sources) for w in widgets if w.get("name") in targets) if s), None)
            try:
                members = client.filter_members(source, spec) if source else []
            except IrisBIError as e:
                cells[i % len(cells)].error("{}: {}".format(label, e))
                continue
        options = [("All", "")] + members
        values = [v for _, v in options]
        start = values.index(c.get("value")) if c.get("value") in values else 0
        chosen = cells[i % len(cells)].selectbox(label, options, index=start, format_func=lambda o: o[0],
                                                key="{}:{}:{}".format(key, owner.get("name"), c.get("name") or i))
        if chosen[1]:
            for t in targets:
                applied.setdefault(t, []).append((spec, chosen[1]))
    return applied


def dashboard(name, client=None):
    """Draws the saved dashboard <name> (Folder/Name) of IRIS BI by its definition; returns the definition, or None
    when IRIS BI refuses it (its message is shown)."""
    client = _client(client)
    try:
        definition = client.dashboard(name)
    except IrisBIError as e:
        st.error("IRIS BI: {}".format(e))
        return None
    st.subheader(definition.get("title") or definition.get("name") or name)
    applied = _filter_controls(client, definition, name)
    widgets = definition.get("widgets") or []
    place = {g.get("name"): g for g in definition.get("widgetsGeometry") or []}

    def at(w):
        g = place.get(w.get("name"), {})
        return (_int(g.get("homeRow")) if g.get("homeRow") not in (None, "") else _int(g.get("top")) // 10,
                _int(g.get("homeCol")) if g.get("homeCol") not in (None, "") else _int(g.get("left")))

    rows = []
    for w in sorted(widgets, key=at):
        if rows and at(rows[-1][-1])[0] == at(w)[0]:
            rows[-1].append(w)
        else:
            rows.append([w])
    for row in rows:
        widths = [max(1, _int(place.get(w.get("name"), {}).get("colSpan")) or _int(place.get(w.get("name"), {}).get("width")) or 1) for w in row]
        for cell, w in zip(st.columns(widths), row):
            with cell:
                show_widget(client, w, applied.get(w.get("name"), []))
    return definition


def _int(v):
    try:
        return int(float(v))
    except (TypeError, ValueError):
        return 0


def pivot(name, filters=None, chart=None, show=True, client=None):
    """The saved pivot table <name> as IRIS BI runs it: drawn as a table (and as a chart: "bar", "column", "line",
    "area" or "pie"), and returned as a pandas DataFrame of its numbers for a calculation of your own."""
    table = _client(client).pivot(name, filters)
    if show:
        show_table(table)
        if chart:
            show_chart(table, chart)
    return table.to_pandas()


def mdx(query, filters=None, chart=None, show=True, client=None):
    """An MDX query run by IRIS BI: drawn as a table (and as a chart), returned as a pandas DataFrame of its numbers."""
    table = _client(client).mdx(query, filters)
    if show:
        show_table(table)
        if chart:
            show_chart(table, chart)
    return table.to_pandas()
