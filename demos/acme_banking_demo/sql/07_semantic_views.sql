/*=============================================================================
  ACME Bank demo - 07 Semantic views

  46 native semantic views on PROD_ACME.GOLD, five per business area (REF, CUS,
  FIN, LND, CRD, SLS, MKT, RSK, SUP) plus one cross-area executive view. They
  are the business layer for Cortex Analyst, Cortex agents and Snowflake
  Intelligence: governed metric definitions on top of the GOLD tables.

  Prerequisites: sql/05_gold_dynamic_tables.sql and sql/06_rls_and_policies.sql
  (and everything before them).

  Design
  - Semantic views are queried with the caller's rights. The row access
    policies (RAP_BRANCH, RAP_COUNTRY), the masking and projection policies and
    the aggregation and join policies on GOLD therefore keep applying: the same
    question returns different answers for FR_CFO_FINANCE and FR_BRANCH_MANAGER,
    and customer level lists work only for roles allowed to read customers.
  - Views are named SV_<AREA>_<TOPIC> and live next to the tables they read.
  - Money is USD only. Ratios are metrics defined as DIV0(SUM(a), NULLIF(SUM(b),
    0)), never an average of row ratios, so every slice is weighted correctly.
  - Window metrics (prior month, prior year, trailing average, running total,
    share of total) need their dimension in the query. Each metric comment says
    which one. SHOW SEMANTIC DIMENSIONS ... FOR METRIC lists them.
  - Joins to DIM_CUSTOMER and FEAT_CUSTOMER_FEATURES use CUSTOMER_ID only, the
    one key the join policy allows.
  - Ideas for the finance, lending and card metrics (margin and attainment
    bands, aging buckets, collection rate, concentration shares, year over year
    and swing detection) come from the Finance 360 report, adapted to banking.
  - Each view carries verified queries written against its logical tables.
    CREATE validates them, so an error there points at the query to fix.

  Known limits
  - GOLD holds no actual operating expense, only OPEX_BUDGET_USD, so cost to
    income uses budgeted OPEX. Every ledger account in the demo chart of
    accounts is a LIABILITY, so SV_FIN_PL is a deposit side view.
  - MART_MARKETING_ROI repeats the full campaign budget on each country and
    branch row. Budget and ROI in SV_MKT_CAMPAIGN_ROI are correct only when
    grouped by campaign_id.
  - Loan measures in MART_RISK_COMPLIANCE are keyed by origination month, so
    NPL ratio by month in SV_LND_ASSET_QUALITY is a vintage view.
=============================================================================*/


