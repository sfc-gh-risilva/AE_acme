/*=============================================================================
  ACME Bank demo - Sales pipeline dashboard

  Audience: sales managers. Role: FR_SALES_MANAGER (GOLD read,
  RL_DB_PART_AR). Warehouse: WH_ACME_BI.

  Reads MART_SALES_PIPELINE and DIM_EMPLOYEE. DIM_EMPLOYEE holds employee
  names and emails, which carry the QUASI_ID tag, so FULL_NAME arrives
  partially masked for this role (first initial, masked email). That is the
  intended behaviour: a sales manager sees attainment per officer without
  needing their contact details.

  CLOSE_MONTH is NULL for opportunities with no close date, so the trend
  tiles filter it out rather than plotting an empty bucket.
=============================================================================*/

USE ROLE FR_SALES_MANAGER;
USE WAREHOUSE WH_ACME_BI;
USE DATABASE PROD_ACME;
USE SCHEMA GOLD;


/*--- Tile 1: pipeline scorecards ------------------------------- scorecard --*/
SELECT SUM(OPPORTUNITIES_COUNT)                       AS OPPORTUNITIES,
       ROUND(SUM(OPEN_PIPELINE_USD) / 1e6, 2)         AS OPEN_PIPELINE_USD_M,
       ROUND(SUM(WEIGHTED_PIPELINE_USD) / 1e6, 2)     AS WEIGHTED_PIPELINE_USD_M,
       ROUND(SUM(WON_AMOUNT_USD) / 1e6, 2)            AS WON_USD_M,
       SUM(WON_COUNT)                                 AS WON,
       SUM(LOST_COUNT)                                AS LOST,
       ROUND(DIV0(SUM(WON_COUNT), NULLIF(SUM(WON_COUNT) + SUM(LOST_COUNT), 0)) * 100, 1)
           AS WIN_RATE_PCT
FROM MART_SALES_PIPELINE;


/*--- Tile 2: won amount and pipeline by month ----------------- line chart --*/
SELECT CLOSE_MONTH,
       ROUND(SUM(WON_AMOUNT_USD), 2)      AS WON_USD,
       ROUND(SUM(PIPELINE_AMOUNT_USD), 2) AS PIPELINE_USD,
       ROUND(SUM(WEIGHTED_PIPELINE_USD), 2) AS WEIGHTED_USD
FROM MART_SALES_PIPELINE
WHERE CLOSE_MONTH IS NOT NULL
  AND CLOSE_MONTH >= DATEADD(month, -24, DATE_TRUNC('month', CURRENT_DATE()))
GROUP BY CLOSE_MONTH
ORDER BY CLOSE_MONTH;


/*--- Tile 3: win rate by product family ----------------------- bar chart ---*/
SELECT PRODUCT_FAMILY,
       SUM(OPPORTUNITIES_COUNT) AS OPPORTUNITIES,
       SUM(WON_COUNT)           AS WON,
       SUM(LOST_COUNT)          AS LOST,
       ROUND(DIV0(SUM(WON_COUNT), NULLIF(SUM(WON_COUNT) + SUM(LOST_COUNT), 0)) * 100, 1)
           AS WIN_RATE_PCT,
       ROUND(SUM(WON_AMOUNT_USD), 2) AS WON_USD
FROM MART_SALES_PIPELINE
GROUP BY PRODUCT_FAMILY
ORDER BY WON_USD DESC;


/*--- Tile 4: pipeline by region ------------------------------- bar chart ---*/
SELECT REGION,
       ROUND(SUM(OPEN_PIPELINE_USD) / 1e6, 2)     AS OPEN_PIPELINE_USD_M,
       ROUND(SUM(WEIGHTED_PIPELINE_USD) / 1e6, 2) AS WEIGHTED_USD_M,
       ROUND(SUM(WON_AMOUNT_USD) / 1e6, 2)        AS WON_USD_M,
       SUM(OPPORTUNITIES_COUNT)                   AS OPPORTUNITIES
FROM MART_SALES_PIPELINE
GROUP BY REGION
ORDER BY WEIGHTED_USD_M DESC;


/*--- Tile 5: lead source effectiveness ------------------------- table ------*/
SELECT LEAD_SOURCE,
       SUM(OPPORTUNITIES_COUNT)      AS OPPORTUNITIES,
       SUM(WON_COUNT)                AS WON,
       ROUND(DIV0(SUM(WON_COUNT), NULLIF(SUM(WON_COUNT) + SUM(LOST_COUNT), 0)) * 100, 1)
           AS WIN_RATE_PCT,
       ROUND(SUM(WON_AMOUNT_USD), 2) AS WON_USD,
       ROUND(DIV0(SUM(WON_AMOUNT_USD), NULLIF(SUM(WON_COUNT), 0)), 2) AS AVG_DEAL_USD
FROM MART_SALES_PIPELINE
GROUP BY LEAD_SOURCE
ORDER BY WON_USD DESC;


/*--- Tile 6: top sales officers by attainment ------------------ table ------*/
-- FULL_NAME and EMAIL are masked for this role; EMPLOYEE_ID identifies the
-- officer without exposing contact details.
SELECT EMPLOYEE_ID,
       FULL_NAME,
       BRANCH_NAME,
       COUNTRY_CODE,
       OPPORTUNITIES_COUNT,
       WON_COUNT,
       ROUND(WIN_RATE * 100, 1)          AS WIN_RATE_PCT,
       ROUND(WON_AMOUNT_USD, 2)          AS WON_USD,
       ROUND(TARGET_AMOUNT_USD, 2)       AS TARGET_USD,
       ROUND(TARGET_ATTAINMENT * 100, 1) AS ATTAINMENT_PCT
FROM DIM_EMPLOYEE
WHERE ROLE_TITLE = 'Sales Officer'
  AND TARGET_AMOUNT_USD > 0
ORDER BY ATTAINMENT_PCT DESC
LIMIT 20;


/*--- Tile 7: attainment distribution by region ---------------- bar chart ---*/
SELECT REGION,
       COUNT(*)                                AS SALES_OFFICERS,
       ROUND(AVG(TARGET_ATTAINMENT) * 100, 1)  AS AVG_ATTAINMENT_PCT,
       COUNT_IF(TARGET_ATTAINMENT >= 1)        AS AT_OR_ABOVE_TARGET,
       COUNT_IF(TARGET_ATTAINMENT < 0.5)       AS BELOW_HALF_TARGET
FROM DIM_EMPLOYEE
WHERE ROLE_TITLE = 'Sales Officer' AND TARGET_AMOUNT_USD > 0
GROUP BY REGION
ORDER BY AVG_ATTAINMENT_PCT DESC;


/*--- Tile 8: open pipeline by country and product ------------- heatmap -----*/
SELECT COUNTRY_CODE, PRODUCT_FAMILY,
       ROUND(SUM(OPEN_PIPELINE_USD), 2) AS OPEN_PIPELINE_USD
FROM MART_SALES_PIPELINE
GROUP BY COUNTRY_CODE, PRODUCT_FAMILY
ORDER BY COUNTRY_CODE, OPEN_PIPELINE_USD DESC;
