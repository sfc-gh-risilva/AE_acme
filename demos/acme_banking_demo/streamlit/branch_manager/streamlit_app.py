"""ACME branch manager app — Streamlit in Snowflake, container runtime.

The point of this app is that it contains no access-control logic. Every query
below reads PROD_ACME.GOLD without a predicate that restricts which branches
the viewer may see. The branch list, the customer list and the transactions are
narrowed by RAP_BRANCH / RAP_COUNTRY, attached to the RLS_BRANCH_SCOPE and
RLS_COUNTRY_SCOPE tags on the GOLD schema. Two different managers open the same
app and see different data.

This only works because the app runs with restricted caller's rights, which
require the container runtime. On a warehouse runtime the app would run with
owner's rights, CURRENT_USER() in the policy would resolve to the app owner,
and every viewer would see the owner's slice instead of their own.
"""

import pandas as pd
import streamlit as st

st.set_page_config(
    page_title="ACME branch manager",
    page_icon=":material/account_balance:",
    layout="wide",
)

# Both connections are created at the very top, before any widget or branch in
# the script. The viewer token that backs the caller's rights session is issued
# once per app session and is only valid for two minutes, so this cannot sit
# behind an if-else or inside a page.
VIEWER = st.connection("snowflake-callers-rights")
OWNER = st.connection("snowflake")

# Caller's rights results are per viewer, and conn.query caches across sessions
# by default. Caching them would serve one manager's rows to another, so every
# viewer query runs uncached.
NO_CACHE = 0

GOLD = "PROD_ACME.GOLD"


def viewer_query(sql: str, params: list | None = None) -> pd.DataFrame:
    """Run a query as the viewer, uncached, so row access policies decide the rows."""
    return VIEWER.query(sql, params=params, ttl=NO_CACHE)


def usd(value: float | None) -> str:
    if value is None or pd.isna(value):
        return "—"
    value = float(value)
    for unit, cut in (("B", 1e9), ("M", 1e6), ("k", 1e3)):
        if abs(value) >= cut:
            return f"${value / cut:,.1f}{unit}"
    return f"${value:,.0f}"


st.title("Branch manager")
st.caption(
    "Reads `PROD_ACME.GOLD` with no branch filter in the app. "
    "Row access policies decide what each manager sees."
)

identity = viewer_query(
    "SELECT CURRENT_USER() AS USER_NAME, CURRENT_ROLE() AS ROLE_NAME, "
    "CURRENT_WAREHOUSE() AS WAREHOUSE_NAME"
).iloc[0]

with st.sidebar:
    st.subheader("Session")
    st.markdown(
        f"**User** `{identity.USER_NAME}`  \n"
        f"**Role** `{identity.ROLE_NAME}`  \n"
        f"**Warehouse** `{identity.WAREHOUSE_NAME}`"
    )
    st.caption(
        "Restricted caller's rights use the viewer's **default** role, not the "
        "role selected in Snowsight."
    )
    trend_days = st.slider("Trend window (days)", 30, 365, 90, step=30)

# RAP_BRANCH filters this list. A manager mapped to two branches gets two rows;
# a manager with no mapping row gets none, which is the safe default.
branches = viewer_query(
    f"""
    SELECT BRANCH_ID, BRANCH_NAME, CITY, COUNTRY_NAME
    FROM {GOLD}.DIM_BRANCH
    ORDER BY BRANCH_NAME
    """
)

if branches.empty:
    st.warning("**Nothing mapped** — no branches are visible to this session.")
    st.markdown(
        "A session holding `FR_BRANCH_MANAGER` with no row in "
        "`GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS` sees no branches at all. "
        "Add a mapping row for this user, or view the app as a user whose "
        "default role is a branch manager role."
    )
    st.stop()

labels = {
    int(row.BRANCH_ID): f"{row.BRANCH_NAME} — {row.CITY}, {row.COUNTRY_NAME}"
    for row in branches.itertuples()
}
branch_id = st.selectbox(
    f"Branch ({len(branches)} visible to you)",
    options=list(labels),
    format_func=lambda b: labels[b],
)

