/*=============================================================================
  ACME Bank demo - 07b Data fixes

  Corrects six problems found after the first full build. Each fix has
  a source-script change (so a rebuild is right) and a patch here (so the
  deployed data is right without a rebuild).

  | # | Problem                                              | Fixed in source        | Patched here |
  |---|------------------------------------------------------|------------------------|--------------|
  | 1 | Budgets 12 months long, 5 to 30 times the revenue    | (this script)        | section 1    |
  | 2 | AML alerts and tickets from 2021 still open          | 02_generate_data.sql   | section 2    |
  | 3 | Churn 55 percent: 90-day window on sparse activity   | 05, 07                 | section 3    |
  | 4 | Dates anchored on CURRENT_DATE(), so churn drifts    | 05                     | section 3    |
  | 5 | Sales officers in only 50 of 150 branches            | 02_generate_data.sql   | section 4    |
  | 6 | SILVER frozen since 2026-12-02 by the RLS policies    | 06_rls_and_policies.sql| section 0    |

  Run order: after 06 and 07, with SILVER and GOLD populated. Sections 1 and 2
  change data and run as FR_DATA_ENGINEER, which holds the read-write database
  role and owns the load tasks. Section 3 only lists what to re-run.

  Why a RAW delete and insert for budgets: RAW feeds BRONZE through append-only
  streams, so a budget row can only reach BRONZE as an insert. The BRONZE copy
  is emptied here too, and the load task refills it from the new RAW rows.
  Status and closing-time corrections need no reload: they are applied to the
  same rows in RAW and BRONZE with the same deterministic expression, and an
  append-only stream ignores updates.

  Not fixed, by decision
  - Fee revenue is about 0.3 percent of revenue; loan interest dominates the
    revenue mix. Fixing it means regenerating the FEE transactions.
=============================================================================*/

/*-----------------------------------------------------------------------------
  0. Unfreeze SILVER and GOLD - run this first

  SILVER has not refreshed since 2026-12-02 15:21. INT_CUSTOMERS and
  INT_EMPLOYEES fail with "no longer incrementalizable because of reason
  'Change tracking is not supported on queries with correlated subquery
  expressions'", and every dynamic table downstream was suspended. Nothing
  loaded into BRONZE since then (including sections 1 to 4 below) has reached
  SILVER, GOLD, the semantic views or the app.

  Cause: the row access policies RAP_BRANCH and RAP_COUNTRY look up the
  mapping tables with a correlated EXISTS. A dynamic table that reads a
  protected table (INT_CUSTOMERS and INT_EMPLOYEES read INT_BRANCHES) inlines
  the policy, so its own query contains a correlated subquery and cannot be
  refreshed incrementally. Two changes: the lookup becomes an uncorrelated
  IN (SELECT ...), and the policy starts with IS_ROLE_IN_SESSION of the
  refresh role (FR_DATA_ENGINEER). The first change alone was not enough:
  with only IS_DATABASE_ROLE_IN_SESSION as the bypass, Snowflake did not treat
  the policy as pass-through for the refresh role and kept the subquery.

  ALTER ... SET BODY changes the policy in place, so its tag attachments on
  the SILVER and GOLD schemas stay.
-----------------------------------------------------------------------------*/

USE ROLE FR_BANK_ADMIN;

ALTER ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH SET BODY ->
    IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')
    OR IS_DATABASE_ROLE_IN_SESSION('RL_PII_GEO_FULL_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_BRANCH_MANAGER')
    OR BRANCH_ID IN (
        SELECT m.ALLOWED_BRANCH_ID FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER());

ALTER ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY SET BODY ->
    IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')
    OR IS_DATABASE_ROLE_IN_SESSION('RL_PII_GEO_FULL_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_COUNTRY_DIRECTOR')
    OR COUNTRY_CODE IN (
        SELECT m.ALLOWED_COUNTRY_CODE FROM GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER());

-- Resume every suspended dynamic table, SILVER then GOLD.
USE ROLE FR_DATA_ENGINEER;
USE WAREHOUSE WH_ACME_ETL;

