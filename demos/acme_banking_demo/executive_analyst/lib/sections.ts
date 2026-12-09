export type SectionSlug =
  | 'network'
  | 'summary'
  | 'growth'
  | 'risk'
  | 'service'
  | 'customers'
  | 'protection'
  | 'access';

export type Section = {
  slug: SectionSlug;
  title: string;
  lede: string;
  /** Semantic views Cortex Analyst may use on this page. Server-side only: the client sends the slug. */
  views: string[];
  suggestions: string[];
};

export const SECTIONS: Section[] = [
  {
    slug: 'network',
    title: 'Branch network',
    lede: 'Every branch you can see, on the map, sized by the measure you pick.',
    views: ['SV_FIN_BRANCH_BUDGET', 'SV_EXEC_BANK_360', 'SV_CUS_CHURN'],
    suggestions: [
      'Which five branches hold the most deposits?',
      'Which branches have the highest churn rate?',
      'How do deposits and loans compare across countries?',
    ],
  },
  {
    slug: 'summary',
    title: 'Executive summary',
    lede: 'Revenue, balance sheet, risk and service in one reading.',
    views: ['SV_EXEC_BANK_360', 'SV_FIN_BRANCH_BUDGET', 'SV_FIN_DAILY_KPIS'],
    suggestions: [
      'What was revenue by month over the last 12 months?',
      'Which branches have the highest revenue per employee?',
      'How do deposits and loans compare across branches?',
    ],
  },
  {
    slug: 'growth',
    title: 'Growth and revenue',
    lede: 'Where volume, pipeline and card spend are coming from.',
    views: ['SV_FIN_TRANSACTIONS', 'SV_SLS_PIPELINE', 'SV_SLS_LEAD_FUNNEL', 'SV_CRD_SPEND'],
    suggestions: [
      'What is the transaction volume by channel?',
      'Which product family has the highest win rate in the sales pipeline?',
      'What are the top 5 merchant categories by approved card spend?',
    ],
  },
  {
    slug: 'risk',
    title: 'Risk and compliance',
    lede: 'Credit quality, repayment behaviour and anti-money-laundering alerts.',
    views: [
      'SV_LND_ASSET_QUALITY',
      'SV_LND_REPAYMENT',
      'SV_RSK_CREDIT_RISK',
      'SV_RSK_AML_ALERTS',
      'SV_RSK_COMPLIANCE_MART',
    ],
    suggestions: [
      'What is the NPL ratio by loan origination year?',
      'How many AML alerts are still open by detection rule?',
      'What is the default rate by credit band?',
    ],
  },
  {
    slug: 'service',
    title: 'Service and churn',
    lede: 'Service levels, ticket backlog and customers at risk of leaving.',
    views: ['SV_SUP_SLA', 'SV_SUP_BACKLOG', 'SV_CUS_CHURN', 'SV_SUP_CUSTOMER_EXPERIENCE'],
    suggestions: [
      'How did the SLA met rate change month by month?',
      'Which customer segments have the most deposits at risk?',
      'How does churn rate vary with the number of products held?',
    ],
  },
  {
    slug: 'customers',
    title: 'Customer detail',
    lede: 'The largest customers, their activity and their latest tickets.',
    views: ['SV_CUS_CUSTOMER_360', 'SV_LND_CUSTOMER_EXPOSURE'],
    suggestions: [
      'How many customers are there by segment and status?',
      'What is the total loan exposure by credit band?',
      'Which segment holds the most deposits?',
    ],
  },
  {
    slug: 'protection',
    title: 'Data protection',
    lede: 'How tags and policies decide what each role is allowed to read.',
    views: ['SV_CUS_CUSTOMER_360', 'SV_RSK_HIGH_RISK_CUSTOMERS'],
    suggestions: [
      'List the first 5 customers with their email and phone.',
      'How many high risk customers are there by segment?',
      'What is the average annual income by segment?',
    ],
  },
  {
    slug: 'access',
    title: 'Access evidence',
    lede: 'The same question answered under owner rights and under your own rights.',
    views: ['SV_FIN_BRANCH_BUDGET'],
    suggestions: [
      'How many branches can I see?',
      'What are the total deposits for the branches I can see?',
      'Which branch has the highest loan to deposit ratio?',
    ],
  },
];

export function findSection(slug: string): Section | undefined {
  return SECTIONS.find((s) => s.slug === slug);
}
