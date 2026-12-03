/*=============================================================================
  ACME Bank demo - Risk and compliance dashboard

  Audience: risk and compliance officers. Role: FR_RISK_COMPLIANCE, which
  holds RL_DB_DDM_FULL_AR (unmasked PII) and RL_PII_GEO_FULL_AR (all rows,
  every country). Warehouse: WH_ACME_BI.

  Reads MART_RISK_COMPLIANCE, plus FCT_AML_ALERTS and DIM_CUSTOMER for the
  case-level tiles. This is the one dashboard whose audience is meant to see
  customer identities: tile 7 lists named customers behind open AML alerts,
  which is exactly what the masking policies deny every other role.

  Governance angle: run tile 7 as FR_RISK_COMPLIANCE, then as
  FR_CFO_FINANCE. The CFO gets the same rows with masked names, because the
  masking policy is on the column rather than on the dashboard.

  NPL ratio: recompute from the USD columns rather than averaging NPL_RATIO
  across rows, so each month is weighted by its outstanding balance.
=============================================================================*/

USE ROLE FR_RISK_COMPLIANCE;
USE WAREHOUSE WH_ACME_BI;
USE DATABASE PROD_ACME;
USE SCHEMA GOLD;


/*--- Tile 1: risk scorecards ----------------------------------- scorecard --*/
SELECT SUM(AML_ALERTS)                             AS AML_ALERTS,
       SUM(AML_ALERTS_OPEN)                        AS AML_OPEN,
       SUM(SAR_FILED)                              AS SAR_FILED,
       SUM(COMPLAINTS)                             AS COMPLAINTS,
       SUM(KYC_HIGH_RISK)                          AS KYC_HIGH_RISK,
       SUM(NPL_COUNT)                              AS NPL_LOANS,
       ROUND(DIV0(SUM(NPL_OUTSTANDING_USD), NULLIF(SUM(LOANS_OUTSTANDING_USD), 0)) * 100, 2)
           AS NPL_RATIO_PCT
FROM MART_RISK_COMPLIANCE;


/*--- Tile 2: NPL ratio by month ------------------------------- line chart --*/
SELECT RISK_MONTH,
       ROUND(SUM(LOANS_OUTSTANDING_USD) / 1e6, 2) AS LOANS_USD_M,
       ROUND(SUM(NPL_OUTSTANDING_USD) / 1e6, 2)   AS NPL_USD_M,
       ROUND(DIV0(SUM(NPL_OUTSTANDING_USD), NULLIF(SUM(LOANS_OUTSTANDING_USD), 0)) * 100, 2)
           AS NPL_RATIO_PCT
FROM MART_RISK_COMPLIANCE
WHERE RISK_MONTH >= DATEADD(month, -24, DATE_TRUNC('month', CURRENT_DATE()))
GROUP BY RISK_MONTH
ORDER BY RISK_MONTH;


/*--- Tile 3: AML alerts by month ------------------------------ bar chart ---*/
SELECT RISK_MONTH,
       SUM(AML_ALERTS)      AS ALERTS,
       SUM(AML_ALERTS_OPEN) AS OPEN_ALERTS,
       SUM(SAR_FILED)       AS SAR_FILED,
       ROUND(AVG(AVG_ALERT_SCORE), 1) AS AVG_SCORE
FROM MART_RISK_COMPLIANCE
WHERE RISK_MONTH >= DATEADD(month, -24, DATE_TRUNC('month', CURRENT_DATE()))
GROUP BY RISK_MONTH
ORDER BY RISK_MONTH;


/*--- Tile 4: NPL ratio by country ----------------------------- bar chart ---*/
SELECT COUNTRY_CODE,
       ROUND(SUM(LOANS_OUTSTANDING_USD) / 1e6, 2) AS LOANS_USD_M,
       ROUND(SUM(NPL_OUTSTANDING_USD) / 1e6, 2)   AS NPL_USD_M,
       SUM(NPL_COUNT)                             AS NPL_LOANS,
       ROUND(DIV0(SUM(NPL_OUTSTANDING_USD), NULLIF(SUM(LOANS_OUTSTANDING_USD), 0)) * 100, 2)
           AS NPL_RATIO_PCT
