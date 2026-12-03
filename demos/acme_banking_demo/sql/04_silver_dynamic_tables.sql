/*=============================================================================
  ACME Bank demo - 04 SILVER dynamic tables

  Cleansed and joined entities, built as dynamic tables over BRONZE.
  SILVER is the source of truth for business rules; GOLD reads only SILVER.

  Prerequisites: sql/00_platform_setup.sql, sql/00_governance_setup.sql,
  sql/01_raw_ddl.sql, sql/02_generate_data.sql, sql/03_bronze_streams_tasks.sql
  with BRONZE loaded.

  Design
  - TARGET_LAG = DOWNSTREAM on every table: SILVER has no schedule of its own
    and refreshes only when a GOLD table needs it. The GOLD tables carry
    TARGET_LAG = '1 hour' (05_gold_dynamic_tables.sql), which is what drives
    the whole graph. A DOWNSTREAM table with no downstream consumer never
    refreshes, so SILVER stays empty until GOLD exists: create 05 next.
  - REFRESH_MODE = INCREMENTAL is set explicitly, not left to AUTO. AUTO is
    conservative and resolves to FULL in cases that incremental refresh does
    in fact support, and it does so silently. Being explicit also fails fast:
    if a definition really cannot be maintained incrementally, CREATE raises
    an error instead of quietly degrading to FULL. SILVER holds the large
    tables, so a FULL refresh here would reprocess millions of rows a cycle.
  - No CURRENT_DATE() or CURRENT_TIMESTAMP() in any SELECT list. Incremental
    refresh requires deterministic expressions in SELECT; those functions are
    only supported inside WHERE, HAVING and QUALIFY filters. One such column
    makes the table FULL, and because a FULL dynamic table exposes no change
    tracking, every table downstream of it is forced to FULL as well. So
    "as of today" values (age, tenure, years open, days since last activity)
    are derived in the GOLD dimensions, which are small enough to refresh in
    full. The raw dates themselves are carried here.
  - Every table exposes BRANCH_ID and COUNTRY_CODE. The tag-based row access
    policies resolve on those signatures and are set on the whole schema
    (06_rls_and_policies.sql), so a table missing them would be silently
    unprotected. Validation check 8 looks for exactly that.
  - Dimensions are type-1 (current state). SCD2 would need a change history,
    and the generator truncates and reloads rather than updating rows, so
    every entity has a single version. See the open items in technical_info.md.
  - NATIONAL_ID, PASSPORT_NUMBER and PAN stay here (they carry the projection
    policy, which only risk and data engineering can select) but do not reach
    GOLD, because a blocked column makes SELECT * fail for every other role.
  - Refreshes run as the owner FR_DATA_ENGINEER, which holds
    RL_DB_DDM_FULL_AR, so SILVER stores unmasked values and the propagated
    PII tags mask them at query time.
  - Money is kept in local currency and in USD (_USD columns derived in
    BRONZE from the daily REF_FX_RATES row).
=============================================================================*/


/*-----------------------------------------------------------------------------
  1. Grants: CREATE DYNAMIC TABLE per schema, via a database role

  SILVER and GOLD are managed access, so SYSADMIN (their owner) grants.
  The privilege lives in a schema-scoped database role, as in section 3 of
  03_bronze_streams_tasks.sql; FR_DATA_ENGINEER only receives the role.
-----------------------------------------------------------------------------*/
/*
USE ROLE SYSADMIN;

CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_SC_SILVER_DT_AR
    COMMENT = 'Create and own dynamic tables in PROD_ACME.SILVER';
CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_SC_GOLD_DT_AR
    COMMENT = 'Create and own dynamic tables in PROD_ACME.GOLD';

GRANT USAGE, CREATE DYNAMIC TABLE ON SCHEMA PROD_ACME.SILVER
    TO DATABASE ROLE PROD_ACME.RL_SC_SILVER_DT_AR;
GRANT USAGE, CREATE DYNAMIC TABLE ON SCHEMA PROD_ACME.GOLD
    TO DATABASE ROLE PROD_ACME.RL_SC_GOLD_DT_AR;

GRANT DATABASE ROLE PROD_ACME.RL_SC_SILVER_DT_AR TO ROLE FR_DATA_ENGINEER;
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_DT_AR   TO ROLE FR_DATA_ENGINEER;*/


/*-----------------------------------------------------------------------------
  2. SILVER dynamic tables
-----------------------------------------------------------------------------*/

USE ROLE FR_DATA_ENGINEER;
USE WAREHOUSE WH_ACME_ETL;
USE DATABASE PROD_ACME;
USE SCHEMA SILVER;