-- Resuming a table that is already active is harmless.
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_BRANCHES RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_EMPLOYEES RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_CUSTOMERS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_CONSENT RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_ACCOUNTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_TRANSACTIONS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_GL_ENTRIES RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_FX_CONVERSIONS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_LOANS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_LOAN_PAYMENTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_CARDS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_CARD_TRANSACTIONS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_OPPORTUNITIES RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_CONTRACTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_CAMPAIGN_EVENTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_SUPPORT_TICKETS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_COMPLAINTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_AML_ALERTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_KYC_REVIEWS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.DIM_CUSTOMER RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.DIM_BRANCH RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.DIM_PRODUCT RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.DIM_EMPLOYEE RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_TRANSACTIONS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_CARD_TRANSACTIONS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_FX_CONVERSIONS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_GL_ENTRIES RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_LOAN_PAYMENTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_CAMPAIGN_EVENTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_OPPORTUNITIES RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_SUPPORT_TICKETS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FCT_AML_ALERTS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.MART_DAILY_KPIS RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.MART_BRANCH_PERFORMANCE RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.MART_FINANCE_PL RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.MART_SALES_PIPELINE RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.MART_MARKETING_ROI RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.MART_RISK_COMPLIANCE RESUME;
ALTER DYNAMIC TABLE PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES RESUME;

-- Refresh the two tables that failed, then look at the result.
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_EMPLOYEES REFRESH;
ALTER DYNAMIC TABLE PROD_ACME.SILVER.INT_CUSTOMERS REFRESH;

-- INT_EMPLOYEES and INT_CUSTOMERS keep the stored message "no longer
-- incrementalizable ... Please recreate", so a refresh will not clear it: they
-- must be recreated. The statements in 04_silver_dynamic_tables.sql carry no
-- schema, so set it first. Running them with GOLD as the current schema creates
-- a copy in GOLD that reads GOLD.INT_BRANCHES and fails.
DROP DYNAMIC TABLE IF EXISTS PROD_ACME.GOLD.INT_BRANCHES;
DROP DYNAMIC TABLE IF EXISTS PROD_ACME.GOLD.INT_EMPLOYEES;
DROP DYNAMIC TABLE IF EXISTS PROD_ACME.GOLD.INT_CUSTOMERS;

USE SCHEMA PROD_ACME.SILVER;
SELECT CURRENT_SCHEMA();   -- must say SILVER

-- Now run, from 04_silver_dynamic_tables.sql, the CREATE OR REPLACE DYNAMIC
-- TABLE statements for INT_EMPLOYEES and then INT_CUSTOMERS. Tables downstream
-- of them reinitialize on their next refresh.

SELECT NAME, STATE, STATE_MESSAGE, REFRESH_START_TIME
FROM TABLE(PROD_ACME.INFORMATION_SCHEMA.DYNAMIC_TABLE_REFRESH_HISTORY(
    NAME_PREFIX => 'PROD_ACME.SILVER.'))
ORDER BY REFRESH_START_TIME DESC LIMIT 10;

USE ROLE FR_DATA_ENGINEER;
USE WAREHOUSE WH_ACME_ETL;
USE DATABASE PROD_ACME;


/*-----------------------------------------------------------------------------
  1. Budgets set from last year's run rate

  The budget table held 12 monthly rows per branch with an amount unrelated to
  what the branch earns, while the mart compared it with all-time revenue, so
  attainment ranged from 0.5 to 29 percent. The new budget covers every month
  that has revenue: a branch factor (0.85 to 1.20) sets how ambitious the plan
  was, a month factor (0.97 to 1.03) adds noise, and operating expense is 50 to
  62 percent of the revenue budget. Attainment then spreads from about 83 to
  118 percent across branches.
-----------------------------------------------------------------------------*/

-- Stop the load so nothing reads the streams while the tables are rebuilt.
ALTER TASK BRONZE.ACME_T_BRONZE_ROOT SUSPEND;

DELETE FROM RAW.FIN_BUDGETS;
DELETE FROM BRONZE.FIN_BUDGETS;

INSERT INTO RAW.FIN_BUDGETS (BRANCH_ID, PERIOD, REVENUE_BUDGET_USD, OPEX_BUDGET_USD)
WITH actual AS (
    SELECT BRANCH_ID,
           DATE_TRUNC('month', KPI_DATE)::DATE AS PERIOD,
           SUM(TOTAL_REVENUE_USD) AS REVENUE_USD
    FROM GOLD.MART_DAILY_KPIS
    GROUP BY 1, 2),
f AS (
    SELECT BRANCH_ID, PERIOD, REVENUE_USD,
           0.85 + 0.35 * MOD(ABS(HASH(BRANCH_ID, 'branch')), 1000) / 1000 AS BRANCH_FACTOR,
           0.97 + 0.06 * MOD(ABS(HASH(BRANCH_ID, PERIOD, 'month')), 1000) / 1000 AS MONTH_NOISE,
           0.50 + 0.12 * MOD(ABS(HASH(BRANCH_ID, 'opex')), 1000) / 1000 AS OPEX_RATIO
    FROM actual)
