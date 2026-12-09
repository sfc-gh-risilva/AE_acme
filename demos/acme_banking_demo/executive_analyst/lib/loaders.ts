import { GOLD } from '@/lib/constants';
import { basemap, branchLatLon } from '@/lib/geo';
import { monthKey } from '@/lib/fmt';
import type { NetworkBranch } from '@/lib/network';
import type { SnowflakeQuery } from '@/lib/run-as';
import { num, panel, sv, type Panel, type Row, type Scope } from '@/lib/sv';

const CREDIT_ORDER = ['POOR', 'FAIR', 'GOOD', 'VERY_GOOD', 'EXCELLENT'];

function numeric(rows: Row[], ...columns: string[]): Row[] {
  return rows.map((r) => {
    const out: Row = { ...r };
    for (const c of columns) if (c in out) out[c] = num(out[c]);
    return out;
  });
}

function withMonth(rows: Row[], column: string): Row[] {
  return rows.map((r) => ({ ...r, [column]: monthKey(r[column]) }));
}

const asNumeric = (p: Panel, ...columns: string[]): Panel => ({ ...p, rows: numeric(p.rows, ...columns) });

export type Who = { user: string; role: string; warehouse: string };
export type Branch = { id: number; label: string };

export async function loadWho(client: SnowflakeQuery): Promise<Who | null> {
  const who = await panel(client, 'SELECT CURRENT_USER() AS U, CURRENT_ROLE() AS R, CURRENT_WAREHOUSE() AS W');
  const w = who.rows[0];
  return w ? { user: String(w.U), role: String(w.R), warehouse: String(w.W ?? '') } : null;
}

export async function loadBranches(client: SnowflakeQuery): Promise<{ branches: Branch[]; error?: string }> {
  const out = await panel(
    client,
    `SELECT BRANCH_ID, BRANCH_NAME, CITY, COUNTRY_NAME FROM ${GOLD}.DIM_BRANCH ORDER BY BRANCH_NAME`,
  );
  return {
    branches: out.rows.map((b) => ({
      id: Number(b.BRANCH_ID),
      label: `${b.BRANCH_NAME} — ${b.CITY}, ${b.COUNTRY_NAME}`,
    })),
    error: out.error,
  };
}

export async function loadSummary(c: SnowflakeQuery, scope: Scope) {
  const [trend, asOf, snapshot, npl, aml, sla] = await Promise.all([
    sv(
      c,
      'SV_FIN_DAILY_KPIS',
      'KPI_MONTH, AGG(REVENUE_TOTAL_USD) AS REVENUE, AGG(REVENUE_TOTAL_USD_PRIOR_YEAR) AS REVENUE_PY, ' +
        'AGG(REVENUE_TOTAL_USD_PRIOR_MONTH) AS REVENUE_PM, AGG(NET_FLOW_USD) AS NET_FLOW, ' +
        'AGG(INFLOW_TOTAL_USD) AS INFLOW, AGG(OUTFLOW_TOTAL_USD) AS OUTFLOW, ' +
        'AGG(FEE_REVENUE_TOTAL_USD) AS FEES, AGG(FX_SPREAD_TOTAL_USD) AS FX_SPREAD, ' +
        'AGG(LOAN_INTEREST_TOTAL_USD) AS LOAN_INTEREST, AGG(TRANSACTION_VOLUME_TOTAL_USD) AS VOLUME',
      scope,
      { by: 'KPI_MONTH', order: 'KPI_MONTH' },
    ),
    sv(c, 'SV_FIN_DAILY_KPIS', 'MAX(KPI_DATE) AS AS_OF_DATE', scope),
    sv(
      c,
      'SV_FIN_BRANCH_BUDGET',
      'AGG(CUSTOMERS_TOTAL) AS CUSTOMERS, AGG(DEPOSITS_TOTAL_USD) AS DEPOSITS, AGG(LOANS_TOTAL_USD) AS LOANS, ' +
        'AGG(LOAN_TO_DEPOSIT_RATIO) AS LOAN_TO_DEPOSIT, AGG(CHURN_RATE_WEIGHTED) AS CHURN, ' +
        'AGG(REVENUE_PER_EMPLOYEE_USD) AS REVENUE_PER_EMPLOYEE',
      scope,
    ),
    sv(c, 'SV_LND_ASSET_QUALITY', 'AGG(NPL_RATIO_WEIGHTED) AS NPL_RATIO', scope),
    sv(c, 'SV_RSK_AML_ALERTS', 'AGG(OPEN_ALERTS) AS OPEN_ALERTS, AGG(SAR_RATE) AS SAR_RATE', scope),
    sv(c, 'SV_SUP_SLA', 'OPENED_MONTH, AGG(SLA_MET_RATE) AS SLA_MET, AGG(TICKETS_TOTAL) AS TICKETS', scope, {
      by: 'OPENED_MONTH',
      order: 'OPENED_MONTH',
    }),
  ]);
  return {
    trend: numeric(withMonth(trend.rows, 'KPI_MONTH'), 'REVENUE', 'REVENUE_PY', 'REVENUE_PM', 'NET_FLOW', 'INFLOW', 'OUTFLOW', 'FEES', 'FX_SPREAD', 'LOAN_INTEREST', 'VOLUME'),
    asOf: asOf.rows[0]?.AS_OF_DATE ?? null,
    snapshot: numeric(snapshot.rows, 'CUSTOMERS', 'DEPOSITS', 'LOANS', 'LOAN_TO_DEPOSIT', 'CHURN', 'REVENUE_PER_EMPLOYEE')[0] ?? {},
    npl: num(npl.rows[0]?.NPL_RATIO),
    aml: numeric(aml.rows, 'OPEN_ALERTS', 'SAR_RATE')[0] ?? {},
    sla: numeric(withMonth(sla.rows, 'OPENED_MONTH'), 'SLA_MET', 'TICKETS'),
    errors: [trend, snapshot, npl, aml, sla].map((p) => p.error).filter(Boolean) as string[],
  };
}

