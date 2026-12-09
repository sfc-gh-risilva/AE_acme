import { CITY_COORDS } from '@/lib/geo';
import type { SnowflakeQuery } from '@/lib/run-as';

/**
 * Sample data for looking at the design without an account. Active only when PREVIEW_FIXTURES=1 and the
 * app is not running on Snowflake (no SNOWFLAKE_HOST), so a deployment can never serve it.
 */
export function fixturesEnabled(): boolean {
  return process.env.PREVIEW_FIXTURES === '1' && !process.env.SNOWFLAKE_HOST;
}

type Row = Record<string, unknown>;

function rand(seed: number): number {
  let x = Math.imul(seed ^ 0x9e3779b9, 0x85ebca6b) >>> 0;
  x ^= x >>> 13;
  x = Math.imul(x, 0xc2b2ae35) >>> 0;
  return ((x ^ (x >>> 16)) >>> 0) / 4294967296;
}

function hashText(text: string): number {
  let h = 2166136261;
  for (const ch of text) h = Math.imul(h ^ ch.charCodeAt(0), 16777619) >>> 0;
  return h;
}

const MONTHS = Array.from({ length: 24 }, (_, i) => {
  const d = new Date(Date.UTC(2024, 11 + i, 1));
  return d.toISOString().slice(0, 10);
});

const DIMENSIONS: Record<string, string[]> = {
  CHANNEL: ['Mobile app', 'Branch', 'Web banking', 'ATM', 'Call centre'],
  PRODUCT_FAMILY: ['Deposits', 'Payments', 'Loans', 'Cards', 'FX', 'Insurance'],
  MERCHANT_CATEGORY: ['Groceries', 'Fuel', 'Travel', 'Restaurants', 'Electronics', 'Health', 'Utilities', 'Retail'],
  CREDIT_BAND: ['POOR', 'FAIR', 'GOOD', 'VERY_GOOD', 'EXCELLENT'],
  DELINQUENCY_BUCKET: ['On time', '1-29 days', '30-59 days', '60-89 days', '90+ days'],
  RULE_CODE: ['STRUCTURING', 'HIGH_VALUE', 'VELOCITY', 'GEO_RISK', 'DORMANT_REACTIVATION'],
  TICKET_AGE_BAND: ['0-3 days', '4-7 days', '8-14 days', '15-30 days', 'Closed'],
  INACTIVITY_BAND: ['0-30', '31-90', '91-180', '181-365', '365+'],
  SLA_BREACH_BAND: ['0', '1', '2-3', '4+'],
  TENURE_BAND: ['<1y', '1-3y', '3-5y', '5-10y', '10y+'],
  PRODUCTS_HELD: ['1', '2', '3', '4', '5+'],
  SEGMENT: ['Retail', 'Premium', 'SME', 'Corporate', 'Private'],
};

const YEARS = ['2018', '2019', '2020', '2021', '2022', '2023', '2024', '2025', '2026'];

function dimensionValues(name: string): unknown[] {
  if (/MONTH$/.test(name)) return MONTHS;
  if (name === 'ORIGINATION_YEAR') return YEARS;
  return DIMENSIONS[name] ?? Array.from({ length: 6 }, (_, i) => `Group ${i + 1}`);
}

function metricValue(alias: string, i: number, n: number): number {
  const r = rand(hashText(alias) + i * 31);
  if (/RATE|RATIO|CHURN|SLA_MET|PROPORTION|TO_DEPOSIT/.test(alias)) return Math.round((0.04 + r * 0.46) * 1000) / 1000;
  if (/MINUTES/.test(alias)) return Math.round(180 + r * 900);
  if (/REVENUE_PER_EMPLOYEE/.test(alias)) return Math.round(90000 + r * 60000);
  const growth = 1 + (i / Math.max(1, n)) * 0.6;
  const season = 1 + Math.sin((i / 12) * Math.PI * 2) * 0.12;
  const base = /USD|REVENUE|SPEND|VOLUME|FLOW|PIPELINE|WON|AMOUNT|DEPOSITS|LOANS|FEES|SPREAD|INTEREST|INFLOW|OUTFLOW|EXPOSURE|AT_RISK/.test(alias)
    ? 2_400_000
    : 1800;
  const prior = /PRIOR|_PY|_PM/.test(alias) ? 0.78 : 1;
  return Math.round(base * (0.55 + r * 0.9) * growth * season * prior);
}

