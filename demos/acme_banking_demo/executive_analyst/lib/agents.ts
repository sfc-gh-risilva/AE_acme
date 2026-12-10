import { GOLD } from '@/lib/constants';

export type AgentId =
  | 'AGT_FINANCE'
  | 'AGT_LENDING'
  | 'AGT_CARDS'
  | 'AGT_SALES'
  | 'AGT_MARKETING'
  | 'AGT_RISK_COMPLIANCE'
  | 'AGT_CUSTOMER_SUPPORT'
  | 'AGT_CUSTOMER_INSIGHTS';

export type AgentInfo = {
  id: AgentId;
  label: string;
  blurb: string;
};

/** The 8 department Cortex Agents in PROD_ACME.GOLD (sql/08_agents_setup.sql). */
export const AGENTS: AgentInfo[] = [
  { id: 'AGT_FINANCE', label: 'Finance', blurb: 'P&L, budgets, daily KPIs, transactions, GL' },
  { id: 'AGT_LENDING', label: 'Lending', blurb: 'Portfolio, repayment, asset quality, exposure' },
  { id: 'AGT_CARDS', label: 'Cards', blurb: 'Spend, disputes, merchants, portfolio' },
  { id: 'AGT_SALES', label: 'Sales', blurb: 'Pipeline, rep performance, lead funnel' },
  { id: 'AGT_MARKETING', label: 'Marketing', blurb: 'Campaign ROI, funnel, channel mix' },
  { id: 'AGT_RISK_COMPLIANCE', label: 'Risk & Compliance', blurb: 'AML alerts, credit risk, high-risk customers' },
  { id: 'AGT_CUSTOMER_SUPPORT', label: 'Customer Support', blurb: 'Tickets, SLA, backlog, channel efficiency' },
  { id: 'AGT_CUSTOMER_INSIGHTS', label: 'Customer Insights', blurb: 'Customer 360, churn, segmentation' },
];

export function findAgent(id: string): AgentInfo | undefined {
  return AGENTS.find((a) => a.id === id);
}

/** PROD_ACME.GOLD.AGT_<DEPT>, split into the path segments the Agents Run API needs. */
export function agentPath(id: AgentId): { database: string; schema: string; name: string } {
  const [database, schema] = GOLD.split('.');
  return { database, schema, name: id };
}