export async function loadGrowth(c: SnowflakeQuery, scope: Scope) {
  const [channels, families, pipeline, cards, merchants] = await Promise.all([
    sv(c, 'SV_FIN_TRANSACTIONS', 'CHANNEL, AGG(TRANSACTION_VOLUME_USD) AS VOLUME', scope, { by: 'CHANNEL', order: 'VOLUME DESC' }),
    sv(c, 'SV_FIN_TRANSACTIONS', 'PRODUCT_FAMILY, AGG(TRANSACTION_VOLUME_USD) AS VOLUME', scope, { by: 'PRODUCT_FAMILY', order: 'VOLUME DESC' }),
    sv(
      c,
      'SV_SLS_PIPELINE',
      'PRODUCT_FAMILY, AGG(OPEN_PIPELINE_TOTAL_USD) AS OPEN_PIPELINE, AGG(WEIGHTED_PIPELINE_TOTAL_USD) AS WEIGHTED, ' +
        'AGG(WON_AMOUNT_TOTAL_USD) AS WON, AGG(WIN_RATE_WEIGHTED) AS WIN_RATE',
      scope,
      { by: 'PRODUCT_FAMILY', order: 'WON DESC' },
    ),
    sv(c, 'SV_CRD_SPEND', 'TXN_MONTH, AGG(APPROVED_SPEND_USD) AS SPEND, AGG(APPROVAL_RATE) AS APPROVAL_RATE', scope, {
      by: 'TXN_MONTH',
      order: 'TXN_MONTH',
    }),
    sv(c, 'SV_CRD_SPEND', 'MERCHANT_CATEGORY, AGG(APPROVED_SPEND_USD) AS SPEND', scope, {
      by: 'MERCHANT_CATEGORY',
      order: 'SPEND DESC LIMIT 8',
    }),
  ]);
  return {
    channels: asNumeric(channels, 'VOLUME').rows,
    families: asNumeric(families, 'VOLUME').rows,
    pipeline: asNumeric(pipeline, 'OPEN_PIPELINE', 'WEIGHTED', 'WON', 'WIN_RATE').rows,
    cards: numeric(withMonth(cards.rows, 'TXN_MONTH'), 'SPEND', 'APPROVAL_RATE'),
    merchants: asNumeric(merchants, 'SPEND').rows,
    errors: [channels, families, pipeline, cards, merchants].map((p) => p.error).filter(Boolean) as string[],
  };
}

