"""IRIS BI in Streamlit: any dashboard, any saved pivot table and any MDX query of an IRIS namespace, run by IRIS BI
over its REST API and drawn by iris_bi_streamlit, as the IRIS user who signs in.

    streamlit run app.py

The IRIS_BI_* environment fills the sign-in form (iris_bi_streamlit/client.py); IRIS_BI_PAGES adds pages of your own,
Streamlit scripts next to this one, separated by commas (title from the file name).
"""
import os

import streamlit as st

import iris_bi_streamlit as bi

st.set_page_config(page_title="IRIS BI", layout="wide")


def listed(what):
    """The dashboards or pivot tables IRIS BI lists for this user; [] with its words when it lists none."""
    try:
        return what(client)
    except bi.IrisBIError as e:
        st.info("IRIS BI: {}".format(e))
        return []


def dashboards_page():
    names = listed(bi.dashboards)
    wanted = st.query_params.get("dashboard", "")
    if wanted and wanted not in names:
        # a dashboard asked for by its address that IRIS BI does not list for this user: IRIS BI answers for it
        bi.dashboard(wanted, client=client)
        return
    if not names:
        return
    name = st.selectbox("Dashboard", names, index=names.index(wanted) if wanted in names else 0)
    st.query_params["dashboard"] = name
    bi.dashboard(name, client=client)


def pivots_page():
    names = listed(bi.pivots)
    if not names:
        return
    wanted = st.query_params.get("pivot", "")
    name = st.selectbox("Pivot table", names, index=names.index(wanted) if wanted in names else 0)
    st.query_params["pivot"] = name
    try:
        bi.pivot(name, chart="column", client=client)
    except bi.IrisBIError as e:
        st.error("IRIS BI: {}".format(e))


def mdx_page():
    cubes = listed(lambda c: c.cubes())
    query = st.text_area("MDX query", value="SELECT FROM [{}]".format(cubes[0]) if cubes else "", height=120)
    if st.button("Run") or st.session_state.get("mdx-ran") == query:
        st.session_state["mdx-ran"] = query
        try:
            bi.mdx(query, chart="column", client=client)
        except bi.IrisBIError as e:
            st.error("IRIS BI: {}".format(e))


pages = [st.Page(dashboards_page, title="Dashboards", url_path="dashboards", default=True),
         st.Page(pivots_page, title="Pivot tables", url_path="pivots"),
         st.Page(mdx_page, title="MDX", url_path="mdx")]
here = os.path.dirname(os.path.abspath(__file__))
for page in filter(None, (p.strip() for p in os.environ.get("IRIS_BI_PAGES", "").split(","))):
    pages.append(st.Page(os.path.join(here, page), title=os.path.splitext(os.path.basename(page))[0].replace("_", " ").capitalize()))

# the page asked for is kept through the sign-in form, which stops the run until the user signs in
client = bi.connected()
current = st.navigation(pages, position="sidebar" if client else "hidden")
client = client or bi.connect()
with st.sidebar:
    st.caption("{} on `{}{}`, namespace {}".format(client.user, client.server, client.root, client.namespace))
    if st.button("Sign out"):
        bi.sign_out()
        st.rerun()
current.run()