FROM MART_RISK_COMPLIANCE
GROUP BY COUNTRY_CODE
ORDER BY NPL_RATIO_PCT DESC;


/*--- Tile 5: AML alerts by rule ------------------------------- bar chart ---*/
SELECT RULE_CODE,
       COUNT(*)                     AS ALERTS,
       COUNT_IF(IS_OPEN)            AS OPEN_ALERTS,
       COUNT_IF(IS_SAR_FILED)       AS SAR_FILED,
       ROUND(AVG(SCORE), 1)         AS AVG_SCORE,
       ROUND(SUM(TRANSACTION_AMOUNT_USD), 2) AS TRIGGERING_VOLUME_USD
FROM FCT_AML_ALERTS
GROUP BY RULE_CODE
ORDER BY ALERTS DESC;


/*--- Tile 6: complaints and KYC by country --------------------- table ------*/
SELECT COUNTRY_CODE,
       SUM(COMPLAINTS)                   AS COMPLAINTS,
       SUM(COMPLAINTS_ESCALATED)         AS ESCALATED,
       ROUND(AVG(AVG_RESOLUTION_DAYS), 1) AS AVG_RESOLUTION_DAYS,
       SUM(KYC_REVIEWS)                  AS KYC_REVIEWS,
       SUM(KYC_HIGH_RISK)                AS KYC_HIGH_RISK,
       SUM(KYC_NOT_PASSED)               AS KYC_NOT_PASSED
FROM MART_RISK_COMPLIANCE
GROUP BY COUNTRY_CODE
ORDER BY COMPLAINTS DESC;


/*--- Tile 7: open AML cases, named ----------------------------- table ------*/
-- The investigation tile. FR_RISK_COMPLIANCE sees real names and national
-- IDs; every other role sees the same rows with those columns masked, and
-- NATIONAL_ID is not in GOLD at all (projection policy), so case work that
-- needs it goes to SILVER.INT_CUSTOMERS.
SELECT a.ALERT_ID,
       a.CREATED_DATE,
       a.RULE_CODE,
       a.SCORE,
       a.ALERT_STATUS,
       c.CUSTOMER_ID,
       c.DISPLAY_NAME,
       c.SEGMENT,
       c.CREDIT_BAND,
       c.COUNTRY_CODE,
       c.BRANCH_NAME,
       ROUND(a.TRANSACTION_AMOUNT_USD, 2) AS TRIGGERING_AMOUNT_USD,
       a.TRANSACTION_CHANNEL
FROM FCT_AML_ALERTS a
JOIN DIM_CUSTOMER c ON c.CUSTOMER_ID = a.CUSTOMER_ID
WHERE a.IS_OPEN
ORDER BY a.SCORE DESC, a.CREATED_DATE DESC
LIMIT 50;


/*--- Tile 8: branch risk ranking ------------------------------- table ------*/
SELECT BRANCH_NAME, COUNTRY_CODE, REGION,
       CUSTOMERS_COUNT,
       AML_ALERTS_COUNT,
       AML_ALERTS_OPEN,
       COMPLAINTS_COUNT,
       ROUND(AVG_COMPLAINT_RESOLUTION_DAYS, 1) AS AVG_RESOLUTION_DAYS,
       ROUND(SLA_MET_RATE * 100, 1)            AS SLA_MET_PCT,
       ROUND(LOANS_OUTSTANDING_USD / 1e6, 2)   AS LOANS_USD_M
FROM MART_BRANCH_PERFORMANCE
ORDER BY AML_ALERTS_OPEN DESC, COMPLAINTS_COUNT DESC
LIMIT 20;