export async function loadRisk(c: SnowflakeQuery, scope: Scope) {
  const [quality, overall, credit, delinquency, repayment, aml, compliance] = await Promise.all([
    sv(c, 'SV_LND_ASSET_QUALITY', 'ORIGINATION_YEAR, AGG(NPL_RATIO_WEIGHTED) AS NPL_RATIO, AGG(OUTSTANDING_TOTAL_USD) AS OUTSTANDING', scope, { by: 'ORIGINATION_YEAR', order: 'ORIGINATION_YEAR' }),
    sv(c, 'SV_LND_ASSET_QUALITY', 'AGG(NPL_RATIO_WEIGHTED) AS NPL_RATIO', scope),
    sv(c, 'SV_RSK_CREDIT_RISK', 'CREDIT_BAND, AGG(DEFAULT_RATE) AS DEFAULT_RATE, AGG(DEFAULTED_EXPOSURE_USD) AS EXPOSURE', scope, { by: 'CREDIT_BAND' }),
    sv(c, 'SV_LND_REPAYMENT', 'DELINQUENCY_BUCKET, AGG(PAYMENTS_TOTAL) AS PAYMENTS', scope, { by: 'DELINQUENCY_BUCKET', order: 'PAYMENTS DESC' }),
    sv(c, 'SV_LND_REPAYMENT', 'AGG(LATE_RATE) AS LATE_RATE', scope),
    sv(c, 'SV_RSK_AML_ALERTS', 'RULE_CODE, AGG(ALERTS_TOTAL) AS ALERTS, AGG(OPEN_ALERTS) AS OPEN_ALERTS, AGG(SAR_RATE) AS SAR_RATE', scope, { by: 'RULE_CODE', order: 'ALERTS DESC' }),
    sv(c, 'SV_RSK_COMPLIANCE_MART', 'AGG(KYC_FAIL_RATE) AS KYC_FAIL_RATE, AGG(ESCALATION_RATE) AS ESCALATION_RATE, AGG(COMPLAINTS_TOTAL) AS COMPLAINTS', scope),
  ]);
  const creditRows = numeric(credit.rows, 'DEFAULT_RATE', 'EXPOSURE').sort(
    (a, b) => CREDIT_ORDER.indexOf(String(a.CREDIT_BAND)) - CREDIT_ORDER.indexOf(String(b.CREDIT_BAND)),
  );
  return {
    quality: numeric(quality.rows, 'NPL_RATIO', 'OUTSTANDING').map((r): Row => ({ ...r, ORIGINATION_YEAR: String(r.ORIGINATION_YEAR) })),
    npl: num(overall.rows[0]?.NPL_RATIO),
    credit: creditRows,
    delinquency: asNumeric(delinquency, 'PAYMENTS').rows,
    lateRate: num(repayment.rows[0]?.LATE_RATE),
    aml: asNumeric(aml, 'ALERTS', 'OPEN_ALERTS', 'SAR_RATE').rows,
    compliance: numeric(compliance.rows, 'KYC_FAIL_RATE', 'ESCALATION_RATE', 'COMPLAINTS')[0] ?? {},
    errors: [quality, overall, credit, delinquency, repayment, aml, compliance].map((p) => p.error).filter(Boolean) as string[],
  };
}

export const CHURN_DRIVERS = {
  inactivity: { label: 'Days since last transaction', column: 'INACTIVITY_BAND' },
  sla: { label: 'SLA breaches', column: 'SLA_BREACH_BAND' },
  tenure: { label: 'Tenure', column: 'TENURE_BAND' },
  products: { label: 'Products held', column: 'PRODUCTS_HELD' },
} as const;
export type ChurnDriver = keyof typeof CHURN_DRIVERS;