-- Branch with its zone, country and region. The geography spine: most other
-- tables take COUNTRY_CODE and REGION from here through BRANCH_ID.
CREATE OR REPLACE DYNAMIC TABLE INT_BRANCHES
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: branches with zone, country and region'
AS
SELECT b.BRANCH_ID,
       b.BRANCH_NAME,
       b.STATUS            AS BRANCH_STATUS,
       b.OPENED_DATE,
       b.ZONE_ID,
       z.CITY,
       z.COUNTRY_CODE,
       z.COUNTRY_NAME,
       z.REGION,
       z.CURRENCY          AS LOCAL_CURRENCY
FROM PROD_ACME.BRONZE.REF_BRANCHES b
JOIN PROD_ACME.BRONZE.REF_GEO_ZONES z ON z.ZONE_ID = b.ZONE_ID;

-- Employees with their branch geography and their manager's name.
CREATE OR REPLACE DYNAMIC TABLE INT_EMPLOYEES
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: employees with branch geography and manager'
AS
SELECT e.EMPLOYEE_ID,
       e.FIRST_NAME,
       e.LAST_NAME,
       e.FIRST_NAME || ' ' || e.LAST_NAME AS FULL_NAME,
       e.EMAIL,
       e.ROLE_TITLE,
       e.DEPARTMENT,
       e.HIRE_DATE,
       e.MANAGER_ID,
       m.FIRST_NAME || ' ' || m.LAST_NAME AS MANAGER_NAME,
       e.BRANCH_ID,
       b.BRANCH_NAME,
       b.COUNTRY_CODE,
       b.REGION
FROM PROD_ACME.BRONZE.REF_EMPLOYEES e
JOIN INT_BRANCHES b ON b.BRANCH_ID = e.BRANCH_ID
LEFT JOIN PROD_ACME.BRONZE.REF_EMPLOYEES m ON m.EMPLOYEE_ID = e.MANAGER_ID;

-- Customer master: profile, primary address, branch geography, latest credit
-- score. One row per customer (type-1).
CREATE OR REPLACE DYNAMIC TABLE INT_CUSTOMERS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: customer master with primary address, branch and credit score'
AS
WITH primary_address AS (
    SELECT CUSTOMER_ID, STREET_ADDRESS, POSTAL_CODE, CITY, COUNTRY_CODE
    FROM PROD_ACME.BRONZE.CUS_CUSTOMER_ADDRESSES
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY CUSTOMER_ID
        ORDER BY IS_PRIMARY DESC, VALID_FROM DESC, ADDRESS_ID) = 1),
latest_score AS (
    SELECT CUSTOMER_ID, SCORE, BAND, BUREAU_DATE
    FROM PROD_ACME.BRONZE.LND_CREDIT_SCORES
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY CUSTOMER_ID ORDER BY BUREAU_DATE DESC, SCORE_ID DESC) = 1)
SELECT c.CUSTOMER_ID,
       c.CUSTOMER_TYPE,
       c.SEGMENT,
       c.FIRST_NAME,
       c.LAST_NAME,
       IFF(c.CUSTOMER_TYPE = 'SME', c.COMPANY_NAME,
           c.FIRST_NAME || ' ' || c.LAST_NAME) AS DISPLAY_NAME,
       c.COMPANY_NAME,
       c.NATIONAL_ID,
       c.PASSPORT_NUMBER,
       c.EMAIL,
       c.PHONE,
       c.BIRTH_DATE,
       c.ANNUAL_INCOME,
       c.LANGUAGE,
       c.ONBOARDING_DATE,
       c.STATUS           AS CUSTOMER_STATUS,
       a.STREET_ADDRESS,
       a.POSTAL_CODE,
       a.CITY,
       s.SCORE            AS CREDIT_SCORE,
       s.BAND             AS CREDIT_BAND,
       s.BUREAU_DATE      AS CREDIT_SCORE_DATE,
       c.BRANCH_ID,
       b.BRANCH_NAME,
       b.COUNTRY_CODE,
       b.COUNTRY_NAME,
       b.REGION,
       c.ZONE_ID
FROM PROD_ACME.BRONZE.CUS_CUSTOMERS c
JOIN INT_BRANCHES b ON b.BRANCH_ID = c.BRANCH_ID
LEFT JOIN primary_address a ON a.CUSTOMER_ID = c.CUSTOMER_ID
LEFT JOIN latest_score s ON s.CUSTOMER_ID = c.CUSTOMER_ID;

-- Current consent per customer and channel: the row valid right now.
CREATE OR REPLACE DYNAMIC TABLE INT_CONSENT
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: current consent per customer and channel'
AS
SELECT cn.CONSENT_ID,
       cn.CUSTOMER_ID,
       cn.CHANNEL,
       cn.STATUS          AS CONSENT_STATUS,
       cn.VALID_FROM,
       cn.VALID_TO,
       cn.LEGAL_REGIME,
       cn.STATUS = 'ACTIVE' AND cn.VALID_TO IS NULL AS IS_CURRENT,
       c.BRANCH_ID,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.CUS_CONSENT cn
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = cn.CUSTOMER_ID
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY cn.CUSTOMER_ID, cn.CHANNEL
    ORDER BY cn.VALID_FROM DESC, cn.CONSENT_ID DESC) = 1;

