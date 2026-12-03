/*=============================================================================
  ACME Bank demo - Marketing ROI dashboard

  Audience: marketing analysts. Role: FR_MARKETING_ANALYST (GOLD read, no
  PII database roles, so every PII column is fully masked). Warehouse:
  WH_ACME_BI.

  Reads MART_MARKETING_ROI only. That matters for this role in particular:
  it also carries the join policy on DIM_CUSTOMER and FEAT_CUSTOMER_FEATURES,
  so it cannot list the customer base. Every tile here works because the mart
  is pre-aggregated per campaign and has no CUSTOMER_ID.

  Governance angle: contrast tile 8 (allowed, joins on CUSTOMER_ID) with a
  bare SELECT * FROM DIM_CUSTOMER as this role, which the join policy blocks.

  Caveat on ROI: campaign budget is per campaign, but the mart has one row per
  campaign and country, so the mart divides the budget across the countries a
  campaign reached. Summing ROI across rows is therefore meaningless; the
  tiles below recompute it from revenue and budget at the level being shown.
=============================================================================*/

USE ROLE FR_MARKETING_ANALYST;
USE WAREHOUSE WH_ACME_BI;
USE DATABASE PROD_ACME;
USE SCHEMA GOLD;


/*--- Tile 1: funnel scorecards --------------------------------- scorecard --*/
SELECT COUNT(DISTINCT CAMPAIGN_ID)        AS CAMPAIGNS,
       SUM(IMPRESSIONS)                   AS IMPRESSIONS,
       SUM(CLICKS)                        AS CLICKS,
       SUM(CONVERSIONS)                   AS CONVERSIONS,
       SUM(CUSTOMERS_REACHED)             AS CUSTOMERS_REACHED,
       ROUND(DIV0(SUM(CLICKS), NULLIF(SUM(IMPRESSIONS), 0)) * 100, 2)   AS CTR_PCT,
       ROUND(DIV0(SUM(CONVERSIONS), NULLIF(SUM(CLICKS), 0)) * 100, 2)   AS CONVERSION_PCT,
       ROUND(SUM(REVENUE_USD), 2)         AS REVENUE_USD
FROM MART_MARKETING_ROI;


/*--- Tile 2: funnel by channel --------------------------------- bar chart --*/
SELECT CAMPAIGN_CHANNEL,
       SUM(IMPRESSIONS) AS IMPRESSIONS,
       SUM(CLICKS)      AS CLICKS,
       SUM(CONVERSIONS) AS CONVERSIONS,
       ROUND(DIV0(SUM(CLICKS), NULLIF(SUM(IMPRESSIONS), 0)) * 100, 2) AS CTR_PCT,
       ROUND(DIV0(SUM(CONVERSIONS), NULLIF(SUM(CLICKS), 0)) * 100, 2) AS CONVERSION_PCT
FROM MART_MARKETING_ROI
GROUP BY CAMPAIGN_CHANNEL
ORDER BY IMPRESSIONS DESC;


/*--- Tile 3: revenue and ROI by channel ------------------------ bar chart --*/
-- ROI recomputed at channel level rather than averaged from the row-level ROI.
SELECT CAMPAIGN_CHANNEL,
       ROUND(SUM(REVENUE_USD), 2) AS REVENUE_USD,
       ROUND(SUM(BUDGET_USD), 2)  AS BUDGET_SHARE_USD,
       ROUND(DIV0(SUM(REVENUE_USD) - SUM(BUDGET_USD), NULLIF(SUM(BUDGET_USD), 0)), 2) AS ROI
FROM MART_MARKETING_ROI
GROUP BY CAMPAIGN_CHANNEL
ORDER BY ROI DESC;