SELECT BRANCH_ID,
       PERIOD,
       ROUND(REVENUE_USD * BRANCH_FACTOR * MONTH_NOISE, 2),
       ROUND(REVENUE_USD * BRANCH_FACTOR * MONTH_NOISE * OPEX_RATIO, 2)
FROM f;

ALTER TABLE RAW.FIN_BUDGETS SET COMMENT = 'Monthly budget per branch in USD, set from the branch run rate (07b_data_fixes.sql)';

-- Resume the load and run it now so BRONZE refills from the new RAW rows.
ALTER TASK BRONZE.ACME_T_BRONZE_ROOT RESUME;
EXECUTE TASK BRONZE.ACME_T_BRONZE_ROOT;

-- Wait for the FIN domain task, then expect 150 branches and a long history.
-- SELECT COUNT(*) AS ROWS_, COUNT(DISTINCT BRANCH_ID) AS BRANCHES, MIN(PERIOD), MAX(PERIOD)
-- FROM BRONZE.FIN_BUDGETS;


/*-----------------------------------------------------------------------------
  2. AML alerts and tickets are worked down

  Status was drawn independently of age, so 25 percent of the 2021 alerts were
  still OPEN and 60 tickets from 2021 were still unclosed (oldest open: 862
  days). Alerts older than 90 days are closed (92 percent false positive, 8
  percent SAR) and tickets older than 30 days are closed with a handling time
  of 10 minutes up to 1.2 times the SLA, the same rule the generator uses.
  The reference date is the last transaction day of the data set.
-----------------------------------------------------------------------------*/

UPDATE RAW.RSK_AML_ALERTS
SET STATUS = IFF(MOD(ABS(HASH(ALERT_ID, 'aml')), 100) < 92, 'CLOSED_FALSE_POSITIVE', 'SAR_FILED')
WHERE STATUS IN ('OPEN', 'UNDER_REVIEW')
  AND CREATED_DATE < DATEADD(day, -90, (SELECT MAX(TRANSACTION_TS)::DATE FROM RAW.FIN_TRANSACTIONS));

UPDATE BRONZE.RSK_AML_ALERTS
SET STATUS = IFF(MOD(ABS(HASH(ALERT_ID, 'aml')), 100) < 92, 'CLOSED_FALSE_POSITIVE', 'SAR_FILED')
WHERE STATUS IN ('OPEN', 'UNDER_REVIEW')
  AND CREATED_DATE < DATEADD(day, -90, (SELECT MAX(TRANSACTION_TS)::DATE FROM RAW.FIN_TRANSACTIONS));

UPDATE RAW.SUP_SUPPORT_TICKETS t
SET CLOSED_TS = DATEADD(minute, c.MINUTES, t.OPENED_TS),
    SLA_MET = c.MINUTES <= c.SLA_MIN
FROM (
    SELECT TICKET_ID, SLA_MIN,
           10 + MOD(ABS(HASH(TICKET_ID, 'ticket')), CAST(ROUND(SLA_MIN * 1.2) AS INT)) AS MINUTES
    FROM (
        SELECT TICKET_ID,
               CASE PRIORITY WHEN 'URGENT' THEN 240 WHEN 'HIGH' THEN 1440 WHEN 'MEDIUM' THEN 2880 ELSE 7200 END AS SLA_MIN
        FROM RAW.SUP_SUPPORT_TICKETS
        WHERE CLOSED_TS IS NULL
          AND OPENED_TS < DATEADD(day, -30, (SELECT MAX(TRANSACTION_TS)::DATE FROM RAW.FIN_TRANSACTIONS)))) c
WHERE t.TICKET_ID = c.TICKET_ID;

UPDATE BRONZE.SUP_SUPPORT_TICKETS t
SET CLOSED_TS = DATEADD(minute, c.MINUTES, t.OPENED_TS),
    SLA_MET = c.MINUTES <= c.SLA_MIN