/*-----------------------------------------------------------------------------
  0. Privileges
  GOLD is a managed access schema owned by SYSADMIN, so only SYSADMIN grants on
  objects in it. FR_DATA_ENGINEER creates the views; every GOLD reader gets
  SELECT through the schema read role.
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;
GRANT CREATE SEMANTIC VIEW ON SCHEMA PROD_ACME.GOLD TO DATABASE ROLE PROD_ACME.RL_SC_GOLD_RW_AR;
GRANT SELECT ON FUTURE SEMANTIC VIEWS IN SCHEMA PROD_ACME.GOLD TO DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR;

USE ROLE FR_DATA_ENGINEER;
USE WAREHOUSE WH_ACME_ETL;
USE DATABASE PROD_ACME;
USE SCHEMA GOLD;



/*-----------------------------------------------------------------------------
  1. Reference data: product catalog, branch network, FX pricing, organization
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_REF_PRODUCT_CATALOG
  TABLES (
    product AS PROD_ACME.GOLD.DIM_PRODUCT
      PRIMARY KEY (PRODUCT_ID)
      WITH SYNONYMS = ('products', 'catalog')
      COMMENT = 'One row per product with its adoption counts and balances'
  )
  DIMENSIONS (
    product.product_id AS PRODUCT_ID
      COMMENT = 'Product identifier',
    product.product_name AS PRODUCT_NAME
      WITH SYNONYMS = ('product')
      COMMENT = 'Commercial product name',
    product.product_family AS PRODUCT_FAMILY
      WITH SYNONYMS = ('family', 'line of business')
      COMMENT = 'Product family, for example deposits, lending, cards, payments',
    product.product_category AS PRODUCT_CATEGORY
      WITH SYNONYMS = ('category')
      COMMENT = 'Product category inside the family',
    product.target_currency AS TARGET_CURRENCY
      COMMENT = 'Currency the product is offered in',
    product.active_flag AS ACTIVE_FLAG
      WITH SYNONYMS = ('is active')
      COMMENT = 'Whether the product is currently offered',
    product.launch_year AS YEAR(LAUNCH_DATE)
      COMMENT = 'Year the product was launched'
  )
  METRICS (
    product.products_count AS COUNT(PRODUCT_ID)
      COMMENT = 'Number of products',
    product.total_accounts AS SUM(ACCOUNTS_COUNT)
      WITH SYNONYMS = ('accounts')
      COMMENT = 'Accounts opened on the product',
    product.product_balance_usd AS SUM(ACCOUNTS_BALANCE_USD)
      WITH SYNONYMS = ('deposits', 'balances')
      COMMENT = 'Balance held in the product accounts, in USD',
    product.total_loans AS SUM(LOANS_COUNT)
      WITH SYNONYMS = ('loans')
      COMMENT = 'Loans granted on the product',
    product.loans_balance_usd AS SUM(LOANS_OUTSTANDING_USD)
      COMMENT = 'Outstanding loan balance on the product, in USD',
    product.total_cards AS SUM(CARDS_COUNT)
      WITH SYNONYMS = ('cards')
      COMMENT = 'Cards issued on the product',
    product.total_contracts AS SUM(CONTRACTS_COUNT)
      COMMENT = 'Contracts signed on the product',
    product.signed_contracts_usd AS SUM(CONTRACTS_SIGNED_USD)
      COMMENT = 'Signed contract amount in USD',
    product.avg_base_spread_bps AS AVG(BASE_SPREAD_BPS)
      COMMENT = 'Average base spread in basis points',
    product.avg_balance_per_account_usd AS DIV0(SUM(ACCOUNTS_BALANCE_USD), NULLIF(SUM(ACCOUNTS_COUNT), 0))
      COMMENT = 'Average balance per account in USD'
  )
  COMMENT = 'Product catalog with take-up: accounts, loans, cards and contracts per product, family and category. Source: DIM_PRODUCT. Products have no geography.'
  AI_VERIFIED_QUERIES (
    ref_catalog_balance_by_family AS (
      QUESTION 'What is the account balance by product family?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT p.product_family, SUM(p.accounts_balance_usd) AS balance_usd FROM product AS p GROUP BY p.product_family ORDER BY balance_usd DESC'
    ),
    ref_catalog_top_products AS (
      QUESTION 'Which five products have the most accounts?'
      SQL 'SELECT p.product_name, SUM(p.accounts_count) AS total_accounts FROM product AS p GROUP BY p.product_name ORDER BY total_accounts DESC LIMIT 5'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_REF_BRANCH_NETWORK
  TABLES (
    branch AS PROD_ACME.GOLD.DIM_BRANCH
      PRIMARY KEY (BRANCH_ID)
      WITH SYNONYMS = ('branches', 'network')
      COMMENT = 'One row per branch with its customer, deposit, loan and staff position'
  )
  DIMENSIONS (
    branch.branch_id AS BRANCH_ID
      COMMENT = 'Branch id',
    branch.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office')
      COMMENT = 'Branch name',
    branch.branch_status AS BRANCH_STATUS
      COMMENT = 'Operating status of the branch',
    branch.city AS CITY
      COMMENT = 'City where the branch is located',
    branch.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('market')
      COMMENT = 'Country code',
    branch.country_name AS COUNTRY_NAME
      WITH SYNONYMS = ('country')
      COMMENT = 'Country name',
    branch.region AS REGION
      WITH SYNONYMS = ('area')
      COMMENT = 'Region',
    branch.local_currency AS LOCAL_CURRENCY
      COMMENT = 'Local currency of the branch country',
    branch.opened_year AS YEAR(OPENED_DATE)
      COMMENT = 'Year the branch opened',
    branch.branch_age_band AS CASE WHEN YEARS_OPEN < 5 THEN 'Under 5 years' WHEN YEARS_OPEN < 10 THEN '5 to 9 years' ELSE '10 years or more' END
      COMMENT = 'Branch age band based on years open'
  )
  METRICS (
    branch.branches_count AS COUNT(BRANCH_ID)
      COMMENT = 'Number of branches',
    branch.total_customers AS SUM(CUSTOMERS_COUNT)
      WITH SYNONYMS = ('customers')
      COMMENT = 'Customers served',
    branch.sme_customers_total AS SUM(SME_CUSTOMERS)
      COMMENT = 'SME customers served',
    branch.churned_customers_total AS SUM(CHURNED_CUSTOMERS)
      COMMENT = 'Churned customers',
    branch.churn_rate AS DIV0(SUM(CHURNED_CUSTOMERS), NULLIF(SUM(CUSTOMERS_COUNT), 0))
      COMMENT = 'Share of customers that churned',
    branch.total_deposits_usd AS SUM(DEPOSITS_USD)
      WITH SYNONYMS = ('deposits')
      COMMENT = 'Deposits in USD',
    branch.total_loans_usd AS SUM(LOANS_OUTSTANDING_USD)
      WITH SYNONYMS = ('loans')
      COMMENT = 'Outstanding loans in USD',
    branch.loan_to_deposit_ratio AS DIV0(SUM(LOANS_OUTSTANDING_USD), NULLIF(SUM(DEPOSITS_USD), 0))
      WITH SYNONYMS = ('LTD')
      COMMENT = 'Outstanding loans divided by deposits. A liquidity and leverage indicator',
    branch.total_employees AS SUM(EMPLOYEES_COUNT)
      WITH SYNONYMS = ('headcount', 'staff')
      COMMENT = 'Employees',
    branch.total_sales_officers AS SUM(SALES_OFFICERS)
      COMMENT = 'Sales officers',
    branch.customers_per_employee AS DIV0(SUM(CUSTOMERS_COUNT), NULLIF(SUM(EMPLOYEES_COUNT), 0))
      COMMENT = 'Customers served per employee',
    branch.deposits_per_employee_usd AS DIV0(SUM(DEPOSITS_USD), NULLIF(SUM(EMPLOYEES_COUNT), 0))
      COMMENT = 'Deposits per employee in USD',
    branch.revenue_budget_total_usd AS SUM(REVENUE_BUDGET_USD)
      COMMENT = 'Revenue budget in USD',
    branch.opex_budget_total_usd AS SUM(OPEX_BUDGET_USD)
      COMMENT = 'Operating expense budget in USD'
  )
  COMMENT = 'Branch network: customers, deposits, loans, staff and budgets per branch, city, country and region. Source: DIM_BRANCH.'
  AI_VERIFIED_QUERIES (
    ref_branch_deposits_country AS (
      QUESTION 'What are total deposits and customers by country?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT b.country_name, SUM(b.deposits_usd) AS deposits_usd, SUM(b.customers_count) AS customers FROM branch AS b GROUP BY b.country_name ORDER BY deposits_usd DESC'
    ),
    ref_branch_ltd AS (
      QUESTION 'What is the loan to deposit ratio by region?'
      SQL 'SELECT b.region, SUM(b.loans_outstanding_usd) / NULLIF(SUM(b.deposits_usd), 0) AS loan_to_deposit FROM branch AS b GROUP BY b.region'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_REF_PRODUCT_ADOPTION_BY_GEO
  TABLES (
    txn AS PROD_ACME.GOLD.FCT_TRANSACTIONS
      PRIMARY KEY (TRANSACTION_ID)
      WITH SYNONYMS = ('transactions')
      COMMENT = 'Account transactions in USD',
    product AS PROD_ACME.GOLD.DIM_PRODUCT
      PRIMARY KEY (PRODUCT_ID)
      WITH SYNONYMS = ('products')
      COMMENT = 'Product dimension'
  )
  RELATIONSHIPS (
    txn_to_product AS txn(PRODUCT_ID) REFERENCES product
  )
  DIMENSIONS (
    product.product_name AS PRODUCT_NAME
      WITH SYNONYMS = ('product')
      COMMENT = 'Product name',
    product.product_family AS PRODUCT_FAMILY
      WITH SYNONYMS = ('family')
      COMMENT = 'Product family',
    product.product_category AS PRODUCT_CATEGORY
      COMMENT = 'Product category',
    txn.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    txn.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    txn.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    txn.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name',
    txn.channel AS CHANNEL
      COMMENT = 'Channel used: MOBILE, ONLINE, ATM, POS or BRANCH',
    txn.transaction_month AS TRANSACTION_MONTH
      COMMENT = 'Month of the transaction',
    txn.segment AS SEGMENT
      COMMENT = 'Customer segment'
  )
  METRICS (
    txn.transactions_count AS COUNT(TRANSACTION_ID)
      WITH SYNONYMS = ('transactions')
      COMMENT = 'Number of transactions',
    txn.transaction_volume_usd AS SUM(ABS_AMOUNT_USD)
      WITH SYNONYMS = ('volume')
      COMMENT = 'Absolute transaction volume in USD',
    txn.avg_transaction_usd AS AVG(ABS_AMOUNT_USD)
      COMMENT = 'Average absolute transaction amount in USD',
    txn.active_customers AS COUNT(DISTINCT CUSTOMER_ID)
      WITH SYNONYMS = ('users')
      COMMENT = 'Distinct customers that transacted',
    product.total_accounts AS SUM(ACCOUNTS_COUNT)
      COMMENT = 'Accounts opened on the product',
    product.product_balance_usd AS SUM(ACCOUNTS_BALANCE_USD)
      COMMENT = 'Balance held on the product in USD'
  )
  COMMENT = 'Where each product is used: transaction activity per product, family, country, region and channel. Sources: FCT_TRANSACTIONS joined to DIM_PRODUCT.'
  AI_VERIFIED_QUERIES (
    ref_adoption_family_country AS (
      QUESTION 'Which product families have the most transactions in each country?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT t.country_code, p.product_family, COUNT(t.transaction_id) AS transactions FROM txn AS t JOIN product AS p ON t.product_id = p.product_id GROUP BY t.country_code, p.product_family ORDER BY transactions DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_REF_FX_PRICING
  TABLES (
    fx AS PROD_ACME.GOLD.FCT_FX_CONVERSIONS
      PRIMARY KEY (CONVERSION_ID)
      WITH SYNONYMS = ('fx', 'currency exchange')
      COMMENT = 'One row per currency conversion with spread revenue in USD'
  )
  DIMENSIONS (
    fx.currency_pair AS CURRENCY_PAIR
      WITH SYNONYMS = ('pair')
      COMMENT = 'Currency pair, for example USD/COP',
    fx.from_currency AS FROM_CURRENCY
      COMMENT = 'Currency sold',
    fx.to_currency AS TO_CURRENCY
      COMMENT = 'Currency bought',
    fx.conversion_month AS CONVERSION_MONTH
      COMMENT = 'Month of the conversion',
    fx.conversion_date AS CONVERSION_DATE
      COMMENT = 'Date of the conversion',
    fx.channel AS CHANNEL
      COMMENT = 'Channel: MOBILE, ONLINE or BRANCH',
    fx.segment AS SEGMENT
      COMMENT = 'Customer segment',
    fx.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    fx.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    fx.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    fx.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    fx.conversions_count AS COUNT(CONVERSION_ID)
      COMMENT = 'Number of conversions',
    fx.fx_volume_usd AS SUM(FROM_AMOUNT_USD)
      WITH SYNONYMS = ('volume')
      COMMENT = 'Converted volume in USD',
    fx.fx_spread_income_usd AS SUM(SPREAD_REVENUE_USD)
      WITH SYNONYMS = ('fx revenue', 'fx income')
      COMMENT = 'Spread revenue in USD',
    fx.avg_spread_bps AS AVG(SPREAD_BPS)
      COMMENT = 'Average spread in basis points',
    fx.effective_spread_bps AS DIV0(SUM(SPREAD_REVENUE_USD), NULLIF(SUM(FROM_AMOUNT_USD), 0)) * 10000
      COMMENT = 'Revenue weighted spread in basis points',
    fx.avg_rate_applied AS AVG(RATE_APPLIED)
      COMMENT = 'Average rate applied. Only comparable inside one currency pair',
    fx.active_customers AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers that converted currency',
    fx.fx_spread_income_usd_prior_month AS LAG(fx_spread_income_usd, 1) OVER (PARTITION BY EXCLUDING fx.conversion_month ORDER BY fx.conversion_month)
      COMMENT = 'Spread revenue one month earlier. Request conversion_month as a dimension. Use it for month over month change.',
    fx.fx_spread_income_usd_prior_year AS LAG(fx_spread_income_usd, 12) OVER (PARTITION BY EXCLUDING fx.conversion_month ORDER BY fx.conversion_month)
      COMMENT = 'Spread revenue twelve months earlier. Request conversion_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Currency exchange pricing: conversions, volume, applied spread and spread revenue per currency pair, channel, country and month. Source: FCT_FX_CONVERSIONS. The rates table REF_FX_RATES lives in BRONZE only, so rates here are the applied rates.'
  AI_VERIFIED_QUERIES (
    ref_fx_pair_revenue AS (
      QUESTION 'Which currency pairs generate the most spread revenue?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT f.currency_pair, SUM(f.spread_revenue_usd) AS spread_revenue_usd, SUM(f.from_amount_usd) AS volume_usd FROM fx AS f GROUP BY f.currency_pair ORDER BY spread_revenue_usd DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_REF_ORG_STRUCTURE
  TABLES (
    emp AS PROD_ACME.GOLD.DIM_EMPLOYEE
      PRIMARY KEY (EMPLOYEE_ID)
      WITH SYNONYMS = ('employees', 'staff')
      COMMENT = 'One row per employee'
  )
  DIMENSIONS (
    emp.role_title AS ROLE_TITLE
      WITH SYNONYMS = ('role', 'position')
      COMMENT = 'Job title',
    emp.department AS DEPARTMENT
      COMMENT = 'Department',
    emp.manager_name AS MANAGER_NAME
      WITH SYNONYMS = ('manager')
      COMMENT = 'Name of the direct manager',
    emp.full_name AS FULL_NAME
      COMMENT = 'Employee name. Partially masked for roles without full PII access',
    emp.hire_year AS YEAR(HIRE_DATE)
      COMMENT = 'Year the employee was hired',
    emp.tenure_band AS CASE WHEN TENURE_MONTHS < 12 THEN 'Under 1 year' WHEN TENURE_MONTHS < 36 THEN '1 to 3 years' WHEN TENURE_MONTHS < 60 THEN '3 to 5 years' ELSE '5 years or more' END
      COMMENT = 'Tenure band',
    emp.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    emp.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    emp.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    emp.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    emp.employees_total AS COUNT(EMPLOYEE_ID)
      WITH SYNONYMS = ('headcount')
      COMMENT = 'Number of employees',
    emp.avg_tenure_months AS AVG(TENURE_MONTHS)
      COMMENT = 'Average tenure in months',
    emp.sales_officers_total AS COUNT_IF(ROLE_TITLE = 'Sales Officer')
      COMMENT = 'Number of sales officers',
    emp.managers_total AS COUNT(DISTINCT MANAGER_ID)
      WITH SYNONYMS = ('span of control')
      COMMENT = 'Distinct managers',
    emp.employees_per_manager AS DIV0(COUNT(EMPLOYEE_ID), NULLIF(COUNT(DISTINCT MANAGER_ID), 0))
      COMMENT = 'Average team size per manager'
  )
  COMMENT = 'Organization structure: employees by role, department, manager, tenure and branch. Source: DIM_EMPLOYEE. Names and emails carry quasi-identifier masking.'
  AI_VERIFIED_QUERIES (
    ref_org_headcount_dept AS (
      QUESTION 'How many employees are there by department?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT e.department, COUNT(e.employee_id) AS employees FROM emp AS e GROUP BY e.department ORDER BY employees DESC'
    )
  );

/*-----------------------------------------------------------------------------
  2. Customers: 360 profile, churn, segmentation, consent, acquisition
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CUS_CUSTOMER_360
  TABLES (
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers', 'clients')
      COMMENT = 'One row per customer with holdings and churn flag'
  )
  DIMENSIONS (
    cust.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type: retail or SME',
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band: POOR, FAIR, GOOD, VERY_GOOD or EXCELLENT',
    cust.customer_status AS CUSTOMER_STATUS
      COMMENT = 'Customer status',
    cust.city AS CITY
      COMMENT = 'Customer city',
    cust.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    cust.country_name AS COUNTRY_NAME
      COMMENT = 'Country name',
    cust.region AS REGION
      COMMENT = 'Region',
    cust.branch_name AS BRANCH_NAME
      COMMENT = 'Home branch',
    cust.preferred_language AS LANGUAGE
      COMMENT = 'Preferred language',
    cust.customer_id AS CUSTOMER_ID
      COMMENT = 'Customer identifier',
    cust.display_name AS DISPLAY_NAME
      COMMENT = 'Customer name. Masked unless the role holds unmasked PII access',
    cust.age_band AS CASE WHEN AGE_YEARS < 25 THEN 'Under 25' WHEN AGE_YEARS < 35 THEN '25 to 34' WHEN AGE_YEARS < 50 THEN '35 to 49' WHEN AGE_YEARS < 65 THEN '50 to 64' ELSE '65 or more' END
      COMMENT = 'Age band',
    cust.tenure_band AS CASE WHEN TENURE_MONTHS < 12 THEN 'Under 1 year' WHEN TENURE_MONTHS < 36 THEN '1 to 3 years' WHEN TENURE_MONTHS < 60 THEN '3 to 5 years' ELSE '5 years or more' END
      COMMENT = 'Tenure band',
    cust.income_band AS CASE WHEN ANNUAL_INCOME IS NULL THEN 'Unknown' WHEN ANNUAL_INCOME < 15000 THEN 'Under 15k' WHEN ANNUAL_INCOME < 40000 THEN '15k to 40k' WHEN ANNUAL_INCOME < 100000 THEN '40k to 100k' ELSE '100k or more' END
      COMMENT = 'Annual income band',
    cust.onboarding_year AS YEAR(ONBOARDING_DATE)
      COMMENT = 'Year the customer was onboarded',
    cust.is_churned AS IS_CHURNED
      COMMENT = 'True when the customer is closed or has had no transaction for 365 days'
  )
  METRICS (
    cust.customers_count AS COUNT(CUSTOMER_ID)
      WITH SYNONYMS = ('clients')
      COMMENT = 'Number of customers',
    cust.churned_customers AS COUNT_IF(IS_CHURNED)
      COMMENT = 'Customers that churned',
    cust.churn_rate AS DIV0(COUNT_IF(IS_CHURNED), NULLIF(COUNT(CUSTOMER_ID), 0))
      WITH SYNONYMS = ('attrition')
      COMMENT = 'Share of customers that churned',
    cust.total_deposits_usd AS SUM(DEPOSITS_USD)
      WITH SYNONYMS = ('deposits')
      COMMENT = 'Deposits in USD',
    cust.total_loans_usd AS SUM(LOANS_OUTSTANDING_USD)
      WITH SYNONYMS = ('loans')
      COMMENT = 'Outstanding loans in USD',
    cust.total_accounts AS SUM(ACCOUNTS_COUNT)
      COMMENT = 'Accounts held',
    cust.total_cards AS SUM(CARDS_COUNT)
      COMMENT = 'Cards held',
    cust.avg_products_held AS AVG(PRODUCTS_HELD)
      WITH SYNONYMS = ('product depth', 'cross sell ratio')
      COMMENT = 'Average products per customer',
    cust.multi_product_rate AS DIV0(COUNT_IF(PRODUCTS_HELD >= 3), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Share of customers holding three or more products',
    cust.avg_credit_score AS AVG(CREDIT_SCORE)
      COMMENT = 'Average credit score',
    cust.avg_annual_income AS AVG(ANNUAL_INCOME)
      COMMENT = 'Average annual income',
    cust.avg_tenure_months AS AVG(TENURE_MONTHS)
      COMMENT = 'Average tenure in months',
    cust.deposits_per_customer_usd AS DIV0(SUM(DEPOSITS_USD), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Average deposits per customer in USD',
    cust.segment_deposit_share AS total_deposits_usd / NULLIF(SUM(total_deposits_usd) OVER (PARTITION BY EXCLUDING cust.segment), 0)
      COMMENT = 'Share of deposits held by each segment, within the other requested dimensions. Request segment as a dimension. Shows deposit concentration'
  )
  COMMENT = 'Customer 360: holdings, balances, product depth, credit profile, tenure and churn per customer segment, geography and branch. Source: DIM_CUSTOMER. Joins to it must use CUSTOMER_ID (join policy).'
  AI_VERIFIED_QUERIES (
    cus_churn_by_segment AS (
      QUESTION 'What is the churn rate by customer segment?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.segment, COUNT(c.customer_id) AS customers, COUNT_IF(c.is_churned) / NULLIF(COUNT(c.customer_id), 0) AS churn_rate FROM cust AS c GROUP BY c.segment ORDER BY churn_rate DESC'
    ),
    cus_deposits_country AS (
      QUESTION 'What are total deposits and number of customers by country?'
      SQL 'SELECT c.country_name, COUNT(c.customer_id) AS customers, SUM(c.deposits_usd) AS deposits_usd FROM cust AS c GROUP BY c.country_name ORDER BY deposits_usd DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CUS_CHURN
  TABLES (
    feat AS PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('features', 'churn features')
      COMMENT = 'One row per customer with 90 day behaviour, service and credit features'
  )
  DIMENSIONS (
    feat.customer_status AS CUSTOMER_STATUS
      COMMENT = 'Customer status',
    feat.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    feat.region AS REGION
      COMMENT = 'Region',
    feat.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type',
    feat.segment AS SEGMENT
      COMMENT = 'Customer segment',
    feat.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band',
    feat.branch_id AS BRANCH_ID
      COMMENT = 'Home branch identifier',
    feat.products_held AS PRODUCTS_HELD
      COMMENT = 'Number of products held',
    feat.tenure_band AS CASE WHEN TENURE_MONTHS < 12 THEN 'Under 1 year' WHEN TENURE_MONTHS < 36 THEN '1 to 3 years' WHEN TENURE_MONTHS < 60 THEN '3 to 5 years' ELSE '5 years or more' END
      COMMENT = 'Tenure band',
    feat.inactivity_band AS CASE WHEN DAYS_SINCE_LAST_TRANSACTION IS NULL THEN 'Never transacted' WHEN DAYS_SINCE_LAST_TRANSACTION <= 30 THEN 'Active in 30 days' WHEN DAYS_SINCE_LAST_TRANSACTION <= 90 THEN '31 to 90 days' WHEN DAYS_SINCE_LAST_TRANSACTION <= 180 THEN '91 to 180 days' WHEN DAYS_SINCE_LAST_TRANSACTION <= 365 THEN '181 to 365 days' ELSE 'Over 365 days' END
      COMMENT = 'Days since the last transaction, banded',
    feat.sla_breach_band AS CASE WHEN TICKETS_SLA_BREACHED = 0 THEN 'No SLA breach' WHEN TICKETS_SLA_BREACHED <= 2 THEN '1 to 2 breaches' ELSE '3 or more breaches' END
      COMMENT = 'Support tickets that breached the SLA, banded',
    feat.is_churned AS LABEL_CHURNED
      WITH SYNONYMS = ('churned')
      COMMENT = 'Churn label: closed or no transaction in 365 days'
  )
  METRICS (
    feat.customers_total AS COUNT(CUSTOMER_ID)
      COMMENT = 'Number of customers',
    feat.churned_customers AS COUNT_IF(LABEL_CHURNED)
      COMMENT = 'Customers that churned',
    feat.churn_rate AS DIV0(COUNT_IF(LABEL_CHURNED), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Share of customers that churned',
    feat.at_risk_customers AS COUNT_IF(NOT LABEL_CHURNED AND DAYS_SINCE_LAST_TRANSACTION BETWEEN 180 AND 365)
      COMMENT = 'Active customers with 180 to 365 days since the last transaction. Demo heuristic for churn risk',
    feat.deposits_at_risk_usd AS SUM(IFF(NOT LABEL_CHURNED AND DAYS_SINCE_LAST_TRANSACTION BETWEEN 180 AND 365, DEPOSITS_USD, 0))
      COMMENT = 'Deposits held by at-risk customers in USD',
    feat.avg_days_since_last_txn AS AVG(DAYS_SINCE_LAST_TRANSACTION)
      COMMENT = 'Average days since the last transaction',
    feat.avg_tx_count_90d AS AVG(TX_COUNT_90D)
      COMMENT = 'Average transactions in the last 90 days',
    feat.avg_tx_volume_90d_usd AS AVG(TX_VOLUME_90D_USD)
      COMMENT = 'Average transaction volume in the last 90 days in USD',
    feat.avg_active_days_90d AS AVG(ACTIVE_DAYS_90D)
      COMMENT = 'Average active days in the last 90 days',
    feat.avg_channels_used_90d AS AVG(CHANNELS_USED_90D)
      COMMENT = 'Average channels used in the last 90 days',
    feat.avg_products_held AS AVG(PRODUCTS_HELD)
      COMMENT = 'Average products held',
    feat.total_complaints AS SUM(COMPLAINTS_COUNT)
      COMMENT = 'Complaints raised',
    feat.total_tickets AS SUM(TICKETS_COUNT)
      COMMENT = 'Support tickets raised',
    feat.total_sla_breaches AS SUM(TICKETS_SLA_BREACHED)
      COMMENT = 'Support tickets that breached the SLA'
  )
  COMMENT = 'Churn analysis: churn and at-risk customers by behaviour in the last 90 days, product depth, service friction and credit band. Source: FEAT_CUSTOMER_FEATURES, the model feature table. The at-risk rule (180 to 365 days without a transaction) is a demo heuristic.'
  AI_VERIFIED_QUERIES (
    cus_churn_inactivity AS (
      QUESTION 'How many customers are in each inactivity band and what is their churn rate?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT f.inactivity_band, COUNT(f.customer_id) AS customers, COUNT_IF(f.is_churned) / NULLIF(COUNT(f.customer_id), 0) AS churn_rate FROM feat AS f GROUP BY f.inactivity_band'
    ),
    cus_churn_products AS (
      QUESTION 'Does churn fall as customers hold more products?'
      SQL 'SELECT f.products_held, COUNT(f.customer_id) AS customers, COUNT_IF(f.is_churned) / NULLIF(COUNT(f.customer_id), 0) AS churn_rate FROM feat AS f GROUP BY f.products_held ORDER BY f.products_held'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CUS_SEGMENTATION
  TABLES (
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers')
      COMMENT = 'One row per customer with holdings'
  )
  DIMENSIONS (
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type: retail or SME',
    cust.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band',
    cust.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    cust.region AS REGION
      COMMENT = 'Region',
    cust.age_band AS CASE WHEN AGE_YEARS < 25 THEN 'Under 25' WHEN AGE_YEARS < 35 THEN '25 to 34' WHEN AGE_YEARS < 50 THEN '35 to 49' WHEN AGE_YEARS < 65 THEN '50 to 64' ELSE '65 or more' END
      COMMENT = 'Age band',
    cust.deposit_tier AS CASE WHEN DEPOSITS_USD = 0 THEN 'No deposits' WHEN DEPOSITS_USD < 1000 THEN 'Under 1k' WHEN DEPOSITS_USD < 10000 THEN '1k to 10k' WHEN DEPOSITS_USD < 100000 THEN '10k to 100k' ELSE '100k or more' END
      COMMENT = 'Deposit tier in USD',
    cust.products_held AS PRODUCTS_HELD
      COMMENT = 'Number of products held'
  )
  METRICS (
    cust.customers_count AS COUNT(CUSTOMER_ID)
      COMMENT = 'Number of customers',
    cust.total_deposits_usd AS SUM(DEPOSITS_USD)
      COMMENT = 'Deposits in USD',
    cust.total_loans_usd AS SUM(LOANS_OUTSTANDING_USD)
      COMMENT = 'Outstanding loans in USD',
    cust.customers_with_loan AS COUNT_IF(LOANS_COUNT > 0)
      COMMENT = 'Customers with at least one loan',
    cust.customers_with_card AS COUNT_IF(CARDS_COUNT > 0)
      COMMENT = 'Customers with at least one card',
    cust.customers_multi_currency AS COUNT_IF(CURRENCIES_HELD > 1)
      COMMENT = 'Customers holding more than one currency',
    cust.loan_penetration AS DIV0(COUNT_IF(LOANS_COUNT > 0), NULLIF(COUNT(CUSTOMER_ID), 0))
      WITH SYNONYMS = ('loan cross sell')
      COMMENT = 'Share of customers with a loan',
    cust.card_penetration AS DIV0(COUNT_IF(CARDS_COUNT > 0), NULLIF(COUNT(CUSTOMER_ID), 0))
      WITH SYNONYMS = ('card cross sell')
      COMMENT = 'Share of customers with a card',
    cust.multi_currency_penetration AS DIV0(COUNT_IF(CURRENCIES_HELD > 1), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Share of customers holding more than one currency',
    cust.avg_annual_income AS AVG(ANNUAL_INCOME)
      COMMENT = 'Average annual income',
    cust.avg_credit_score AS AVG(CREDIT_SCORE)
      COMMENT = 'Average credit score',
    cust.deposits_per_customer_usd AS DIV0(SUM(DEPOSITS_USD), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Deposits per customer in USD',
    cust.loans_per_customer_usd AS DIV0(SUM(LOANS_OUTSTANDING_USD), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Outstanding loans per customer in USD'
  )
  COMMENT = 'Customer value segmentation and cross-sell penetration: deposit tiers, income and age bands, and the share of customers with a loan, card or foreign currency holding. Source: DIM_CUSTOMER.'
  AI_VERIFIED_QUERIES (
    cus_seg_penetration AS (
      QUESTION 'What are the loan and card penetration rates by customer segment?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.segment, COUNT_IF(c.loans_count > 0) / NULLIF(COUNT(c.customer_id), 0) AS loan_penetration, COUNT_IF(c.cards_count > 0) / NULLIF(COUNT(c.customer_id), 0) AS card_penetration FROM cust AS c GROUP BY c.segment'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CUS_CONSENT_PRIVACY
  TABLES (
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers')
      COMMENT = 'One row per customer with the number of active consents'
  )
  DIMENSIONS (
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type',
    cust.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    cust.region AS REGION
      COMMENT = 'Region',
    cust.preferred_language AS LANGUAGE
      COMMENT = 'Preferred language',
    cust.onboarding_year AS YEAR(ONBOARDING_DATE)
      COMMENT = 'Year the customer was onboarded',
    cust.consent_status AS IFF(ACTIVE_CONSENTS = 0, 'No active consent', 'Has active consent')
      COMMENT = 'Whether the customer has any active consent'
  )
  METRICS (
    cust.customers_count AS COUNT(CUSTOMER_ID)
      COMMENT = 'Number of customers',
    cust.customers_without_consent AS COUNT_IF(ACTIVE_CONSENTS = 0)
      COMMENT = 'Customers with no active consent',
    cust.consent_coverage_rate AS DIV0(COUNT_IF(ACTIVE_CONSENTS > 0), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Share of customers with at least one active consent',
    cust.avg_active_consents AS AVG(ACTIVE_CONSENTS)
      COMMENT = 'Average active consents per customer',
    cust.customers_multi_consent AS COUNT_IF(ACTIVE_CONSENTS >= 2)
      COMMENT = 'Customers with two or more active consents'
  )
  COMMENT = 'Consent and privacy coverage: customers with and without an active consent, by segment, country and language. Source: DIM_CUSTOMER (ACTIVE_CONSENTS).'
  AI_VERIFIED_QUERIES (
    cus_consent_country AS (
      QUESTION 'What is the consent coverage by country?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.country_code, COUNT_IF(c.active_consents > 0) / NULLIF(COUNT(c.customer_id), 0) AS consent_coverage FROM cust AS c GROUP BY c.country_code ORDER BY consent_coverage'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CUS_ACQUISITION
  TABLES (
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers')
      COMMENT = 'One row per customer with onboarding date and churn flag'
  )
  DIMENSIONS (
    cust.onboarding_month AS DATE_TRUNC('month', ONBOARDING_DATE)::DATE
      WITH SYNONYMS = ('acquisition month')
      COMMENT = 'Month the customer was onboarded',
    cust.onboarding_quarter AS DATE_TRUNC('quarter', ONBOARDING_DATE)::DATE
      COMMENT = 'Quarter the customer was onboarded',
    cust.onboarding_year AS YEAR(ONBOARDING_DATE)
      COMMENT = 'Year the customer was onboarded',
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type',
    cust.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    cust.region AS REGION
      COMMENT = 'Region',
    cust.branch_name AS BRANCH_NAME
      COMMENT = 'Home branch'
  )
  METRICS (
    cust.new_customers AS COUNT(CUSTOMER_ID)
      WITH SYNONYMS = ('acquisitions', 'new clients')
      COMMENT = 'Customers onboarded',
    cust.retained_customers AS COUNT_IF(NOT IS_CHURNED)
      COMMENT = 'Onboarded customers that are still active',
    cust.cohort_retention_rate AS DIV0(COUNT_IF(NOT IS_CHURNED), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Share of the onboarded customers that are still active',
    cust.cohort_deposits_usd AS SUM(DEPOSITS_USD)
      COMMENT = 'Deposits held today by the onboarded customers in USD',
    cust.deposits_per_new_customer_usd AS DIV0(SUM(DEPOSITS_USD), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Deposits held today per onboarded customer in USD',
    cust.new_customers_prior_month AS LAG(new_customers, 1) OVER (PARTITION BY EXCLUDING cust.onboarding_month ORDER BY cust.onboarding_month)
      COMMENT = 'New customers one month earlier. Request onboarding_month as a dimension. Use it for month over month change.',
    cust.new_customers_prior_year AS LAG(new_customers, 12) OVER (PARTITION BY EXCLUDING cust.onboarding_month ORDER BY cust.onboarding_month)
      COMMENT = 'New customers twelve months earlier. Request onboarding_month as a dimension. Use it for year over year change.',
    cust.cumulative_customers AS SUM(new_customers) OVER (PARTITION BY EXCLUDING cust.onboarding_month ORDER BY cust.onboarding_month ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
      COMMENT = 'Running total of onboarded customers by month. Request onboarding_month as a dimension'
  )
  COMMENT = 'Customer acquisition: new customers per month, quarter and year by segment, country and branch, with retention and cumulative growth. Source: DIM_CUSTOMER (ONBOARDING_DATE).'
  AI_VERIFIED_QUERIES (
    cus_acq_monthly AS (
      QUESTION 'How many new customers did we onboard each month?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT DATE_TRUNC(''month'', c.onboarding_date) AS onboarding_month, COUNT(c.customer_id) AS new_customers FROM cust AS c GROUP BY DATE_TRUNC(''month'', c.onboarding_date) ORDER BY onboarding_month'
    ),
    cus_acq_retention_year AS (
      QUESTION 'What is the retention rate by onboarding year?'
      SQL 'SELECT YEAR(c.onboarding_date) AS onboarding_year, COUNT_IF(NOT c.is_churned) / NULLIF(COUNT(c.customer_id), 0) AS retention FROM cust AS c GROUP BY YEAR(c.onboarding_date) ORDER BY onboarding_year'
    )
  );

/*-----------------------------------------------------------------------------
  3. Finance: P&L, budget, daily KPIs, transactions, general ledger
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_FIN_PL
  TABLES (
    pl AS PROD_ACME.GOLD.MART_FINANCE_PL
      WITH SYNONYMS = ('finance', 'ledger', 'P&L')
      COMMENT = 'Monthly ledger movement per country, branch and account'
  )
  DIMENSIONS (
    pl.entry_month AS ENTRY_MONTH
      WITH SYNONYMS = ('month', 'period')
      COMMENT = 'Month of the ledger entries',
    pl.entry_year AS YEAR(ENTRY_MONTH)
      WITH SYNONYMS = ('year')
      COMMENT = 'Year of the ledger entries',
    pl.entry_quarter AS DATE_TRUNC('quarter', ENTRY_MONTH)::DATE
      COMMENT = 'Quarter of the ledger entries',
    pl.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country')
      COMMENT = 'Country code',
    pl.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    pl.account_code AS ACCOUNT_CODE
      COMMENT = 'Ledger account code',
    pl.account_name AS ACCOUNT_NAME
      WITH SYNONYMS = ('gl account')
      COMMENT = 'Ledger account name',
    pl.account_type AS ACCOUNT_TYPE
      COMMENT = 'Ledger account type'
  )
  METRICS (
    pl.entries_total AS SUM(ENTRIES_COUNT)
      COMMENT = 'Number of ledger entries',
    pl.total_net_usd AS SUM(NET_AMOUNT_USD)
      WITH SYNONYMS = ('net movement', 'net position')
      COMMENT = 'Net ledger movement in USD',
    pl.total_credit_usd AS SUM(CREDIT_USD)
      WITH SYNONYMS = ('credits')
      COMMENT = 'Credits in USD',
    pl.total_debit_usd AS SUM(DEBIT_USD)
      WITH SYNONYMS = ('debits')
      COMMENT = 'Debits in USD, shown as a positive amount',
    pl.credit_to_debit_ratio AS DIV0(SUM(CREDIT_USD), NULLIF(SUM(DEBIT_USD), 0))
      COMMENT = 'Credits divided by debits. Above 1 means more money in than out',
    pl.avg_entry_net_usd AS DIV0(SUM(NET_AMOUNT_USD), NULLIF(SUM(ENTRIES_COUNT), 0))
      COMMENT = 'Average net amount per ledger entry in USD',
    pl.total_net_usd_prior_month AS LAG(total_net_usd, 1) OVER (PARTITION BY EXCLUDING pl.entry_month ORDER BY pl.entry_month)
      COMMENT = 'Net ledger movement one month earlier. Request entry_month as a dimension. Use it for month over month change.',
    pl.total_net_usd_prior_year AS LAG(total_net_usd, 12) OVER (PARTITION BY EXCLUDING pl.entry_month ORDER BY pl.entry_month)
      COMMENT = 'Net ledger movement twelve months earlier. Request entry_month as a dimension. Use it for year over year change.',
    pl.net_trailing_3m_avg_usd AS AVG(total_net_usd) OVER (PARTITION BY EXCLUDING pl.entry_month ORDER BY pl.entry_month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
      COMMENT = 'Average net movement over the current and two previous months. Compare it with the month to spot unusual swings. Request entry_month as a dimension',
    pl.net_cumulative_usd AS SUM(total_net_usd) OVER (PARTITION BY EXCLUDING pl.entry_month ORDER BY pl.entry_month ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
      COMMENT = 'Running total of net movement. Also request entry_year to restart it each year. Request entry_month as a dimension'
  )
  COMMENT = 'Monthly ledger position per country, branch and ledger account in USD: credits, debits and net movement with month over month and year over year comparisons. Source: MART_FINANCE_PL. Every account in the demo chart is a deposit-side LIABILITY account, so this is not a full income statement.'
  AI_VERIFIED_QUERIES (
    fin_pl_monthly AS (
      QUESTION 'What was the net ledger movement by month?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT p.entry_month, SUM(p.net_amount_usd) AS net_usd, SUM(p.credit_usd) AS credit_usd, SUM(p.debit_usd) AS debit_usd FROM pl AS p GROUP BY p.entry_month ORDER BY p.entry_month'
    ),
    fin_pl_by_account AS (
      QUESTION 'Which ledger accounts carry the largest net movement?'
      SQL 'SELECT p.account_name, SUM(p.net_amount_usd) AS net_usd FROM pl AS p GROUP BY p.account_name ORDER BY ABS(SUM(p.net_amount_usd)) DESC LIMIT 10'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_FIN_BRANCH_BUDGET
  TABLES (
    bp AS PROD_ACME.GOLD.MART_BRANCH_PERFORMANCE
      PRIMARY KEY (BRANCH_ID)
      WITH SYNONYMS = ('branch performance', 'budget')
      COMMENT = 'One row per branch with revenue, budget, balances and service indicators'
  )
  DIMENSIONS (
    bp.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    bp.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office')
      COMMENT = 'Branch name',
    bp.city AS CITY
      COMMENT = 'City',
    bp.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    bp.country_name AS COUNTRY_NAME
      WITH SYNONYMS = ('country')
      COMMENT = 'Country name',
    bp.region AS REGION
      COMMENT = 'Region',
    bp.attainment_band AS CASE WHEN BUDGET_ATTAINMENT > 1.1 THEN 'Above target (over 110%)' WHEN BUDGET_ATTAINMENT >= 0.9 THEN 'Within target (90% to 110%)' ELSE 'Below target (under 90%)' END
      COMMENT = 'Revenue attainment band against the revenue budget',
    bp.margin_band AS CASE WHEN TOTAL_REVENUE_USD <= 0 THEN 'No revenue' WHEN (TOTAL_REVENUE_USD - OPEX_BUDGET_USD) / TOTAL_REVENUE_USD < 0.1 THEN 'Tight margin (under 10%) - review costs' ELSE 'Healthy margin (10% or more)' END
      COMMENT = 'Margin of revenue over budgeted OPEX. Under 10 percent signals costs to review'
  )
  METRICS (
    bp.branches_count AS COUNT(BRANCH_ID)
      COMMENT = 'Number of branches',
    bp.revenue_usd_total AS SUM(TOTAL_REVENUE_USD)
      WITH SYNONYMS = ('revenue', 'income')
      COMMENT = 'Revenue in USD: fees, FX spread and loan interest',
    bp.revenue_budget_total_usd AS SUM(REVENUE_BUDGET_USD)
      WITH SYNONYMS = ('budget')
      COMMENT = 'Revenue budget in USD',
    bp.revenue_variance_usd AS SUM(TOTAL_REVENUE_USD) - SUM(REVENUE_BUDGET_USD)
      COMMENT = 'Revenue minus revenue budget in USD',
    bp.attainment_ratio AS DIV0(SUM(TOTAL_REVENUE_USD), NULLIF(SUM(REVENUE_BUDGET_USD), 0))
      WITH SYNONYMS = ('target attainment', 'budget achievement')
      COMMENT = 'Revenue divided by revenue budget',
    bp.opex_budget_total_usd AS SUM(OPEX_BUDGET_USD)
      WITH SYNONYMS = ('cost budget')
      COMMENT = 'Operating expense budget in USD',
    bp.budgeted_cost_to_income AS DIV0(SUM(OPEX_BUDGET_USD), NULLIF(SUM(TOTAL_REVENUE_USD), 0))
      WITH SYNONYMS = ('cost income ratio', 'efficiency ratio')
      COMMENT = 'Budgeted OPEX divided by revenue. Lower is better',
    bp.budgeted_margin_usd AS SUM(TOTAL_REVENUE_USD) - SUM(OPEX_BUDGET_USD)
      COMMENT = 'Revenue minus budgeted OPEX in USD',
    bp.net_interest_total_usd AS SUM(NET_INTEREST_USD)
      WITH SYNONYMS = ('net interest income', 'NII')
      COMMENT = 'Net interest in USD: loan interest received less interest paid',
    bp.net_interest_share_of_revenue AS DIV0(SUM(NET_INTEREST_USD), NULLIF(SUM(TOTAL_REVENUE_USD), 0))
      COMMENT = 'Net interest as a share of revenue',
    bp.deposits_total_usd AS SUM(DEPOSITS_USD)
      COMMENT = 'Deposits in USD',
    bp.loans_total_usd AS SUM(LOANS_OUTSTANDING_USD)
      COMMENT = 'Outstanding loans in USD',
    bp.loan_to_deposit_ratio AS DIV0(SUM(LOANS_OUTSTANDING_USD), NULLIF(SUM(DEPOSITS_USD), 0))
      COMMENT = 'Outstanding loans divided by deposits',
    bp.customers_total AS SUM(CUSTOMERS_COUNT)
      COMMENT = 'Customers',
    bp.churn_rate_weighted AS DIV0(SUM(CHURNED_CUSTOMERS), NULLIF(SUM(CUSTOMERS_COUNT), 0))
      COMMENT = 'Share of customers that churned',
    bp.revenue_per_employee_usd AS DIV0(SUM(TOTAL_REVENUE_USD), NULLIF(SUM(EMPLOYEES_COUNT), 0))
      COMMENT = 'Revenue per employee in USD',
    bp.branches_below_target AS COUNT_IF(BUDGET_ATTAINMENT < 0.9)
      COMMENT = 'Branches with revenue under 90 percent of budget',
    bp.branches_above_target AS COUNT_IF(BUDGET_ATTAINMENT > 1.1)
      COMMENT = 'Branches with revenue over 110 percent of budget',
    bp.transaction_volume_total_usd AS SUM(TRANSACTION_VOLUME_USD)
      COMMENT = 'Transaction volume in USD',
    bp.card_spend_total_usd AS SUM(CARD_SPEND_USD)
      COMMENT = 'Card spend in USD'
  )
  COMMENT = 'Branch performance against budget: revenue, attainment bands, budgeted cost to income, deposits, loans and service indicators per branch. Source: MART_BRANCH_PERFORMANCE. Costs are budgeted OPEX: the GOLD layer holds no actual operating expense.'
  AI_VERIFIED_QUERIES (
    fin_bp_attainment AS (
      QUESTION 'Which branches are furthest below their revenue budget?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT b.branch_name, b.country_name, SUM(b.total_revenue_usd) AS revenue_usd, SUM(b.revenue_budget_usd) AS budget_usd, SUM(b.total_revenue_usd) / NULLIF(SUM(b.revenue_budget_usd), 0) AS attainment FROM bp AS b GROUP BY b.branch_name, b.country_name ORDER BY attainment LIMIT 10'
    ),
    fin_bp_country_cti AS (
      QUESTION 'What is the budgeted cost to income ratio by country?'
      SQL 'SELECT b.country_name, SUM(b.opex_budget_usd) / NULLIF(SUM(b.total_revenue_usd), 0) AS cost_to_income FROM bp AS b GROUP BY b.country_name ORDER BY cost_to_income DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_FIN_DAILY_KPIS
  TABLES (
    k AS PROD_ACME.GOLD.MART_DAILY_KPIS
      WITH SYNONYMS = ('kpis', 'daily kpis')
      COMMENT = 'Daily KPIs per country and branch'
  )
  DIMENSIONS (
    k.kpi_date AS KPI_DATE
      WITH SYNONYMS = ('day')
      COMMENT = 'Date',
    k.kpi_month AS KPI_MONTH
      WITH SYNONYMS = ('period')
      COMMENT = 'Month',
    k.kpi_year AS YEAR(KPI_DATE)
      COMMENT = 'Year',
    k.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country')
      COMMENT = 'Country code',
    k.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier'
  )
  METRICS (
    k.transactions_total AS SUM(TRANSACTIONS_COUNT)
      COMMENT = 'Number of account transactions',
    k.transaction_volume_total_usd AS SUM(TRANSACTION_VOLUME_USD)
      WITH SYNONYMS = ('volume')
      COMMENT = 'Transaction volume in USD',
    k.inflow_total_usd AS SUM(INFLOW_USD)
      WITH SYNONYMS = ('inflows', 'deposit inflows')
      COMMENT = 'Money in (credits) in USD',
    k.outflow_total_usd AS SUM(OUTFLOW_USD)
      WITH SYNONYMS = ('outflows', 'withdrawals')
      COMMENT = 'Money out (debits) in USD',
    k.net_flow_usd AS SUM(INFLOW_USD) - SUM(OUTFLOW_USD)
      WITH SYNONYMS = ('net deposit flow')
      COMMENT = 'Inflows minus outflows in USD',
    k.outflow_to_inflow_ratio AS DIV0(SUM(OUTFLOW_USD), NULLIF(SUM(INFLOW_USD), 0))
      COMMENT = 'Outflows divided by inflows. Above 1 means a net drain on deposits',
    k.fee_revenue_total_usd AS SUM(FEE_REVENUE_USD)
      WITH SYNONYMS = ('fees')
      COMMENT = 'Fee revenue in USD',
    k.fx_spread_total_usd AS SUM(FX_SPREAD_REVENUE_USD)
      COMMENT = 'FX spread revenue in USD',
    k.loan_interest_total_usd AS SUM(LOAN_INTEREST_RECEIVED_USD)
      COMMENT = 'Loan interest received in USD',
    k.loan_principal_total_usd AS SUM(LOAN_PRINCIPAL_RECEIVED_USD)
      COMMENT = 'Loan principal received in USD',
    k.revenue_total_usd AS SUM(TOTAL_REVENUE_USD)
      WITH SYNONYMS = ('revenue', 'income')
      COMMENT = 'Revenue in USD: fees, FX spread and loan interest',
    k.net_interest_total_usd AS SUM(NET_INTEREST_USD)
      WITH SYNONYMS = ('NII')
      COMMENT = 'Net interest in USD: loan interest received less interest paid',
    k.fee_share_of_revenue AS DIV0(SUM(FEE_REVENUE_USD), NULLIF(SUM(TOTAL_REVENUE_USD), 0))
      COMMENT = 'Fees as a share of revenue',
    k.fx_share_of_revenue AS DIV0(SUM(FX_SPREAD_REVENUE_USD), NULLIF(SUM(TOTAL_REVENUE_USD), 0))
      COMMENT = 'FX spread as a share of revenue',
    k.interest_share_of_revenue AS DIV0(SUM(LOAN_INTEREST_RECEIVED_USD), NULLIF(SUM(TOTAL_REVENUE_USD), 0))
      COMMENT = 'Loan interest as a share of revenue',
    k.card_spend_total_usd AS SUM(CARD_SPEND_USD)
      COMMENT = 'Approved card spend in USD',
    k.fx_volume_total_usd AS SUM(FX_VOLUME_USD)
      COMMENT = 'FX conversion volume in USD',
    k.late_payments_total AS SUM(LATE_PAYMENTS)
      COMMENT = 'Late loan payments',
    k.avg_active_customers_per_branch_day AS AVG(ACTIVE_CUSTOMERS)
      COMMENT = 'Average distinct customers transacting per branch per day. Not additive across days or branches',
    k.revenue_total_usd_prior_month AS LAG(revenue_total_usd, 1) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month)
      COMMENT = 'Revenue one month earlier. Request kpi_month as a dimension. Use it for month over month change.',
    k.revenue_total_usd_prior_year AS LAG(revenue_total_usd, 12) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month)
      COMMENT = 'Revenue twelve months earlier. Request kpi_month as a dimension. Use it for year over year change.',
    k.net_flow_usd_prior_month AS LAG(net_flow_usd, 1) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month)
      COMMENT = 'Net flow one month earlier. Request kpi_month as a dimension. Use it for month over month change.',
    k.net_flow_usd_prior_year AS LAG(net_flow_usd, 12) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month)
      COMMENT = 'Net flow twelve months earlier. Request kpi_month as a dimension. Use it for year over year change.',
    k.revenue_trailing_3m_avg_usd AS AVG(revenue_total_usd) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
      COMMENT = 'Average revenue over the current and two previous months, for seasonality and swing checks. Request kpi_month as a dimension'
  )
  COMMENT = 'Daily bank KPIs per country and branch in USD: flows, revenue mix, card spend, FX, loan receipts and late payments, with month over month and year over year comparisons. Source: MART_DAILY_KPIS.'
  AI_VERIFIED_QUERIES (
    fin_kpi_revenue_mix AS (
      QUESTION 'What is the revenue mix by month between fees, FX and loan interest?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT k.kpi_month, SUM(k.fee_revenue_usd) AS fees_usd, SUM(k.fx_spread_revenue_usd) AS fx_usd, SUM(k.loan_interest_received_usd) AS interest_usd FROM k AS k GROUP BY k.kpi_month ORDER BY k.kpi_month'
    ),
    fin_kpi_net_flow AS (
      QUESTION 'Which countries have the largest net deposit outflow?'
      SQL 'SELECT k.country_code, SUM(k.inflow_usd) - SUM(k.outflow_usd) AS net_flow_usd FROM k AS k GROUP BY k.country_code ORDER BY net_flow_usd LIMIT 5'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_FIN_TRANSACTIONS
  TABLES (
    txn AS PROD_ACME.GOLD.FCT_TRANSACTIONS
      PRIMARY KEY (TRANSACTION_ID)
      WITH SYNONYMS = ('transactions', 'payments')
      COMMENT = 'One row per account transaction'
  )
  DIMENSIONS (
    txn.transaction_date AS TRANSACTION_DATE
      COMMENT = 'Date of the transaction',
    txn.transaction_month AS TRANSACTION_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Month of the transaction',
    txn.channel AS CHANNEL
      COMMENT = 'Channel: MOBILE, ONLINE, ATM, POS or BRANCH',
    txn.category AS CATEGORY
      COMMENT = 'Transaction category, for example FEE or INTEREST',
    txn.direction AS DIRECTION
      COMMENT = 'CREDIT for money in, DEBIT for money out',
    txn.currency AS CURRENCY
      COMMENT = 'Transaction currency',
    txn.product_family AS PRODUCT_FAMILY
      COMMENT = 'Product family of the account',
    txn.segment AS SEGMENT
      COMMENT = 'Customer segment',
    txn.is_fx_leg AS IS_FX_LEG
      COMMENT = 'True when the transaction is a leg of an FX conversion',
    txn.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    txn.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    txn.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    txn.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    txn.transactions_total AS COUNT(TRANSACTION_ID)
      COMMENT = 'Number of transactions',
    txn.transaction_volume_usd AS SUM(ABS_AMOUNT_USD)
      WITH SYNONYMS = ('volume')
      COMMENT = 'Absolute transaction volume in USD',
    txn.net_flow_usd AS SUM(AMOUNT_USD)
      COMMENT = 'Signed net flow in USD: credits minus debits',
    txn.inflow_usd AS SUM(IFF(DIRECTION = 'CREDIT', AMOUNT_USD, 0))
      WITH SYNONYMS = ('inflows')
      COMMENT = 'Money in in USD',
    txn.outflow_usd AS SUM(IFF(DIRECTION = 'DEBIT', -AMOUNT_USD, 0))
      WITH SYNONYMS = ('outflows')
      COMMENT = 'Money out in USD',
    txn.fee_revenue_usd AS SUM(IFF(CATEGORY = 'FEE', -AMOUNT_USD, 0))
      COMMENT = 'Fees charged in USD',
    txn.avg_transaction_usd AS AVG(ABS_AMOUNT_USD)
      COMMENT = 'Average absolute transaction amount in USD',
    txn.largest_transaction_usd AS MAX(ABS_AMOUNT_USD)
      COMMENT = 'Largest absolute transaction in USD',
    txn.active_customers AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers that transacted',
    txn.channel_volume_share AS transaction_volume_usd / NULLIF(SUM(transaction_volume_usd) OVER (PARTITION BY EXCLUDING txn.channel), 0)
      COMMENT = 'Share of volume by channel, within the other requested dimensions. Request channel as a dimension',
    txn.transaction_volume_usd_prior_month AS LAG(transaction_volume_usd, 1) OVER (PARTITION BY EXCLUDING txn.transaction_month ORDER BY txn.transaction_month)
      COMMENT = 'Transaction volume one month earlier. Request transaction_month as a dimension. Use it for month over month change.',
    txn.transaction_volume_usd_prior_year AS LAG(transaction_volume_usd, 12) OVER (PARTITION BY EXCLUDING txn.transaction_month ORDER BY txn.transaction_month)
      COMMENT = 'Transaction volume twelve months earlier. Request transaction_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Account transactions in USD by channel, category, direction, currency, product family, segment and geography, with inflows, outflows and channel mix. Source: FCT_TRANSACTIONS. Customer level questions are subject to the aggregation policy.'
  AI_VERIFIED_QUERIES (
    fin_txn_channel_mix AS (
      QUESTION 'What share of transaction volume goes through each channel?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT t.channel, SUM(t.abs_amount_usd) AS volume_usd FROM txn AS t GROUP BY t.channel ORDER BY volume_usd DESC'
    ),
    fin_txn_fees_country AS (
      QUESTION 'How much fee revenue did each country generate?'
      SQL 'SELECT t.country_code, SUM(IFF(t.category = ''FEE'', -t.amount_usd, 0)) AS fee_revenue_usd FROM txn AS t GROUP BY t.country_code ORDER BY fee_revenue_usd DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_FIN_GL_DETAIL
  TABLES (
    gl AS PROD_ACME.GOLD.FCT_GL_ENTRIES
      PRIMARY KEY (GL_ENTRY_ID)
      WITH SYNONYMS = ('general ledger', 'gl')
      COMMENT = 'One row per ledger entry'
  )
  DIMENSIONS (
    gl.entry_date AS ENTRY_DATE
      COMMENT = 'Date of the entry',
    gl.entry_month AS ENTRY_MONTH
      WITH SYNONYMS = ('period')
      COMMENT = 'Month of the entry',
    gl.entry_year AS YEAR(ENTRY_MONTH)
      COMMENT = 'Year of the entry',
    gl.account_code AS ACCOUNT_CODE
      COMMENT = 'Ledger account code',
    gl.account_name AS ACCOUNT_NAME
      COMMENT = 'Ledger account name',
    gl.account_type AS ACCOUNT_TYPE
      COMMENT = 'Ledger account type',
    gl.entry_side AS ENTRY_SIDE
      COMMENT = 'CREDIT or DEBIT side of the entry',
    gl.currency AS CURRENCY
      COMMENT = 'Original currency of the entry',
    gl.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    gl.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    gl.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    gl.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    gl.entries_total AS COUNT(GL_ENTRY_ID)
      COMMENT = 'Number of ledger entries',
    gl.ledger_net_usd AS SUM(AMOUNT_USD)
      WITH SYNONYMS = ('ledger imbalance', 'ledger gap')
      COMMENT = 'Signed sum of entries in USD. Credits are positive and debits negative, so a balanced ledger sums to zero',
    gl.credits_usd AS SUM(IFF(ENTRY_SIDE = 'CREDIT', AMOUNT_USD, 0))
      COMMENT = 'Credit entries in USD',
    gl.debits_usd AS SUM(IFF(ENTRY_SIDE = 'DEBIT', -AMOUNT_USD, 0))
      COMMENT = 'Debit entries in USD, shown as a positive amount',
    gl.avg_entry_usd AS AVG(ABS(AMOUNT_USD))
      COMMENT = 'Average absolute entry amount in USD',
    gl.largest_entry_usd AS MAX(ABS(AMOUNT_USD))
      COMMENT = 'Largest absolute entry in USD',
    gl.distinct_accounts AS COUNT(DISTINCT ACCOUNT_CODE)
      COMMENT = 'Distinct ledger accounts used',
    gl.entries_total_prior_month AS LAG(entries_total, 1) OVER (PARTITION BY EXCLUDING gl.entry_month ORDER BY gl.entry_month)
      COMMENT = 'Entry count one month earlier. Request entry_month as a dimension. Use it for month over month change.',
    gl.entries_total_prior_year AS LAG(entries_total, 12) OVER (PARTITION BY EXCLUDING gl.entry_month ORDER BY gl.entry_month)
      COMMENT = 'Entry count twelve months earlier. Request entry_month as a dimension. Use it for year over year change.',
    gl.entries_trailing_3m_avg AS AVG(entries_total) OVER (PARTITION BY EXCLUDING gl.entry_month ORDER BY gl.entry_month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
      COMMENT = 'Average number of entries over the current and two previous months. Compare it with the month to spot unusual swings. Request entry_month as a dimension'
  )
  COMMENT = 'General ledger detail in USD for controllers: entries by account, account type, side, currency, month and branch, with a ledger balance check and swing detection. Source: FCT_GL_ENTRIES.'
  AI_VERIFIED_QUERIES (
    fin_gl_balance_check AS (
      QUESTION 'Does the ledger balance by month?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT g.entry_month, SUM(IFF(g.entry_side = ''CREDIT'', g.amount_usd, 0)) AS credits_usd, SUM(IFF(g.entry_side = ''DEBIT'', -g.amount_usd, 0)) AS debits_usd, SUM(g.amount_usd) AS ledger_net_usd FROM gl AS g GROUP BY g.entry_month ORDER BY g.entry_month'
    ),
    fin_gl_largest_accounts AS (
      QUESTION 'Which ledger accounts carry the largest balances?'
      SQL 'SELECT g.account_name, SUM(g.amount_usd) AS net_usd FROM gl AS g GROUP BY g.account_name ORDER BY ABS(SUM(g.amount_usd)) DESC LIMIT 10'
    )
  );

/*-----------------------------------------------------------------------------
  4. Lending: portfolio, repayment, asset quality, product profitability, exposure
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_LND_PORTFOLIO
  TABLES (
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('borrowers', 'customers')
      COMMENT = 'One row per customer with loan holdings'
  )
  DIMENSIONS (
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type: retail or SME',
    cust.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band',
    cust.city AS CITY
      COMMENT = 'Customer city',
    cust.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    cust.country_name AS COUNTRY_NAME
      COMMENT = 'Country name',
    cust.region AS REGION
      COMMENT = 'Region',
    cust.branch_name AS BRANCH_NAME
      COMMENT = 'Home branch'
  )
  METRICS (
    cust.customers_total AS COUNT(CUSTOMER_ID)
      COMMENT = 'Number of customers',
    cust.borrowers AS COUNT_IF(LOANS_COUNT > 0)
      COMMENT = 'Customers with at least one loan',
    cust.loans_total AS SUM(LOANS_COUNT)
      COMMENT = 'Number of loans',
    cust.outstanding_usd AS SUM(LOANS_OUTSTANDING_USD)
      WITH SYNONYMS = ('loan book', 'exposure')
      COMMENT = 'Outstanding loan balance in USD',
    cust.npl_loans AS SUM(LOANS_NON_PERFORMING)
      COMMENT = 'Non-performing loans',
    cust.npl_borrowers AS COUNT_IF(LOANS_NON_PERFORMING > 0)
      COMMENT = 'Borrowers with at least one non-performing loan',
    cust.npl_exposure_usd AS SUM(IFF(LOANS_NON_PERFORMING > 0, LOANS_OUTSTANDING_USD, 0))
      COMMENT = 'Outstanding balance of borrowers with a non-performing loan in USD',
    cust.npl_exposure_ratio AS DIV0(SUM(IFF(LOANS_NON_PERFORMING > 0, LOANS_OUTSTANDING_USD, 0)), NULLIF(SUM(LOANS_OUTSTANDING_USD), 0))
      WITH SYNONYMS = ('NPL ratio')
      COMMENT = 'Share of the loan book held by borrowers with a non-performing loan',
    cust.borrower_npl_rate AS DIV0(COUNT_IF(LOANS_NON_PERFORMING > 0), NULLIF(COUNT_IF(LOANS_COUNT > 0), 0))
      COMMENT = 'Share of borrowers with a non-performing loan',
    cust.avg_loan_outstanding_usd AS DIV0(SUM(LOANS_OUTSTANDING_USD), NULLIF(SUM(LOANS_COUNT), 0))
      COMMENT = 'Average outstanding balance per loan in USD',
    cust.avg_exposure_per_borrower_usd AS DIV0(SUM(LOANS_OUTSTANDING_USD), NULLIF(COUNT_IF(LOANS_COUNT > 0), 0))
      COMMENT = 'Average outstanding balance per borrower in USD',
    cust.deposits_total_usd AS SUM(DEPOSITS_USD)
      COMMENT = 'Deposits in USD',
    cust.loan_to_deposit_ratio AS DIV0(SUM(LOANS_OUTSTANDING_USD), NULLIF(SUM(DEPOSITS_USD), 0))
      COMMENT = 'Outstanding loans divided by deposits'
  )
  COMMENT = 'Loan portfolio by customer segment, credit band and geography: borrowers, loans, outstanding balance, non-performing exposure and loan to deposit. Source: DIM_CUSTOMER. Non-performing exposure is customer level: all loans of a customer with at least one non-performing loan.'
  AI_VERIFIED_QUERIES (
    lnd_port_by_band AS (
      QUESTION 'What is the outstanding loan balance and non-performing share by credit band?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.credit_band, SUM(c.loans_outstanding_usd) AS outstanding_usd, SUM(IFF(c.loans_non_performing > 0, c.loans_outstanding_usd, 0)) / NULLIF(SUM(c.loans_outstanding_usd), 0) AS npl_exposure_ratio FROM cust AS c GROUP BY c.credit_band'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_LND_REPAYMENT
  TABLES (
    pay AS PROD_ACME.GOLD.FCT_LOAN_PAYMENTS
      PRIMARY KEY (PAYMENT_ID)
      WITH SYNONYMS = ('payments', 'repayments')
      COMMENT = 'One row per loan installment payment'
  )
  DIMENSIONS (
    pay.payment_date AS PAYMENT_DATE
      COMMENT = 'Payment date',
    pay.payment_month AS PAYMENT_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Payment month',
    pay.payment_status AS PAYMENT_STATUS
      COMMENT = 'LATE or ON_TIME',
    pay.product_category AS PRODUCT_CATEGORY
      COMMENT = 'Loan product category',
    pay.segment AS SEGMENT
      COMMENT = 'Customer segment',
    pay.currency AS CURRENCY
      COMMENT = 'Original loan currency',
    pay.delinquency_bucket AS CASE WHEN DAYS_LATE <= 0 THEN 'On time' WHEN DAYS_LATE <= 30 THEN '1 to 30 days late' WHEN DAYS_LATE <= 60 THEN '31 to 60 days late' WHEN DAYS_LATE <= 90 THEN '61 to 90 days late' ELSE 'Over 90 days late' END
      WITH SYNONYMS = ('aging bucket', 'days past due bucket')
      COMMENT = 'Delinquency bucket by days late',
    pay.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    pay.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    pay.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    pay.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    pay.payments_total AS COUNT(PAYMENT_ID)
      COMMENT = 'Number of payments',
    pay.principal_received_total_usd AS SUM(PRINCIPAL_PAID_USD)
      COMMENT = 'Principal paid in USD',
    pay.interest_received_total_usd AS SUM(INTEREST_PAID_USD)
      WITH SYNONYMS = ('interest income', 'interest received')
      COMMENT = 'Interest paid in USD',
    pay.collected_total_usd AS SUM(TOTAL_PAID_USD)
      WITH SYNONYMS = ('collections')
      COMMENT = 'Principal plus interest paid in USD',
    pay.late_payments_total AS COUNT_IF(PAYMENT_STATUS = 'LATE')
      COMMENT = 'Payments marked late',
    pay.on_time_rate AS DIV0(COUNT_IF(PAYMENT_STATUS = 'ON_TIME'), NULLIF(COUNT(PAYMENT_ID), 0))
      WITH SYNONYMS = ('collection rate', 'collection effectiveness')
      COMMENT = 'Share of payments made on time. Proxy for collection effectiveness',
    pay.late_rate AS DIV0(COUNT_IF(PAYMENT_STATUS = 'LATE'), NULLIF(COUNT(PAYMENT_ID), 0))
      COMMENT = 'Share of payments marked late',
    pay.late_amount_usd AS SUM(IFF(PAYMENT_STATUS = 'LATE', TOTAL_PAID_USD, 0))
      COMMENT = 'Amount paid late in USD',
    pay.late_amount_share AS DIV0(SUM(IFF(PAYMENT_STATUS = 'LATE', TOTAL_PAID_USD, 0)), NULLIF(SUM(TOTAL_PAID_USD), 0))
      COMMENT = 'Share of the amount paid that was paid late',
    pay.avg_days_late_when_late AS AVG(IFF(DAYS_LATE > 0, DAYS_LATE, NULL))
      WITH SYNONYMS = ('DPD')
      COMMENT = 'Average days late, counting only late payments',
    pay.max_days_late AS MAX(DAYS_LATE)
      COMMENT = 'Longest delay in days',
    pay.severely_late_payments AS COUNT_IF(DAYS_LATE > 90)
      COMMENT = 'Payments more than 90 days late',
    pay.borrowers_paying AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers that made a payment',
    pay.collected_total_usd_prior_month AS LAG(collected_total_usd, 1) OVER (PARTITION BY EXCLUDING pay.payment_month ORDER BY pay.payment_month)
      COMMENT = 'Total paid one month earlier. Request payment_month as a dimension. Use it for month over month change.',
    pay.collected_total_usd_prior_year AS LAG(collected_total_usd, 12) OVER (PARTITION BY EXCLUDING pay.payment_month ORDER BY pay.payment_month)
      COMMENT = 'Total paid twelve months earlier. Request payment_month as a dimension. Use it for year over year change.',
    pay.late_rate_prior_month AS LAG(late_rate, 1) OVER (PARTITION BY EXCLUDING pay.payment_month ORDER BY pay.payment_month)
      COMMENT = 'Late payment rate one month earlier. Request payment_month as a dimension. Use it for month over month change.',
    pay.late_rate_prior_year AS LAG(late_rate, 12) OVER (PARTITION BY EXCLUDING pay.payment_month ORDER BY pay.payment_month)
      COMMENT = 'Late payment rate twelve months earlier. Request payment_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Loan repayment behaviour: principal and interest paid, on-time and late payments, delinquency buckets and days late, by month, product category and geography. Source: FCT_LOAN_PAYMENTS. PAYMENT_STATUS is LATE or ON_TIME; days late can be negative when a payment arrives early.'
  AI_VERIFIED_QUERIES (
    lnd_rep_buckets AS (
      QUESTION 'How many payments fall in each delinquency bucket?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT CASE WHEN p.days_late <= 0 THEN ''On time'' WHEN p.days_late <= 30 THEN ''1 to 30 days late'' WHEN p.days_late <= 60 THEN ''31 to 60 days late'' WHEN p.days_late <= 90 THEN ''61 to 90 days late'' ELSE ''Over 90 days late'' END AS bucket, COUNT(p.payment_id) AS payments, SUM(p.total_paid_usd) AS paid_usd FROM pay AS p GROUP BY 1 ORDER BY 1'
    ),
    lnd_rep_late_month AS (
      QUESTION 'What is the late payment rate by month?'
      SQL 'SELECT p.payment_month, COUNT_IF(p.payment_status = ''LATE'') / NULLIF(COUNT(p.payment_id), 0) AS late_rate FROM pay AS p GROUP BY p.payment_month ORDER BY p.payment_month'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_LND_ASSET_QUALITY
  TABLES (
    rc AS PROD_ACME.GOLD.MART_RISK_COMPLIANCE
      WITH SYNONYMS = ('asset quality', 'npl')
      COMMENT = 'Risk and compliance position per month, country and branch'
  )
  DIMENSIONS (
    rc.origination_month AS RISK_MONTH
      WITH SYNONYMS = ('vintage', 'month')
      COMMENT = 'Origination month of the loans (vintage). For the AML and KYC measures of the same mart the month is the event month',
    rc.origination_year AS YEAR(RISK_MONTH)
      COMMENT = 'Origination year of the loans',
    rc.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    rc.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier'
  )
  METRICS (
    rc.loans_originated_total AS SUM(LOANS_ORIGINATED)
      COMMENT = 'Loans originated',
    rc.outstanding_total_usd AS SUM(LOANS_OUTSTANDING_USD)
      WITH SYNONYMS = ('loan book')
      COMMENT = 'Outstanding balance in USD',
    rc.npl_outstanding_total_usd AS SUM(NPL_OUTSTANDING_USD)
      COMMENT = 'Outstanding balance of non-performing loans in USD',
    rc.npl_loans_total AS SUM(NPL_COUNT)
      COMMENT = 'Non-performing loans',
    rc.npl_ratio_weighted AS DIV0(SUM(NPL_OUTSTANDING_USD), NULLIF(SUM(LOANS_OUTSTANDING_USD), 0))
      WITH SYNONYMS = ('NPL ratio', 'non performing ratio', 'bad loans')
      COMMENT = 'Non-performing balance divided by outstanding balance. Weighted by balance, never an average of monthly ratios',
    rc.npl_count_rate AS DIV0(SUM(NPL_COUNT), NULLIF(SUM(LOANS_ORIGINATED), 0))
      COMMENT = 'Non-performing loans divided by loans originated',
    rc.avg_loan_size_usd AS DIV0(SUM(LOANS_OUTSTANDING_USD), NULLIF(SUM(LOANS_ORIGINATED), 0))
      COMMENT = 'Average outstanding balance per originated loan in USD',
    rc.npl_ratio_weighted_prior_month AS LAG(npl_ratio_weighted, 1) OVER (PARTITION BY EXCLUDING rc.origination_month ORDER BY rc.origination_month)
      COMMENT = 'Npl ratio one month earlier. Request origination_month as a dimension. Use it for month over month change.',
    rc.npl_ratio_weighted_prior_year AS LAG(npl_ratio_weighted, 12) OVER (PARTITION BY EXCLUDING rc.origination_month ORDER BY rc.origination_month)
      COMMENT = 'Npl ratio twelve months earlier. Request origination_month as a dimension. Use it for year over year change.',
    rc.npl_ratio_trailing_3m_avg AS AVG(npl_ratio_weighted) OVER (PARTITION BY EXCLUDING rc.origination_month ORDER BY rc.origination_month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
      COMMENT = 'Average NPL ratio over the current and two previous vintages. Request origination_month as a dimension'
  )
  COMMENT = 'Loan asset quality per origination month, country and branch: originations, outstanding, non-performing exposure and NPL ratio recomputed from USD balances. Source: MART_RISK_COMPLIANCE. For loans, the month is the ORIGINATION month, so the ratio by month is a vintage view.'
  AI_VERIFIED_QUERIES (
    lnd_aq_country AS (
      QUESTION 'What is the NPL ratio by country?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT r.country_code, SUM(r.npl_outstanding_usd) / NULLIF(SUM(r.loans_outstanding_usd), 0) AS npl_ratio FROM rc AS r GROUP BY r.country_code ORDER BY npl_ratio DESC'
    ),
    lnd_aq_vintage AS (
      QUESTION 'How does the NPL ratio change by origination month?'
      SQL 'SELECT r.risk_month, SUM(r.npl_outstanding_usd) / NULLIF(SUM(r.loans_outstanding_usd), 0) AS npl_ratio FROM rc AS r GROUP BY r.risk_month ORDER BY r.risk_month'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_LND_PRODUCT_PROFITABILITY
  TABLES (
    pay AS PROD_ACME.GOLD.FCT_LOAN_PAYMENTS
      PRIMARY KEY (PAYMENT_ID)
      WITH SYNONYMS = ('payments')
      COMMENT = 'One row per loan installment payment',
    product AS PROD_ACME.GOLD.DIM_PRODUCT
      PRIMARY KEY (PRODUCT_ID)
      WITH SYNONYMS = ('products')
      COMMENT = 'Product dimension with loan take-up'
  )
  RELATIONSHIPS (
    pay_to_product AS pay(PRODUCT_ID) REFERENCES product
  )
  DIMENSIONS (
    product.product_name AS PRODUCT_NAME
      WITH SYNONYMS = ('product')
      COMMENT = 'Loan product name',
    product.product_family AS PRODUCT_FAMILY
      COMMENT = 'Product family',
    product.product_category AS PRODUCT_CATEGORY
      COMMENT = 'Product category',
    pay.payment_month AS PAYMENT_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Payment month',
    pay.segment AS SEGMENT
      COMMENT = 'Customer segment',
    pay.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    pay.region AS REGION
      COMMENT = 'Region'
  )
  METRICS (
    pay.interest_received_usd AS SUM(INTEREST_PAID_USD)
      WITH SYNONYMS = ('interest income')
      COMMENT = 'Interest received in USD',
    pay.principal_received_usd AS SUM(PRINCIPAL_PAID_USD)
      COMMENT = 'Principal received in USD',
    pay.interest_share_of_payments AS DIV0(SUM(INTEREST_PAID_USD), NULLIF(SUM(TOTAL_PAID_USD), 0))
      COMMENT = 'Interest as a share of total paid',
    pay.avg_interest_per_payment_usd AS DIV0(SUM(INTEREST_PAID_USD), NULLIF(COUNT(PAYMENT_ID), 0))
      COMMENT = 'Average interest per payment in USD',
    pay.late_rate AS DIV0(COUNT_IF(PAYMENT_STATUS = 'LATE'), NULLIF(COUNT(PAYMENT_ID), 0))
      COMMENT = 'Share of payments marked late',
    pay.payments_total AS COUNT(PAYMENT_ID)
      COMMENT = 'Number of payments',
    product.total_loans AS SUM(LOANS_COUNT)
      COMMENT = 'Loans granted on the product',
    product.loans_balance_usd AS SUM(LOANS_OUTSTANDING_USD)
      COMMENT = 'Outstanding balance on the product in USD'
  )
  COMMENT = 'Loan product performance: interest and principal received, interest share, late rate and product take-up per loan product, segment and geography. Sources: FCT_LOAN_PAYMENTS joined to DIM_PRODUCT.'
  AI_VERIFIED_QUERIES (
    lnd_prof_product AS (
      QUESTION 'Which loan products generate the most interest?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT p.product_name, SUM(y.interest_paid_usd) AS interest_usd, COUNT_IF(y.payment_status = ''LATE'') / NULLIF(COUNT(y.payment_id), 0) AS late_rate FROM pay AS y JOIN product AS p ON y.product_id = p.product_id GROUP BY p.product_name ORDER BY interest_usd DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_LND_CUSTOMER_EXPOSURE
  TABLES (
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers', 'borrowers')
      COMMENT = 'One row per customer with loan and deposit holdings',
    feat AS PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('features')
      COMMENT = 'One row per customer with payment behaviour features'
  )
  RELATIONSHIPS (
    feat_to_cust AS feat(CUSTOMER_ID) REFERENCES cust
  )
  DIMENSIONS (
    cust.customer_id AS CUSTOMER_ID
      COMMENT = 'Customer identifier',
    cust.display_name AS DISPLAY_NAME
      COMMENT = 'Customer name. Masked unless the role holds unmasked PII access',
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band',
    cust.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    cust.region AS REGION
      COMMENT = 'Region',
    cust.branch_name AS BRANCH_NAME
      COMMENT = 'Home branch',
    cust.has_npl AS LOANS_NON_PERFORMING > 0
      COMMENT = 'True when the customer has at least one non-performing loan'
  )
  METRICS (
    cust.borrowers AS COUNT_IF(LOANS_COUNT > 0)
      COMMENT = 'Customers with at least one loan',
    cust.outstanding_usd AS SUM(LOANS_OUTSTANDING_USD)
      COMMENT = 'Outstanding loan balance in USD',
    cust.priority_exposure_usd AS SUM(IFF(LOANS_NON_PERFORMING > 0, LOANS_OUTSTANDING_USD, 0))
      WITH SYNONYMS = ('collections priority', 'chase first')
      COMMENT = 'Outstanding balance of customers with a non-performing loan. The balance to chase first',
    cust.npl_loans AS SUM(LOANS_NON_PERFORMING)
      COMMENT = 'Non-performing loans',
    cust.deposits_total_usd AS SUM(DEPOSITS_USD)
      COMMENT = 'Deposits held by the customers in USD',
    cust.net_exposure_usd AS SUM(LOANS_OUTSTANDING_USD) - SUM(DEPOSITS_USD)
      COMMENT = 'Outstanding loans minus deposits in USD',
    feat.late_payments_history AS SUM(LATE_PAYMENTS)
      COMMENT = 'Late payments in the customer payment history',
    feat.payments_history AS SUM(LOAN_PAYMENTS_COUNT)
      COMMENT = 'Loan payments in the customer payment history',
    feat.late_payment_rate AS DIV0(SUM(LATE_PAYMENTS), NULLIF(SUM(LOAN_PAYMENTS_COUNT), 0))
      COMMENT = 'Late payments divided by payments',
    feat.avg_days_late_history AS AVG(AVG_DAYS_LATE)
      COMMENT = 'Average of the per customer average days late'
  )
  COMMENT = 'Borrower exposure and collections priority: outstanding loans, non-performing loans, deposits held and late payment history per customer. Sources: DIM_CUSTOMER and FEAT_CUSTOMER_FEATURES, joined on CUSTOMER_ID. Listing individual customers needs a role that can read them; others only get aggregates.'
  AI_VERIFIED_QUERIES (
    lnd_exp_chase AS (
      QUESTION 'Which customers should collections chase first?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.customer_id, c.display_name, SUM(c.loans_outstanding_usd) AS outstanding_usd FROM cust AS c WHERE c.loans_non_performing > 0 GROUP BY c.customer_id, c.display_name ORDER BY outstanding_usd DESC LIMIT 20'
    )
  );

/*-----------------------------------------------------------------------------
  5. Cards: spend, disputes, merchants, portfolio, country trends
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CRD_SPEND
  TABLES (
    card AS PROD_ACME.GOLD.FCT_CARD_TRANSACTIONS
      PRIMARY KEY (CARD_TXN_ID)
      WITH SYNONYMS = ('card transactions', 'card payments')
      COMMENT = 'One row per card transaction'
  )
  DIMENSIONS (
    card.card_type AS CARD_TYPE
      COMMENT = 'Card type',
    card.network AS NETWORK
      COMMENT = 'Card network',
    card.merchant_category AS MERCHANT_CATEGORY
      COMMENT = 'Merchant category',
    card.txn_status AS TXN_STATUS
      COMMENT = 'Authorization outcome: APPROVED, DECLINED or REVERSED',
    card.currency AS CURRENCY
      COMMENT = 'Original transaction currency',
    card.segment AS SEGMENT
      COMMENT = 'Customer segment',
    card.txn_date AS TXN_DATE
      COMMENT = 'Transaction date',
    card.txn_month AS TXN_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Transaction month',
    card.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    card.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    card.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    card.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    card.transactions_total AS COUNT(CARD_TXN_ID)
      COMMENT = 'Card transactions, including declined',
    card.approved_transactions AS COUNT_IF(TXN_STATUS = 'APPROVED')
      COMMENT = 'Approved card transactions',
    card.declined_transactions AS COUNT_IF(TXN_STATUS = 'DECLINED')
      COMMENT = 'Declined card transactions',
    card.approved_spend_usd AS SUM(IFF(TXN_STATUS = 'APPROVED', AMOUNT_USD, 0))
      WITH SYNONYMS = ('card spend', 'spend')
      COMMENT = 'Approved card spend in USD',
    card.approval_rate AS DIV0(COUNT_IF(TXN_STATUS = 'APPROVED'), NULLIF(COUNT(CARD_TXN_ID), 0))
      COMMENT = 'Share of card transactions approved',
    card.decline_rate AS DIV0(COUNT_IF(TXN_STATUS = 'DECLINED'), NULLIF(COUNT(CARD_TXN_ID), 0))
      COMMENT = 'Share of card transactions declined',
    card.avg_ticket_usd AS DIV0(SUM(IFF(TXN_STATUS = 'APPROVED', AMOUNT_USD, 0)), NULLIF(COUNT_IF(TXN_STATUS = 'APPROVED'), 0))
      COMMENT = 'Average approved ticket in USD',
    card.active_cards AS COUNT(DISTINCT CARD_ID)
      COMMENT = 'Distinct cards used',
    card.active_cardholders AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers that used a card',
    card.spend_per_card_usd AS DIV0(SUM(IFF(TXN_STATUS = 'APPROVED', AMOUNT_USD, 0)), NULLIF(COUNT(DISTINCT CARD_ID), 0))
      COMMENT = 'Approved spend per active card in USD',
    card.approved_spend_usd_prior_month AS LAG(approved_spend_usd, 1) OVER (PARTITION BY EXCLUDING card.txn_month ORDER BY card.txn_month)
      COMMENT = 'Approved spend one month earlier. Request txn_month as a dimension. Use it for month over month change.',
    card.approved_spend_usd_prior_year AS LAG(approved_spend_usd, 12) OVER (PARTITION BY EXCLUDING card.txn_month ORDER BY card.txn_month)
      COMMENT = 'Approved spend twelve months earlier. Request txn_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Card spend in USD by card type, network, merchant category, status, country and month: approved spend, approval rate and ticket size. Source: FCT_CARD_TRANSACTIONS.'
  AI_VERIFIED_QUERIES (
    crd_spend_network AS (
      QUESTION 'How much did cardholders spend by card network and type?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.network, c.card_type, SUM(IFF(c.txn_status = ''APPROVED'', c.amount_usd, 0)) AS spend_usd FROM card AS c GROUP BY c.network, c.card_type ORDER BY spend_usd DESC'
    ),
    crd_spend_approval AS (
      QUESTION 'What is the card approval rate by country?'
      SQL 'SELECT c.country_code, COUNT_IF(c.txn_status = ''APPROVED'') / NULLIF(COUNT(c.card_txn_id), 0) AS approval_rate FROM card AS c GROUP BY c.country_code ORDER BY approval_rate'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CRD_DISPUTES
  TABLES (
    card AS PROD_ACME.GOLD.FCT_CARD_TRANSACTIONS
      PRIMARY KEY (CARD_TXN_ID)
      WITH SYNONYMS = ('card transactions')
      COMMENT = 'One row per card transaction with dispute outcome'
  )
  DIMENSIONS (
    card.dispute_reason AS DISPUTE_REASON
      COMMENT = 'Dispute reason: FRAUD, NOT_RECEIVED, DUPLICATE, WRONG_AMOUNT or OTHER',
    card.dispute_status AS DISPUTE_STATUS
      COMMENT = 'Dispute outcome',
    card.card_type AS CARD_TYPE
      COMMENT = 'Card type',
    card.network AS NETWORK
      COMMENT = 'Card network',
    card.merchant_category AS MERCHANT_CATEGORY
      COMMENT = 'Merchant category',
    card.txn_month AS TXN_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Transaction month',
    card.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    card.region AS REGION
      COMMENT = 'Region'
  )
  METRICS (
    card.transactions_total AS COUNT(CARD_TXN_ID)
      COMMENT = 'Card transactions',
    card.disputes_total AS COUNT_IF(IS_DISPUTED)
      WITH SYNONYMS = ('chargebacks')
      COMMENT = 'Disputed transactions',
    card.dispute_rate AS DIV0(COUNT_IF(IS_DISPUTED), NULLIF(COUNT(CARD_TXN_ID), 0))
      COMMENT = 'Share of card transactions disputed',
    card.disputed_amount_usd AS SUM(IFF(IS_DISPUTED, AMOUNT_USD, 0))
      COMMENT = 'Disputed amount in USD',
    card.open_disputes AS COUNT_IF(IS_DISPUTED AND DISPUTE_STATUS = 'OPEN')
      COMMENT = 'Disputes still open',
    card.rejected_disputes AS COUNT_IF(IS_DISPUTED AND DISPUTE_STATUS = 'REJECTED')
      COMMENT = 'Disputes rejected',
    card.avg_resolution_days AS AVG(DISPUTE_RESOLUTION_DAYS)
      COMMENT = 'Average days to resolve a dispute',
    card.disputes_over_30_days AS COUNT_IF(DISPUTE_RESOLUTION_DAYS > 30)
      COMMENT = 'Disputes that took more than 30 days to resolve',
    card.dispute_rate_prior_month AS LAG(dispute_rate, 1) OVER (PARTITION BY EXCLUDING card.txn_month ORDER BY card.txn_month)
      COMMENT = 'Dispute rate one month earlier. Request txn_month as a dimension. Use it for month over month change.',
    card.dispute_rate_prior_year AS LAG(dispute_rate, 12) OVER (PARTITION BY EXCLUDING card.txn_month ORDER BY card.txn_month)
      COMMENT = 'Dispute rate twelve months earlier. Request txn_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Card disputes: dispute rate, disputed value, reasons, outcomes and resolution time by card type, network, merchant category, country and month. Source: FCT_CARD_TRANSACTIONS. DISPUTE_STATUS is OPEN, RESOLVED_CUSTOMER, RESOLVED_MERCHANT or REJECTED.'
  AI_VERIFIED_QUERIES (
    crd_disp_reason AS (
      QUESTION 'What are the main dispute reasons and how long do they take to resolve?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.dispute_reason, COUNT_IF(c.is_disputed) AS disputes, AVG(c.dispute_resolution_days) AS avg_days FROM card AS c WHERE c.is_disputed GROUP BY c.dispute_reason ORDER BY disputes DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CRD_MERCHANT
  TABLES (
    card AS PROD_ACME.GOLD.FCT_CARD_TRANSACTIONS
      PRIMARY KEY (CARD_TXN_ID)
      WITH SYNONYMS = ('card transactions')
      COMMENT = 'One row per card transaction'
  )
  DIMENSIONS (
    card.merchant_name AS MERCHANT_NAME
      WITH SYNONYMS = ('merchant', 'vendor')
      COMMENT = 'Merchant name',
    card.merchant_category AS MERCHANT_CATEGORY
      COMMENT = 'Merchant category',
    card.mcc AS MCC
      COMMENT = 'Merchant category code',
    card.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    card.txn_month AS TXN_MONTH
      COMMENT = 'Transaction month'
  )
  METRICS (
    card.merchant_spend_usd AS SUM(IFF(TXN_STATUS = 'APPROVED', AMOUNT_USD, 0))
      COMMENT = 'Approved spend in USD',
    card.approved_tickets AS COUNT_IF(TXN_STATUS = 'APPROVED')
      COMMENT = 'Approved transactions',
    card.avg_ticket_usd AS DIV0(SUM(IFF(TXN_STATUS = 'APPROVED', AMOUNT_USD, 0)), NULLIF(COUNT_IF(TXN_STATUS = 'APPROVED'), 0))
      COMMENT = 'Average approved ticket in USD',
    card.distinct_customers AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers that spent',
    card.dispute_rate AS DIV0(COUNT_IF(IS_DISPUTED), NULLIF(COUNT(CARD_TXN_ID), 0))
      COMMENT = 'Share of transactions disputed',
    card.spend_share AS merchant_spend_usd / NULLIF(SUM(merchant_spend_usd) OVER (PARTITION BY EXCLUDING card.merchant_name), 0)
      WITH SYNONYMS = ('merchant concentration')
      COMMENT = 'Share of spend by merchant, within the other requested dimensions. Request merchant_name as a dimension. Shows merchant concentration',
    card.category_spend_share AS merchant_spend_usd / NULLIF(SUM(merchant_spend_usd) OVER (PARTITION BY EXCLUDING card.merchant_category), 0)
      COMMENT = 'Share of spend by merchant category, within the other requested dimensions. Request merchant_category as a dimension'
  )
  COMMENT = 'Merchant and MCC analysis of card spend: spend, tickets, customers, share of spend and dispute rate per merchant, category and country. Source: FCT_CARD_TRANSACTIONS.'
  AI_VERIFIED_QUERIES (
    crd_merch_top AS (
      QUESTION 'Who are the top 10 merchants by card spend and what share of spend do they hold?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.merchant_name, SUM(IFF(c.txn_status = ''APPROVED'', c.amount_usd, 0)) AS spend_usd FROM card AS c GROUP BY c.merchant_name ORDER BY spend_usd DESC LIMIT 10'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CRD_PORTFOLIO
  TABLES (
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers', 'cardholders')
      COMMENT = 'One row per customer with cards held',
    feat AS PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('features')
      COMMENT = 'One row per customer with 90 day card activity'
  )
  RELATIONSHIPS (
    feat_to_cust AS feat(CUSTOMER_ID) REFERENCES cust
  )
  DIMENSIONS (
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type',
    cust.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band',
    cust.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    cust.region AS REGION
      COMMENT = 'Region',
    cust.branch_name AS BRANCH_NAME
      COMMENT = 'Home branch',
    cust.card_holder_status AS IFF(CARDS_COUNT > 0, 'Cardholder', 'No card')
      COMMENT = 'Whether the customer holds a card'
  )
  METRICS (
    cust.customers_total AS COUNT(CUSTOMER_ID)
      COMMENT = 'Number of customers',
    cust.cardholders AS COUNT_IF(CARDS_COUNT > 0)
      COMMENT = 'Customers with at least one card',
    cust.card_penetration AS DIV0(COUNT_IF(CARDS_COUNT > 0), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Share of customers with a card',
    cust.cards_total AS SUM(CARDS_COUNT)
      COMMENT = 'Cards issued',
    cust.cards_per_cardholder AS DIV0(SUM(CARDS_COUNT), NULLIF(COUNT_IF(CARDS_COUNT > 0), 0))
      COMMENT = 'Cards per cardholder',
    feat.card_spend_90d_total_usd AS SUM(CARD_SPEND_90D_USD)
      COMMENT = 'Card spend in the last 90 days in USD',
    feat.card_txns_90d_total AS SUM(CARD_TX_COUNT_90D)
      COMMENT = 'Card transactions in the last 90 days',
    feat.disputes_90d_total AS SUM(DISPUTES_90D)
      COMMENT = 'Card disputes in the last 90 days',
    feat.avg_card_spend_90d_usd AS AVG(CARD_SPEND_90D_USD)
      COMMENT = 'Average card spend per customer in the last 90 days in USD'
  )
  COMMENT = 'Card portfolio and cardholder behaviour: card penetration, cards per holder and 90 day card activity by segment, credit band and geography. Sources: DIM_CUSTOMER and FEAT_CUSTOMER_FEATURES, joined on CUSTOMER_ID.'
  AI_VERIFIED_QUERIES (
    crd_port_pen AS (
      QUESTION 'What is the card penetration by segment and country?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.country_code, c.segment, COUNT_IF(c.cards_count > 0) / NULLIF(COUNT(c.customer_id), 0) AS penetration FROM cust AS c GROUP BY c.country_code, c.segment'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_CRD_COUNTRY_TRENDS
  TABLES (
    k AS PROD_ACME.GOLD.MART_DAILY_KPIS
      WITH SYNONYMS = ('daily kpis')
      COMMENT = 'Daily KPIs per country and branch'
  )
  DIMENSIONS (
    k.kpi_date AS KPI_DATE
      COMMENT = 'Date',
    k.kpi_month AS KPI_MONTH
      WITH SYNONYMS = ('period')
      COMMENT = 'Month',
    k.kpi_year AS YEAR(KPI_DATE)
      COMMENT = 'Year',
    k.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country')
      COMMENT = 'Country code',
    k.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier'
  )
  METRICS (
    k.card_spend_usd_total AS SUM(CARD_SPEND_USD)
      WITH SYNONYMS = ('card spend')
      COMMENT = 'Approved card spend in USD',
    k.card_transactions_total AS SUM(CARD_TRANSACTIONS_COUNT)
      COMMENT = 'Card transactions',
    k.disputes_total AS SUM(DISPUTES_COUNT)
      COMMENT = 'Disputed card transactions',
    k.dispute_rate AS DIV0(SUM(DISPUTES_COUNT), NULLIF(SUM(CARD_TRANSACTIONS_COUNT), 0))
      COMMENT = 'Disputes divided by card transactions',
    k.avg_ticket_usd AS DIV0(SUM(CARD_SPEND_USD), NULLIF(SUM(CARD_TRANSACTIONS_COUNT), 0))
      COMMENT = 'Card spend per card transaction in USD',
    k.card_share_of_volume AS DIV0(SUM(CARD_SPEND_USD), NULLIF(SUM(TRANSACTION_VOLUME_USD), 0))
      COMMENT = 'Card spend as a share of account transaction volume',
    k.country_spend_share AS card_spend_usd_total / NULLIF(SUM(card_spend_usd_total) OVER (PARTITION BY EXCLUDING k.country_code), 0)
      COMMENT = 'Share of card spend by country, within the other requested dimensions. Request country_code as a dimension',
    k.card_spend_usd_total_prior_month AS LAG(card_spend_usd_total, 1) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month)
      COMMENT = 'Card spend one month earlier. Request kpi_month as a dimension. Use it for month over month change.',
    k.card_spend_usd_total_prior_year AS LAG(card_spend_usd_total, 12) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month)
      COMMENT = 'Card spend twelve months earlier. Request kpi_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Card activity trends by country and month: spend, transactions, disputes, ticket size and share of total spend, with month over month and year over year. Source: MART_DAILY_KPIS.'
  AI_VERIFIED_QUERIES (
    crd_trend_country AS (
      QUESTION 'How did card spend evolve by country each month?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT k.kpi_month, k.country_code, SUM(k.card_spend_usd) AS spend_usd FROM k AS k GROUP BY k.kpi_month, k.country_code ORDER BY k.kpi_month'
    )
  );

/*-----------------------------------------------------------------------------
  6. Sales: pipeline, rep performance, lead funnel, product wins, branch sales
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SLS_PIPELINE
  TABLES (
    sp AS PROD_ACME.GOLD.MART_SALES_PIPELINE
      WITH SYNONYMS = ('pipeline', 'sales')
      COMMENT = 'Pipeline per close month, product family, lead source and branch'
  )
  DIMENSIONS (
    sp.close_month AS CLOSE_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Expected or actual close month',
    sp.close_year AS YEAR(CLOSE_MONTH)
      COMMENT = 'Close year',
    sp.product_family AS PRODUCT_FAMILY
      COMMENT = 'Product family',
    sp.lead_source AS LEAD_SOURCE
      COMMENT = 'Lead source: BRANCH, WEB, REFERRAL or CALL_CENTER',
    sp.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    sp.region AS REGION
      COMMENT = 'Region',
    sp.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier'
  )
  METRICS (
    sp.opportunities_total AS SUM(OPPORTUNITIES_COUNT)
      COMMENT = 'Opportunities',
    sp.pipeline_usd AS SUM(PIPELINE_AMOUNT_USD)
      COMMENT = 'Total pipeline amount in USD',
    sp.weighted_pipeline_total_usd AS SUM(WEIGHTED_PIPELINE_USD)
      WITH SYNONYMS = ('forecast')
      COMMENT = 'Probability weighted pipeline in USD',
    sp.open_pipeline_total_usd AS SUM(OPEN_PIPELINE_USD)
      COMMENT = 'Open pipeline in USD',
    sp.won_total AS SUM(WON_COUNT)
      COMMENT = 'Opportunities won',
    sp.lost_total AS SUM(LOST_COUNT)
      COMMENT = 'Opportunities lost',
    sp.won_amount_total_usd AS SUM(WON_AMOUNT_USD)
      WITH SYNONYMS = ('bookings', 'closed won')
      COMMENT = 'Signed amount of won opportunities in USD',
    sp.win_rate_weighted AS DIV0(SUM(WON_COUNT), NULLIF(SUM(WON_COUNT) + SUM(LOST_COUNT), 0))
      WITH SYNONYMS = ('win rate', 'conversion rate')
      COMMENT = 'Wins divided by closed opportunities',
    sp.avg_won_deal_usd AS DIV0(SUM(WON_AMOUNT_USD), NULLIF(SUM(WON_COUNT), 0))
      COMMENT = 'Average signed amount per won opportunity in USD',
    sp.open_share_of_pipeline AS DIV0(SUM(OPEN_PIPELINE_USD), NULLIF(SUM(PIPELINE_AMOUNT_USD), 0))
      COMMENT = 'Share of pipeline still open',
    sp.family_open_pipeline_share AS open_pipeline_total_usd / NULLIF(SUM(open_pipeline_total_usd) OVER (PARTITION BY EXCLUDING sp.product_family), 0)
      COMMENT = 'Share of open pipeline by product family, within the other requested dimensions. Request product_family as a dimension',
    sp.won_amount_total_usd_prior_month AS LAG(won_amount_total_usd, 1) OVER (PARTITION BY EXCLUDING sp.close_month ORDER BY sp.close_month)
      COMMENT = 'Won amount one month earlier. Request close_month as a dimension. Use it for month over month change.',
    sp.won_amount_total_usd_prior_year AS LAG(won_amount_total_usd, 12) OVER (PARTITION BY EXCLUDING sp.close_month ORDER BY sp.close_month)
      COMMENT = 'Won amount twelve months earlier. Request close_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Sales pipeline by close month, product family, lead source and geography: pipeline, weighted pipeline, wins, losses, win rate and deal size. Source: MART_SALES_PIPELINE.'
  AI_VERIFIED_QUERIES (
    sls_pipe_family AS (
      QUESTION 'What is the open pipeline and win rate by product family?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT s.product_family, SUM(s.open_pipeline_usd) AS open_pipeline_usd, SUM(s.won_count) / NULLIF(SUM(s.won_count) + SUM(s.lost_count), 0) AS win_rate FROM sp AS s GROUP BY s.product_family ORDER BY open_pipeline_usd DESC'
    ),
    sls_pipe_month AS (
      QUESTION 'How much did we win each month?'
      SQL 'SELECT s.close_month, SUM(s.won_amount_usd) AS won_usd FROM sp AS s GROUP BY s.close_month ORDER BY s.close_month'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SLS_REP_PERFORMANCE
  TABLES (
    emp AS PROD_ACME.GOLD.DIM_EMPLOYEE
      PRIMARY KEY (EMPLOYEE_ID)
      WITH SYNONYMS = ('reps', 'sales officers', 'employees')
      COMMENT = 'One row per employee with pipeline and target attainment'
  )
  DIMENSIONS (
    emp.full_name AS FULL_NAME
      WITH SYNONYMS = ('rep', 'officer')
      COMMENT = 'Employee name. Partially masked for roles without full PII access',
    emp.role_title AS ROLE_TITLE
      COMMENT = 'Job title',
    emp.department AS DEPARTMENT
      COMMENT = 'Department',
    emp.manager_name AS MANAGER_NAME
      COMMENT = 'Manager name',
    emp.attainment_band AS CASE WHEN TARGET_AMOUNT_USD IS NULL OR TARGET_AMOUNT_USD = 0 THEN 'No target' WHEN TARGET_ATTAINMENT > 1.1 THEN 'Above target (over 110%)' WHEN TARGET_ATTAINMENT >= 0.9 THEN 'Within target (90% to 110%)' ELSE 'Below target (under 90%)' END
      COMMENT = 'Target attainment band',
    emp.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    emp.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    emp.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    emp.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    emp.employees_total AS COUNT(EMPLOYEE_ID)
      COMMENT = 'Number of employees',
    emp.reps_with_target AS COUNT_IF(TARGET_AMOUNT_USD > 0)
      COMMENT = 'Employees with a sales target',
    emp.won_total_usd AS SUM(WON_AMOUNT_USD)
      COMMENT = 'Won amount in USD',
    emp.target_total_usd AS SUM(TARGET_AMOUNT_USD)
      COMMENT = 'Sales target in USD',
    emp.target_attainment_weighted AS DIV0(SUM(WON_AMOUNT_USD), NULLIF(SUM(TARGET_AMOUNT_USD), 0))
      WITH SYNONYMS = ('attainment', 'quota attainment')
      COMMENT = 'Won amount divided by target',
    emp.reps_above_target AS COUNT_IF(TARGET_AMOUNT_USD > 0 AND TARGET_ATTAINMENT > 1.1)
      COMMENT = 'Reps above 110 percent of target',
    emp.reps_below_target AS COUNT_IF(TARGET_AMOUNT_USD > 0 AND TARGET_ATTAINMENT < 0.9)
      COMMENT = 'Reps below 90 percent of target',
    emp.won_deals AS SUM(WON_COUNT)
      COMMENT = 'Won opportunities',
    emp.lost_deals AS SUM(LOST_COUNT)
      COMMENT = 'Lost opportunities',
    emp.win_rate_weighted AS DIV0(SUM(WON_COUNT), NULLIF(SUM(WON_COUNT) + SUM(LOST_COUNT), 0))
      COMMENT = 'Wins divided by closed opportunities',
    emp.open_pipeline_total_usd AS SUM(OPEN_PIPELINE_USD)
      COMMENT = 'Open pipeline in USD',
    emp.opportunities_total AS SUM(OPPORTUNITIES_COUNT)
      COMMENT = 'Opportunities owned',
    emp.won_per_rep_usd AS DIV0(SUM(WON_AMOUNT_USD), NULLIF(COUNT_IF(TARGET_AMOUNT_USD > 0), 0))
      COMMENT = 'Won amount per rep with a target in USD'
  )
  COMMENT = 'Sales rep performance against target: won amount, target, attainment bands, win rate and open pipeline per employee, manager and branch. Source: DIM_EMPLOYEE. Only sales roles carry pipeline and targets; filter ROLE_TITLE = Sales Officer for rep rankings. Names and emails are masked for roles without full PII access.'
  AI_VERIFIED_QUERIES (
    sls_rep_attain AS (
      QUESTION 'Which sales officers are furthest below target?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT e.full_name, e.branch_name, SUM(e.won_amount_usd) AS won_usd, SUM(e.target_amount_usd) AS target_usd, SUM(e.won_amount_usd) / NULLIF(SUM(e.target_amount_usd), 0) AS attainment FROM emp AS e WHERE e.target_amount_usd > 0 GROUP BY e.full_name, e.branch_name ORDER BY attainment LIMIT 10'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SLS_LEAD_FUNNEL
  TABLES (
    opp AS PROD_ACME.GOLD.FCT_OPPORTUNITIES
      PRIMARY KEY (OPPORTUNITY_ID)
      WITH SYNONYMS = ('opportunities', 'deals')
      COMMENT = 'One row per sales opportunity'
  )
  DIMENSIONS (
    opp.lead_source AS LEAD_SOURCE
      COMMENT = 'Lead source',
    opp.stage AS STAGE
      COMMENT = 'Pipeline stage',
    opp.product_family AS PRODUCT_FAMILY
      COMMENT = 'Product family',
    opp.product_name AS PRODUCT_NAME
      COMMENT = 'Product name',
    opp.created_month AS DATE_TRUNC('month', CREATED_DATE)::DATE
      COMMENT = 'Month the opportunity was created',
    opp.close_month AS CLOSE_MONTH
      COMMENT = 'Close month',
    opp.owner_name AS OWNER_NAME
      COMMENT = 'Opportunity owner. Partially masked for roles without full PII access',
    opp.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    opp.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    opp.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    opp.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    opp.opportunities_total AS COUNT(OPPORTUNITY_ID)
      COMMENT = 'Opportunities',
    opp.distinct_leads AS COUNT(DISTINCT LEAD_ID)
      COMMENT = 'Distinct leads',
    opp.won_deals AS COUNT_IF(IS_WON)
      COMMENT = 'Won opportunities',
    opp.lost_deals AS COUNT_IF(IS_LOST)
      COMMENT = 'Lost opportunities',
    opp.open_deals AS COUNT_IF(IS_OPEN)
      COMMENT = 'Open opportunities',
    opp.win_rate AS DIV0(COUNT_IF(IS_WON), NULLIF(COUNT_IF(IS_WON) + COUNT_IF(IS_LOST), 0))
      COMMENT = 'Wins divided by closed opportunities',
    opp.lead_to_win_rate AS DIV0(COUNT_IF(IS_WON), NULLIF(COUNT(DISTINCT LEAD_ID), 0))
      COMMENT = 'Won opportunities divided by distinct leads',
    opp.amount_usd_total AS SUM(AMOUNT_USD)
      COMMENT = 'Opportunity amount in USD',
    opp.weighted_amount_total_usd AS SUM(WEIGHTED_AMOUNT_USD)
      COMMENT = 'Probability weighted amount in USD',
    opp.avg_sales_cycle_days AS AVG(IFF(IS_WON, DATEDIFF('day', CREATED_DATE, CLOSE_DATE), NULL))
      WITH SYNONYMS = ('sales cycle', 'time to close')
      COMMENT = 'Average days from creation to close for won opportunities',
    opp.avg_probability AS AVG(PROBABILITY)
      COMMENT = 'Average win probability'
  )
  COMMENT = 'Lead to opportunity to win funnel: leads, opportunities by stage, wins, losses, conversion and sales cycle by lead source, product, month and geography. Source: FCT_OPPORTUNITIES. Stages: PROSPECTING, QUALIFICATION, PROPOSAL, NEGOTIATION, CLOSED_WON and CLOSED_LOST.'
  AI_VERIFIED_QUERIES (
    sls_funnel_source AS (
      QUESTION 'Which lead sources convert best into won deals?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT o.lead_source, COUNT(DISTINCT o.lead_id) AS leads, COUNT_IF(o.is_won) AS won, COUNT_IF(o.is_won) / NULLIF(COUNT(DISTINCT o.lead_id), 0) AS lead_to_win FROM opp AS o GROUP BY o.lead_source ORDER BY lead_to_win DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SLS_PRODUCT_WINS
  TABLES (
    opp AS PROD_ACME.GOLD.FCT_OPPORTUNITIES
      PRIMARY KEY (OPPORTUNITY_ID)
      WITH SYNONYMS = ('opportunities', 'contracts')
      COMMENT = 'One row per sales opportunity, with the signed contract when won'
  )
  DIMENSIONS (
    opp.product_family AS PRODUCT_FAMILY
      COMMENT = 'Product family',
    opp.product_name AS PRODUCT_NAME
      WITH SYNONYMS = ('product')
      COMMENT = 'Product name',
    opp.signed_month AS DATE_TRUNC('month', SIGNED_DATE)::DATE
      COMMENT = 'Month the contract was signed',
    opp.lead_source AS LEAD_SOURCE
      COMMENT = 'Lead source',
    opp.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    opp.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    opp.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    opp.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    opp.signed_total_usd AS SUM(IFF(IS_WON, SIGNED_AMOUNT_USD, 0))
      WITH SYNONYMS = ('bookings', 'closed won amount')
      COMMENT = 'Signed amount of won opportunities in USD',
    opp.contracts_signed AS COUNT(DISTINCT CONTRACT_ID)
      COMMENT = 'Distinct contracts signed',
    opp.won_deals AS COUNT_IF(IS_WON)
      COMMENT = 'Won opportunities',
    opp.avg_signed_deal_usd AS DIV0(SUM(IFF(IS_WON, SIGNED_AMOUNT_USD, 0)), NULLIF(COUNT_IF(IS_WON), 0))
      COMMENT = 'Average signed amount per won opportunity in USD',
    opp.win_rate AS DIV0(COUNT_IF(IS_WON), NULLIF(COUNT_IF(IS_WON) + COUNT_IF(IS_LOST), 0))
      COMMENT = 'Wins divided by closed opportunities',
    opp.signed_share AS signed_total_usd / NULLIF(SUM(signed_total_usd) OVER (PARTITION BY EXCLUDING opp.product_name), 0)
      COMMENT = 'Share of signed amount by product, within the other requested dimensions. Request product_name as a dimension',
    opp.signed_total_usd_prior_month AS LAG(signed_total_usd, 1) OVER (PARTITION BY EXCLUDING opp.signed_month ORDER BY opp.signed_month)
      COMMENT = 'Signed amount one month earlier. Request signed_month as a dimension. Use it for month over month change.',
    opp.signed_total_usd_prior_year AS LAG(signed_total_usd, 12) OVER (PARTITION BY EXCLUDING opp.signed_month ORDER BY opp.signed_month)
      COMMENT = 'Signed amount twelve months earlier. Request signed_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Won business by product: signed amount, contracts, average deal and share of signed amount by product family, name, signing month and geography. Source: FCT_OPPORTUNITIES (won opportunities carry the signed contract).'
  AI_VERIFIED_QUERIES (
    sls_wins_product AS (
      QUESTION 'Which products have the most signed business?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT o.product_name, SUM(IFF(o.is_won, o.signed_amount_usd, 0)) AS signed_usd, COUNT_IF(o.is_won) AS won_deals FROM opp AS o GROUP BY o.product_name ORDER BY signed_usd DESC LIMIT 10'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SLS_BRANCH_SALES
  TABLES (
    opp AS PROD_ACME.GOLD.FCT_OPPORTUNITIES
      PRIMARY KEY (OPPORTUNITY_ID)
      WITH SYNONYMS = ('opportunities')
      COMMENT = 'One row per sales opportunity',
    branch AS PROD_ACME.GOLD.DIM_BRANCH
      PRIMARY KEY (BRANCH_ID)
      WITH SYNONYMS = ('branches')
      COMMENT = 'Branch dimension with customer and staff counts'
  )
  RELATIONSHIPS (
    opp_to_branch AS opp(BRANCH_ID) REFERENCES branch
  )
  DIMENSIONS (
    branch.branch_name AS BRANCH_NAME
      COMMENT = 'Branch name',
    branch.city AS CITY
      COMMENT = 'City',
    branch.country_name AS COUNTRY_NAME
      COMMENT = 'Country name',
    branch.region AS REGION
      COMMENT = 'Region',
    opp.close_month AS CLOSE_MONTH
      COMMENT = 'Close month',
    opp.product_family AS PRODUCT_FAMILY
      COMMENT = 'Product family'
  )
  METRICS (
    opp.opportunities_total AS COUNT(OPPORTUNITY_ID)
      COMMENT = 'Opportunities',
    opp.won_deals AS COUNT_IF(IS_WON)
      COMMENT = 'Won opportunities',
    opp.won_amount_usd AS SUM(IFF(IS_WON, SIGNED_AMOUNT_USD, 0))
      COMMENT = 'Signed amount in USD',
    opp.open_pipeline_usd AS SUM(IFF(IS_OPEN, AMOUNT_USD, 0))
      COMMENT = 'Open pipeline in USD',
    opp.win_rate AS DIV0(COUNT_IF(IS_WON), NULLIF(COUNT_IF(IS_WON) + COUNT_IF(IS_LOST), 0))
      COMMENT = 'Wins divided by closed opportunities',
    branch.sales_officers_total AS SUM(SALES_OFFICERS)
      COMMENT = 'Sales officers',
    branch.customers_total AS SUM(CUSTOMERS_COUNT)
      COMMENT = 'Customers',
    branch.employees_total AS SUM(EMPLOYEES_COUNT)
      COMMENT = 'Employees'
  )
  COMMENT = 'Branch sales comparison: pipeline, wins and win rate next to branch size, staff and customers. Sources: FCT_OPPORTUNITIES joined to DIM_BRANCH.'
  AI_VERIFIED_QUERIES (
    sls_branch_rank AS (
      QUESTION 'Which branches won the most business?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT b.branch_name, b.country_name, SUM(IFF(o.is_won, o.signed_amount_usd, 0)) AS won_usd FROM opp AS o JOIN branch AS b ON o.branch_id = b.branch_id GROUP BY b.branch_name, b.country_name ORDER BY won_usd DESC LIMIT 10'
    )
  );

/*-----------------------------------------------------------------------------
  7. Marketing: campaign ROI, funnel, channel mix, attribution, segment response
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_MKT_CAMPAIGN_ROI
  TABLES (
    roi AS PROD_ACME.GOLD.MART_MARKETING_ROI
      WITH SYNONYMS = ('campaigns', 'marketing')
      COMMENT = 'Funnel and revenue per campaign, country and branch'
  )
  DIMENSIONS (
    roi.campaign_id AS CAMPAIGN_ID
      COMMENT = 'Campaign identifier',
    roi.campaign_name AS CAMPAIGN_NAME
      WITH SYNONYMS = ('campaign')
      COMMENT = 'Campaign name',
    roi.campaign_channel AS CAMPAIGN_CHANNEL
      WITH SYNONYMS = ('channel')
      COMMENT = 'Campaign channel',
    roi.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    roi.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    roi.start_month AS DATE_TRUNC('month', START_DATE)::DATE
      COMMENT = 'Month the campaign started',
    roi.start_year AS YEAR(START_DATE)
      COMMENT = 'Year the campaign started'
  )
  METRICS (
    roi.campaigns_total AS COUNT(DISTINCT CAMPAIGN_ID)
      COMMENT = 'Distinct campaigns',
    roi.impressions_total AS SUM(IMPRESSIONS)
      COMMENT = 'Impressions',
    roi.clicks_total AS SUM(CLICKS)
      COMMENT = 'Clicks',
    roi.conversions_total AS SUM(CONVERSIONS)
      COMMENT = 'Conversions',
    roi.customers_reached_total AS SUM(CUSTOMERS_REACHED)
      COMMENT = 'Customers reached, summed across rows. A customer reached in two countries counts twice',
    roi.campaign_revenue_usd AS SUM(REVENUE_USD)
      COMMENT = 'Revenue attributed to the campaign in USD',
    roi.ctr_weighted AS DIV0(SUM(CLICKS), NULLIF(SUM(IMPRESSIONS), 0))
      WITH SYNONYMS = ('CTR')
      COMMENT = 'Clicks divided by impressions',
    roi.conversion_rate_weighted AS DIV0(SUM(CONVERSIONS), NULLIF(SUM(CLICKS), 0))
      COMMENT = 'Conversions divided by clicks',
    roi.revenue_per_conversion_usd AS DIV0(SUM(REVENUE_USD), NULLIF(SUM(CONVERSIONS), 0))
      COMMENT = 'Revenue per conversion in USD',
    roi.campaign_budget_usd AS AVG(BUDGET_USD)
      COMMENT = 'Campaign budget in USD. Correct only when grouped by campaign_id, because the budget repeats on each row of the campaign',
    roi.campaign_roi AS DIV0(SUM(REVENUE_USD) - AVG(BUDGET_USD), NULLIF(AVG(BUDGET_USD), 0))
      WITH SYNONYMS = ('ROI', 'return on marketing')
      COMMENT = 'Return on investment: revenue less budget over budget. Correct only when grouped by campaign_id'
  )
  COMMENT = 'Campaign funnel and ROI per campaign, channel and country: impressions, clicks, conversions, revenue, CTR and conversion rate. Source: MART_MARKETING_ROI, which has no CUSTOMER_ID. Campaign budget is per campaign and repeats on every country and branch row of the mart, so budget and ROI are only correct when grouped by campaign_id.'
  AI_VERIFIED_QUERIES (
    mkt_roi_campaign AS (
      QUESTION 'Which campaigns have the best return on investment?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT r.campaign_name, SUM(r.revenue_usd) AS revenue_usd, AVG(r.budget_usd) AS budget_usd, (SUM(r.revenue_usd) - AVG(r.budget_usd)) / NULLIF(AVG(r.budget_usd), 0) AS roi FROM roi AS r GROUP BY r.campaign_id, r.campaign_name ORDER BY roi DESC LIMIT 10'
    ),
    mkt_roi_channel_funnel AS (
      QUESTION 'What are the click through and conversion rates by channel?'
      SQL 'SELECT r.campaign_channel, SUM(r.clicks) / NULLIF(SUM(r.impressions), 0) AS ctr, SUM(r.conversions) / NULLIF(SUM(r.clicks), 0) AS conversion_rate FROM roi AS r GROUP BY r.campaign_channel'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_MKT_FUNNEL
  TABLES (
    ev AS PROD_ACME.GOLD.FCT_CAMPAIGN_EVENTS
      PRIMARY KEY (EVENT_ID)
      WITH SYNONYMS = ('campaign events', 'marketing events')
      COMMENT = 'One row per campaign event'
  )
  DIMENSIONS (
    ev.campaign_name AS CAMPAIGN_NAME
      WITH SYNONYMS = ('campaign')
      COMMENT = 'Campaign name',
    ev.campaign_channel AS CAMPAIGN_CHANNEL
      COMMENT = 'Campaign channel',
    ev.event_type AS EVENT_TYPE
      COMMENT = 'Event type',
    ev.event_month AS EVENT_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Month of the event',
    ev.event_date AS EVENT_DATE
      COMMENT = 'Date of the event',
    ev.channel AS CHANNEL
      COMMENT = 'Channel where the event happened',
    ev.segment AS SEGMENT
      COMMENT = 'Customer segment',
    ev.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    ev.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    ev.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    ev.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    ev.events_total AS COUNT(EVENT_ID)
      COMMENT = 'Campaign events',
    ev.impressions_total AS COUNT_IF(IS_IMPRESSION)
      COMMENT = 'Impressions',
    ev.clicks_total AS COUNT_IF(IS_CLICK)
      COMMENT = 'Clicks',
    ev.conversions_total AS COUNT_IF(IS_CONVERSION)
      COMMENT = 'Conversions',
    ev.click_through_rate AS DIV0(COUNT_IF(IS_CLICK), NULLIF(COUNT_IF(IS_IMPRESSION), 0))
      WITH SYNONYMS = ('CTR')
      COMMENT = 'Clicks divided by impressions',
    ev.click_to_conversion_rate AS DIV0(COUNT_IF(IS_CONVERSION), NULLIF(COUNT_IF(IS_CLICK), 0))
      COMMENT = 'Conversions divided by clicks',
    ev.impression_to_conversion_rate AS DIV0(COUNT_IF(IS_CONVERSION), NULLIF(COUNT_IF(IS_IMPRESSION), 0))
      COMMENT = 'Conversions divided by impressions',
    ev.event_revenue_usd AS SUM(REVENUE_USD)
      COMMENT = 'Revenue in USD',
    ev.revenue_per_conversion_usd AS DIV0(SUM(REVENUE_USD), NULLIF(COUNT_IF(IS_CONVERSION), 0))
      COMMENT = 'Revenue per conversion in USD',
    ev.customers_reached AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers reached',
    ev.conversions_total_prior_month AS LAG(conversions_total, 1) OVER (PARTITION BY EXCLUDING ev.event_month ORDER BY ev.event_month)
      COMMENT = 'Conversions one month earlier. Request event_month as a dimension. Use it for month over month change.',
    ev.conversions_total_prior_year AS LAG(conversions_total, 12) OVER (PARTITION BY EXCLUDING ev.event_month ORDER BY ev.event_month)
      COMMENT = 'Conversions twelve months earlier. Request event_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Marketing funnel at event level: impressions, clicks, conversions, revenue and reach by campaign, channel, segment, country and month. Source: FCT_CAMPAIGN_EVENTS.'
  AI_VERIFIED_QUERIES (
    mkt_funnel_campaign AS (
      QUESTION 'What is the funnel for each campaign?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT e.campaign_name, COUNT_IF(e.is_impression) AS impressions, COUNT_IF(e.is_click) AS clicks, COUNT_IF(e.is_conversion) AS conversions FROM ev AS e GROUP BY e.campaign_name ORDER BY conversions DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_MKT_CHANNEL_MIX
  TABLES (
    ev AS PROD_ACME.GOLD.FCT_CAMPAIGN_EVENTS
      PRIMARY KEY (EVENT_ID)
      WITH SYNONYMS = ('campaign events')
      COMMENT = 'One row per campaign event'
  )
  DIMENSIONS (
    ev.campaign_channel AS CAMPAIGN_CHANNEL
      COMMENT = 'Campaign channel',
    ev.channel AS CHANNEL
      COMMENT = 'Channel where the event happened',
    ev.event_month AS EVENT_MONTH
      COMMENT = 'Month of the event',
    ev.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    ev.region AS REGION
      COMMENT = 'Region'
  )
  METRICS (
    ev.conversions_total AS COUNT_IF(IS_CONVERSION)
      COMMENT = 'Conversions',
    ev.clicks_total AS COUNT_IF(IS_CLICK)
      COMMENT = 'Clicks',
    ev.impressions_total AS COUNT_IF(IS_IMPRESSION)
      COMMENT = 'Impressions',
    ev.channel_revenue_usd AS SUM(REVENUE_USD)
      COMMENT = 'Revenue in USD',
    ev.conversion_rate_by_click AS DIV0(COUNT_IF(IS_CONVERSION), NULLIF(COUNT_IF(IS_CLICK), 0))
      COMMENT = 'Conversions divided by clicks',
    ev.revenue_per_conversion_usd AS DIV0(SUM(REVENUE_USD), NULLIF(COUNT_IF(IS_CONVERSION), 0))
      COMMENT = 'Revenue per conversion in USD',
    ev.conversion_share AS conversions_total / NULLIF(SUM(conversions_total) OVER (PARTITION BY EXCLUDING ev.campaign_channel), 0)
      COMMENT = 'Share of conversions by campaign channel, within the other requested dimensions. Request campaign_channel as a dimension',
    ev.revenue_share AS channel_revenue_usd / NULLIF(SUM(channel_revenue_usd) OVER (PARTITION BY EXCLUDING ev.campaign_channel), 0)
      COMMENT = 'Share of revenue by campaign channel, within the other requested dimensions. Request campaign_channel as a dimension'
  )
  COMMENT = 'Channel mix and efficiency: share of conversions and revenue by campaign channel, with conversion rate and revenue per conversion by region and month. Source: FCT_CAMPAIGN_EVENTS.'
  AI_VERIFIED_QUERIES (
    mkt_mix_channel AS (
      QUESTION 'What share of conversions and revenue comes from each campaign channel?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT e.campaign_channel, COUNT_IF(e.is_conversion) AS conversions, SUM(e.revenue_usd) AS revenue_usd FROM ev AS e GROUP BY e.campaign_channel ORDER BY revenue_usd DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_MKT_LEAD_ATTRIBUTION
  TABLES (
    opp AS PROD_ACME.GOLD.FCT_OPPORTUNITIES
      PRIMARY KEY (OPPORTUNITY_ID)
      WITH SYNONYMS = ('opportunities')
      COMMENT = 'One row per sales opportunity with the originating campaign'
  )
  DIMENSIONS (
    opp.campaign_id AS CAMPAIGN_ID
      COMMENT = 'Originating campaign identifier',
    opp.lead_source AS LEAD_SOURCE
      COMMENT = 'Lead source',
    opp.product_family AS PRODUCT_FAMILY
      COMMENT = 'Product family',
    opp.stage AS STAGE
      COMMENT = 'Pipeline stage',
    opp.created_month AS DATE_TRUNC('month', CREATED_DATE)::DATE
      COMMENT = 'Month the opportunity was created',
    opp.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    opp.region AS REGION
      COMMENT = 'Region'
  )
  METRICS (
    opp.opportunities_total AS COUNT(OPPORTUNITY_ID)
      COMMENT = 'Opportunities',
    opp.distinct_leads AS COUNT(DISTINCT LEAD_ID)
      COMMENT = 'Distinct leads',
    opp.won_deals AS COUNT_IF(IS_WON)
      COMMENT = 'Won opportunities',
    opp.win_rate AS DIV0(COUNT_IF(IS_WON), NULLIF(COUNT_IF(IS_WON) + COUNT_IF(IS_LOST), 0))
      COMMENT = 'Wins divided by closed opportunities',
    opp.signed_total_usd AS SUM(IFF(IS_WON, SIGNED_AMOUNT_USD, 0))
      COMMENT = 'Signed amount in USD',
    opp.open_pipeline_usd AS SUM(IFF(IS_OPEN, AMOUNT_USD, 0))
      COMMENT = 'Open pipeline in USD',
    opp.pipeline_per_lead_usd AS DIV0(SUM(AMOUNT_USD), NULLIF(COUNT(DISTINCT LEAD_ID), 0))
      COMMENT = 'Pipeline amount per lead in USD'
  )
  COMMENT = 'Campaign to sales attribution: opportunities, wins and signed amount by campaign id, lead source and product family. Source: FCT_OPPORTUNITIES. The campaign name is not carried here; use campaign_id.'
  AI_VERIFIED_QUERIES (
    mkt_attr_campaign AS (
      QUESTION 'Which campaigns produced the most signed business?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT o.campaign_id, SUM(IFF(o.is_won, o.signed_amount_usd, 0)) AS signed_usd, COUNT_IF(o.is_won) AS won_deals FROM opp AS o WHERE o.campaign_id IS NOT NULL GROUP BY o.campaign_id ORDER BY signed_usd DESC LIMIT 10'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_MKT_SEGMENT_RESPONSE
  TABLES (
    ev AS PROD_ACME.GOLD.FCT_CAMPAIGN_EVENTS
      PRIMARY KEY (EVENT_ID)
      WITH SYNONYMS = ('campaign events')
      COMMENT = 'One row per campaign event',
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers')
      COMMENT = 'Customer dimension, used only for segmentation'
  )
  RELATIONSHIPS (
    ev_to_cust AS ev(CUSTOMER_ID) REFERENCES cust
  )
  DIMENSIONS (
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type',
    cust.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band',
    cust.age_band AS CASE WHEN AGE_YEARS < 25 THEN 'Under 25' WHEN AGE_YEARS < 35 THEN '25 to 34' WHEN AGE_YEARS < 50 THEN '35 to 49' WHEN AGE_YEARS < 65 THEN '50 to 64' ELSE '65 or more' END
      COMMENT = 'Age band',
    ev.campaign_channel AS CAMPAIGN_CHANNEL
      COMMENT = 'Campaign channel',
    ev.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    ev.event_month AS EVENT_MONTH
      COMMENT = 'Month of the event'
  )
  METRICS (
    ev.impressions_total AS COUNT_IF(IS_IMPRESSION)
      COMMENT = 'Impressions',
    ev.clicks_total AS COUNT_IF(IS_CLICK)
      COMMENT = 'Clicks',
    ev.conversions_total AS COUNT_IF(IS_CONVERSION)
      COMMENT = 'Conversions',
    ev.click_through_rate AS DIV0(COUNT_IF(IS_CLICK), NULLIF(COUNT_IF(IS_IMPRESSION), 0))
      COMMENT = 'Clicks divided by impressions',
    ev.conversion_rate_by_click AS DIV0(COUNT_IF(IS_CONVERSION), NULLIF(COUNT_IF(IS_CLICK), 0))
      COMMENT = 'Conversions divided by clicks',
    ev.response_revenue_usd AS SUM(REVENUE_USD)
      COMMENT = 'Revenue in USD',
    ev.customers_reached AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers reached'
  )
  COMMENT = 'Campaign response by customer segment, credit band and age band: clicks, conversions and revenue. Sources: FCT_CAMPAIGN_EVENTS joined to DIM_CUSTOMER on CUSTOMER_ID. No customer identifier is exposed, and the join policy and aggregation policy still apply.'
  AI_VERIFIED_QUERIES (
    mkt_seg_resp AS (
      QUESTION 'Which customer segments respond best to campaigns?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.segment, COUNT_IF(e.is_conversion) AS conversions, COUNT_IF(e.is_conversion) / NULLIF(COUNT_IF(e.is_click), 0) AS conversion_rate, SUM(e.revenue_usd) AS revenue_usd FROM ev AS e JOIN cust AS c ON e.customer_id = c.customer_id GROUP BY c.segment ORDER BY revenue_usd DESC'
    )
  );

/*-----------------------------------------------------------------------------
  8. Risk and compliance: AML alerts, compliance mart, credit risk, high risk customers, alert operations
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_RSK_AML_ALERTS
  TABLES (
    al AS PROD_ACME.GOLD.FCT_AML_ALERTS
      PRIMARY KEY (ALERT_ID)
      WITH SYNONYMS = ('aml alerts', 'alerts', 'suspicious activity')
      COMMENT = 'One row per AML alert with its triggering transaction'
  )
  DIMENSIONS (
    al.rule_code AS RULE_CODE
      WITH SYNONYMS = ('rule', 'scenario')
      COMMENT = 'Rule that raised the alert: STRUCTURING, HIGH_VALUE, RAPID_MOVEMENT, GEO_RISK or SANCTIONS_SCREEN',
    al.alert_status AS ALERT_STATUS
      COMMENT = 'Alert status',
    al.score_band AS CASE WHEN SCORE >= 80 THEN 'High (80 or more)' WHEN SCORE >= 60 THEN 'Medium (60 to 79)' ELSE 'Low (under 60)' END
      COMMENT = 'Alert score band',
    al.transaction_channel AS TRANSACTION_CHANNEL
      COMMENT = 'Channel of the triggering transaction',
    al.transaction_category AS TRANSACTION_CATEGORY
      COMMENT = 'Category of the triggering transaction',
    al.created_date AS CREATED_DATE
      COMMENT = 'Alert creation date',
    al.created_month AS CREATED_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Alert creation month',
    al.segment AS SEGMENT
      COMMENT = 'Customer segment',
    al.credit_band AS CREDIT_BAND
      COMMENT = 'Customer credit band',
    al.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    al.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    al.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    al.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    al.alerts_total AS COUNT(ALERT_ID)
      COMMENT = 'Number of alerts',
    al.open_alerts AS COUNT_IF(IS_OPEN)
      WITH SYNONYMS = ('backlog')
      COMMENT = 'Alerts open or under review',
    al.sar_filed_total AS COUNT_IF(IS_SAR_FILED)
      WITH SYNONYMS = ('SAR')
      COMMENT = 'Alerts that ended in a SAR filing',
    al.sar_rate AS DIV0(COUNT_IF(IS_SAR_FILED), NULLIF(COUNT(ALERT_ID), 0))
      COMMENT = 'Share of alerts that ended in a SAR filing',
    al.open_rate AS DIV0(COUNT_IF(IS_OPEN), NULLIF(COUNT(ALERT_ID), 0))
      COMMENT = 'Share of alerts still open',
    al.false_positive_rate AS DIV0(COUNT_IF(ALERT_STATUS = 'CLOSED_FALSE_POSITIVE'), NULLIF(COUNT_IF(NOT IS_OPEN), 0))
      COMMENT = 'False positives as a share of closed alerts',
    al.avg_alert_score AS AVG(SCORE)
      COMMENT = 'Average alert score',
    al.triggering_volume_usd AS SUM(TRANSACTION_AMOUNT_USD)
      COMMENT = 'Value of the triggering transactions in USD',
    al.avg_triggering_amount_usd AS AVG(TRANSACTION_AMOUNT_USD)
      COMMENT = 'Average triggering transaction in USD',
    al.alerts_without_transaction AS COUNT_IF(NOT HAS_TRANSACTION)
      COMMENT = 'Alerts with no triggering transaction',
    al.customers_alerted AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers with an alert',
    al.alerts_total_prior_month AS LAG(alerts_total, 1) OVER (PARTITION BY EXCLUDING al.created_month ORDER BY al.created_month)
      COMMENT = 'Alerts one month earlier. Request created_month as a dimension. Use it for month over month change.',
    al.alerts_total_prior_year AS LAG(alerts_total, 12) OVER (PARTITION BY EXCLUDING al.created_month ORDER BY al.created_month)
      COMMENT = 'Alerts twelve months earlier. Request created_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'AML alerts by rule, status, score band, channel and geography: alert volumes, open alerts, SAR filings, false positives and triggering volume. Source: FCT_AML_ALERTS. Statuses: OPEN, UNDER_REVIEW, CLOSED_FALSE_POSITIVE and SAR_FILED. Scores range from 40 to 100.'
  AI_VERIFIED_QUERIES (
    rsk_aml_rule AS (
      QUESTION 'How many alerts, open alerts and SAR filings does each rule produce?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT a.rule_code, COUNT(a.alert_id) AS alerts, COUNT_IF(a.is_open) AS open_alerts, COUNT_IF(a.is_sar_filed) AS sar_filed FROM al AS a GROUP BY a.rule_code ORDER BY alerts DESC'
    ),
    rsk_aml_fp AS (
      QUESTION 'Which rules have the highest false positive rate?'
      SQL 'SELECT a.rule_code, COUNT_IF(a.alert_status = ''CLOSED_FALSE_POSITIVE'') / NULLIF(COUNT_IF(NOT a.is_open), 0) AS false_positive_rate FROM al AS a GROUP BY a.rule_code ORDER BY false_positive_rate DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_RSK_COMPLIANCE_MART
  TABLES (
    rc AS PROD_ACME.GOLD.MART_RISK_COMPLIANCE
      WITH SYNONYMS = ('compliance', 'risk')
      COMMENT = 'Risk and compliance counts per month, country and branch'
  )
  DIMENSIONS (
    rc.risk_month AS RISK_MONTH
      WITH SYNONYMS = ('month', 'period')
      COMMENT = 'Month of the event',
    rc.risk_year AS YEAR(RISK_MONTH)
      COMMENT = 'Year of the event',
    rc.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    rc.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier'
  )
  METRICS (
    rc.aml_alerts_total AS SUM(AML_ALERTS)
      COMMENT = 'AML alerts',
    rc.aml_open_total AS SUM(AML_ALERTS_OPEN)
      COMMENT = 'AML alerts still open',
    rc.sar_filed_total AS SUM(SAR_FILED)
      COMMENT = 'SAR filings',
    rc.avg_alert_score_overall AS AVG(AVG_ALERT_SCORE)
      COMMENT = 'Average of the monthly average alert score',
    rc.complaints_total AS SUM(COMPLAINTS)
      COMMENT = 'Complaints',
    rc.complaints_escalated_total AS SUM(COMPLAINTS_ESCALATED)
      COMMENT = 'Escalated complaints',
    rc.escalation_rate AS DIV0(SUM(COMPLAINTS_ESCALATED), NULLIF(SUM(COMPLAINTS), 0))
      COMMENT = 'Share of complaints escalated',
    rc.avg_complaint_resolution_days AS AVG(AVG_RESOLUTION_DAYS)
      COMMENT = 'Average of the monthly average complaint resolution days',
    rc.kyc_reviews_total AS SUM(KYC_REVIEWS)
      COMMENT = 'KYC reviews',
    rc.kyc_high_risk_total AS SUM(KYC_HIGH_RISK)
      COMMENT = 'KYC reviews rated high risk',
    rc.kyc_not_passed_total AS SUM(KYC_NOT_PASSED)
      COMMENT = 'KYC reviews not passed',
    rc.kyc_high_risk_rate AS DIV0(SUM(KYC_HIGH_RISK), NULLIF(SUM(KYC_REVIEWS), 0))
      COMMENT = 'Share of KYC reviews rated high risk',
    rc.kyc_fail_rate AS DIV0(SUM(KYC_NOT_PASSED), NULLIF(SUM(KYC_REVIEWS), 0))
      COMMENT = 'Share of KYC reviews not passed',
    rc.aml_alerts_total_prior_month AS LAG(aml_alerts_total, 1) OVER (PARTITION BY EXCLUDING rc.risk_month ORDER BY rc.risk_month)
      COMMENT = 'Aml alerts one month earlier. Request risk_month as a dimension. Use it for month over month change.',
    rc.aml_alerts_total_prior_year AS LAG(aml_alerts_total, 12) OVER (PARTITION BY EXCLUDING rc.risk_month ORDER BY rc.risk_month)
      COMMENT = 'Aml alerts twelve months earlier. Request risk_month as a dimension. Use it for year over year change.',
    rc.complaints_total_prior_month AS LAG(complaints_total, 1) OVER (PARTITION BY EXCLUDING rc.risk_month ORDER BY rc.risk_month)
      COMMENT = 'Complaints one month earlier. Request risk_month as a dimension. Use it for month over month change.',
    rc.complaints_total_prior_year AS LAG(complaints_total, 12) OVER (PARTITION BY EXCLUDING rc.risk_month ORDER BY rc.risk_month)
      COMMENT = 'Complaints twelve months earlier. Request risk_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Monthly risk and compliance position per country and branch: AML alerts, SAR filings, complaints, escalations, KYC reviews and failures, with month over month and year over year. Source: MART_RISK_COMPLIANCE. Loan measures of this mart are in SV_LND_ASSET_QUALITY.'
  AI_VERIFIED_QUERIES (
    rsk_comp_country AS (
      QUESTION 'Which countries have the highest KYC failure and complaint escalation rates?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT r.country_code, SUM(r.kyc_not_passed) / NULLIF(SUM(r.kyc_reviews), 0) AS kyc_fail_rate, SUM(r.complaints_escalated) / NULLIF(SUM(r.complaints), 0) AS escalation_rate FROM rc AS r GROUP BY r.country_code ORDER BY kyc_fail_rate DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_RSK_CREDIT_RISK
  TABLES (
    feat AS PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('credit risk', 'customers')
      COMMENT = 'One row per customer with credit and payment behaviour features'
  )
  DIMENSIONS (
    feat.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band: POOR, FAIR, GOOD, VERY_GOOD or EXCELLENT',
    feat.segment AS SEGMENT
      COMMENT = 'Customer segment',
    feat.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type',
    feat.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    feat.region AS REGION
      COMMENT = 'Region',
    feat.branch_id AS BRANCH_ID
      COMMENT = 'Home branch identifier',
    feat.income_band AS CASE WHEN ANNUAL_INCOME IS NULL THEN 'Unknown' WHEN ANNUAL_INCOME < 15000 THEN 'Under 15k' WHEN ANNUAL_INCOME < 40000 THEN '15k to 40k' WHEN ANNUAL_INCOME < 100000 THEN '40k to 100k' ELSE '100k or more' END
      COMMENT = 'Annual income band'
  )
  METRICS (
    feat.customers_total AS COUNT(CUSTOMER_ID)
      COMMENT = 'Number of customers',
    feat.borrowers AS COUNT_IF(LOANS_COUNT > 0)
      COMMENT = 'Customers with a loan',
    feat.defaulted_customers AS COUNT_IF(LABEL_DEFAULTED)
      COMMENT = 'Customers with a non-performing loan',
    feat.default_rate AS DIV0(COUNT_IF(LABEL_DEFAULTED), NULLIF(COUNT_IF(LOANS_COUNT > 0), 0))
      WITH SYNONYMS = ('NPL borrower rate')
      COMMENT = 'Defaulted customers divided by borrowers',
    feat.outstanding_total_usd AS SUM(LOANS_OUTSTANDING_USD)
      COMMENT = 'Outstanding loan balance in USD',
    feat.defaulted_exposure_usd AS SUM(IFF(LABEL_DEFAULTED, LOANS_OUTSTANDING_USD, 0))
      COMMENT = 'Outstanding balance of defaulted customers in USD',
    feat.defaulted_exposure_ratio AS DIV0(SUM(IFF(LABEL_DEFAULTED, LOANS_OUTSTANDING_USD, 0)), NULLIF(SUM(LOANS_OUTSTANDING_USD), 0))
      COMMENT = 'Share of the loan book held by defaulted customers',
    feat.avg_credit_score_overall AS AVG(CREDIT_SCORE)
      COMMENT = 'Average credit score',
    feat.avg_days_late_overall AS AVG(AVG_DAYS_LATE)
      COMMENT = 'Average of the per customer average days late',
    feat.late_payment_rate AS DIV0(SUM(LATE_PAYMENTS), NULLIF(SUM(LOAN_PAYMENTS_COUNT), 0))
      COMMENT = 'Late payments divided by loan payments',
    feat.avg_income AS AVG(ANNUAL_INCOME)
      COMMENT = 'Average annual income'
  )
  COMMENT = 'Credit risk by credit band, segment and geography using the default label of the feature table: default rate, exposure of defaulted customers, payment lateness and credit score. Source: FEAT_CUSTOMER_FEATURES. A customer is labelled defaulted when at least one of their loans is non-performing.'
  AI_VERIFIED_QUERIES (
    rsk_credit_band AS (
      QUESTION 'What is the default rate by credit band?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT f.credit_band, COUNT_IF(f.label_defaulted) / NULLIF(COUNT_IF(f.loans_count > 0), 0) AS default_rate, SUM(f.loans_outstanding_usd) AS outstanding_usd FROM feat AS f GROUP BY f.credit_band'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_RSK_HIGH_RISK_CUSTOMERS
  TABLES (
    al AS PROD_ACME.GOLD.FCT_AML_ALERTS
      PRIMARY KEY (ALERT_ID)
      WITH SYNONYMS = ('alerts')
      COMMENT = 'One row per AML alert',
    cust AS PROD_ACME.GOLD.DIM_CUSTOMER
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers')
      COMMENT = 'One row per customer'
  )
  RELATIONSHIPS (
    alert_to_cust AS al(CUSTOMER_ID) REFERENCES cust
  )
  DIMENSIONS (
    cust.customer_id AS CUSTOMER_ID
      COMMENT = 'Customer identifier',
    cust.display_name AS DISPLAY_NAME
      COMMENT = 'Customer name. Masked unless the role holds unmasked PII access',
    cust.segment AS SEGMENT
      COMMENT = 'Customer segment',
    cust.credit_band AS CREDIT_BAND
      COMMENT = 'Credit band',
    cust.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    cust.branch_name AS BRANCH_NAME
      COMMENT = 'Home branch',
    al.rule_code AS RULE_CODE
      COMMENT = 'Rule that raised the alert',
    al.alert_status AS ALERT_STATUS
      COMMENT = 'Alert status',
    al.created_month AS CREATED_MONTH
      COMMENT = 'Alert creation month',
    al.score_band AS CASE WHEN SCORE >= 80 THEN 'High (80 or more)' WHEN SCORE >= 60 THEN 'Medium (60 to 79)' ELSE 'Low (under 60)' END
      COMMENT = 'Alert score band'
  )
  METRICS (
    al.alerts_total AS COUNT(ALERT_ID)
      COMMENT = 'Number of alerts',
    al.open_alerts AS COUNT_IF(IS_OPEN)
      COMMENT = 'Alerts open or under review',
    al.sar_filed_total AS COUNT_IF(IS_SAR_FILED)
      COMMENT = 'SAR filings',
    al.max_alert_score AS MAX(SCORE)
      COMMENT = 'Highest alert score',
    al.triggering_volume_usd AS SUM(TRANSACTION_AMOUNT_USD)
      COMMENT = 'Value of the triggering transactions in USD',
    cust.customers_total AS COUNT(CUSTOMER_ID)
      COMMENT = 'Number of customers',
    cust.deposits_total_usd AS SUM(DEPOSITS_USD)
      COMMENT = 'Deposits of the customers in USD',
    cust.outstanding_total_usd AS SUM(LOANS_OUTSTANDING_USD)
      COMMENT = 'Outstanding loans of the customers in USD'
  )
  COMMENT = 'Customers behind AML alerts: alert counts, SAR filings and triggering value next to the customer profile. Sources: FCT_AML_ALERTS joined to DIM_CUSTOMER on CUSTOMER_ID. Customer names are visible only to roles holding unmasked PII access, and customer level lists are blocked for roles under the aggregation policy.'
  AI_VERIFIED_QUERIES (
    rsk_hr_named AS (
      QUESTION 'Which customers have the most open AML alerts?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT c.customer_id, c.display_name, COUNT_IF(a.is_open) AS open_alerts, MAX(a.score) AS max_score FROM al AS a JOIN cust AS c ON a.customer_id = c.customer_id GROUP BY c.customer_id, c.display_name ORDER BY open_alerts DESC, max_score DESC LIMIT 20'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_RSK_ALERT_OPERATIONS
  TABLES (
    al AS PROD_ACME.GOLD.FCT_AML_ALERTS
      PRIMARY KEY (ALERT_ID)
      WITH SYNONYMS = ('alert operations', 'aml backlog')
      COMMENT = 'One row per AML alert'
  )
  DIMENSIONS (
    al.open_age_band AS CASE WHEN NOT IS_OPEN THEN 'Closed' WHEN DATEDIFF('day', CREATED_DATE, CURRENT_DATE()) <= 7 THEN 'Open up to 7 days' WHEN DATEDIFF('day', CREATED_DATE, CURRENT_DATE()) <= 30 THEN 'Open 8 to 30 days' WHEN DATEDIFF('day', CREATED_DATE, CURRENT_DATE()) <= 90 THEN 'Open 31 to 90 days' ELSE 'Open over 90 days' END
      WITH SYNONYMS = ('backlog age', 'alert age')
      COMMENT = 'Age band of open alerts. Closed alerts are grouped as Closed',
    al.rule_code AS RULE_CODE
      COMMENT = 'Rule that raised the alert',
    al.alert_status AS ALERT_STATUS
      COMMENT = 'Alert status',
    al.created_month AS CREATED_MONTH
      COMMENT = 'Alert creation month',
    al.branch_name AS BRANCH_NAME
      COMMENT = 'Branch',
    al.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    al.region AS REGION
      COMMENT = 'Region'
  )
  METRICS (
    al.alerts_created AS COUNT(ALERT_ID)
      COMMENT = 'Alerts created',
    al.open_alerts AS COUNT_IF(IS_OPEN)
      COMMENT = 'Alerts open or under review',
    al.open_over_30_days AS COUNT_IF(IS_OPEN AND DATEDIFF('day', CREATED_DATE, CURRENT_DATE()) > 30)
      COMMENT = 'Open alerts older than 30 days',
    al.open_over_90_days AS COUNT_IF(IS_OPEN AND DATEDIFF('day', CREATED_DATE, CURRENT_DATE()) > 90)
      COMMENT = 'Open alerts older than 90 days',
    al.oldest_open_alert_days AS MAX(IFF(IS_OPEN, DATEDIFF('day', CREATED_DATE, CURRENT_DATE()), NULL))
      COMMENT = 'Age in days of the oldest open alert',
    al.avg_open_age_days AS AVG(IFF(IS_OPEN, DATEDIFF('day', CREATED_DATE, CURRENT_DATE()), NULL))
      COMMENT = 'Average age in days of open alerts',
    al.backlog_share AS DIV0(COUNT_IF(IS_OPEN), NULLIF(COUNT(ALERT_ID), 0))
      COMMENT = 'Share of alerts still open',
    al.sar_conversion_rate AS DIV0(COUNT_IF(IS_SAR_FILED), NULLIF(COUNT(ALERT_ID), 0))
      COMMENT = 'Share of alerts that ended in a SAR filing'
  )
  COMMENT = 'AML alert operations: backlog ageing, oldest open alerts, alert intake by month and SAR conversion by rule and branch. Source: FCT_AML_ALERTS. Ageing is measured to the current date when the view is queried.'
  AI_VERIFIED_QUERIES (
    rsk_ops_aging AS (
      QUESTION 'How old are the open AML alerts?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT a.rule_code, COUNT_IF(a.is_open) AS open_alerts, MAX(IFF(a.is_open, DATEDIFF(''day'', a.created_date, CURRENT_DATE()), NULL)) AS oldest_days FROM al AS a GROUP BY a.rule_code ORDER BY open_alerts DESC'
    )
  );

/*-----------------------------------------------------------------------------
  9. Customer support: tickets, SLA, backlog, customer experience, channel efficiency
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SUP_TICKETS
  TABLES (
    t AS PROD_ACME.GOLD.FCT_SUPPORT_TICKETS
      PRIMARY KEY (TICKET_ID)
      WITH SYNONYMS = ('tickets', 'support cases')
      COMMENT = 'One row per support ticket'
  )
  DIMENSIONS (
    t.channel AS CHANNEL
      COMMENT = 'Channel the ticket came through',
    t.priority AS PRIORITY
      COMMENT = 'Ticket priority',
    t.subject AS SUBJECT
      WITH SYNONYMS = ('topic', 'reason')
      COMMENT = 'Ticket subject',
    t.opened_date AS OPENED_DATE
      COMMENT = 'Date the ticket was opened',
    t.opened_month AS OPENED_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Month the ticket was opened',
    t.segment AS SEGMENT
      COMMENT = 'Customer segment',
    t.is_open AS IS_OPEN
      COMMENT = 'True while the ticket is not closed',
    t.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    t.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    t.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    t.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    t.tickets_total AS COUNT(TICKET_ID)
      WITH SYNONYMS = ('cases', 'contacts')
      COMMENT = 'Number of tickets',
    t.open_tickets AS COUNT_IF(IS_OPEN)
      COMMENT = 'Tickets not yet closed',
    t.closed_tickets AS COUNT_IF(NOT IS_OPEN)
      COMMENT = 'Closed tickets',
    t.avg_handling_minutes AS AVG(HANDLING_MINUTES)
      WITH SYNONYMS = ('AHT', 'handle time')
      COMMENT = 'Average handling time in minutes',
    t.median_handling_minutes AS MEDIAN(HANDLING_MINUTES)
      COMMENT = 'Median handling time in minutes',
    t.total_handling_hours AS SUM(HANDLING_MINUTES) / 60
      WITH SYNONYMS = ('workload')
      COMMENT = 'Total handling time in hours',
    t.customers_served AS COUNT(DISTINCT CUSTOMER_ID)
      COMMENT = 'Distinct customers with a ticket',
    t.tickets_per_customer AS DIV0(COUNT(TICKET_ID), NULLIF(COUNT(DISTINCT CUSTOMER_ID), 0))
      COMMENT = 'Tickets per customer with a ticket',
    t.tickets_total_prior_month AS LAG(tickets_total, 1) OVER (PARTITION BY EXCLUDING t.opened_month ORDER BY t.opened_month)
      COMMENT = 'Tickets one month earlier. Request opened_month as a dimension. Use it for month over month change.',
    t.tickets_total_prior_year AS LAG(tickets_total, 12) OVER (PARTITION BY EXCLUDING t.opened_month ORDER BY t.opened_month)
      COMMENT = 'Tickets twelve months earlier. Request opened_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Support tickets by channel, priority, subject, segment and geography: volumes, open tickets, handling time and customers served. Source: FCT_SUPPORT_TICKETS. Priorities: LOW, MEDIUM, HIGH and URGENT.'
  AI_VERIFIED_QUERIES (
    sup_tix_channel AS (
      QUESTION 'How many tickets does each channel receive and how long do they take?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT t.channel, COUNT(t.ticket_id) AS tickets, AVG(t.handling_minutes) AS avg_minutes FROM t AS t GROUP BY t.channel ORDER BY tickets DESC'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SUP_SLA
  TABLES (
    t AS PROD_ACME.GOLD.FCT_SUPPORT_TICKETS
      PRIMARY KEY (TICKET_ID)
      WITH SYNONYMS = ('tickets', 'support cases')
      COMMENT = 'One row per support ticket'
  )
  DIMENSIONS (
    t.priority AS PRIORITY
      COMMENT = 'Ticket priority',
    t.channel AS CHANNEL
      COMMENT = 'Channel',
    t.opened_month AS OPENED_MONTH
      WITH SYNONYMS = ('month')
      COMMENT = 'Month the ticket was opened',
    t.sla_outcome AS CASE WHEN SLA_MET IS NULL THEN 'Not measured' WHEN SLA_MET THEN 'SLA met' ELSE 'SLA breached' END
      COMMENT = 'SLA outcome of the ticket',
    t.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    t.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    t.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    t.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    t.tickets_total AS COUNT(TICKET_ID)
      COMMENT = 'Number of tickets',
    t.sla_tracked AS COUNT_IF(SLA_MET IS NOT NULL)
      COMMENT = 'Tickets with a known SLA outcome',
    t.sla_met_total AS COUNT_IF(SLA_MET)
      COMMENT = 'Tickets that met the SLA',
    t.sla_breached_total AS COUNT_IF(SLA_MET = FALSE)
      WITH SYNONYMS = ('breaches')
      COMMENT = 'Tickets that breached the SLA',
    t.sla_met_rate AS DIV0(COUNT_IF(SLA_MET), NULLIF(COUNT_IF(SLA_MET IS NOT NULL), 0))
      WITH SYNONYMS = ('SLA compliance', 'SLA attainment')
      COMMENT = 'Share of measured tickets that met the SLA',
    t.sla_breach_rate AS DIV0(COUNT_IF(SLA_MET = FALSE), NULLIF(COUNT_IF(SLA_MET IS NOT NULL), 0))
      COMMENT = 'Share of measured tickets that breached the SLA',
    t.avg_handling_minutes AS AVG(HANDLING_MINUTES)
      COMMENT = 'Average handling time in minutes',
    t.sla_met_rate_prior_month AS LAG(sla_met_rate, 1) OVER (PARTITION BY EXCLUDING t.opened_month ORDER BY t.opened_month)
      COMMENT = 'Sla met rate one month earlier. Request opened_month as a dimension. Use it for month over month change.',
    t.sla_met_rate_prior_year AS LAG(sla_met_rate, 12) OVER (PARTITION BY EXCLUDING t.opened_month ORDER BY t.opened_month)
      COMMENT = 'Sla met rate twelve months earlier. Request opened_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Service level performance: SLA met rate, breaches and handling time by priority, channel, branch, country and month. Source: FCT_SUPPORT_TICKETS. The rate counts only tickets where the SLA outcome is known.'
  AI_VERIFIED_QUERIES (
    sup_sla_priority AS (
      QUESTION 'What is the SLA met rate by priority?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT t.priority, COUNT_IF(t.sla_met) / NULLIF(COUNT_IF(t.sla_met IS NOT NULL), 0) AS sla_met_rate FROM t AS t GROUP BY t.priority'
    ),
    sup_sla_branch AS (
      QUESTION 'Which branches breach the SLA the most?'
      SQL 'SELECT t.branch_name, COUNT_IF(t.sla_met = FALSE) AS breaches, COUNT_IF(t.sla_met = FALSE) / NULLIF(COUNT_IF(t.sla_met IS NOT NULL), 0) AS breach_rate FROM t AS t GROUP BY t.branch_name ORDER BY breaches DESC LIMIT 10'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SUP_BACKLOG
  TABLES (
    t AS PROD_ACME.GOLD.FCT_SUPPORT_TICKETS
      PRIMARY KEY (TICKET_ID)
      WITH SYNONYMS = ('tickets', 'support cases')
      COMMENT = 'One row per support ticket'
  )
  DIMENSIONS (
    t.ticket_age_band AS CASE WHEN NOT IS_OPEN THEN 'Closed' WHEN DATEDIFF('day', OPENED_DATE, CURRENT_DATE()) <= 7 THEN 'Open up to 7 days' WHEN DATEDIFF('day', OPENED_DATE, CURRENT_DATE()) <= 30 THEN 'Open 8 to 30 days' ELSE 'Open over 30 days' END
      WITH SYNONYMS = ('backlog age')
      COMMENT = 'Age band of open tickets. Closed tickets are grouped as Closed',
    t.priority AS PRIORITY
      COMMENT = 'Ticket priority',
    t.channel AS CHANNEL
      COMMENT = 'Channel',
    t.segment AS SEGMENT
      COMMENT = 'Customer segment',
    t.country_code AS COUNTRY_CODE
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country code of the branch that owns the record',
    t.region AS REGION
      WITH SYNONYMS = ('area', 'zone')
      COMMENT = 'Region of the branch that owns the record',
    t.branch_id AS BRANCH_ID
      COMMENT = 'Branch identifier',
    t.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office', 'branch')
      COMMENT = 'Branch name'
  )
  METRICS (
    t.tickets_total AS COUNT(TICKET_ID)
      COMMENT = 'Number of tickets',
    t.open_tickets AS COUNT_IF(IS_OPEN)
      WITH SYNONYMS = ('backlog')
      COMMENT = 'Tickets not yet closed',
    t.open_over_7_days AS COUNT_IF(IS_OPEN AND DATEDIFF('day', OPENED_DATE, CURRENT_DATE()) > 7)
      COMMENT = 'Open tickets older than 7 days',
    t.open_over_30_days AS COUNT_IF(IS_OPEN AND DATEDIFF('day', OPENED_DATE, CURRENT_DATE()) > 30)
      COMMENT = 'Open tickets older than 30 days',
    t.oldest_open_ticket_days AS MAX(IFF(IS_OPEN, DATEDIFF('day', OPENED_DATE, CURRENT_DATE()), NULL))
      COMMENT = 'Age in days of the oldest open ticket',
    t.avg_open_age_days AS AVG(IFF(IS_OPEN, DATEDIFF('day', OPENED_DATE, CURRENT_DATE()), NULL))
      COMMENT = 'Average age in days of open tickets',
    t.backlog_rate AS DIV0(COUNT_IF(IS_OPEN), NULLIF(COUNT(TICKET_ID), 0))
      COMMENT = 'Share of tickets still open'
  )
  COMMENT = 'Support backlog: open tickets and their age by priority, channel and branch. Source: FCT_SUPPORT_TICKETS. Age is measured to the current date when the view is queried.'
  AI_VERIFIED_QUERIES (
    sup_back_priority AS (
      QUESTION 'How many open tickets are older than 30 days by priority?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT t.priority, COUNT_IF(t.is_open) AS open_tickets, COUNT_IF(t.is_open AND DATEDIFF(''day'', t.opened_date, CURRENT_DATE()) > 30) AS over_30_days FROM t AS t GROUP BY t.priority'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SUP_CUSTOMER_EXPERIENCE
  TABLES (
    feat AS PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES
      PRIMARY KEY (CUSTOMER_ID)
      WITH SYNONYMS = ('customers', 'customer experience')
      COMMENT = 'One row per customer with service and churn features'
  )
  DIMENSIONS (
    feat.sla_breach_band AS CASE WHEN TICKETS_SLA_BREACHED = 0 THEN 'No SLA breach' WHEN TICKETS_SLA_BREACHED <= 2 THEN '1 to 2 breaches' ELSE '3 or more breaches' END
      COMMENT = 'Support tickets of the customer that breached the SLA, banded',
    feat.ticket_band AS CASE WHEN TICKETS_COUNT = 0 THEN 'No tickets' WHEN TICKETS_COUNT <= 2 THEN '1 to 2 tickets' WHEN TICKETS_COUNT <= 5 THEN '3 to 5 tickets' ELSE 'More than 5 tickets' END
      COMMENT = 'Tickets raised by the customer, banded',
    feat.complaint_band AS CASE WHEN COMPLAINTS_COUNT = 0 THEN 'No complaints' WHEN COMPLAINTS_COUNT = 1 THEN '1 complaint' ELSE '2 or more complaints' END
      COMMENT = 'Complaints raised by the customer, banded',
    feat.segment AS SEGMENT
      COMMENT = 'Customer segment',
    feat.customer_type AS CUSTOMER_TYPE
      COMMENT = 'Customer type',
    feat.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    feat.region AS REGION
      COMMENT = 'Region',
    feat.is_churned AS LABEL_CHURNED
      COMMENT = 'Churn label'
  )
  METRICS (
    feat.customers_total AS COUNT(CUSTOMER_ID)
      COMMENT = 'Number of customers',
    feat.churned_customers AS COUNT_IF(LABEL_CHURNED)
      COMMENT = 'Customers that churned',
    feat.churn_rate AS DIV0(COUNT_IF(LABEL_CHURNED), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Share of customers that churned',
    feat.tickets_total AS SUM(TICKETS_COUNT)
      COMMENT = 'Support tickets',
    feat.sla_breaches_total AS SUM(TICKETS_SLA_BREACHED)
      COMMENT = 'Tickets that breached the SLA',
    feat.complaints_total AS SUM(COMPLAINTS_COUNT)
      COMMENT = 'Complaints',
    feat.tickets_per_customer AS DIV0(SUM(TICKETS_COUNT), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Tickets per customer',
    feat.complaints_per_customer AS DIV0(SUM(COMPLAINTS_COUNT), NULLIF(COUNT(CUSTOMER_ID), 0))
      COMMENT = 'Complaints per customer',
    feat.deposits_total_usd AS SUM(DEPOSITS_USD)
      COMMENT = 'Deposits held in USD'
  )
  COMMENT = 'Customer experience and churn: churn rate by number of support tickets, SLA breaches and complaints per customer. Source: FEAT_CUSTOMER_FEATURES. Answers whether poor service is linked to churn.'
  AI_VERIFIED_QUERIES (
    sup_cx_churn AS (
      QUESTION 'Do customers with SLA breaches churn more?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT CASE WHEN f.tickets_sla_breached = 0 THEN ''No SLA breach'' WHEN f.tickets_sla_breached <= 2 THEN ''1 to 2 breaches'' ELSE ''3 or more breaches'' END AS breach_band, COUNT(f.customer_id) AS customers, COUNT_IF(f.label_churned) / NULLIF(COUNT(f.customer_id), 0) AS churn_rate FROM feat AS f GROUP BY 1 ORDER BY 1'
    )
  );

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_SUP_CHANNEL_EFFICIENCY
  TABLES (
    t AS PROD_ACME.GOLD.FCT_SUPPORT_TICKETS
      PRIMARY KEY (TICKET_ID)
      WITH SYNONYMS = ('tickets', 'support cases')
      COMMENT = 'One row per support ticket'
  )
  DIMENSIONS (
    t.channel AS CHANNEL
      COMMENT = 'Channel',
    t.priority AS PRIORITY
      COMMENT = 'Ticket priority',
    t.opened_month AS OPENED_MONTH
      COMMENT = 'Month the ticket was opened',
    t.country_code AS COUNTRY_CODE
      COMMENT = 'Country code',
    t.region AS REGION
      COMMENT = 'Region'
  )
  METRICS (
    t.tickets_total AS COUNT(TICKET_ID)
      COMMENT = 'Number of tickets',
    t.avg_handling_minutes AS AVG(HANDLING_MINUTES)
      COMMENT = 'Average handling time in minutes',
    t.total_handling_hours AS SUM(HANDLING_MINUTES) / 60
      COMMENT = 'Total handling time in hours',
    t.sla_met_rate AS DIV0(COUNT_IF(SLA_MET), NULLIF(COUNT_IF(SLA_MET IS NOT NULL), 0))
      COMMENT = 'Share of measured tickets that met the SLA',
    t.tickets_per_handling_hour AS DIV0(COUNT(TICKET_ID), NULLIF(SUM(HANDLING_MINUTES) / 60, 0))
      COMMENT = 'Tickets resolved per hour of handling time',
    t.channel_ticket_share AS tickets_total / NULLIF(SUM(tickets_total) OVER (PARTITION BY EXCLUDING t.channel), 0)
      COMMENT = 'Share of tickets by channel, within the other requested dimensions. Request channel as a dimension',
    t.avg_handling_minutes_prior_month AS LAG(avg_handling_minutes, 1) OVER (PARTITION BY EXCLUDING t.opened_month ORDER BY t.opened_month)
      COMMENT = 'Average handling time one month earlier. Request opened_month as a dimension. Use it for month over month change.',
    t.avg_handling_minutes_prior_year AS LAG(avg_handling_minutes, 12) OVER (PARTITION BY EXCLUDING t.opened_month ORDER BY t.opened_month)
      COMMENT = 'Average handling time twelve months earlier. Request opened_month as a dimension. Use it for year over year change.'
  )
  COMMENT = 'Support channel efficiency: ticket share, handling time and SLA rate by channel, region and month. Source: FCT_SUPPORT_TICKETS.'
  AI_VERIFIED_QUERIES (
    sup_chan_eff AS (
      QUESTION 'Which support channel is the fastest and which meets the SLA most often?'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT t.channel, AVG(t.handling_minutes) AS avg_minutes, COUNT_IF(t.sla_met) / NULLIF(COUNT_IF(t.sla_met IS NOT NULL), 0) AS sla_met_rate FROM t AS t GROUP BY t.channel ORDER BY avg_minutes'
    )
  );

/*-----------------------------------------------------------------------------
  10. Executive: cross-area bank 360
-----------------------------------------------------------------------------*/