-- Accounts with product, customer and branch geography.
CREATE OR REPLACE DYNAMIC TABLE INT_ACCOUNTS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: accounts with product, customer and geography'
AS
SELECT a.ACCOUNT_ID,
       a.ACCOUNT_NUMBER,
       a.CUSTOMER_ID,
       c.CUSTOMER_TYPE,
       c.SEGMENT,
       a.PRODUCT_ID,
       p.FAMILY           AS PRODUCT_FAMILY,
       p.CATEGORY         AS PRODUCT_CATEGORY,
       p.PRODUCT_NAME,
       a.CURRENCY,
       a.OPENED_DATE,
       a.STATUS           AS ACCOUNT_STATUS,
       a.OPENING_BALANCE,
       a.CURRENT_BALANCE,
       a.OPENING_BALANCE_USD,
       a.CURRENT_BALANCE_USD,
       p.FAMILY IN ('ACCOUNTS', 'SAVINGS_INVESTMENT') AS IS_DEPOSIT_ACCOUNT,
       a.BRANCH_ID,
       b.BRANCH_NAME,
       b.COUNTRY_CODE,
       b.REGION
FROM PROD_ACME.BRONZE.FIN_ACCOUNTS a
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = a.CUSTOMER_ID
JOIN INT_BRANCHES b ON b.BRANCH_ID = a.BRANCH_ID
JOIN PROD_ACME.BRONZE.REF_PRODUCTS p ON p.PRODUCT_ID = a.PRODUCT_ID;

-- Transactions enriched with account, customer, product and geography.
CREATE OR REPLACE DYNAMIC TABLE INT_TRANSACTIONS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: transactions with account, customer and geography'
AS
SELECT t.TRANSACTION_ID,
       t.ACCOUNT_ID,
       a.CUSTOMER_ID,
       a.SEGMENT,
       a.PRODUCT_ID,
       a.PRODUCT_FAMILY,
       t.TRANSACTION_TS,
       t.TRANSACTION_TS::DATE AS TRANSACTION_DATE,
       DATE_TRUNC('month', t.TRANSACTION_TS)::DATE AS TRANSACTION_MONTH,
       t.AMOUNT,
       t.AMOUNT_USD,
       ABS(t.AMOUNT_USD)  AS ABS_AMOUNT_USD,
       IFF(t.AMOUNT >= 0, 'CREDIT', 'DEBIT') AS DIRECTION,
       t.CURRENCY,
       t.CHANNEL,
       t.CATEGORY,
       t.DESCRIPTION,
       t.FX_CONVERSION_ID,
       t.FX_CONVERSION_ID IS NOT NULL AS IS_FX_LEG,
       a.BRANCH_ID,
       a.BRANCH_NAME,
       a.COUNTRY_CODE,
       a.REGION
FROM PROD_ACME.BRONZE.FIN_TRANSACTIONS t
JOIN INT_ACCOUNTS a ON a.ACCOUNT_ID = t.ACCOUNT_ID;

-- General ledger with the chart of accounts and branch geography.
CREATE OR REPLACE DYNAMIC TABLE INT_GL_ENTRIES
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: GL entries with chart of accounts and geography'
AS
SELECT g.GL_ENTRY_ID,
       g.ENTRY_DATE,
       DATE_TRUNC('month', g.ENTRY_DATE)::DATE AS ENTRY_MONTH,
       g.ACCOUNT_CODE,
       coa.ACCOUNT_NAME,
       coa.ACCOUNT_TYPE,
       g.TRANSACTION_ID,
       g.AMOUNT,
       g.AMOUNT_USD,
       g.CURRENCY,
       g.ENTRY_SIDE,
       a.BRANCH_ID,
       a.BRANCH_NAME,
       g.COUNTRY_CODE,
       a.REGION
FROM PROD_ACME.BRONZE.FIN_GL_ENTRIES g
JOIN PROD_ACME.BRONZE.FIN_TRANSACTIONS t ON t.TRANSACTION_ID = g.TRANSACTION_ID
JOIN INT_ACCOUNTS a ON a.ACCOUNT_ID = t.ACCOUNT_ID
LEFT JOIN GOVERNANCE.SEED.CHART_OF_ACCOUNTS coa ON coa.ACCOUNT_CODE = g.ACCOUNT_CODE;