FROM (
    SELECT TICKET_ID, SLA_MIN,
           10 + MOD(ABS(HASH(TICKET_ID, 'ticket')), CAST(ROUND(SLA_MIN * 1.2) AS INT)) AS MINUTES
    FROM (
        SELECT TICKET_ID,
               CASE PRIORITY WHEN 'URGENT' THEN 240 WHEN 'HIGH' THEN 1440 WHEN 'MEDIUM' THEN 2880 ELSE 7200 END AS SLA_MIN
        FROM BRONZE.SUP_SUPPORT_TICKETS
        WHERE CLOSED_TS IS NULL
          AND OPENED_TS < DATEADD(day, -30, (SELECT MAX(TRANSACTION_TS)::DATE FROM RAW.FIN_TRANSACTIONS)))) c
WHERE t.TICKET_ID = c.TICKET_ID;

-- Check: no alert older than 90 days and no ticket older than 30 days is open.
-- SELECT COUNT_IF(STATUS IN ('OPEN', 'UNDER_REVIEW')) AS OPEN_ALERTS,
--        COUNT_IF(STATUS IN ('OPEN', 'UNDER_REVIEW') AND CREATED_DATE < DATEADD(day, -90, '2026-11-30')) AS OLD_OPEN
-- FROM BRONZE.RSK_AML_ALERTS;
-- SELECT COUNT_IF(CLOSED_TS IS NULL) AS OPEN_TICKETS,
--        COUNT_IF(CLOSED_TS IS NULL AND OPENED_TS < DATEADD(day, -30, '2026-11-30')) AS OLD_OPEN
-- FROM BRONZE.SUP_SUPPORT_TICKETS;


/*-----------------------------------------------------------------------------
  3. Churn window and reference date

  Customers transact about ten times in six years, so "no transaction in 90
  days" flagged 55 percent of the bank as churned. 05_gold_dynamic_tables.sql
  now flags a customer as churned when closed or inactive for 365 days (about
  22 percent), measures from the last transaction day of the data set instead
  of CURRENT_DATE(), and anchors the 90-day feature windows the same way.
  07_semantic_views.sql carries the new bands (180 to 365 days is at risk).

  A dynamic table's query cannot be altered, so re-run these statements. They
  need no data change. Run them as FR_DATA_ENGINEER with USE SCHEMA
  PROD_ACME.GOLD set first (the statements carry no schema), in this order:

    1. 05_gold_dynamic_tables.sql: the CREATE OR REPLACE DYNAMIC TABLE
       statements for DIM_CUSTOMER, DIM_BRANCH and FEAT_CUSTOMER_FEATURES, then
       the MART_BRANCH_PERFORMANCE statement (it reads DIM_BRANCH).
    2. 06_rls_and_policies.sql section 7: the two ALTER TABLE statements that
       put the join-policy tag back on DIM_CUSTOMER and FEAT_CUSTOMER_FEATURES.
       The row access, aggregation, masking and projection policies come back
       by themselves: they are attached to schema or column tags.
    3. 07_semantic_views.sql in full, as it is idempotent.

  Then refresh the terminal GOLD tables (below) and run sections 4 and 5.
-----------------------------------------------------------------------------*/

-- ALTER DYNAMIC TABLE GOLD.DIM_CUSTOMER REFRESH;
-- ALTER DYNAMIC TABLE GOLD.DIM_BRANCH REFRESH;
-- ALTER DYNAMIC TABLE GOLD.FEAT_CUSTOMER_FEATURES REFRESH;
-- ALTER DYNAMIC TABLE GOLD.MART_BRANCH_PERFORMANCE REFRESH;
-- ALTER DYNAMIC TABLE GOLD.MART_RISK_COMPLIANCE REFRESH;
-- ALTER DYNAMIC TABLE GOLD.MART_DAILY_KPIS REFRESH;


/*-----------------------------------------------------------------------------
  4. Sales officers in every branch

  The generator made an employee a Sales Officer when its id was a multiple
  of 9 and placed employee n in branch ((n - 1) mod 150) + 1, so officers only
  ever landed in branches whose number is a multiple of 3: 50 of 150. Leads,
  and so opportunities, belong to officers, which left 100 branches with no
  pipeline.

  Each country has more officers than branches, so the existing officers are
  spread over the branches of their own country, round robin by employee id.
  Staying inside the country keeps regions, targets and languages unchanged.
  Leads, targets and KYC reviews point at the employee, not at a branch, so
  only REF_EMPLOYEES changes: BRANCH_ID, and MANAGER_ID, which is the branch
  manager's employee id and equals the branch id.
-----------------------------------------------------------------------------*/