CREATE OR REPLACE SEMANTIC VIEW PROD_ACME.GOLD.SV_EXEC_BANK_360
  TABLES (
    k AS PROD_ACME.GOLD.MART_DAILY_KPIS
      WITH SYNONYMS = ('daily kpis', 'bank kpis')
      COMMENT = 'Daily KPIs per country and branch',
    bp AS PROD_ACME.GOLD.MART_BRANCH_PERFORMANCE
      PRIMARY KEY (BRANCH_ID)
      WITH SYNONYMS = ('branch performance')
      COMMENT = 'One row per branch with balances, budget and service indicators',
    rc AS PROD_ACME.GOLD.MART_RISK_COMPLIANCE
      WITH SYNONYMS = ('risk', 'compliance')
      COMMENT = 'Risk and compliance position per month and branch'
  )
  RELATIONSHIPS (
    kpi_to_branch AS k(BRANCH_ID) REFERENCES bp,
    risk_to_branch AS rc(BRANCH_ID) REFERENCES bp
  )
  DIMENSIONS (
    bp.branch_name AS BRANCH_NAME
      WITH SYNONYMS = ('office')
      COMMENT = 'Branch name',
    bp.city AS CITY
      COMMENT = 'City',
    bp.country_name AS COUNTRY_NAME
      WITH SYNONYMS = ('country', 'market')
      COMMENT = 'Country name',
    bp.region AS REGION
      COMMENT = 'Region',
    k.kpi_month AS KPI_MONTH
      WITH SYNONYMS = ('month', 'period')
      COMMENT = 'Month of the daily KPIs',
    k.kpi_year AS YEAR(KPI_DATE)
      COMMENT = 'Year of the daily KPIs',
    rc.risk_month AS RISK_MONTH
      COMMENT = 'Month of the risk and compliance events'
  )
  METRICS (
    k.revenue_total_usd AS SUM(TOTAL_REVENUE_USD)
      WITH SYNONYMS = ('revenue', 'income')
      COMMENT = 'Revenue in USD: fees, FX spread and loan interest',
    k.net_interest_usd_total AS SUM(NET_INTEREST_USD)
      WITH SYNONYMS = ('NII')
      COMMENT = 'Net interest in USD',
    k.inflow_usd_total AS SUM(INFLOW_USD)
      COMMENT = 'Money in in USD',
    k.outflow_usd_total AS SUM(OUTFLOW_USD)
      COMMENT = 'Money out in USD',
    k.net_flow_usd_total AS SUM(INFLOW_USD) - SUM(OUTFLOW_USD)
      COMMENT = 'Inflows minus outflows in USD',
    k.transaction_volume_usd_total AS SUM(TRANSACTION_VOLUME_USD)
      COMMENT = 'Transaction volume in USD',
    k.card_spend_usd_sum AS SUM(CARD_SPEND_USD)
      COMMENT = 'Approved card spend in USD',
    k.fx_volume_usd_sum AS SUM(FX_VOLUME_USD)
      COMMENT = 'FX volume in USD',
    k.late_payments_sum AS SUM(LATE_PAYMENTS)
      COMMENT = 'Late loan payments',
    k.revenue_total_usd_prior_month AS LAG(revenue_total_usd, 1) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month)
      COMMENT = 'Revenue one month earlier. Request kpi_month as a dimension. Use it for month over month change.',
    k.revenue_total_usd_prior_year AS LAG(revenue_total_usd, 12) OVER (PARTITION BY EXCLUDING k.kpi_month ORDER BY k.kpi_month)
      COMMENT = 'Revenue twelve months earlier. Request kpi_month as a dimension. Use it for year over year change.',
    bp.deposits_usd_sum AS SUM(DEPOSITS_USD)
      COMMENT = 'Deposits in USD',
    bp.loans_usd_sum AS SUM(LOANS_OUTSTANDING_USD)
      COMMENT = 'Outstanding loans in USD',
    bp.loan_to_deposit AS DIV0(SUM(LOANS_OUTSTANDING_USD), NULLIF(SUM(DEPOSITS_USD), 0))
      COMMENT = 'Outstanding loans divided by deposits',
    bp.customers_sum AS SUM(CUSTOMERS_COUNT)
      COMMENT = 'Customers',
    bp.churn_rate_sum AS DIV0(SUM(CHURNED_CUSTOMERS), NULLIF(SUM(CUSTOMERS_COUNT), 0))
      COMMENT = 'Share of customers that churned',
    bp.branch_revenue_usd AS SUM(TOTAL_REVENUE_USD)
      COMMENT = 'Revenue in USD by branch, all time',
    bp.branch_revenue_budget_usd AS SUM(REVENUE_BUDGET_USD)
      COMMENT = 'Revenue budget in USD',
    bp.budget_attainment_overall AS DIV0(SUM(TOTAL_REVENUE_USD), NULLIF(SUM(REVENUE_BUDGET_USD), 0))
      COMMENT = 'Revenue divided by revenue budget',
    bp.budgeted_cost_to_income_overall AS DIV0(SUM(OPEX_BUDGET_USD), NULLIF(SUM(TOTAL_REVENUE_USD), 0))
      COMMENT = 'Budgeted OPEX divided by revenue',
    bp.sla_met_rate_avg AS AVG(SLA_MET_RATE)
      COMMENT = 'Average of branch SLA met rates',
    bp.complaints_sum AS SUM(COMPLAINTS_COUNT)
      COMMENT = 'Complaints',
    rc.npl_ratio_overall AS DIV0(SUM(NPL_OUTSTANDING_USD), NULLIF(SUM(LOANS_OUTSTANDING_USD), 0))
      WITH SYNONYMS = ('NPL ratio')
      COMMENT = 'Non-performing balance divided by outstanding balance',
    rc.aml_open_sum AS SUM(AML_ALERTS_OPEN)
      COMMENT = 'AML alerts still open',
    rc.kyc_high_risk_sum AS SUM(KYC_HIGH_RISK)
      COMMENT = 'KYC reviews rated high risk'
  )
  COMMENT = 'Executive view across the bank: revenue, flows, balances, budget attainment, churn, NPL ratio and compliance by month, country, region and branch. Sources: MART_DAILY_KPIS, MART_BRANCH_PERFORMANCE and MART_RISK_COMPLIANCE joined on BRANCH_ID. Branch level balances have no month: combine time slices only with the daily KPI and risk measures.'
  AI_VERIFIED_QUERIES (
    exec_country_summary AS (
      QUESTION 'Give me revenue, deposits and loans by country.'
      ONBOARDING_QUESTION TRUE
      SQL 'SELECT b.country_name, SUM(b.total_revenue_usd) AS revenue_usd, SUM(b.deposits_usd) AS deposits_usd, SUM(b.loans_outstanding_usd) AS loans_usd FROM bp AS b GROUP BY b.country_name ORDER BY revenue_usd DESC'
    ),
    exec_revenue_trend AS (
      QUESTION 'How has revenue trended by month?'
      SQL 'SELECT k.kpi_month, SUM(k.total_revenue_usd) AS revenue_usd FROM k AS k GROUP BY k.kpi_month ORDER BY k.kpi_month'
    )
  );


