"""ACME executive view — Streamlit in Snowflake, container runtime.

Aggregate panels read the GOLD semantic views (SV_*), so every KPI uses the
metric definitions the data team published. Row-level panels (customers,
tickets) read GOLD tables. None of the queries carries an access predicate:
the row access policies (RAP_BRANCH / RAP_COUNTRY) on the GOLD tables narrow
what each viewer sees, and the semantic views inherit that because they read the
same tables. The branch selector only narrows within what the viewer may see.

This only works because the app runs with restricted caller's rights, which
require the container runtime. On a warehouse runtime the app would run with
owner's rights, CURRENT_USER() in the policy would resolve to the app owner,
and every viewer would see the owner's slice instead of their own.
"""

from datetime import date

import altair as alt
import pandas as pd
import streamlit as st

st.set_page_config(
    page_title="ACME executive view",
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

SECTIONS = [
    "Executive summary",
    "Growth and revenue",
    "Risk and compliance",
    "Service and churn",
    "Customer detail",
    "Data protection",
    "Access evidence",
]
CREDIT_ORDER = ["POOR", "FAIR", "GOOD", "VERY_GOOD", "EXCELLENT"]


def usd(value: float | None) -> str:
    if value is None or pd.isna(value):
        return "—"
    value = float(value)
    for unit, cut in (("B", 1e9), ("M", 1e6), ("k", 1e3)):
        if abs(value) >= cut:
            return f"${value / cut:,.1f}{unit}"
    return f"${value:,.0f}"


def pct(value: float | None, digits: int = 1) -> str:
    if value is None or pd.isna(value):
        return "—"
    return f"{float(value):.{digits}%}"


def count(value: float | None) -> str:
    if value is None or pd.isna(value):
        return "—"
    return f"{int(value):,}"


def change(current: float | None, previous: float | None) -> float | None:
    if current is None or previous is None or pd.isna(current) or pd.isna(previous):
        return None
    if float(previous) == 0:
        return None
    return float(current) / float(previous) - 1


def delta_text(value: float | None) -> str | None:
    return None if value is None else f"{value:+.1%}"


def run(sql: str, params: list | None = None) -> pd.DataFrame:
    """Run a query as the viewer. A policy can block a query, so show it as a warning."""
    try:
        return VIEWER.query(sql, params=params, ttl=NO_CACHE)
    except Exception as exc:
        st.warning(f"A panel could not load: {str(exc).splitlines()[0]}", icon=":material/lock:")
        return pd.DataFrame()


def quiet(conn, sql: str) -> pd.DataFrame:
    """Run a metadata query that the session may not be allowed to read; return nothing if so."""
    try:
        return conn.query(sql, ttl=NO_CACHE)
    except Exception:
        return pd.DataFrame()


# One fictional customer, run through the same rules as the masking policies in
# GOVERNANCE.POLICIES (MP_PII_STRING / MP_PII_DATE / MP_PII_NUMBER). The three
# tiers are the full role, the partial role (RL_DB_PART_AR) and no PII role.
SAMPLE_CUSTOMER = {
    "name": "María Gómez",
    "email": "maria.gomez@mail.example.com",
    "phone": "+57 3001234567",
    "birth": date(1984, 3, 12),
    "income": 48250,
    "postal": "110111",
    "national_id": "1020304050",
}
MASKED = "***MASKED***"


def simulate_masking() -> pd.DataFrame:
    c = SAMPLE_CUSTOMER
    email_user, email_domain = c["email"].split("@")
    return pd.DataFrame(
        [
            ("Name", "QUASI_ID", c["name"], f"{c['name'][0]}***", MASKED),
            ("Email", "QUASI_ID", c["email"], f"{email_user[0]}***@{email_domain}", MASKED),
            ("Phone", "QUASI_ID", c["phone"], f"***{c['phone'][-4:]}", MASKED),
            ("Birth date", "SENSITIVE", str(c["birth"]), f"{c['birth'].year}-01-01", "NULL"),
            ("Annual income", "SENSITIVE", f"{c['income']:,}", f"{round(c['income'], -4):,}", "NULL"),
            ("Postal code", "SENSITIVE", c["postal"], f"***{c['postal'][-3:]}", MASKED),
            (
                "National ID",
                "IDENTIFIER",
                c["national_id"],
                f"{'*' * (len(c['national_id']) - 4)}{c['national_id'][-4:]}",
                MASKED,
            ),
            ("City", "GEO", "Bogotá", "Bogotá", "Bogotá"),
        ],
        columns=["Column", "Category", "Full access", "Partial access", "No PII role"],
    )


def numeric(df: pd.DataFrame, *columns: str) -> pd.DataFrame:
    for column in columns:
        if column in df:
            df[column] = pd.to_numeric(df[column], errors="coerce")
    return df


def months(df: pd.DataFrame, column: str) -> pd.DataFrame:
    if column in df:
        df[column] = pd.to_datetime(df[column])
    return df


def sv(view: str, select: str, by: str = "", order: str = "") -> pd.DataFrame:
    """Query a semantic view for the current scope. Metrics in `select` use AGG()."""
    where = "WHERE BRANCH_ID = ?" if BRANCH_ID is not None else ""
    params = [BRANCH_ID] if BRANCH_ID is not None else None
    sql = f"SELECT {select} FROM {GOLD}.{view} {where}"
    if by:
        sql += f" GROUP BY {by}"
    if order:
        sql += f" ORDER BY {order}"
    return run(sql, params)


def first(df: pd.DataFrame) -> pd.Series:
    return df.iloc[0] if not df.empty else pd.Series(dtype="object")


def line_chart(df: pd.DataFrame, x: str, series: dict[str, str], fmt: str, text: str) -> None:
    long = df[[x, *series]].melt(x, var_name="key", value_name="value")
    long["series"] = long["key"].map(series)
    chart = (
        alt.Chart(long)
        .mark_line(point=True)
        .encode(
            x=alt.X(f"{x}:T", title=None, axis=alt.Axis(format="%b %y")),
            y=alt.Y("value:Q", title=None, axis=alt.Axis(format=fmt)),
            color=alt.Color("series:N", title=None, legend=alt.Legend(orient="top")),
            tooltip=[
                alt.Tooltip(f"{x}:T", title="Month", format="%b %Y"),
                alt.Tooltip("series:N", title="Series"),
                alt.Tooltip("value:Q", title="Value", format=",.2f"),
            ],
        )
        .properties(height=280)
    )
    st.altair_chart(chart, alt=text)


def column_chart(
    df: pd.DataFrame, x: str, series: dict[str, str], fmt: str, text: str, stacked: bool = True
) -> None:
    long = df[[x, *series]].melt(x, var_name="key", value_name="value")
    long["series"] = long["key"].map(series)
    chart = (
        alt.Chart(long)
        .mark_bar()
        .encode(
            x=alt.X(f"{x}:T", title=None, axis=alt.Axis(format="%b %y")),
            y=alt.Y("value:Q", title=None, axis=alt.Axis(format=fmt), stack=True if stacked else None),
            color=alt.Color("series:N", title=None, legend=alt.Legend(orient="top")),
            tooltip=[
                alt.Tooltip(f"{x}:T", title="Month", format="%b %Y"),
                alt.Tooltip("series:N", title="Series"),
                alt.Tooltip("value:Q", title="Value", format=",.2f"),
            ],
        )
        .properties(height=280)
    )
    st.altair_chart(chart, alt=text)


def bar_chart(
    df: pd.DataFrame, category: str, value: str, fmt: str, text: str, order: list[str] | None = None
) -> None:
    chart = (
        alt.Chart(df)
        .mark_bar()
        .encode(
            y=alt.Y(f"{category}:N", title=None, sort=order if order else "-x"),
            x=alt.X(f"{value}:Q", title=None, axis=alt.Axis(format=fmt)),
            tooltip=[
                alt.Tooltip(f"{category}:N", title="Group"),
                alt.Tooltip(f"{value}:Q", title="Value", format=",.3f"),
            ],
        )
        .properties(height=max(120, 34 * len(df) + 30))
    )
    st.altair_chart(chart, alt=text)


def grouped_bar_chart(
    df: pd.DataFrame, category: str, series: dict[str, str], fmt: str, text: str
) -> None:
    long = df[[category, *series]].melt(category, var_name="key", value_name="value")
    long["series"] = long["key"].map(series)
    chart = (
        alt.Chart(long)
        .mark_bar()
        .encode(
            y=alt.Y(f"{category}:N", title=None),
            x=alt.X("value:Q", title=None, axis=alt.Axis(format=fmt)),
            yOffset="series:N",
            color=alt.Color("series:N", title=None, legend=alt.Legend(orient="top")),
            tooltip=[
                alt.Tooltip(f"{category}:N", title="Group"),
                alt.Tooltip("series:N", title="Series"),
                alt.Tooltip("value:Q", title="Value", format=",.0f"),
            ],
        )
        .properties(height=max(160, 54 * len(df) + 40))
    )
    st.altair_chart(chart, alt=text)


def card(title: str, icon: str):
    box = st.container(border=True)
    box.markdown(f"**:material/{icon}: {title}**")
    return box


identity = run(
    "SELECT CURRENT_USER() AS USER_NAME, CURRENT_ROLE() AS ROLE_NAME, "
    "CURRENT_WAREHOUSE() AS WAREHOUSE_NAME"
)
if identity.empty:
    st.stop()
identity = identity.iloc[0]

# RAP_BRANCH filters this list. A manager mapped to two branches gets two rows;
# a manager with no mapping row gets none, which is the safe default.
branches = run(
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

with st.sidebar:
    st.subheader("Scope")
    if len(labels) == 1:
        BRANCH_ID = next(iter(labels))
        st.markdown(f"**{labels[BRANCH_ID]}**")
        scope_label = labels[BRANCH_ID]
    else:
        pick = st.selectbox(
            f"Branch ({len(labels)} visible to you)",
            options=[None, *labels],
            format_func=lambda b: f"All {len(labels)} visible branches" if b is None else labels[b],
        )
        BRANCH_ID = None if pick is None else int(pick)
        scope_label = f"All {len(labels)} visible branches" if BRANCH_ID is None else labels[BRANCH_ID]
    window = st.slider("Months shown", 6, 36, 12, step=6)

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

st.title("ACME executive view", icon=":material/account_balance:")
with st.container(horizontal=True):
    st.badge(scope_label, icon=":material/location_on:", color="blue")
    st.badge(f"Role {identity.ROLE_NAME}", icon=":material/shield_person:", color="green")
    st.badge("Source: GOLD semantic views", icon=":material/hub:", color="gray")

section = st.segmented_control(
    "Section", SECTIONS, default=SECTIONS[0], key="section", label_visibility="collapsed"
) or SECTIONS[0]

trend = sv(
    "SV_FIN_DAILY_KPIS",
    "KPI_MONTH, AGG(REVENUE_TOTAL_USD) AS REVENUE, "
    "AGG(REVENUE_TOTAL_USD_PRIOR_YEAR) AS REVENUE_PY, "
    "AGG(REVENUE_TOTAL_USD_PRIOR_MONTH) AS REVENUE_PM, "
    "AGG(NET_FLOW_USD) AS NET_FLOW, AGG(INFLOW_TOTAL_USD) AS INFLOW, "
    "AGG(OUTFLOW_TOTAL_USD) AS OUTFLOW, AGG(FEE_REVENUE_TOTAL_USD) AS FEES, "
    "AGG(FX_SPREAD_TOTAL_USD) AS FX_SPREAD, AGG(LOAN_INTEREST_TOTAL_USD) AS LOAN_INTEREST, "
    "AGG(TRANSACTION_VOLUME_TOTAL_USD) AS VOLUME",
    by="KPI_MONTH",
    order="KPI_MONTH",
)
trend = months(
    numeric(
        trend, "REVENUE", "REVENUE_PY", "REVENUE_PM", "NET_FLOW", "INFLOW", "OUTFLOW",
        "FEES", "FX_SPREAD", "LOAN_INTEREST", "VOLUME",
    ),
    "KPI_MONTH",
)
shown = trend.tail(window)

as_of = first(
    sv("SV_FIN_DAILY_KPIS", "MAX(KPI_DATE) AS AS_OF_DATE")
).get("AS_OF_DATE")
if as_of is not None and not pd.isna(as_of):
    st.caption(f"Data through {pd.to_datetime(as_of):%d %b %Y}.")


if section == "Executive summary":
    snapshot = numeric(
        sv(
            "SV_FIN_BRANCH_BUDGET",
            "AGG(CUSTOMERS_TOTAL) AS CUSTOMERS, AGG(DEPOSITS_TOTAL_USD) AS DEPOSITS, "
            "AGG(LOANS_TOTAL_USD) AS LOANS, AGG(LOAN_TO_DEPOSIT_RATIO) AS LOAN_TO_DEPOSIT, "
            "AGG(CHURN_RATE_WEIGHTED) AS CHURN, AGG(REVENUE_PER_EMPLOYEE_USD) AS REVENUE_PER_EMPLOYEE",
        ),
        "CUSTOMERS", "DEPOSITS", "LOANS", "LOAN_TO_DEPOSIT", "CHURN", "REVENUE_PER_EMPLOYEE",
    )
    npl = numeric(
        sv("SV_LND_ASSET_QUALITY", "AGG(NPL_RATIO_WEIGHTED) AS NPL_RATIO"), "NPL_RATIO"
    )
    aml = numeric(
        sv("SV_RSK_AML_ALERTS", "AGG(OPEN_ALERTS) AS OPEN_ALERTS, AGG(SAR_RATE) AS SAR_RATE"),
        "OPEN_ALERTS", "SAR_RATE",
    )
    sla = months(
        numeric(
            sv(
                "SV_SUP_SLA",
                "OPENED_MONTH, AGG(SLA_MET_RATE) AS SLA_MET, AGG(TICKETS_TOTAL) AS TICKETS",
                by="OPENED_MONTH",
                order="OPENED_MONTH",
            ),
            "SLA_MET", "TICKETS",
        ),
        "OPENED_MONTH",
    )
    snap, risk, alerts = first(snapshot), first(npl), first(aml)

    if len(trend) >= 2:
        cur, prev = trend.iloc[-1], trend.iloc[-2]
        revenue_mom = change(cur.REVENUE, prev.REVENUE)
        revenue_yoy = change(cur.REVENUE, cur.REVENUE_PY)
        volume_mom = change(cur.VOLUME, prev.VOLUME)
        spark = shown.tail(12)

        st.markdown("#### Performance")
        with st.container(horizontal=True):
            st.metric(
                "Revenue, latest month",
                usd(cur.REVENUE),
                delta_text(revenue_mom),
                delta_description="vs prior month",
                chart_data=spark["REVENUE"].tolist(),
                chart_type="area",
                border=True,
            )
            st.metric(
                "Revenue vs same month last year",
                usd(cur.REVENUE_PY),
                delta_text(revenue_yoy),
                delta_description="vs a year ago",
                chart_data=spark["REVENUE_PY"].tolist(),
                chart_type="line",
                border=True,
            )
            st.metric(
                "Net flow, latest month",
                usd(cur.NET_FLOW),
                f"{(cur.NET_FLOW - prev.NET_FLOW):+,.0f}",
                delta_description="vs prior month",
                chart_data=spark["NET_FLOW"].tolist(),
                chart_type="bar",
                border=True,
            )
            st.metric(
                "Transaction volume",
                usd(cur.VOLUME),
                delta_text(volume_mom),
                delta_description="vs prior month",
                chart_data=spark["VOLUME"].tolist(),
                chart_type="area",
                border=True,
            )

    st.markdown("#### Balance sheet and customers")
    with st.container(horizontal=True):
        st.metric("Customers", count(snap.get("CUSTOMERS")), border=True)
        st.metric("Deposits", usd(snap.get("DEPOSITS")), border=True)
        st.metric("Loans outstanding", usd(snap.get("LOANS")), border=True)
        st.metric("Loan to deposit", pct(snap.get("LOAN_TO_DEPOSIT")), border=True)

    st.markdown("#### Risk and service")
    with st.container(horizontal=True):
        st.metric(
            "SLA met, latest month",
            pct(sla.iloc[-1].SLA_MET) if not sla.empty else "—",
            border=True,
        )
        st.metric("NPL ratio", pct(risk.get("NPL_RATIO")), border=True)
        st.metric("Customer churn", pct(snap.get("CHURN")), border=True)
        st.metric("Open AML alerts", count(alerts.get("OPEN_ALERTS")), border=True)

    if len(trend) >= 2:
        highlights = [
            f"Revenue reached {usd(cur.REVENUE)} in {cur.KPI_MONTH:%B %Y}"
            + (f", {revenue_mom:+.1%} on the prior month" if revenue_mom is not None else "")
            + (f" and {revenue_yoy:+.1%} on a year ago." if revenue_yoy is not None else "."),
        ]
        mix = {
            "fees": float(cur.FEES),
            "FX spread": float(cur.FX_SPREAD),
            "loan interest": float(cur.LOAN_INTEREST),
        }
        total_mix = sum(mix.values())
        if total_mix > 0:
            top = max(mix, key=mix.get)
            highlights.append(
                f"{top.capitalize()} is the largest revenue source at {mix[top] / total_mix:.0%} of the mix."
            )
        direction = "net inflow" if cur.NET_FLOW >= 0 else "net outflow"
        highlights.append(f"Customers moved {usd(abs(cur.NET_FLOW))} of {direction} in the latest month.")
        if not sla.empty and len(sla) >= 2:
            gap = float(sla.iloc[-1].SLA_MET) - float(sla.iloc[-2].SLA_MET)
            highlights.append(
                f"Service levels {'improved' if gap >= 0 else 'slipped'} by {abs(gap) * 100:.1f} "
                "percentage points against the prior month."
            )
        with card("Highlights", "lightbulb"):
            for line in highlights:
                st.markdown(f"- {line}")

        left, right = st.columns(2)
        with left:
            with card("Revenue against prior year", "trending_up"):
                line_chart(
                    shown, "KPI_MONTH", {"REVENUE": "This year", "REVENUE_PY": "Prior year"},
                    "$~s", "Monthly revenue compared with the same month a year earlier",
                )
        with right:
            with card("Revenue mix", "stacked_bar_chart"):
                column_chart(
                    shown, "KPI_MONTH",
                    {"FEES": "Fees", "FX_SPREAD": "FX spread", "LOAN_INTEREST": "Loan interest"},
                    "$~s", "Monthly revenue split into fees, FX spread and loan interest",
                )
        with card("Money in and out", "swap_vert"):
            column_chart(
                shown, "KPI_MONTH", {"INFLOW": "Money in", "OUTFLOW": "Money out"},
                "$~s", "Monthly inflows and outflows in USD", stacked=False,
            )
    else:
        st.info("No daily KPIs for this scope yet.")

elif section == "Growth and revenue":
    channels = numeric(
        sv("SV_FIN_TRANSACTIONS", "CHANNEL, AGG(TRANSACTION_VOLUME_USD) AS VOLUME", by="CHANNEL"),
        "VOLUME",
    )
    families = numeric(
        sv(
            "SV_FIN_TRANSACTIONS", "PRODUCT_FAMILY, AGG(TRANSACTION_VOLUME_USD) AS VOLUME",
            by="PRODUCT_FAMILY",
        ),
        "VOLUME",
    )
    left, right = st.columns(2)
    with left:
        with card("Channel mix by volume", "devices"):
            if channels.empty:
                st.info("No transactions for this scope.")
            else:
                bar_chart(channels, "CHANNEL", "VOLUME", "$~s", "Transaction volume by channel")
    with right:
        with card("Volume by product family", "category"):
            if families.empty:
                st.info("No transactions for this scope.")
            else:
                bar_chart(families, "PRODUCT_FAMILY", "VOLUME", "$~s", "Transaction volume by product family")

    pipeline = numeric(
        sv(
            "SV_SLS_PIPELINE",
            "PRODUCT_FAMILY, AGG(OPEN_PIPELINE_TOTAL_USD) AS OPEN_PIPELINE, "
            "AGG(WEIGHTED_PIPELINE_TOTAL_USD) AS WEIGHTED, AGG(WON_AMOUNT_TOTAL_USD) AS WON, "
            "AGG(WIN_RATE_WEIGHTED) AS WIN_RATE",
            by="PRODUCT_FAMILY",
            order="WON DESC",
        ),
        "OPEN_PIPELINE", "WEIGHTED", "WON", "WIN_RATE",
    )
    with card("Sales pipeline", "filter_alt"):
        if pipeline.empty:
            st.info("No sales pipeline is recorded for this scope.")
        else:
            with st.container(horizontal=True):
                st.metric("Open pipeline", usd(pipeline["OPEN_PIPELINE"].sum()), border=True)
                st.metric("Weighted pipeline", usd(pipeline["WEIGHTED"].sum()), border=True)
                st.metric("Won to date", usd(pipeline["WON"].sum()), border=True)
                st.metric("Best win rate", pct(pipeline["WIN_RATE"].max()), border=True)
            grouped_bar_chart(
                pipeline, "PRODUCT_FAMILY",
                {"OPEN_PIPELINE": "Open", "WEIGHTED": "Weighted", "WON": "Won"},
                "$~s", "Open, weighted and won pipeline by product family",
            )

    cards = months(
        numeric(
            sv(
                "SV_CRD_SPEND",
                "TXN_MONTH, AGG(APPROVED_SPEND_USD) AS SPEND, AGG(APPROVAL_RATE) AS APPROVAL_RATE",
                by="TXN_MONTH",
                order="TXN_MONTH",
            ),
            "SPEND", "APPROVAL_RATE",
        ),
        "TXN_MONTH",
    )
    merchants = numeric(
        sv(
            "SV_CRD_SPEND", "MERCHANT_CATEGORY, AGG(APPROVED_SPEND_USD) AS SPEND",
            by="MERCHANT_CATEGORY", order="SPEND DESC LIMIT 8",
        ),
        "SPEND",
    )
    left, right = st.columns(2)
    with left:
        with card("Card spend", "credit_card"):
            if cards.empty:
                st.info("No card activity for this scope.")
            else:
                line_chart(
                    cards.tail(window), "TXN_MONTH", {"SPEND": "Approved spend"},
                    "$~s", "Monthly approved card spend",
                )
                st.caption(f"Approval rate in the latest month: {pct(cards.iloc[-1].APPROVAL_RATE)}")
    with right:
        with card("Top merchant categories", "storefront"):
            if merchants.empty:
                st.info("No card activity for this scope.")
            else:
                bar_chart(merchants, "MERCHANT_CATEGORY", "SPEND", "$~s", "Approved card spend by merchant category")

elif section == "Risk and compliance":
    quality = numeric(
        sv(
            "SV_LND_ASSET_QUALITY",
            "ORIGINATION_YEAR, AGG(NPL_RATIO_WEIGHTED) AS NPL_RATIO, AGG(OUTSTANDING_TOTAL_USD) AS OUTSTANDING",
            by="ORIGINATION_YEAR", order="ORIGINATION_YEAR",
        ),
        "NPL_RATIO", "OUTSTANDING",
    )
    if not quality.empty:
        quality["ORIGINATION_YEAR"] = quality["ORIGINATION_YEAR"].astype(str)
    overall = numeric(
        sv("SV_LND_ASSET_QUALITY", "AGG(NPL_RATIO_WEIGHTED) AS NPL_RATIO"), "NPL_RATIO"
    )
    credit = numeric(
        sv(
            "SV_RSK_CREDIT_RISK",
            "CREDIT_BAND, AGG(DEFAULT_RATE) AS DEFAULT_RATE, AGG(DEFAULTED_EXPOSURE_USD) AS EXPOSURE",
            by="CREDIT_BAND",
        ),
        "DEFAULT_RATE", "EXPOSURE",
    )
    delinquency = numeric(
        sv(
            "SV_LND_REPAYMENT", "DELINQUENCY_BUCKET, AGG(PAYMENTS_TOTAL) AS PAYMENTS",
            by="DELINQUENCY_BUCKET", order="PAYMENTS DESC",
        ),
        "PAYMENTS",
    )
    repayment = numeric(
        sv("SV_LND_REPAYMENT", "AGG(LATE_RATE) AS LATE_RATE"), "LATE_RATE"
    )
    aml = numeric(
        sv(
            "SV_RSK_AML_ALERTS",
            "RULE_CODE, AGG(ALERTS_TOTAL) AS ALERTS, AGG(OPEN_ALERTS) AS OPEN_ALERTS, AGG(SAR_RATE) AS SAR_RATE",
            by="RULE_CODE", order="ALERTS DESC",
        ),
        "ALERTS", "OPEN_ALERTS", "SAR_RATE",
    )
    compliance = numeric(
        sv(
            "SV_RSK_COMPLIANCE_MART",
            "AGG(KYC_FAIL_RATE) AS KYC_FAIL_RATE, AGG(ESCALATION_RATE) AS ESCALATION_RATE, "
            "AGG(COMPLAINTS_TOTAL) AS COMPLAINTS",
        ),
        "KYC_FAIL_RATE", "ESCALATION_RATE", "COMPLAINTS",
    )
    comp, rep, ovr = first(compliance), first(repayment), first(overall)

    st.markdown("#### Credit and compliance indicators")
    with st.container(horizontal=True):
        st.metric("NPL ratio", pct(ovr.get("NPL_RATIO")), border=True)
        st.metric("Late payment rate", pct(rep.get("LATE_RATE")), border=True)
        st.metric("KYC reviews not passed", pct(comp.get("KYC_FAIL_RATE")), border=True)
        st.metric("Complaints escalated", pct(comp.get("ESCALATION_RATE")), border=True)

    left, right = st.columns(2)
    with left:
        with card("NPL ratio by origination year", "trending_down"):
            if quality.empty:
                st.info("No loans for this scope.")
            else:
                bar_chart(
                    quality, "ORIGINATION_YEAR", "NPL_RATIO", ".0%",
                    "Non-performing loan ratio by loan origination year",
                    order=quality["ORIGINATION_YEAR"].tolist(),
                )
                st.caption("A vintage view: the year is when the loan was originated.")
    with right:
        with card("Default rate by credit band", "credit_score"):
            if credit.empty:
                st.info("No borrowers for this scope.")
            else:
                credit = credit.assign(
                    CREDIT_BAND=pd.Categorical(credit["CREDIT_BAND"], CREDIT_ORDER, ordered=True)
                ).sort_values("CREDIT_BAND")
                credit["CREDIT_BAND"] = credit["CREDIT_BAND"].astype(str)
                bar_chart(
                    credit, "CREDIT_BAND", "DEFAULT_RATE", ".0%",
                    "Share of borrowers with a non-performing loan, by credit band",
                    order=credit["CREDIT_BAND"].tolist(),
                )

    left, right = st.columns(2)
    with left:
        with card("Repayment timeliness", "event_available"):
            if delinquency.empty:
                st.info("No loan payments for this scope.")
            else:
                bar_chart(
                    delinquency, "DELINQUENCY_BUCKET", "PAYMENTS", ",.0f",
                    "Number of loan payments by delinquency bucket",
                )
    with right:
        with card("AML alerts by rule", "policy"):
            if aml.empty:
                st.info("No AML alerts for this scope.")
            else:
                grouped_bar_chart(
                    aml, "RULE_CODE", {"ALERTS": "All alerts", "OPEN_ALERTS": "Still open"},
                    ",.0f", "AML alerts and open alerts by detection rule",
                )

elif section == "Service and churn":
    backlog = numeric(
        sv(
            "SV_SUP_BACKLOG",
            "TICKET_AGE_BAND, AGG(OPEN_TICKETS) AS OPEN_TICKETS",
            by="TICKET_AGE_BAND", order="OPEN_TICKETS DESC",
        ),
        "OPEN_TICKETS",
    )
    sla = months(
        numeric(
            sv(
                "SV_SUP_SLA",
                "OPENED_MONTH, AGG(SLA_MET_RATE) AS SLA_MET, AGG(AVG_HANDLING_MINUTES) AS HANDLING_MINUTES, "
                "AGG(TICKETS_TOTAL) AS TICKETS",
                by="OPENED_MONTH", order="OPENED_MONTH",
            ),
            "SLA_MET", "HANDLING_MINUTES", "TICKETS",
        ),
        "OPENED_MONTH",
    )
    open_now = numeric(
        sv(
            "SV_SUP_BACKLOG",
            "AGG(OPEN_TICKETS) AS OPEN_TICKETS, AGG(OPEN_OVER_30_DAYS) AS OVER_30, "
            "AGG(OLDEST_OPEN_TICKET_DAYS) AS OLDEST",
        ),
        "OPEN_TICKETS", "OVER_30", "OLDEST",
    )
    ticket, last = first(open_now), (sla.iloc[-1] if not sla.empty else pd.Series(dtype="object"))

    st.markdown("#### Service levels")
    with st.container(horizontal=True):
        st.metric("SLA met, latest month", pct(last.get("SLA_MET")), border=True)
        st.metric(
            "Average handling time",
            "—" if pd.isna(last.get("HANDLING_MINUTES", float("nan")))
            else f"{float(last['HANDLING_MINUTES']) / 60:,.1f} h",
            border=True,
        )
        st.metric("Open tickets", count(ticket.get("OPEN_TICKETS")), border=True)
        st.metric("Open over 30 days", count(ticket.get("OVER_30")), border=True)

    left, right = st.columns(2)
    with left:
        with card("SLA met rate", "timer"):
            if sla.empty:
                st.info("No tickets for this scope.")
            else:
                line_chart(
                    sla.tail(window), "OPENED_MONTH", {"SLA_MET": "SLA met"}, ".0%",
                    "Share of tickets that met the SLA each month",
                )
    with right:
        with card("Open ticket age", "hourglass_top"):
            open_only = backlog if backlog.empty else backlog[backlog["TICKET_AGE_BAND"] != "Closed"]
            if open_only.empty:
                st.info("No open tickets for this scope.")
            else:
                bar_chart(open_only, "TICKET_AGE_BAND", "OPEN_TICKETS", ",.0f", "Open tickets by age band")

    drivers = {
        "Days since last transaction": "INACTIVITY_BAND",
        "SLA breaches": "SLA_BREACH_BAND",
        "Tenure": "TENURE_BAND",
        "Products held": "PRODUCTS_HELD",
    }
    st.markdown("#### Churn")
    choice = st.segmented_control(
        "Churn by", list(drivers), default="Days since last transaction", key="churn_driver"
    ) or "Days since last transaction"
    column = drivers[choice]
    churn = numeric(
        sv(
            "SV_CUS_CHURN",
            f"{column} AS DRIVER, AGG(CUSTOMERS_TOTAL) AS CUSTOMERS, AGG(CHURN_RATE) AS CHURN_RATE",
            by=column, order="DRIVER",
        ),
        "CUSTOMERS", "CHURN_RATE",
    )
    segments = numeric(
        sv(
            "SV_CUS_CHURN",
            "SEGMENT, AGG(CUSTOMERS_TOTAL) AS CUSTOMERS, AGG(CHURN_RATE) AS CHURN_RATE, "
            "AGG(AT_RISK_CUSTOMERS) AS AT_RISK, AGG(DEPOSITS_AT_RISK_USD) AS DEPOSITS_AT_RISK",
            by="SEGMENT", order="DEPOSITS_AT_RISK DESC",
        ),
        "CUSTOMERS", "CHURN_RATE", "AT_RISK", "DEPOSITS_AT_RISK",
    )
    left, right = st.columns(2)
    with left:
        with card(f"Churn rate by {choice.lower()}", "person_off"):
            if churn.empty:
                st.info("No customers for this scope.")
            else:
                churn["DRIVER"] = churn["DRIVER"].astype(str)
                bar_chart(
                    churn, "DRIVER", "CHURN_RATE", ".0%",
                    f"Share of customers that churned, by {choice.lower()}",
                    order=churn["DRIVER"].tolist(),
                )
    with right:
        with card("Customers at risk by segment", "group_remove"):
            if segments.empty:
                st.info("No customers for this scope.")
            else:
                st.dataframe(
                    segments,
                    hide_index=True,
                    width="stretch",
                    alt="Customers and deposits at risk by segment",
                    column_config={
                        "SEGMENT": "Segment",
                        "CUSTOMERS": st.column_config.NumberColumn("Customers", format="%d"),
                        "CHURN_RATE": st.column_config.NumberColumn("Churn rate", format="percent"),
                        "AT_RISK": st.column_config.NumberColumn("At risk", format="%d"),
                        "DEPOSITS_AT_RISK": st.column_config.NumberColumn(
                            "Deposits at risk", format="compact"
                        ),
                    },
                )
                st.caption("At risk: active customers with 180 to 365 days since their last transaction. Churned: closed, or no transaction in 365 days.")

elif section == "Customer detail":
    where = "WHERE BRANCH_ID = ?" if BRANCH_ID is not None else ""
    params = [BRANCH_ID] if BRANCH_ID is not None else None

    # PII here is still masked by the column masking policies on top of the row
    # filter, so what a manager reads depends on their PII database roles too.
    customers = run(
        f"""
        SELECT CUSTOMER_ID, DISPLAY_NAME, SEGMENT, CUSTOMER_STATUS, CREDIT_BAND,
               ACCOUNTS_COUNT, DEPOSITS_USD, LOANS_OUTSTANDING_USD, PRODUCTS_HELD,
               LAST_TRANSACTION_DATE, IS_CHURNED
        FROM {GOLD}.DIM_CUSTOMER
        {where}
        ORDER BY DEPOSITS_USD DESC
        LIMIT 500
        """,
        params,
    )
    with card("Top customers by deposits", "groups"):
        if customers.empty:
            st.info("No customers visible for this scope.")
        else:
            st.caption(f"Top {len(customers)} customers. PII is masked by policy.")
            st.dataframe(
                customers,
                hide_index=True,
                width="stretch",
                alt="Top customers by deposits for the selected scope",
                column_config={
                    "DEPOSITS_USD": st.column_config.NumberColumn("Deposits", format="compact"),
                    "LOANS_OUTSTANDING_USD": st.column_config.NumberColumn("Loans", format="compact"),
                },
            )
            picked = st.selectbox(
                "Drill into a customer",
                options=customers["CUSTOMER_ID"].tolist(),
                format_func=lambda c: (
                    f"{c} — {customers.loc[customers.CUSTOMER_ID == c, 'DISPLAY_NAME'].iloc[0]}"
                ),
            )
            transactions = run(
                f"""
                SELECT TRANSACTION_TS, DIRECTION, CATEGORY, CHANNEL, CURRENCY,
                       AMOUNT_USD, PRODUCT_FAMILY
                FROM {GOLD}.FCT_TRANSACTIONS
                WHERE CUSTOMER_ID = ?
                ORDER BY TRANSACTION_TS DESC
                LIMIT 200
                """,
                [picked],
            )
            st.markdown("**Recent transactions**")
            if transactions.empty:
                st.info("No transactions for this customer.")
            else:
                st.dataframe(
                    transactions,
                    hide_index=True,
                    width="stretch",
                    alt="Recent transactions for the selected customer",
                )

    tickets = run(
        f"""
        SELECT TICKET_ID, OPENED_TS, CHANNEL, PRIORITY, SUBJECT, SEGMENT,
               IS_OPEN, HANDLING_MINUTES, SLA_MET
        FROM {GOLD}.FCT_SUPPORT_TICKETS
        {where}
        ORDER BY OPENED_TS DESC
        LIMIT 300
        """,
        params,
    )
    with card("Latest support tickets", "support_agent"):
        if tickets.empty:
            st.info("No support tickets visible for this scope.")
        else:
            with st.container(horizontal=True):
                st.metric("Tickets shown", f"{len(tickets):,}", border=True)
                st.metric("Still open", f"{int(tickets['IS_OPEN'].sum()):,}", border=True)
            st.dataframe(
                tickets,
                hide_index=True,
                width="stretch",
                alt="Latest support tickets for the selected scope",
            )

elif section == "Data protection":
    st.markdown(
        "Customer data in this bank is protected by **tags and policies**, not by "
        "code in the app. A tag on a column says what the data is; the policy "
        "attached to that tag decides what each role may see. Every panel below "
        "runs as you, so the result is what your role is allowed to read."
    )

    refs = quiet(
        OWNER,
        f"""
        SELECT POLICY_KIND, POLICY_NAME, REF_COLUMN_NAME, TAG_NAME
        FROM TABLE(PROD_ACME.INFORMATION_SCHEMA.POLICY_REFERENCES(
            REF_ENTITY_NAME => '{GOLD}.DIM_CUSTOMER', REF_ENTITY_DOMAIN => 'TABLE'))
        """,
    )
    if not refs.empty:
        refs = refs.drop_duplicates()
        masked_columns = refs.loc[refs["POLICY_KIND"] == "MASKING_POLICY", "REF_COLUMN_NAME"].nunique()
        with st.container(horizontal=True):
            st.metric("Columns masked by policy", f"{masked_columns:,}", border=True)
            st.metric("Policy types on this table", f"{refs['POLICY_KIND'].nunique():,}", border=True)
            st.metric("Branches visible to you", f"{len(labels):,}", border=True)

    sample = run(
        f"""
        SELECT CUSTOMER_ID, DISPLAY_NAME, EMAIL, PHONE, BIRTH_DATE, ANNUAL_INCOME,
               POSTAL_CODE, CITY
        FROM {GOLD}.DIM_CUSTOMER
        {"WHERE BRANCH_ID = ?" if BRANCH_ID is not None else ""}
        ORDER BY DEPOSITS_USD DESC
        LIMIT 8
        """,
        [BRANCH_ID] if BRANCH_ID is not None else None,
    )
    with card("What this session reads", "visibility"):
        st.caption(
            f"Eight customers from `DIM_CUSTOMER`, queried as role `{identity.ROLE_NAME}`. "
            "The query has no masking logic; the policies rewrite the values on the way out."
        )
        if sample.empty:
            st.info("No customers visible for this scope.")
        else:
            st.dataframe(
                sample,
                hide_index=True,
                width="stretch",
                alt="Customer personal data as this role sees it, after masking",
            )

    with card("The same customer through three roles", "compare"):
        st.caption(
            "A fictional customer run through the rules of the masking policies. "
            "The full role sees the value, the partial role sees a reduced form, and "
            "everyone else gets a mask or nothing."
        )
        st.dataframe(
            simulate_masking(),
            hide_index=True,
            width="stretch",
            alt="One fictional customer shown as the full, partial and no-access roles would see it",
        )

    left, right = st.columns(2)
    with left:
        with card("Policies attached to DIM_CUSTOMER", "policy"):
            if refs.empty:
                st.info("The policy catalog is not readable from this session.")
            else:
                catalog = (
                    refs.assign(
                        COLUMNS=refs["REF_COLUMN_NAME"].fillna("whole table"),
                        KIND=refs["POLICY_KIND"].str.replace("_", " ").str.capitalize(),
                    )
                    .groupby(["KIND", "POLICY_NAME", "TAG_NAME"], as_index=False)
                    .agg(COLUMNS=("COLUMNS", lambda s: ", ".join(sorted(set(s)))))
                )
                st.dataframe(
                    catalog,
                    hide_index=True,
                    width="stretch",
                    alt="Governance policies attached to the customer dimension, with their tags",
                    column_config={
                        "KIND": "Policy type",
                        "POLICY_NAME": "Policy",
                        "TAG_NAME": "Driven by tag",
                        "COLUMNS": "Applies to",
                    },
                )
                st.caption("Policies are attached to tags, so a new column with the tag is protected at once.")
    with right:
        with card("Blocked outright: projection policy", "block"):
            st.caption(
                "National ID and passport number cannot be selected at all, not even "
                "masked, except by risk and data engineering roles."
            )
            if st.button("Try to read national IDs", icon=":material/lock_open:", key="try_projection"):
                try:
                    VIEWER.query(
                        "SELECT NATIONAL_ID FROM PROD_ACME.SILVER.INT_CUSTOMERS LIMIT 1", ttl=NO_CACHE
                    )
                    st.success("This role is allowed to read national IDs.", icon=":material/check_circle:")
                except Exception as exc:
                    message = str(exc).splitlines()[0]
                    st.error(
                        message,
                        title="Blocked by the projection policy"
                        if "projection" in message.lower()
                        else "Blocked",
                        icon=":material/block:",
                    )

    with card("Roles and what they receive", "badge"):
        st.dataframe(
            pd.DataFrame(
                [
                    ("Risk and compliance, data engineering", "Full values, and the only roles that can select national IDs and card numbers"),
                    ("Branch managers, country directors, CFO and finance, sales managers", "Partial values, and only the rows of their own branches or country"),
                    ("Marketing analysts, app consumers", "Masked values; customer tables must be joined on the key, never listed"),
                    ("Junior service agents", "Masked values, and only groups of at least 10 customers"),
                ],
                columns=["Role family", "What the policies allow"],
            ),
            hide_index=True,
            width="stretch",
            alt="How each role family is treated by the data protection policies",
        )

else:
    st.markdown(
        "The same queries, run twice over two connections in this one app. The only "
        "difference is whose privileges the query carries."
    )
    # AGG() is only valid in a semantic view query, so the two reads are separate.
    table_sql = (
        f"SELECT CURRENT_USER() AS U, CURRENT_ROLE() AS R, "
        f"(SELECT COUNT(*) FROM {GOLD}.DIM_BRANCH) AS BRANCHES"
    )
    sv_sql = f"SELECT AGG(BRANCHES_COUNT) AS BRANCHES FROM {GOLD}.SV_FIN_BRANCH_BUDGET"

    owner_rows = OWNER.query(table_sql, ttl=NO_CACHE).iloc[0]
    owner_sv = OWNER.query(sv_sql, ttl=NO_CACHE).iloc[0]
    viewer_rows = run(table_sql)
    viewer_sv = run(sv_sql)

    left, right = st.columns(2)
    with left:
        with card("Owner's rights", "admin_panel_settings"):
            st.caption("`st.connection(\"snowflake\")`")
            st.metric("Branches in DIM_BRANCH", f"{int(owner_rows.BRANCHES):,}", border=True)
            st.metric("Branches in the semantic view", count(owner_sv.BRANCHES), border=True)
            st.markdown(f"User `{owner_rows.U}` · role `{owner_rows.R}`")
    with right:
        with card("Restricted caller's rights", "verified_user"):
            st.caption("`st.connection(\"snowflake-callers-rights\")`")
            if viewer_rows.empty or viewer_sv.empty:
                st.info("The viewer session could not be read.")
            else:
                viewer_rows, viewer_sv = viewer_rows.iloc[0], viewer_sv.iloc[0]
                st.metric("Branches in DIM_BRANCH", f"{int(viewer_rows.BRANCHES):,}", border=True)
                st.metric("Branches in the semantic view", count(viewer_sv.BRANCHES), border=True)
                st.markdown(f"User `{viewer_rows.U}` · role `{viewer_rows.R}`")

    st.info(
        "The owner side is unfiltered because the app owner does not hold "
        "`FR_BRANCH_MANAGER`, so `RAP_BRANCH` lets it through. The semantic view shows "
        "the same split as the table: it reads the same policy-protected data, so "
        "every KPI in this app is already scoped to the viewer. A warehouse-runtime "
        "version of this app could not demonstrate that.",
        title="Why the numbers differ",
        icon=":material/info:",
    )