/** Pull the aliases out of `SELECT ... FROM`: `AGG(X) AS Y` gives Y, a bare column gives itself. */
function selectItems(sql: string): { expr: string; alias: string }[] {
  const body = sql.replace(/\s+/g, ' ').match(/^SELECT (.*?) FROM /i)?.[1] ?? '';
  const parts: string[] = [];
  let depth = 0;
  let cur = '';
  for (const ch of body) {
    if (ch === '(') depth++;
    if (ch === ')') depth--;
    if (ch === ',' && depth === 0) {
      parts.push(cur.trim());
      cur = '';
    } else cur += ch;
  }
  if (cur.trim()) parts.push(cur.trim());
  return parts.map((p) => {
    const as = p.match(/^(.*) AS ([A-Z0-9_]+)$/i);
    return as ? { expr: as[1].trim(), alias: as[2].toUpperCase() } : { expr: p, alias: p.toUpperCase() };
  });
}

function cities(): { country: string; city: string }[] {
  return Object.entries(CITY_COORDS).flatMap(([country, list]) => Object.keys(list).map((city) => ({ country, city })));
}

const COUNTRY_NAMES: Record<string, string> = {
  AR: 'Argentina', BR: 'Brazil', CL: 'Chile', CO: 'Colombia', CR: 'Costa Rica', HN: 'Honduras',
  MX: 'Mexico', PA: 'Panama', PE: 'Peru', UY: 'Uruguay',
};
const BRANCH_COUNT: Record<string, number> = { AR: 18, BR: 28, CL: 16, CO: 22, CR: 8, HN: 4, MX: 28, PA: 6, PE: 14, UY: 6 };

function branches(): Row[] {
  const out: Row[] = [];
  let id = 1;
  const byCountry = new Map<string, string[]>();
  for (const c of cities()) byCountry.set(c.country, [...(byCountry.get(c.country) ?? []), c.city]);
  for (const [country, count] of Object.entries(BRANCH_COUNT)) {
    const list = byCountry.get(country) ?? [];
    for (let k = 0; k < count; k++, id++) {
      const city = list[k % list.length];
      const size = 0.35 + rand(id * 17) * 1.3 + (city === list[0] ? 0.9 : 0);
      const customers = Math.round(2600 * size);
      out.push({
        BRANCH_ID: id,
        BRANCH_NAME: `${city} ${k < list.length ? 'Central' : `Branch ${Math.floor(k / list.length) + 1}`}`,
        CITY: city,
        COUNTRY_CODE: country,
        COUNTRY_NAME: COUNTRY_NAMES[country],
        CUSTOMERS_COUNT: customers,
        CHURNED_CUSTOMERS: Math.round(customers * (0.12 + rand(id * 5) * 0.2)),
        DEPOSITS_USD: Math.round(52_000_000 * size),
        LOANS_OUTSTANDING_USD: Math.round(31_000_000 * size * (0.6 + rand(id * 3) * 0.7)),
        EMPLOYEES_COUNT: Math.round(14 * size) + 4,
        REVENUE_BUDGET_USD: Math.round(4_100_000 * size),
      });
    }
  }
  return out;
}

const NAMES = ['M*** G***', 'J*** P***', 'L*** R***', 'A*** S***', 'C*** T***', 'D*** M***', 'F*** O***', 'S*** V***'];