/*-----------------------------------------------------------------------------
  Verification

  After the run, as SYSADMIN, re-grant to cover views created before the FUTURE
  grant took effect, then check the count:

      USE ROLE SYSADMIN;
      GRANT SELECT ON ALL SEMANTIC VIEWS IN SCHEMA PROD_ACME.GOLD
          TO DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR;

      SHOW SEMANTIC VIEWS IN SCHEMA PROD_ACME.GOLD;          -- expect 46
      SHOW SEMANTIC METRICS IN PROD_ACME.GOLD.SV_FIN_PL;
      SHOW SEMANTIC DIMENSIONS IN PROD_ACME.GOLD.SV_FIN_PL
          FOR METRIC total_net_usd_prior_month;              -- required = true

  Query a view directly (window metrics need their dimension in the query):

      SELECT * FROM SEMANTIC_VIEW(
          PROD_ACME.GOLD.SV_FIN_DAILY_KPIS
          DIMENSIONS k.kpi_month
          METRICS k.revenue_total_usd, k.revenue_total_usd_prior_year
      ) ORDER BY kpi_month;

  Governance angle: run the same query as FR_CFO_FINANCE and as
  FR_BRANCH_MANAGER. The branch manager sees only the mapped branches, because
  RAP_BRANCH filters the underlying mart. Then run SV_RSK_HIGH_RISK_CUSTOMERS
  as FR_RISK_COMPLIANCE and FR_CFO_FINANCE: same rows, masked names for the CFO.
-----------------------------------------------------------------------------*/
