"""Sam's Monday sheet in Streamlit, and a number of his own on top of it: the share of each product's plan baskets to
31 Jan that cannot be assembled (the sheet gives the counts).

    streamlit run sam_example.py      (IRIS_BI_SERVER, IRIS_BI_ROOT, IRIS_BI_NAMESPACE=SC, or the sign-in form)
"""
import streamlit as st

import iris_bi_streamlit as bi

bi.connect()
bi.dashboard("Holiday Rush/Monday sheet")

st.subheader("Plan to 31 Jan: share of the baskets that cannot be assembled")
plan = bi.pivot("Holiday Rush/Plan to 31 Jan", show=False)
share = (plan["Cannot be assembled"] / plan["Plan baskets"]).dropna()
total = share.pop("All products to 31 Jan")
st.metric("All products", "{:.1%}".format(total))
st.bar_chart(share.sort_values(ascending=False).rename("share"), horizontal=True, sort=False)
