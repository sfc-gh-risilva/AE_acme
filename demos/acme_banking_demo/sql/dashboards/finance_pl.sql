/*=============================================================================
  ACME Bank demo - Finance and P&L dashboard

  Audience: CFO and controllers. Role: FR_CFO_FINANCE (GOLD read,
  RL_DB_PART_AR so PII is partially masked). Warehouse: WH_ACME_BI.

  Reads MART_FINANCE_PL, MART_DAILY_KPIS and MART_BRANCH_PERFORMANCE.
  All amounts are USD: the ledger holds ten local currencies, so only the
  USD columns are comparable across countries. Tile 7 shows why.

  ACCOUNT_TYPE is LIABILITY for every deposit ledger account in the demo
  chart of accounts, so the P&L here is a deposit-side view rather than a
  full income statement.
=============================================================================*/

USE ROLE FR_CFO_FINANCE;
USE WAREHOUSE WH_ACME_BI;
USE DATABASE PROD_ACME;
USE SCHEMA GOLD;


/*--- Tile 1: position scorecards ------------------------------- scorecard --*/
SELECT ROUND(SUM(DEPOSITS_USD) / 1e6, 1)          AS DEPOSITS_USD_M,
       ROUND(SUM(LOANS_OUTSTANDING_USD) / 1e6, 1) AS LOANS_USD_M,
       ROUND(SUM(TOTAL_REVENUE_USD) / 1e6, 2)     AS REVENUE_USD_M,
       ROUND(SUM(NET_INTEREST_USD) / 1e6, 2)      AS NET_INTEREST_USD_M,
       ROUND(SUM(REVENUE_BUDGET_USD) / 1e6, 1)    AS REVENUE_BUDGET_USD_M,
       ROUND(DIV0(SUM(TOTAL_REVENUE_USD), NULLIF(SUM(REVENUE_BUDGET_USD), 0)) * 100, 1)
           AS BUDGET_ATTAINMENT_PCT
FROM MART_BRANCH_PERFORMANCE;


/*--- Tile 2: ledger movement by month and account ------------- line chart --*/
SELECT ENTRY_MONTH,
       ACCOUNT_NAME,
       ROUND(SUM(NET_AMOUNT_USD), 2) AS NET_USD
FROM MART_FINANCE_PL
WHERE ENTRY_MONTH >= DATEADD(month, -24, DATE_TRUNC('month', CURRENT_DATE()))
GROUP BY ENTRY_MONTH, ACCOUNT_NAME
ORDER BY ENTRY_MONTH, ACCOUNT_NAME;


/*--- Tile 3: credits vs debits by month ----------------------- bar chart ---*/
SELECT ENTRY_MONTH,
       ROUND(SUM(CREDIT_USD), 2)                   AS CREDIT_USD,
       ROUND(SUM(DEBIT_USD), 2)                    AS DEBIT_USD,
       ROUND(SUM(CREDIT_USD) - SUM(DEBIT_USD), 2)  AS NET_USD,
       SUM(ENTRIES_COUNT)                          AS ENTRIES
FROM MART_FINANCE_PL
WHERE ENTRY_MONTH >= DATEADD(month, -24, DATE_TRUNC('month', CURRENT_DATE()))
GROUP BY ENTRY_MONTH
ORDER BY ENTRY_MONTH;


/*--- Tile 4: revenue vs budget by branch ----------------------- table ------*/
SELECT BRANCH_NAME, COUNTRY_CODE, REGION,
       ROUND(TOTAL_REVENUE_USD, 2)       AS REVENUE_USD,
       ROUND(REVENUE_BUDGET_USD, 2)      AS BUDGET_USD,
       ROUND(TOTAL_REVENUE_USD - REVENUE_BUDGET_USD, 2) AS VARIANCE_USD,
       ROUND(BUDGET_ATTAINMENT * 100, 1) AS ATTAINMENT_PCT,
       ROUND(OPEX_BUDGET_USD, 2)         AS OPEX_BUDGET_USD
FROM MART_BRANCH_PERFORMANCE
ORDER BY ATTAINMENT_PCT DESC;


/*--- Tile 5: revenue mix by month ----------------------------- bar chart ---*/
SELECT KPI_MONTH,
       ROUND(SUM(FEE_REVENUE_USD), 2)            AS FEES_USD,
       ROUND(SUM(FX_SPREAD_REVENUE_USD), 2)      AS FX_SPREAD_USD,
       ROUND(SUM(LOAN_INTEREST_RECEIVED_USD), 2) AS LOAN_INTEREST_USD,
       ROUND(SUM(NET_INTEREST_USD), 2)           AS NET_INTEREST_USD
FROM MART_DAILY_KPIS
WHERE KPI_DATE >= DATEADD(month, -24, CURRENT_DATE())
GROUP BY KPI_MONTH
ORDER BY KPI_MONTH;


/*--- Tile 6: deposit flows by country ------------------------- bar chart ---*/
SELECT COUNTRY_CODE,
       ROUND(SUM(INFLOW_USD) / 1e6, 2)  AS INFLOW_USD_M,
       ROUND(SUM(OUTFLOW_USD) / 1e6, 2) AS OUTFLOW_USD_M,
       ROUND((SUM(INFLOW_USD) - SUM(OUTFLOW_USD)) / 1e6, 2) AS NET_FLOW_USD_M
FROM MART_DAILY_KPIS
GROUP BY COUNTRY_CODE
ORDER BY NET_FLOW_USD_M DESC;


/*--- Tile 7: ledger by country and account type ---------------- table ------*/
-- Grouped by ACCOUNT_TYPE as well as country: the ledger spans ten local
-- currencies, so only the USD figure is comparable.
SELECT COUNTRY_CODE, ACCOUNT_TYPE, ACCOUNT_NAME,
       SUM(ENTRIES_COUNT)            AS ENTRIES,
       ROUND(SUM(NET_AMOUNT_USD), 2) AS NET_USD
FROM MART_FINANCE_PL
GROUP BY COUNTRY_CODE, ACCOUNT_TYPE, ACCOUNT_NAME
ORDER BY COUNTRY_CODE, ACCOUNT_NAME;


/*--- Tile 8: late loan payments by month ---------------------- line chart --*/
SELECT KPI_MONTH,
       SUM(LATE_PAYMENTS) AS LATE_PAYMENTS,
       ROUND(SUM(LOAN_PRINCIPAL_RECEIVED_USD), 2) AS PRINCIPAL_RECEIVED_USD,
       ROUND(SUM(LOAN_INTEREST_RECEIVED_USD), 2)  AS INTEREST_RECEIVED_USD
FROM MART_DAILY_KPIS
WHERE KPI_DATE >= DATEADD(month, -24, CURRENT_DATE())
GROUP BY KPI_MONTH
ORDER BY KPI_MONTH;
