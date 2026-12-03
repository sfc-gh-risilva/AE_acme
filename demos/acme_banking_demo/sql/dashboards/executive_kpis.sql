/*=============================================================================
  ACME Bank demo - Executive KPIs dashboard

  Audience: executives and the board. Roles: FR_APP_CONSUMER (GOLD read only)
  or FR_CFO_FINANCE. Warehouse: WH_ACME_BI.

  Reads MART_DAILY_KPIS and MART_BRANCH_PERFORMANCE only, so no PII and no
  CUSTOMER_ID: the aggregation and join policies never come into play and the
  tiles work for every role that can read GOLD.

  Governance angle for the demo: run the same tile as FR_APP_CONSUMER and as
  FR_BRANCH_MANAGER. The numbers shrink to the manager's mapped branches
  because the row access policy filters the mart, not the query. Nothing in
  these queries mentions a branch filter.

  Assemble in Snowsight: New Dashboard, then one tile per query below. The
  chart type in each comment is a suggestion, not something SQL controls.
=============================================================================*/

USE ROLE FR_APP_CONSUMER;
USE WAREHOUSE WH_ACME_BI;
USE DATABASE PROD_ACME;
USE SCHEMA GOLD;


/*--- Tile 1: headline scorecards ------------------------------- scorecard --*/
SELECT SUM(CUSTOMERS_COUNT)                  AS CUSTOMERS,
       COUNT(*)                              AS BRANCHES,
       ROUND(SUM(DEPOSITS_USD) / 1e6, 1)     AS DEPOSITS_USD_M,
       ROUND(SUM(LOANS_OUTSTANDING_USD) / 1e6, 1) AS LOANS_USD_M,
       ROUND(SUM(TOTAL_REVENUE_USD) / 1e6, 2)     AS REVENUE_USD_M,
       ROUND(AVG(CHURN_RATE) * 100, 1)       AS AVG_CHURN_RATE_PCT
FROM MART_BRANCH_PERFORMANCE;


/*--- Tile 2: revenue by month --------------------------------- line chart --*/
SELECT KPI_MONTH,
       ROUND(SUM(TOTAL_REVENUE_USD), 2)        AS REVENUE_USD,
       ROUND(SUM(FEE_REVENUE_USD), 2)          AS FEE_REVENUE_USD,
       ROUND(SUM(FX_SPREAD_REVENUE_USD), 2)    AS FX_SPREAD_USD,
       ROUND(SUM(LOAN_INTEREST_RECEIVED_USD), 2) AS LOAN_INTEREST_USD
FROM MART_DAILY_KPIS
WHERE KPI_DATE >= DATEADD(month, -24, CURRENT_DATE())
GROUP BY KPI_MONTH
ORDER BY KPI_MONTH;


/*--- Tile 3: transaction volume by country -------------------- bar chart ---*/
SELECT COUNTRY_CODE,
       ROUND(SUM(TRANSACTION_VOLUME_USD) / 1e6, 1) AS VOLUME_USD_M,
       SUM(TRANSACTIONS_COUNT)                     AS TRANSACTIONS
FROM MART_DAILY_KPIS
GROUP BY COUNTRY_CODE
ORDER BY VOLUME_USD_M DESC;


/*--- Tile 4: deposits and lending by region ------------------- bar chart ---*/
SELECT REGION,
       ROUND(SUM(DEPOSITS_USD) / 1e6, 1)          AS DEPOSITS_USD_M,
       ROUND(SUM(LOANS_OUTSTANDING_USD) / 1e6, 1) AS LOANS_USD_M,
       SUM(CUSTOMERS_COUNT)                       AS CUSTOMERS
FROM MART_BRANCH_PERFORMANCE
GROUP BY REGION
ORDER BY DEPOSITS_USD_M DESC;


/*--- Tile 5: card spend and FX volume by month ---------------- line chart --*/
SELECT KPI_MONTH,
       ROUND(SUM(CARD_SPEND_USD), 2) AS CARD_SPEND_USD,
       ROUND(SUM(FX_VOLUME_USD), 2)  AS FX_VOLUME_USD,
       SUM(FX_CONVERSIONS_COUNT)     AS FX_CONVERSIONS
FROM MART_DAILY_KPIS
WHERE KPI_DATE >= DATEADD(month, -24, CURRENT_DATE())
GROUP BY KPI_MONTH
ORDER BY KPI_MONTH;


/*--- Tile 6: daily active customers --------------------------- line chart --*/
SELECT KPI_DATE,
       SUM(ACTIVE_CUSTOMERS) AS ACTIVE_CUSTOMERS,
       SUM(TRANSACTIONS_COUNT) AS TRANSACTIONS
FROM MART_DAILY_KPIS
WHERE KPI_DATE >= DATEADD(day, -90, CURRENT_DATE())
GROUP BY KPI_DATE
ORDER BY KPI_DATE;


/*--- Tile 7: top 10 branches by revenue ------------------------ table ------*/
SELECT BRANCH_NAME, COUNTRY_CODE, REGION,
       CUSTOMERS_COUNT,
       ROUND(DEPOSITS_USD / 1e6, 2)     AS DEPOSITS_USD_M,
       ROUND(TOTAL_REVENUE_USD, 2)      AS REVENUE_USD,
       ROUND(BUDGET_ATTAINMENT * 100, 1) AS BUDGET_ATTAINMENT_PCT,
       ROUND(CHURN_RATE * 100, 1)       AS CHURN_RATE_PCT
FROM MART_BRANCH_PERFORMANCE
ORDER BY TOTAL_REVENUE_USD DESC
LIMIT 10;


/*--- Tile 8: churn rate by region ----------------------------- bar chart ---*/
SELECT REGION,
       SUM(CUSTOMERS_COUNT)   AS CUSTOMERS,
       SUM(CHURNED_CUSTOMERS) AS CHURNED,
       ROUND(DIV0(SUM(CHURNED_CUSTOMERS), NULLIF(SUM(CUSTOMERS_COUNT), 0)) * 100, 1)
           AS CHURN_RATE_PCT
FROM MART_BRANCH_PERFORMANCE
GROUP BY REGION
ORDER BY CHURN_RATE_PCT DESC;