-- Currency exchange with the spread actually applied against the daily rate.
CREATE OR REPLACE DYNAMIC TABLE INT_FX_CONVERSIONS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: currency exchange with applied spread and USD value'
AS
SELECT f.CONVERSION_ID,
       f.CUSTOMER_ID,
       c.SEGMENT,
       f.FROM_ACCOUNT_ID,
       f.TO_ACCOUNT_ID,
       f.PRODUCT_ID,
       f.FROM_CURRENCY,
       f.TO_CURRENCY,
       f.FROM_CURRENCY || '/' || f.TO_CURRENCY AS CURRENCY_PAIR,
       f.FROM_AMOUNT,
       f.TO_AMOUNT,
       f.FROM_AMOUNT_USD,
       f.TO_AMOUNT_USD,
       f.RATE_APPLIED,
       f.SPREAD_BPS,
       ROUND(f.FROM_AMOUNT_USD * f.SPREAD_BPS / 10000.0, 2) AS SPREAD_REVENUE_USD,
       f.CONVERSION_TS,
       f.CONVERSION_TS::DATE AS CONVERSION_DATE,
       DATE_TRUNC('month', f.CONVERSION_TS)::DATE AS CONVERSION_MONTH,
       f.CHANNEL,
       c.BRANCH_ID,
       c.BRANCH_NAME,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.FIN_FX_CONVERSIONS f
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = f.CUSTOMER_ID;

-- Loans with their schedule and payment position: outstanding, arrears, NPL.
CREATE OR REPLACE DYNAMIC TABLE INT_LOANS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: loans with outstanding, payment position and NPL flag'
AS
WITH sched AS (
    SELECT LOAN_ID,
           COUNT(*) AS INSTALLMENTS_TOTAL,
           SUM(INTEREST_DUE) AS INTEREST_SCHEDULED,
           MAX(DUE_DATE) AS LAST_DUE_DATE
    FROM PROD_ACME.BRONZE.LND_LOAN_SCHEDULE
    GROUP BY LOAN_ID),
paid AS (
    SELECT LOAN_ID,
           COUNT(*) AS INSTALLMENTS_PAID,
           SUM(PRINCIPAL_PAID) AS PRINCIPAL_PAID,
           SUM(INTEREST_PAID) AS INTEREST_PAID,
           COUNT_IF(STATUS = 'LATE') AS LATE_PAYMENTS,
           MAX(PAYMENT_DATE) AS LAST_PAYMENT_DATE
    FROM PROD_ACME.BRONZE.LND_LOAN_PAYMENTS
    GROUP BY LOAN_ID)
SELECT l.LOAN_ID,
       l.CUSTOMER_ID,
       l.ACCOUNT_ID,
       l.PRODUCT_ID,
       p.PRODUCT_NAME,
       p.CATEGORY         AS PRODUCT_CATEGORY,
       l.PRINCIPAL,
       l.PRINCIPAL_USD,
       l.OUTSTANDING,
       l.OUTSTANDING_USD,
       l.INTEREST_RATE,
       l.TERM_MONTHS,
       l.ORIGINATION_DATE,
       DATE_TRUNC('month', l.ORIGINATION_DATE)::DATE AS ORIGINATION_MONTH,
       l.CURRENCY,
       l.STATUS           AS LOAN_STATUS,
       COALESCE(s.INSTALLMENTS_TOTAL, 0) AS INSTALLMENTS_TOTAL,
       COALESCE(pa.INSTALLMENTS_PAID, 0) AS INSTALLMENTS_PAID,
       COALESCE(s.INSTALLMENTS_TOTAL, 0) - COALESCE(pa.INSTALLMENTS_PAID, 0) AS INSTALLMENTS_UNPAID,
       COALESCE(pa.LATE_PAYMENTS, 0)     AS LATE_PAYMENTS,
       COALESCE(pa.PRINCIPAL_PAID, 0)    AS PRINCIPAL_PAID,
       COALESCE(pa.INTEREST_PAID, 0)     AS INTEREST_PAID,
       s.INTEREST_SCHEDULED,
       s.LAST_DUE_DATE,
       pa.LAST_PAYMENT_DATE,
       -- Non-performing: the generator sets STATUS = 'DEFAULT' when three or
       -- more due installments went unpaid, so the flag is just the status.
       -- Deriving it from CURRENT_DATE() here would force a full refresh.
       l.STATUS = 'DEFAULT' AS IS_NON_PERFORMING,
       l.STATUS = 'ACTIVE' AND l.OUTSTANDING > 0 AS IS_OPEN,
       c.SEGMENT,
       c.CUSTOMER_TYPE,
       c.CREDIT_SCORE,
       c.CREDIT_BAND,
       c.BRANCH_ID,
       c.BRANCH_NAME,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.LND_LOANS l
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = l.CUSTOMER_ID
JOIN PROD_ACME.BRONZE.REF_PRODUCTS p ON p.PRODUCT_ID = l.PRODUCT_ID
LEFT JOIN sched s ON s.LOAN_ID = l.LOAN_ID
LEFT JOIN paid pa ON pa.LOAN_ID = l.LOAN_ID;