overview, customers_tab, service_tab, evidence = st.tabs(
    ["Overview", "Customers", "Service", "Access evidence"]
)

with overview:
    perf = viewer_query(
        f"""
        SELECT CUSTOMERS_COUNT, CHURN_RATE, DEPOSITS_USD, LOANS_OUTSTANDING_USD,
               TRANSACTION_VOLUME_USD, TOTAL_REVENUE_USD, BUDGET_ATTAINMENT,
               SLA_MET_RATE, AML_ALERTS_OPEN, EMPLOYEES_COUNT
        FROM {GOLD}.MART_BRANCH_PERFORMANCE
        WHERE BRANCH_ID = ?
        """,
        params=[branch_id],
    )

    if perf.empty:
        st.info("No performance row for this branch yet.")
    else:
        k = perf.iloc[0]
        with st.container(horizontal=True):
            st.metric("Customers", f"{int(k.CUSTOMERS_COUNT):,}", border=True)
            st.metric("Deposits", usd(k.DEPOSITS_USD), border=True)
            st.metric("Loans outstanding", usd(k.LOANS_OUTSTANDING_USD), border=True)
            st.metric("Revenue", usd(k.TOTAL_REVENUE_USD), border=True)
        with st.container(horizontal=True):
            st.metric("Churn rate", f"{float(k.CHURN_RATE):.1%}", border=True)
            st.metric("Budget attainment", f"{float(k.BUDGET_ATTAINMENT):.1%}", border=True)
            st.metric("SLA met", f"{float(k.SLA_MET_RATE):.1%}", border=True)
            st.metric("Open AML alerts", f"{int(k.AML_ALERTS_OPEN):,}", border=True)

    # The window is anchored on the latest date present in the mart rather than
    # CURRENT_DATE, because the demo data set has a fixed end date.
    daily = viewer_query(
        f"""
        SELECT KPI_DATE, TRANSACTIONS_COUNT, TRANSACTION_VOLUME_USD,
               ACTIVE_CUSTOMERS, TOTAL_REVENUE_USD
        FROM {GOLD}.MART_DAILY_KPIS
        WHERE BRANCH_ID = ?
          AND KPI_DATE >= DATEADD(day, -?, (SELECT MAX(KPI_DATE) FROM {GOLD}.MART_DAILY_KPIS))
        ORDER BY KPI_DATE
        """,
        params=[branch_id, trend_days],
    )

    if daily.empty:
        st.info("No daily KPIs in this window.")
    else:
        left, right = st.columns(2)
        with left:
            with st.container(border=True):
                st.subheader("Transaction volume")
                st.line_chart(
                    daily,
                    x="KPI_DATE",
                    y="TRANSACTION_VOLUME_USD",
                    alt="Daily transaction volume in USD for the selected branch",
                )
        with right:
            with st.container(border=True):
                st.subheader("Active customers")
                st.line_chart(
                    daily,
                    x="KPI_DATE",
                    y="ACTIVE_CUSTOMERS",
                    alt="Daily active customers for the selected branch",
                )

