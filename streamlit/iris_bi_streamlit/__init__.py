"""Run IRIS BI dashboards and pivot tables in Streamlit apps, over the IRIS BI REST API.

    import iris_bi_streamlit as bi
    bi.connect()
    bi.dashboard("Sales/Overview")

client.Client works without Streamlit (the Python standard library only); view draws on a Streamlit page.
"""
import importlib.util

from .client import Client, IrisBIError, Table

__version__ = "1.0.0"

if importlib.util.find_spec("streamlit") is not None:
    from .view import (connect, connected, dashboard, dashboards, kind, login, mdx, pivot, pivots, show_chart, show_table,
                       show_widget, sign_out)