-- Loan payments against their scheduled installment.
-- BRONZE.LND_LOAN_PAYMENTS carries no currency or USD column (the currency
-- lives on the loan), so the USD conversion happens here, at the rate for the
-- payment date. Totals across countries are only meaningful in USD.
CREATE OR REPLACE DYNAMIC TABLE INT_LOAN_PAYMENTS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: loan payments with scheduled installment and USD value'
AS
SELECT lp.PAYMENT_ID,
       lp.LOAN_ID,
       l.CUSTOMER_ID,
       l.PRODUCT_ID,
       l.PRODUCT_CATEGORY,
       lp.INSTALLMENT_NO,
       lp.PAYMENT_DATE,
       DATE_TRUNC('month', lp.PAYMENT_DATE)::DATE AS PAYMENT_MONTH,
       ls.DUE_DATE,
       DATEDIFF(day, ls.DUE_DATE, lp.PAYMENT_DATE) AS DAYS_LATE,
       lp.PRINCIPAL_PAID,
       lp.INTEREST_PAID,
       lp.PRINCIPAL_PAID + lp.INTEREST_PAID AS TOTAL_PAID,
       ROUND(lp.PRINCIPAL_PAID / IFF(l.CURRENCY = 'USD', 1, r.RATE_VS_USD), 2) AS PRINCIPAL_PAID_USD,
       ROUND(lp.INTEREST_PAID  / IFF(l.CURRENCY = 'USD', 1, r.RATE_VS_USD), 2) AS INTEREST_PAID_USD,
       ROUND((lp.PRINCIPAL_PAID + lp.INTEREST_PAID)
             / IFF(l.CURRENCY = 'USD', 1, r.RATE_VS_USD), 2) AS TOTAL_PAID_USD,
       ls.PRINCIPAL_DUE,
       ls.INTEREST_DUE,
       lp.STATUS          AS PAYMENT_STATUS,
       l.CURRENCY,
       l.SEGMENT,
       l.BRANCH_ID,
       l.BRANCH_NAME,
       l.COUNTRY_CODE,
       l.REGION
FROM PROD_ACME.BRONZE.LND_LOAN_PAYMENTS lp
JOIN INT_LOANS l ON l.LOAN_ID = lp.LOAN_ID
LEFT JOIN PROD_ACME.BRONZE.LND_LOAN_SCHEDULE ls
       ON ls.LOAN_ID = lp.LOAN_ID AND ls.INSTALLMENT_NO = lp.INSTALLMENT_NO
LEFT JOIN PROD_ACME.BRONZE.REF_FX_RATES r
       ON r.CURRENCY = l.CURRENCY AND r.RATE_DATE = lp.PAYMENT_DATE;

-- Cards with product, customer and geography. PAN stays projection-restricted.
CREATE OR REPLACE DYNAMIC TABLE INT_CARDS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: cards with product, customer and geography'
AS
SELECT k.CARD_ID,
       k.CUSTOMER_ID,
       k.ACCOUNT_ID,
       k.PRODUCT_ID,
       p.PRODUCT_NAME,
       p.CATEGORY         AS PRODUCT_CATEGORY,
       k.PAN,
       k.CARD_TYPE,
       k.NETWORK,
       k.ISSUE_DATE,
       k.EXPIRY_DATE,
       k.STATUS           AS CARD_STATUS,
       k.CREDIT_LIMIT,
       k.CARD_TYPE IN ('CREDIT', 'BUSINESS') AS IS_CREDIT_CARD,
       a.CURRENCY,
       c.SEGMENT,
       c.BRANCH_ID,
       c.BRANCH_NAME,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.CRD_CARDS k
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = k.CUSTOMER_ID
JOIN INT_ACCOUNTS a ON a.ACCOUNT_ID = k.ACCOUNT_ID
JOIN PROD_ACME.BRONZE.REF_PRODUCTS p ON p.PRODUCT_ID = k.PRODUCT_ID;

-- Card transactions with merchant category and dispute outcome.
CREATE OR REPLACE DYNAMIC TABLE INT_CARD_TRANSACTIONS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: card transactions with merchant category and disputes'
AS
SELECT ct.CARD_TXN_ID,
       ct.CARD_ID,
       k.CUSTOMER_ID,
       k.ACCOUNT_ID,
       k.PRODUCT_ID,
       k.CARD_TYPE,
       k.NETWORK,
       ct.TXN_TS,
       ct.TXN_TS::DATE    AS TXN_DATE,
       DATE_TRUNC('month', ct.TXN_TS)::DATE AS TXN_MONTH,
       ct.MERCHANT_NAME,
       ct.MCC,
       m.CATEGORY         AS MERCHANT_CATEGORY,
       ct.AMOUNT,
       ct.AMOUNT_USD,
       ct.CURRENCY,
       ct.STATUS          AS TXN_STATUS,
       d.DISPUTE_ID IS NOT NULL AS IS_DISPUTED,
       d.REASON           AS DISPUTE_REASON,
       d.STATUS           AS DISPUTE_STATUS,
       d.RESOLUTION_DAYS  AS DISPUTE_RESOLUTION_DAYS,
       k.SEGMENT,
       k.BRANCH_ID,
       k.BRANCH_NAME,
       k.COUNTRY_CODE,
       k.REGION