with customers_tab:
    # PII here is still masked by the column masking policies on top of the row
    # filter, so what a manager reads depends on their PII database roles too.
    customers = viewer_query(
        f"""
        SELECT CUSTOMER_ID, DISPLAY_NAME, SEGMENT, CUSTOMER_STATUS, CREDIT_BAND,
               ACCOUNTS_COUNT, DEPOSITS_USD, LOANS_OUTSTANDING_USD, PRODUCTS_HELD,
               LAST_TRANSACTION_DATE, IS_CHURNED
        FROM {GOLD}.DIM_CUSTOMER
        WHERE BRANCH_ID = ?
        ORDER BY DEPOSITS_USD DESC
        LIMIT 500
        """,
        params=[branch_id],
    )

    if customers.empty:
        st.info("No customers visible for this branch.")
    else:
        st.caption(f"Top {len(customers)} customers by deposits. PII is masked by policy.")
        st.dataframe(
            customers,
            hide_index=True,
            width="stretch",
            alt="Customers of the selected branch",
        )

        picked = st.selectbox(
            "Drill into a customer",
            options=customers["CUSTOMER_ID"].tolist(),
            format_func=lambda c: (
                f"{c} — {customers.loc[customers.CUSTOMER_ID == c, 'DISPLAY_NAME'].iloc[0]}"
            ),
        )

        transactions = viewer_query(
            f"""
            SELECT TRANSACTION_TS, DIRECTION, CATEGORY, CHANNEL, CURRENCY,
                   AMOUNT_USD, PRODUCT_FAMILY
            FROM {GOLD}.FCT_TRANSACTIONS
            WHERE CUSTOMER_ID = ?
            ORDER BY TRANSACTION_TS DESC
            LIMIT 200
            """,
            params=[picked],
        )
        with st.container(border=True):
            st.subheader("Recent transactions")
            if transactions.empty:
                st.info("No transactions for this customer.")
            else:
                st.dataframe(
                    transactions,
                    hide_index=True,
                    width="stretch",
                    alt="Recent transactions for the selected customer",
                )

with service_tab:
    tickets = viewer_query(
        f"""
        SELECT TICKET_ID, OPENED_TS, CHANNEL, PRIORITY, SUBJECT, SEGMENT,
               IS_OPEN, HANDLING_MINUTES, SLA_MET
        FROM {GOLD}.FCT_SUPPORT_TICKETS
        WHERE BRANCH_ID = ?
        ORDER BY OPENED_TS DESC
        LIMIT 300
        """,
        params=[branch_id],
    )

    if tickets.empty:
        st.info("No support tickets visible for this branch.")
    else:
        open_count = int(tickets["IS_OPEN"].sum())
        with st.container(horizontal=True):
            st.metric("Tickets shown", f"{len(tickets):,}", border=True)
            st.metric("Still open", f"{open_count:,}", border=True)
        st.dataframe(
            tickets,
            hide_index=True,
            width="stretch",
            alt="Support tickets for the selected branch",
        )

with evidence:
    st.markdown(
        "The same `COUNT(*)` on `DIM_BRANCH`, run twice over two connections in "
        "this one app. The only difference is whose privileges the query carries."
    )

    owner_rows = OWNER.query(
        f"SELECT CURRENT_USER() AS U, CURRENT_ROLE() AS R, "
        f"(SELECT COUNT(*) FROM {GOLD}.DIM_BRANCH) AS BRANCHES",
        ttl=NO_CACHE,
    ).iloc[0]
    viewer_rows = viewer_query(
        f"SELECT CURRENT_USER() AS U, CURRENT_ROLE() AS R, "
        f"(SELECT COUNT(*) FROM {GOLD}.DIM_BRANCH) AS BRANCHES"
    ).iloc[0]

    left, right = st.columns(2)
    with left:
        with st.container(border=True):
            st.subheader("Owner's rights")
            st.caption("`st.connection(\"snowflake\")`")
            st.metric("Branches", f"{int(owner_rows.BRANCHES):,}", border=True)
            st.markdown(f"User `{owner_rows.U}` · role `{owner_rows.R}`")
    with right:
        with st.container(border=True):
            st.subheader("Restricted caller's rights")
            st.caption("`st.connection(\"snowflake-callers-rights\")`")
            st.metric("Branches", f"{int(viewer_rows.BRANCHES):,}", border=True)
            st.markdown(f"User `{viewer_rows.U}` · role `{viewer_rows.R}`")

    st.info(
        "**Why the numbers differ** — the owner side is unfiltered because the "
        "app owner does not hold `FR_BRANCH_MANAGER`, so `RAP_BRANCH` lets it "
        "through. That is also why a warehouse-runtime version of this app "
        "could not demonstrate RLS at all."
    )