function answer(sql: string): Row[] {
  const text = sql.replace(/\s+/g, ' ');
  if (/CURRENT_USER\(\) AS U, CURRENT_ROLE\(\) AS R, CURRENT_WAREHOUSE\(\)/i.test(text)) {
    return [{ U: 'ANA_BOGOTA', R: 'FR_BRANCH_MANAGER', W: 'WH_ACME_BI' }];
  }
  if (/CURRENT_USER\(\) AS U, CURRENT_ROLE\(\) AS R, \(SELECT COUNT/i.test(text)) {
    return [{ U: 'ANA_BOGOTA', R: 'FR_BRANCH_MANAGER', BRANCHES: 150 }];
  }
  if (/AGG\(BRANCHES_COUNT\)/i.test(text)) return [{ BRANCHES: 150 }];
  if (/FROM PROD_ACME\.GOLD\.DIM_BRANCH/i.test(text)) {
    const all = branches();
    return /BRANCH_NAME, CITY, COUNTRY_NAME FROM/i.test(text) && !/DEPOSITS_USD/.test(text) ? all : all;
  }
  if (/POLICY_REFERENCES/i.test(text)) {
    const cols = ['DISPLAY_NAME', 'EMAIL', 'PHONE', 'BIRTH_DATE', 'ANNUAL_INCOME', 'POSTAL_CODE', 'NATIONAL_ID'];
    return [
      ...cols.map((c) => ({ POLICY_KIND: 'MASKING_POLICY', POLICY_NAME: c === 'ANNUAL_INCOME' ? 'MP_PII_NUMBER' : c === 'BIRTH_DATE' ? 'MP_PII_DATE' : 'MP_PII_STRING', REF_COLUMN_NAME: c, TAG_NAME: 'PII_CATEGORY' })),
      { POLICY_KIND: 'ROW_ACCESS_POLICY', POLICY_NAME: 'RAP_BRANCH', REF_COLUMN_NAME: 'BRANCH_ID', TAG_NAME: 'RLS_BRANCH_COL' },
      { POLICY_KIND: 'JOIN_POLICY', POLICY_NAME: 'JP_CUSTOMER_AUDIENCE', REF_COLUMN_NAME: null, TAG_NAME: 'JOIN_POLICY_TAG' },
    ];
  }
  if (/FROM PROD_ACME\.GOLD\.DIM_CUSTOMER/i.test(text)) {
    if (/EMAIL, PHONE/i.test(text)) {
      return NAMES.map((n, i) => ({
        CUSTOMER_ID: `C${100200 + i}`, DISPLAY_NAME: n, EMAIL: `${n[0].toLowerCase()}***@mail.example.com`,
        PHONE: `***${4100 + i * 37}`, BIRTH_DATE: `19${70 + i}-01-01`, ANNUAL_INCOME: 40000 + i * 10000,
        POSTAL_CODE: `***${100 + i}`, CITY: 'Bogota',
      }));
    }
    return Array.from({ length: 40 }, (_, i) => ({
      CUSTOMER_ID: `C${100200 + i}`, DISPLAY_NAME: NAMES[i % NAMES.length], SEGMENT: DIMENSIONS.SEGMENT[i % 5],
      CUSTOMER_STATUS: i % 9 === 0 ? 'CLOSED' : 'ACTIVE', CREDIT_BAND: DIMENSIONS.CREDIT_BAND[i % 5],
      ACCOUNTS_COUNT: 1 + (i % 4), DEPOSITS_USD: 900000 - i * 18000, LOANS_OUTSTANDING_USD: 120000 + (i % 7) * 22000,
      PRODUCTS_HELD: 1 + (i % 5), LAST_TRANSACTION_DATE: '2026-11-2' + (i % 9), IS_CHURNED: i % 11 === 0,
    }));
  }
  if (/FCT_SUPPORT_TICKETS/i.test(text)) {
    return Array.from({ length: 30 }, (_, i) => ({
      TICKET_ID: `T${5000 + i}`, OPENED_TS: `2026-11-${10 + (i % 18)} 10:${10 + i}:00`, CHANNEL: DIMENSIONS.CHANNEL[i % 5],
      PRIORITY: ['LOW', 'MEDIUM', 'HIGH'][i % 3], SUBJECT: ['Card blocked', 'Statement', 'Loan question', 'Fee dispute'][i % 4],
      SEGMENT: DIMENSIONS.SEGMENT[i % 5], IS_OPEN: i % 4 === 0, HANDLING_MINUTES: 90 + i * 11, SLA_MET: i % 5 !== 0,
    }));
  }
  if (/FCT_TRANSACTIONS WHERE CUSTOMER_ID/i.test(text)) {
    return Array.from({ length: 20 }, (_, i) => ({
      TRANSACTION_TS: `2026-11-${28 - (i % 18)} 1${i % 9}:2${i % 6}:00`, DIRECTION: i % 3 ? 'DEBIT' : 'CREDIT',
      CATEGORY: DIMENSIONS.MERCHANT_CATEGORY[i % 8], CHANNEL: DIMENSIONS.CHANNEL[i % 5], CURRENCY: 'COP',
      AMOUNT_USD: 20 + i * 37.5, PRODUCT_FAMILY: DIMENSIONS.PRODUCT_FAMILY[i % 6],
    }));
  }
  if (/MAX\(KPI_DATE\)/i.test(text)) return [{ AS_OF_DATE: '2026-11-30' }];

  const items = selectItems(text);
  const by = text.match(/GROUP BY ([A-Z0-9_]+)/i)?.[1]?.toUpperCase();
  if (!by) {
    return [Object.fromEntries(items.map((it) => [it.alias, metricValue(it.alias, 10, 24)]))];
  }
  const dimAlias = items.find((it) => it.expr.toUpperCase() === by)?.alias;
  const values = dimensionValues(by);
  const limit = Number(text.match(/LIMIT (\d+)/i)?.[1] ?? values.length);
  return values.slice(0, limit).map((v, i) =>
    Object.fromEntries(items.map((it) => [it.alias, it.alias === dimAlias ? v : metricValue(it.alias, i, values.length)])),
  );
}

export function fixtureClient(): SnowflakeQuery {
  return {
    query: async (sql: string) => {
      const rows = answer(sql);
      return { rows, columns: Object.keys(rows[0] ?? {}).map((name) => ({ name })), queryId: 'fixture', rowCount: rows.length };
    },
    fetch: async () => {
      throw new Error('Cortex Analyst is not available with sample data.');
    },
  } as unknown as SnowflakeQuery;
}