FROM PROD_ACME.BRONZE.CRD_CARD_TRANSACTIONS ct
JOIN INT_CARDS k ON k.CARD_ID = ct.CARD_ID
LEFT JOIN GOVERNANCE.SEED.MERCHANTS m ON m.MERCHANT_NAME = ct.MERCHANT_NAME
LEFT JOIN PROD_ACME.BRONZE.CRD_DISPUTES d ON d.CARD_TXN_ID = ct.CARD_TXN_ID;

-- Opportunities with their lead, owner and the contract they produced.
CREATE OR REPLACE DYNAMIC TABLE INT_OPPORTUNITIES
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: opportunities with lead, owner and resulting contract'
AS
SELECT o.OPPORTUNITY_ID,
       o.LEAD_ID,
       ld.SOURCE          AS LEAD_SOURCE,
       ld.STATUS          AS LEAD_STATUS,
       ld.CAMPAIGN_ID,
       o.PRODUCT_ID,
       p.PRODUCT_NAME,
       p.FAMILY           AS PRODUCT_FAMILY,
       o.STAGE,
       o.AMOUNT_USD,
       o.PROBABILITY,
       ROUND(o.AMOUNT_USD * o.PROBABILITY / 100.0, 2) AS WEIGHTED_AMOUNT_USD,
       o.CREATED_DATE,
       o.CLOSE_DATE,
       DATE_TRUNC('month', o.CLOSE_DATE)::DATE AS CLOSE_MONTH,
       o.STAGE = 'CLOSED_WON'  AS IS_WON,
       o.STAGE = 'CLOSED_LOST' AS IS_LOST,
       o.STAGE NOT IN ('CLOSED_WON', 'CLOSED_LOST') AS IS_OPEN,
       pc.CONTRACT_ID,
       pc.SIGNED_AMOUNT_USD,
       pc.SIGNED_DATE,
       e.EMPLOYEE_ID,
       e.FULL_NAME        AS OWNER_NAME,
       e.BRANCH_ID,
       e.BRANCH_NAME,
       e.COUNTRY_CODE,
       e.REGION
FROM PROD_ACME.BRONZE.SLS_OPPORTUNITIES o
JOIN PROD_ACME.BRONZE.SLS_LEADS ld ON ld.LEAD_ID = o.LEAD_ID
JOIN INT_EMPLOYEES e ON e.EMPLOYEE_ID = ld.EMPLOYEE_ID
JOIN PROD_ACME.BRONZE.REF_PRODUCTS p ON p.PRODUCT_ID = o.PRODUCT_ID
LEFT JOIN PROD_ACME.BRONZE.SLS_PRODUCT_CONTRACTS pc ON pc.OPPORTUNITY_ID = o.OPPORTUNITY_ID;

-- Signed contracts, including the direct and digital ones with no opportunity.
CREATE OR REPLACE DYNAMIC TABLE INT_CONTRACTS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: signed contracts with customer, product and geography'
AS
SELECT pc.CONTRACT_ID,
       pc.OPPORTUNITY_ID,
       pc.OPPORTUNITY_ID IS NULL AS IS_DIRECT_SALE,
       pc.CUSTOMER_ID,
       pc.PRODUCT_ID,
       p.PRODUCT_NAME,
       p.FAMILY           AS PRODUCT_FAMILY,
       p.CATEGORY         AS PRODUCT_CATEGORY,
       pc.SIGNED_AMOUNT_USD,
       pc.SIGNED_DATE,
       DATE_TRUNC('month', pc.SIGNED_DATE)::DATE AS SIGNED_MONTH,
       c.CUSTOMER_TYPE,
       c.SEGMENT,
       c.BRANCH_ID,
       c.BRANCH_NAME,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.SLS_PRODUCT_CONTRACTS pc
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = pc.CUSTOMER_ID
JOIN PROD_ACME.BRONZE.REF_PRODUCTS p ON p.PRODUCT_ID = pc.PRODUCT_ID;

-- Campaign events with campaign attributes and customer geography.
CREATE OR REPLACE DYNAMIC TABLE INT_CAMPAIGN_EVENTS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: campaign events with campaign attributes and geography'
AS
SELECT ev.EVENT_ID,
       ev.CAMPAIGN_ID,
       cp.NAME            AS CAMPAIGN_NAME,
       cp.CHANNEL         AS CAMPAIGN_CHANNEL,
       cp.BUDGET_USD      AS CAMPAIGN_BUDGET_USD,
       cp.START_DATE      AS CAMPAIGN_START_DATE,
       cp.END_DATE        AS CAMPAIGN_END_DATE,
       ev.CUSTOMER_ID,
       ev.EVENT_TYPE,
       ev.EVENT_TS,
       ev.EVENT_TS::DATE  AS EVENT_DATE,
       DATE_TRUNC('month', ev.EVENT_TS)::DATE AS EVENT_MONTH,
       ev.CHANNEL,
       ev.REVENUE_USD,
       ev.EVENT_TYPE = 'IMPRESSION' AS IS_IMPRESSION,
       ev.EVENT_TYPE = 'CLICK'      AS IS_CLICK,
       ev.EVENT_TYPE = 'CONVERSION' AS IS_CONVERSION,
       c.SEGMENT,
       c.CUSTOMER_TYPE,
       c.BRANCH_ID,
       c.BRANCH_NAME,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.MKT_CAMPAIGN_EVENTS ev
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = ev.CUSTOMER_ID
JOIN PROD_ACME.BRONZE.MKT_CAMPAIGNS cp ON cp.CAMPAIGN_ID = ev.CAMPAIGN_ID;

