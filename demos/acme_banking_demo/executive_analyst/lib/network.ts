export type NetworkBranch = {
  id: number;
  name: string;
  city: string;
  country: string;
  countryName: string;
  customers: number;
  churned: number;
  deposits: number;
  loans: number;
  employees: number;
  revenueBudget: number;
  /** Position in the 640 x 760 map box. */
  x: number;
  y: number;
};

export type MetricKey = 'deposits' | 'customers' | 'loans' | 'churn' | 'revenue';

export type Metric = {
  key: MetricKey;
  label: string;
  unit: 'usd' | 'count' | 'pct';
  /** A rate is the ratio of two sums, so a country's value is not the sum of its branches. */
  value: (b: NetworkBranch) => number;
};

const ratio = (a: number, b: number) => (b > 0 ? a / b : 0);

export const METRICS: Metric[] = [
  { key: 'deposits', label: 'Deposits', unit: 'usd', value: (b) => b.deposits },
  { key: 'customers', label: 'Customers', unit: 'count', value: (b) => b.customers },
  { key: 'loans', label: 'Loans outstanding', unit: 'usd', value: (b) => b.loans },
  { key: 'revenue', label: 'Revenue budget', unit: 'usd', value: (b) => b.revenueBudget },
  { key: 'churn', label: 'Churn rate', unit: 'pct', value: (b) => ratio(b.churned, b.customers) },
];

export function metricByKey(key: string | undefined): Metric {
  return METRICS.find((m) => m.key === key) ?? METRICS[0];
}

/** One value for a group of branches: the sum, or for churn the group's own ratio. */
export function groupValue(metric: Metric, branches: NetworkBranch[]): number {
  if (metric.key === 'churn') {
    return ratio(
      branches.reduce((n, b) => n + b.churned, 0),
      branches.reduce((n, b) => n + b.customers, 0),
    );
  }
  return branches.reduce((n, b) => n + metric.value(b), 0);
}

export type CountryTotal = { code: string; name: string; branches: number; value: number; customers: number };

export function countryTotals(metric: Metric, branches: NetworkBranch[]): CountryTotal[] {
  const groups = new Map<string, NetworkBranch[]>();
  for (const b of branches) groups.set(b.country, [...(groups.get(b.country) ?? []), b]);
  return [...groups.entries()]
    .map(([code, list]) => ({
      code,
      name: list[0].countryName,
      branches: list.length,
      value: groupValue(metric, list),
      customers: list.reduce((n, b) => n + b.customers, 0),
    }))
    .sort((a, b) => b.value - a.value);
}

export function rank(metric: Metric, branches: NetworkBranch[], top: number): NetworkBranch[] {
  return [...branches].sort((a, b) => metric.value(b) - metric.value(a)).slice(0, top);
}

/** 0 to 1 against the largest value, with a square root so small branches stay visible. */
export function scale(value: number, max: number): number {
  return max > 0 ? Math.sqrt(Math.max(0, value) / max) : 0;
}
