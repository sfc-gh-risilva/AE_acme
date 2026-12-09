/*=============================================================================
  ACME banking demo - Executive Ledger on Snowflake App Runtime (SAR)

  The same Next.js code as the container service in setup.sql, deployed as an
  App Runtime application service so the two can be compared side by side:

      container service   ACME_EXECUTIVE_ANALYST       pool SYSTEM_COMPUTE_POOL_CPU (setup.sql)
      App Runtime app     ACME_EXECUTIVE_ANALYST_SAR   compute chosen by the platform (this file)

  Deploy from the project folder with the Snowflake CLI (app.yml is the manifest):

      cd demos/acme_banking_demo/executive_analyst
      snow app validate -c SALES_RISILVA
      snow app deploy  -c SALES_RISILVA --verbose

  Run section 1 BEFORE the deploy and section 3 AFTER it.
=============================================================================*/

USE ROLE SYSADMIN;
USE WAREHOUSE WH_ACME_BI;


/*-----------------------------------------------------------------------------
  1. Grants for the deploy role (SYSADMIN here)

  Creating the app needs these on the target schema. The caller grants are the
  same ones the Streamlit app and the container service use; they are repeated
  because GRANT is idempotent and this app can be deployed on its own.
-----------------------------------------------------------------------------*/

GRANT CREATE APPLICATION SERVICE ON SCHEMA PROD_ACME.GOLD TO ROLE SYSADMIN;
GRANT CREATE ARTIFACT REPOSITORY ON SCHEMA PROD_ACME.GOLD TO ROLE SYSADMIN;
GRANT CREATE STAGE               ON SCHEMA PROD_ACME.GOLD TO ROLE SYSADMIN;

-- If the deploy names BIND SERVICE ENDPOINT, check PUBLIC first, then grant it
-- to the deploy role (as ACCOUNTADMIN) only if it is missing:
--   SHOW GRANTS TO ROLE PUBLIC ->> SELECT * FROM $1 WHERE "privilege" = 'BIND SERVICE ENDPOINT';
--   GRANT BIND SERVICE ENDPOINT ON ACCOUNT TO ROLE SYSADMIN;

USE ROLE ACCOUNTADMIN;
GRANT MANAGE CALLER GRANTS ON ACCOUNT TO ROLE SYSADMIN;
USE ROLE SYSADMIN;

GRANT CALLER USAGE ON DATABASE PROD_ACME      TO ROLE SYSADMIN;
GRANT CALLER USAGE ON SCHEMA PROD_ACME.GOLD   TO ROLE SYSADMIN;
GRANT CALLER USAGE ON SCHEMA PROD_ACME.SILVER TO ROLE SYSADMIN;
GRANT CALLER USAGE ON WAREHOUSE WH_ACME_BI    TO ROLE SYSADMIN;

GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.GOLD   TO ROLE SYSADMIN;
GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.SILVER TO ROLE SYSADMIN;
GRANT INHERITED CALLER SELECT ON ALL SEMANTIC VIEWS IN SCHEMA PROD_ACME.GOLD   TO ROLE SYSADMIN;

-- Cortex Analyst needs the SNOWFLAKE.CORTEX_USER database role. With restricted
-- caller's rights the viewer's own role is not enough, even though PUBLIC holds
-- CORTEX_USER: the app owner must also be allowed to run with it, or Analyst
-- answers HTTP 403 ("Cortex Analyst refused this session"). Confirmed on this
-- account on 2026-12-07: this one grant is enough; it was the only missing piece.
-- ACCOUNTADMIN holds MANAGE CALLER GRANTS.
USE ROLE ACCOUNTADMIN;
GRANT CALLER DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE SYSADMIN;
-- Not needed here. Only if a future 403 persists, the AI functions privilege:
-- GRANT CALLER USE AI FUNCTIONS ON ACCOUNT TO ROLE SYSADMIN;
USE ROLE SYSADMIN;


/*-----------------------------------------------------------------------------
  2. Deploy                                  -- RUN ON YOUR MACHINE, NOT IN SQL

  `snow app deploy` prints the endpoint URL. App Runtime needs no image, no
  Dockerfile and no service specification: the platform builds from app.yml.
  Caller's rights needs no configuration either; the platform injects the
  signed-in user's token on every request.
-----------------------------------------------------------------------------*/


/*-----------------------------------------------------------------------------
  3. Let the viewers open it                 -- RUN AFTER THE DEPLOY
-----------------------------------------------------------------------------*/

GRANT USAGE ON APPLICATION SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR TO ROLE FR_BRANCH_MANAGER;
-- GRANT USAGE ON APPLICATION SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR TO ROLE FR_COUNTRY_DIRECTOR;
-- GRANT USAGE ON APPLICATION SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR TO ROLE FR_RISK_COMPLIANCE;
-- GRANT USAGE ON APPLICATION SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR TO ROLE FR_CFO_FINANCE;


/*-----------------------------------------------------------------------------
  4. Verification and comparison
-----------------------------------------------------------------------------*/

-- 4.1 Which compute the platform picked. A managed pool shows an empty
--     compute_pool column; that is expected.
SHOW APPLICATION SERVICES LIKE 'ACME_EXECUTIVE_ANALYST_SAR' IN SCHEMA PROD_ACME.GOLD;
DESCRIBE APPLICATION SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR;

-- 4.2 The connectivity gate, same as the container service: open
--     https://<app url>/api/analyst/check as ANA_BOGOTA. It must return ok:true.
--     A 403 here means the CORTEX_USER caller grant in section 1 is missing, or
--     the user's DEFAULT role cannot SELECT the semantic views (an ACCOUNTADMIN
--     default role cannot).

-- 4.3 Live logs (event-table monitoring does not work on serverless).
--     snow app events -c SALES_RISILVA

-- 4.4 Compare the two deployments on the same question, signed in as the same
--     user, and read the elapsed time of the Analyst call in the query history:
-- SELECT START_TIME, USER_NAME, ROLE_NAME, TOTAL_ELAPSED_TIME, LEFT(QUERY_TEXT, 80)
-- FROM TABLE(INFORMATION_SCHEMA.QUERY_HISTORY(RESULT_LIMIT => 200))
-- WHERE QUERY_TEXT ILIKE '%SV_FIN_DAILY_KPIS%'
-- ORDER BY START_TIME DESC;

/*-----------------------------------------------------------------------------
  Teardown
  -- snow app teardown -c SALES_RISILVA --force
-----------------------------------------------------------------------------*/