-- Support tickets with SLA outcome.
CREATE OR REPLACE DYNAMIC TABLE INT_SUPPORT_TICKETS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: support tickets with handling time and SLA outcome'
AS
SELECT t.TICKET_ID,
       t.CUSTOMER_ID,
       t.CHANNEL,
       t.PRIORITY,
       t.SUBJECT,
       t.OPENED_TS,
       t.OPENED_TS::DATE  AS OPENED_DATE,
       DATE_TRUNC('month', t.OPENED_TS)::DATE AS OPENED_MONTH,
       t.CLOSED_TS,
       t.CLOSED_TS IS NULL AS IS_OPEN,
       DATEDIFF(minute, t.OPENED_TS, t.CLOSED_TS) AS HANDLING_MINUTES,
       t.SLA_MET,
       c.SEGMENT,
       c.CUSTOMER_TYPE,
       c.BRANCH_ID,
       c.BRANCH_NAME,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.SUP_SUPPORT_TICKETS t
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = t.CUSTOMER_ID;

-- Complaints with the branch they were raised against.
CREATE OR REPLACE DYNAMIC TABLE INT_COMPLAINTS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: complaints with category, status and geography'
AS
SELECT cm.COMPLAINT_ID,
       cm.CUSTOMER_ID,
       cm.CATEGORY,
       cm.DESCRIPTION,
       cm.OPENED_DATE,
       DATE_TRUNC('month', cm.OPENED_DATE)::DATE AS OPENED_MONTH,
       cm.STATUS          AS COMPLAINT_STATUS,
       cm.RESOLUTION_DAYS,
       cm.STATUS = 'RESOLVED' AS IS_RESOLVED,
       cm.STATUS = 'ESCALATED' AS IS_ESCALATED,
       c.SEGMENT,
       c.CUSTOMER_TYPE,
       cm.BRANCH_ID,
       b.BRANCH_NAME,
       b.COUNTRY_CODE,
       b.REGION
FROM PROD_ACME.BRONZE.RSK_COMPLAINTS cm
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = cm.CUSTOMER_ID
JOIN INT_BRANCHES b ON b.BRANCH_ID = cm.BRANCH_ID;

-- AML alerts with the triggering transaction, where there is one.
CREATE OR REPLACE DYNAMIC TABLE INT_AML_ALERTS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: AML alerts with the triggering transaction'
AS
SELECT al.ALERT_ID,
       al.CUSTOMER_ID,
       al.TRANSACTION_ID,
       al.TRANSACTION_ID IS NOT NULL AS HAS_TRANSACTION,
       t.AMOUNT_USD       AS TRANSACTION_AMOUNT_USD,
       t.CHANNEL          AS TRANSACTION_CHANNEL,
       t.CATEGORY         AS TRANSACTION_CATEGORY,
       al.RULE_CODE,
       al.SCORE,
       al.STATUS          AS ALERT_STATUS,
       al.CREATED_DATE,
       DATE_TRUNC('month', al.CREATED_DATE)::DATE AS CREATED_MONTH,
       al.STATUS IN ('OPEN', 'UNDER_REVIEW') AS IS_OPEN,
       al.STATUS = 'SAR_FILED' AS IS_SAR_FILED,
       c.SEGMENT,
       c.CUSTOMER_TYPE,
       c.CREDIT_BAND,
       c.BRANCH_ID,
       c.BRANCH_NAME,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.RSK_AML_ALERTS al
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = al.CUSTOMER_ID
LEFT JOIN INT_TRANSACTIONS t ON t.TRANSACTION_ID = al.TRANSACTION_ID;

-- KYC reviews with the reviewing employee.
CREATE OR REPLACE DYNAMIC TABLE INT_KYC_REVIEWS
    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = WH_ACME_ETL
    REFRESH_MODE = INCREMENTAL
    COMMENT = 'SILVER: KYC reviews with reviewer and outcome'
AS
SELECT k.KYC_ID,
       k.CUSTOMER_ID,
       k.EMPLOYEE_ID,
       e.FULL_NAME        AS REVIEWER_NAME,
       k.REVIEW_DATE,
       DATE_TRUNC('month', k.REVIEW_DATE)::DATE AS REVIEW_MONTH,
       k.RISK_RATING,
       k.OUTCOME,
       k.OUTCOME = 'PASSED' AS IS_PASSED,
       k.RISK_RATING = 'HIGH' AS IS_HIGH_RISK,
       c.SEGMENT,
       c.CUSTOMER_TYPE,
       c.BRANCH_ID,
       c.BRANCH_NAME,
       c.COUNTRY_CODE,
       c.REGION