/*--- Tile 4: top 15 campaigns by ROI --------------------------- table ------*/
SELECT CAMPAIGN_NAME, CAMPAIGN_CHANNEL,
       SUM(IMPRESSIONS)           AS IMPRESSIONS,
       SUM(CONVERSIONS)           AS CONVERSIONS,
       SUM(CUSTOMERS_REACHED)     AS CUSTOMERS_REACHED,
       ROUND(SUM(REVENUE_USD), 2) AS REVENUE_USD,
       ROUND(SUM(BUDGET_USD), 2)  AS BUDGET_USD,
       ROUND(DIV0(SUM(REVENUE_USD) - SUM(BUDGET_USD), NULLIF(SUM(BUDGET_USD), 0)), 2) AS ROI
FROM MART_MARKETING_ROI
GROUP BY CAMPAIGN_ID, CAMPAIGN_NAME, CAMPAIGN_CHANNEL
HAVING SUM(BUDGET_USD) > 0
ORDER BY ROI DESC
LIMIT 15;


/*--- Tile 5: campaigns losing money --------------------------- table ------*/
SELECT CAMPAIGN_NAME, CAMPAIGN_CHANNEL,
       ROUND(SUM(REVENUE_USD), 2) AS REVENUE_USD,
       ROUND(SUM(BUDGET_USD), 2)  AS BUDGET_USD,
       ROUND(SUM(REVENUE_USD) - SUM(BUDGET_USD), 2) AS NET_USD,
       ROUND(DIV0(SUM(REVENUE_USD) - SUM(BUDGET_USD), NULLIF(SUM(BUDGET_USD), 0)), 2) AS ROI
FROM MART_MARKETING_ROI
GROUP BY CAMPAIGN_ID, CAMPAIGN_NAME, CAMPAIGN_CHANNEL
HAVING SUM(BUDGET_USD) > 0 AND SUM(REVENUE_USD) < SUM(BUDGET_USD)
ORDER BY NET_USD
LIMIT 15;


/*--- Tile 6: reach and revenue by country ---------------------- bar chart --*/
SELECT COUNTRY_CODE,
       SUM(CUSTOMERS_REACHED)     AS CUSTOMERS_REACHED,
       SUM(CONVERSIONS)           AS CONVERSIONS,
       ROUND(SUM(REVENUE_USD), 2) AS REVENUE_USD,
       ROUND(DIV0(SUM(REVENUE_USD), NULLIF(SUM(CONVERSIONS), 0)), 2) AS REVENUE_PER_CONVERSION_USD
FROM MART_MARKETING_ROI
GROUP BY COUNTRY_CODE
ORDER BY REVENUE_USD DESC;


/*--- Tile 7: campaigns running by start month ----------------- line chart --*/
SELECT DATE_TRUNC('month', START_DATE)::DATE AS START_MONTH,
       COUNT(DISTINCT CAMPAIGN_ID) AS CAMPAIGNS,
       ROUND(SUM(BUDGET_USD), 2)   AS BUDGET_USD,
       ROUND(SUM(REVENUE_USD), 2)  AS REVENUE_USD
FROM MART_MARKETING_ROI
GROUP BY START_MONTH
ORDER BY START_MONTH;


/*--- Tile 8: conversion by customer segment -------------------- table ------*/
-- The join policy requires DIM_CUSTOMER to be joined on CUSTOMER_ID, so this
-- works while a bare SELECT on DIM_CUSTOMER does not. Grouping also satisfies
-- the aggregation policy's minimum group size.
SELECT c.SEGMENT,
       COUNT(DISTINCT e.CUSTOMER_ID) AS CUSTOMERS,
       COUNT_IF(e.IS_CONVERSION)     AS CONVERSIONS,
       ROUND(SUM(e.REVENUE_USD), 2)  AS REVENUE_USD
FROM FCT_CAMPAIGN_EVENTS e
JOIN DIM_CUSTOMER c ON c.CUSTOMER_ID = e.CUSTOMER_ID
GROUP BY c.SEGMENT
ORDER BY REVENUE_USD DESC;