CREATE OR REPLACE TEMPORARY TABLE OFFICER_MOVES AS
WITH br AS (
    SELECT BRANCH_ID, COUNTRY_CODE,
           ROW_NUMBER() OVER (PARTITION BY COUNTRY_CODE ORDER BY BRANCH_ID) - 1 AS BN,
           COUNT(*) OVER (PARTITION BY COUNTRY_CODE) AS NB
    FROM RAW.REF_BRANCHES),
off AS (
    SELECT e.EMPLOYEE_ID, b.COUNTRY_CODE,
           ROW_NUMBER() OVER (PARTITION BY b.COUNTRY_CODE ORDER BY e.EMPLOYEE_ID) - 1 AS RN
    FROM RAW.REF_EMPLOYEES e
    JOIN RAW.REF_BRANCHES b ON b.BRANCH_ID = e.BRANCH_ID
    WHERE e.ROLE_TITLE = 'Sales Officer')
SELECT off.EMPLOYEE_ID, br.BRANCH_ID AS NEW_BRANCH_ID
FROM off
JOIN br ON br.COUNTRY_CODE = off.COUNTRY_CODE AND br.BN = MOD(off.RN, br.NB);

UPDATE RAW.REF_EMPLOYEES e
SET BRANCH_ID = m.NEW_BRANCH_ID, MANAGER_ID = m.NEW_BRANCH_ID
FROM OFFICER_MOVES m
WHERE e.EMPLOYEE_ID = m.EMPLOYEE_ID;

UPDATE BRONZE.REF_EMPLOYEES e
SET BRANCH_ID = m.NEW_BRANCH_ID, MANAGER_ID = m.NEW_BRANCH_ID
FROM OFFICER_MOVES m
WHERE e.EMPLOYEE_ID = m.EMPLOYEE_ID;

-- Check: every branch has at least one officer, and no country changed.
-- SELECT COUNT(DISTINCT BRANCH_ID) AS BRANCHES_WITH_OFFICER, COUNT(*) AS OFFICERS
-- FROM BRONZE.REF_EMPLOYEES WHERE ROLE_TITLE = 'Sales Officer';   -- expect 150 and 206

-- Let SILVER and GOLD pick it up, then check the pipeline mart covers 150 branches:
-- ALTER DYNAMIC TABLE GOLD.MART_SALES_PIPELINE REFRESH;
-- SELECT COUNT(DISTINCT BRANCH_ID) FROM GOLD.MART_SALES_PIPELINE;
-- ALTER DYNAMIC TABLE GOLD.DIM_EMPLOYEE REFRESH;


/*-----------------------------------------------------------------------------
  5. Verification, after the refreshes
-----------------------------------------------------------------------------*/

-- 5.1 Budget attainment now spreads around 100 percent (was 0.5 to 29).
SELECT COUNT(*) AS BRANCHES,
       ROUND(MIN(BUDGET_ATTAINMENT), 3) AS MIN_ATTAINMENT,
       ROUND(MEDIAN(BUDGET_ATTAINMENT), 3) AS MEDIAN_ATTAINMENT,
       ROUND(MAX(BUDGET_ATTAINMENT), 3) AS MAX_ATTAINMENT
FROM GOLD.MART_BRANCH_PERFORMANCE
WHERE REVENUE_BUDGET_USD > 0;

-- 5.2 Churn is about 22 percent (was 55) and at-risk customers exist.
SELECT ROUND(AVG(IFF(IS_CHURNED, 1, 0)), 3) AS CHURN_RATE,
       COUNT_IF(NOT IS_CHURNED AND DAYS_SINCE_LAST_TRANSACTION BETWEEN 180 AND 365) AS AT_RISK
FROM GOLD.DIM_CUSTOMER;

-- 5.3 The backlog is recent: oldest open alert and ticket, in days.
SELECT (SELECT MAX(DATEDIFF(day, CREATED_DATE, '2026-11-30')) FROM GOLD.FCT_AML_ALERTS WHERE IS_OPEN) AS OLDEST_OPEN_ALERT_DAYS,
       (SELECT MAX(DATEDIFF(day, OPENED_DATE, '2026-11-30')) FROM GOLD.FCT_SUPPORT_TICKETS WHERE IS_OPEN) AS OLDEST_OPEN_TICKET_DAYS;

-- 5.4 Every branch has a pipeline (was 50 of 150).
SELECT COUNT(DISTINCT BRANCH_ID) AS BRANCHES_WITH_PIPELINE FROM GOLD.MART_SALES_PIPELINE;