export async function loadService(c: SnowflakeQuery, scope: Scope, driver: ChurnDriver) {
  const column = CHURN_DRIVERS[driver].column;
  const [backlog, sla, openNow, churn, segments] = await Promise.all([
    sv(c, 'SV_SUP_BACKLOG', 'TICKET_AGE_BAND, AGG(OPEN_TICKETS) AS OPEN_TICKETS', scope, { by: 'TICKET_AGE_BAND', order: 'OPEN_TICKETS DESC' }),
    sv(c, 'SV_SUP_SLA', 'OPENED_MONTH, AGG(SLA_MET_RATE) AS SLA_MET, AGG(AVG_HANDLING_MINUTES) AS HANDLING_MINUTES, AGG(TICKETS_TOTAL) AS TICKETS', scope, { by: 'OPENED_MONTH', order: 'OPENED_MONTH' }),
    sv(c, 'SV_SUP_BACKLOG', 'AGG(OPEN_TICKETS) AS OPEN_TICKETS, AGG(OPEN_OVER_30_DAYS) AS OVER_30, AGG(OLDEST_OPEN_TICKET_DAYS) AS OLDEST', scope),
    sv(c, 'SV_CUS_CHURN', `${column} AS DRIVER, AGG(CUSTOMERS_TOTAL) AS CUSTOMERS, AGG(CHURN_RATE) AS CHURN_RATE`, scope, { by: column, order: 'DRIVER' }),
    sv(c, 'SV_CUS_CHURN', 'SEGMENT, AGG(CUSTOMERS_TOTAL) AS CUSTOMERS, AGG(CHURN_RATE) AS CHURN_RATE, AGG(AT_RISK_CUSTOMERS) AS AT_RISK, AGG(DEPOSITS_AT_RISK_USD) AS DEPOSITS_AT_RISK', scope, { by: 'SEGMENT', order: 'DEPOSITS_AT_RISK DESC' }),
  ]);
  return {
    backlog: asNumeric(backlog, 'OPEN_TICKETS').rows.filter((r) => r.TICKET_AGE_BAND !== 'Closed'),
    sla: numeric(withMonth(sla.rows, 'OPENED_MONTH'), 'SLA_MET', 'HANDLING_MINUTES', 'TICKETS'),
    openNow: numeric(openNow.rows, 'OPEN_TICKETS', 'OVER_30', 'OLDEST')[0] ?? {},
    churn: numeric(churn.rows, 'CUSTOMERS', 'CHURN_RATE').map((r): Row => ({ ...r, DRIVER: String(r.DRIVER) })),
    segments: asNumeric(segments, 'CUSTOMERS', 'CHURN_RATE', 'AT_RISK', 'DEPOSITS_AT_RISK').rows,
    errors: [backlog, sla, openNow, churn, segments].map((p) => p.error).filter(Boolean) as string[],
  };
}

export async function loadCustomers(c: SnowflakeQuery, scope: Scope, customer: string | null) {
  const where = scope.branch === null ? '' : 'WHERE BRANCH_ID = ?';
  const binds = scope.branch === null ? [] : [scope.branch];
  const [customers, tickets, transactions] = await Promise.all([
    panel(
      c,
      `SELECT CUSTOMER_ID, DISPLAY_NAME, SEGMENT, CUSTOMER_STATUS, CREDIT_BAND, ACCOUNTS_COUNT, DEPOSITS_USD,
              LOANS_OUTSTANDING_USD, PRODUCTS_HELD, LAST_TRANSACTION_DATE, IS_CHURNED
       FROM ${GOLD}.DIM_CUSTOMER ${where} ORDER BY DEPOSITS_USD DESC LIMIT 200`,
      binds,
    ),
    panel(
      c,
      `SELECT TICKET_ID, OPENED_TS, CHANNEL, PRIORITY, SUBJECT, SEGMENT, IS_OPEN, HANDLING_MINUTES, SLA_MET
       FROM ${GOLD}.FCT_SUPPORT_TICKETS ${where} ORDER BY OPENED_TS DESC LIMIT 100`,
      binds,
    ),
    customer
      ? panel(
          c,
          `SELECT TRANSACTION_TS, DIRECTION, CATEGORY, CHANNEL, CURRENCY, AMOUNT_USD, PRODUCT_FAMILY
           FROM ${GOLD}.FCT_TRANSACTIONS WHERE CUSTOMER_ID = ? ORDER BY TRANSACTION_TS DESC LIMIT 100`,
          [customer],
        )
      : Promise.resolve<Panel>({ rows: [] }),
  ]);
  return {
    customers: customers.rows,
    tickets: tickets.rows,
    transactions: transactions.rows,
    errors: [customers, tickets, transactions].map((p) => p.error).filter(Boolean) as string[],
  };
}