FROM PROD_ACME.BRONZE.RSK_KYC_REVIEWS k
JOIN INT_CUSTOMERS c ON c.CUSTOMER_ID = k.CUSTOMER_ID
LEFT JOIN INT_EMPLOYEES e ON e.EMPLOYEE_ID = k.EMPLOYEE_ID;


/*-----------------------------------------------------------------------------
  3. Verification

  Nothing refreshes yet: every table is DOWNSTREAM and GOLD does not exist.
  Run 05_gold_dynamic_tables.sql, then come back to these checks. To force a
  refresh now without GOLD, use ALTER DYNAMIC TABLE <name> REFRESH (it
  cascades upstream).
-----------------------------------------------------------------------------*/

-- Resolved refresh mode per table. SHOW DYNAMIC TABLES is the only source of
-- refresh_mode and refresh_mode_reason: the INFORMATION_SCHEMA.DYNAMIC_TABLES
-- table function does not return them, and it has no NAME_PREFIX argument.
-- Every table here should report INCREMENTAL.
SHOW DYNAMIC TABLES IN SCHEMA PROD_ACME.SILVER;

SELECT "name", "target_lag", "refresh_mode", "refresh_mode_reason",
       "scheduling_state", "rows"
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
ORDER BY "name";

-- Lag metrics and the last refresh state come from the table function, which
-- takes NAME (not a prefix) and needs a large RESULT_LIMIT before ORDER BY
-- applies to every table.
SELECT NAME, SCHEMA_NAME, TARGET_LAG_SEC, TARGET_LAG_TYPE,
       SCHEDULING_STATE:state::TEXT AS SCHEDULING_STATE,
       LAST_COMPLETED_REFRESH_STATE, LAST_COMPLETED_REFRESH_STATE_MESSAGE,
       MEAN_LAG_SEC, LATEST_DATA_TIMESTAMP
FROM TABLE(INFORMATION_SCHEMA.DYNAMIC_TABLES(RESULT_LIMIT => 10000))
WHERE DATABASE_NAME = 'PROD_ACME' AND SCHEMA_NAME = 'SILVER'
ORDER BY NAME;

-- Every table must expose BRANCH_ID and COUNTRY_CODE, or the row access
-- policies in 06_rls_and_policies.sql will not resolve (validation check 8)
SELECT t.TABLE_NAME,
       COUNT_IF(c.COLUMN_NAME = 'BRANCH_ID')    AS HAS_BRANCH_ID,
       COUNT_IF(c.COLUMN_NAME = 'COUNTRY_CODE') AS HAS_COUNTRY_CODE
FROM PROD_ACME.INFORMATION_SCHEMA.TABLES t
LEFT JOIN PROD_ACME.INFORMATION_SCHEMA.COLUMNS c
       ON c.TABLE_SCHEMA = t.TABLE_SCHEMA AND c.TABLE_NAME = t.TABLE_NAME
WHERE t.TABLE_SCHEMA = 'SILVER'
GROUP BY t.TABLE_NAME
HAVING HAS_BRANCH_ID = 0 OR HAS_COUNTRY_CODE = 0
ORDER BY t.TABLE_NAME;

-- Reconciliation against BRONZE (run after the first refresh)
SELECT 'INT_CUSTOMERS' AS TABLE_NAME,
       (SELECT COUNT(*) FROM PROD_ACME.BRONZE.CUS_CUSTOMERS) AS BRONZE_ROWS,
       (SELECT COUNT(*) FROM INT_CUSTOMERS) AS SILVER_ROWS
UNION ALL
SELECT 'INT_TRANSACTIONS',
       (SELECT COUNT(*) FROM PROD_ACME.BRONZE.FIN_TRANSACTIONS),
       (SELECT COUNT(*) FROM INT_TRANSACTIONS)
UNION ALL
SELECT 'INT_CARD_TRANSACTIONS',
       (SELECT COUNT(*) FROM PROD_ACME.BRONZE.CRD_CARD_TRANSACTIONS),
       (SELECT COUNT(*) FROM INT_CARD_TRANSACTIONS)
UNION ALL
SELECT 'INT_LOANS',
       (SELECT COUNT(*) FROM PROD_ACME.BRONZE.LND_LOANS),
       (SELECT COUNT(*) FROM INT_LOANS)
UNION ALL
SELECT 'INT_CAMPAIGN_EVENTS',
       (SELECT COUNT(*) FROM PROD_ACME.BRONZE.MKT_CAMPAIGN_EVENTS),
       (SELECT COUNT(*) FROM INT_CAMPAIGN_EVENTS);