export async function loadProtection(viewer: SnowflakeQuery, owner: SnowflakeQuery, scope: Scope) {
  const where = scope.branch === null ? '' : 'WHERE BRANCH_ID = ?';
  const [sample, refs] = await Promise.all([
    panel(
      viewer,
      `SELECT CUSTOMER_ID, DISPLAY_NAME, EMAIL, PHONE, BIRTH_DATE, ANNUAL_INCOME, POSTAL_CODE, CITY
       FROM ${GOLD}.DIM_CUSTOMER ${where} ORDER BY DEPOSITS_USD DESC LIMIT 8`,
      scope.branch === null ? [] : [scope.branch],
    ),
    panel(
      owner,
      `SELECT POLICY_KIND, POLICY_NAME, REF_COLUMN_NAME, TAG_NAME
       FROM TABLE(PROD_ACME.INFORMATION_SCHEMA.POLICY_REFERENCES(REF_ENTITY_NAME => '${GOLD}.DIM_CUSTOMER', REF_ENTITY_DOMAIN => 'TABLE'))`,
    ),
  ]);
  const seen = new Set<string>();
  const catalog = new Map<string, { kind: string; policy: string; tag: string; columns: Set<string> }>();
  let masked = 0;
  const kinds = new Set<string>();
  for (const r of refs.rows) {
    const key = [r.POLICY_KIND, r.POLICY_NAME, r.REF_COLUMN_NAME, r.TAG_NAME].join('|');
    if (seen.has(key)) continue;
    seen.add(key);
    kinds.add(String(r.POLICY_KIND));
    if (r.POLICY_KIND === 'MASKING_POLICY' && r.REF_COLUMN_NAME) masked += 1;
    const group = `${r.POLICY_KIND}|${r.POLICY_NAME}|${r.TAG_NAME}`;
    const entry = catalog.get(group) ?? {
      kind: String(r.POLICY_KIND).replace(/_/g, ' ').toLowerCase(),
      policy: String(r.POLICY_NAME),
      tag: String(r.TAG_NAME ?? ''),
      columns: new Set<string>(),
    };
    entry.columns.add(String(r.REF_COLUMN_NAME ?? 'whole table'));
    catalog.set(group, entry);
  }
  return {
    sample: sample.rows,
    sampleError: sample.error,
    catalog: [...catalog.values()].map((e) => ({ ...e, columns: [...e.columns].sort().join(', ') })),
    maskedColumns: masked,
    policyKinds: kinds.size,
    refsReadable: refs.rows.length > 0,
  };
}

export async function loadAccess(viewer: SnowflakeQuery, owner: SnowflakeQuery) {
  const tableSql = `SELECT CURRENT_USER() AS U, CURRENT_ROLE() AS R, (SELECT COUNT(*) FROM ${GOLD}.DIM_BRANCH) AS BRANCHES`;
  const svSql = `SELECT AGG(BRANCHES_COUNT) AS BRANCHES FROM ${GOLD}.SV_FIN_BRANCH_BUDGET`;
  const [ot, os, vt, vs] = await Promise.all([
    panel(owner, tableSql),
    panel(owner, svSql),
    panel(viewer, tableSql),
    panel(viewer, svSql),
  ]);
  const side = (t: Panel, s: Panel) => ({
    user: t.rows[0]?.U ? String(t.rows[0].U) : null,
    role: t.rows[0]?.R ? String(t.rows[0].R) : null,
    tableBranches: num(t.rows[0]?.BRANCHES),
    viewBranches: num(s.rows[0]?.BRANCHES),
    error: t.error ?? s.error,
  });
  return { owner: side(ot, os), viewer: side(vt, vs) };
}

export async function loadNetwork(c: SnowflakeQuery) {
  const out = await panel(
    c,
    `SELECT BRANCH_ID, BRANCH_NAME, CITY, COUNTRY_CODE, COUNTRY_NAME, CUSTOMERS_COUNT, CHURNED_CUSTOMERS,
            DEPOSITS_USD, LOANS_OUTSTANDING_USD, EMPLOYEES_COUNT, REVENUE_BUDGET_USD
     FROM ${GOLD}.DIM_BRANCH`,
  );
  const map = basemap();
  const branches: NetworkBranch[] = out.rows.map((r) => {
    const country = String(r.COUNTRY_CODE);
    const city = String(r.CITY);
    const id = Number(r.BRANCH_ID);
    const [x, y] = map.project(...branchLatLon(country, city, id));
    const n = (v: unknown) => (Number.isFinite(num(v)) ? num(v) : 0);
    return {
      id,
      name: String(r.BRANCH_NAME),
      city,
      country,
      countryName: String(r.COUNTRY_NAME),
      customers: n(r.CUSTOMERS_COUNT),
      churned: n(r.CHURNED_CUSTOMERS),
      deposits: n(r.DEPOSITS_USD),
      loans: n(r.LOANS_OUTSTANDING_USD),
      employees: n(r.EMPLOYEES_COUNT),
      revenueBudget: n(r.REVENUE_BUDGET_USD),
      x: Math.round(x * 10) / 10,
      y: Math.round(y * 10) / 10,
    };
  });
  return {
    branches,
    countries: map.countries,
    errors: out.error ? [out.error] : [],
  };
}
