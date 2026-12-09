/*=============================================================================
  ACME banking demo — branch manager Streamlit app setup

  The app is deployed from this directory with the Snowflake CLI:

      cd demos/acme_banking_demo/streamlit/branch_manager
      snow streamlit deploy -c SALES_RISILVA --replace

  Run sections 1 to 4 BEFORE deploying, and sections 5 and 6 AFTER, because
  section 5 grants on the STREAMLIT object that the deploy creates.

  Why this app needs restricted caller's rights
  ---------------------------------------------
  A Streamlit app runs with the privileges of its owner by default. Under
  owner's rights, CURRENT_USER() inside RAP_BRANCH resolves to the app owner,
  so every viewer would see the owner's slice of the data and the row access
  policy would demonstrate nothing. Restricted caller's rights run the query
  with the viewer's own privileges, and they are only supported on the
  container runtime - never on a warehouse runtime.

  Caller grants are what makes it safe: the app cannot use a viewer privilege
  unless an administrator has expressly allowed that privilege here.
=============================================================================*/

USE ROLE SYSADMIN;
USE WAREHOUSE WH_ACME_BI;


/*-----------------------------------------------------------------------------
  1. Allow the app owner role to hold caller grants

  MANAGE CALLER GRANTS is an account-level privilege. SYSADMIN is the owner of
  the deployed app here because it is the role the deploy connection uses; if
  you deploy with a different role, substitute it everywhere below.
-----------------------------------------------------------------------------*/

USE ROLE ACCOUNTADMIN;

GRANT MANAGE CALLER GRANTS ON ACCOUNT TO ROLE SYSADMIN;

USE ROLE SYSADMIN;


/*-----------------------------------------------------------------------------
  2. Caller grants for the app owner

  These say which of the viewer's privileges the app is allowed to run with.
  Without them the caller's rights connection cannot read anything, even when
  the viewer has SELECT on the table in their own right.

  GOLD objects are dynamic tables, so the INHERITED form covers the existing
  marts and any new ones added later without revisiting this script.
-----------------------------------------------------------------------------*/

GRANT CALLER USAGE ON DATABASE PROD_ACME       TO ROLE SYSADMIN;
GRANT CALLER USAGE ON SCHEMA PROD_ACME.GOLD    TO ROLE SYSADMIN;

GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.GOLD
    TO ROLE SYSADMIN;

-- The executive panels read the SV_* semantic views, so the app also needs to
-- run with the viewer's SELECT on them. Viewers already hold that SELECT
-- through RL_SC_GOLD_RO_AR (07_semantic_views.sql, section 0). A semantic view
-- reads the same policy-protected tables, so RAP_BRANCH still decides the rows.
-- If your account rejects the plural form, grant per view instead:
--   GRANT CALLER SELECT ON SEMANTIC VIEW PROD_ACME.GOLD.<SV_NAME> TO ROLE SYSADMIN;
GRANT INHERITED CALLER SELECT ON ALL SEMANTIC VIEWS IN SCHEMA PROD_ACME.GOLD
    TO ROLE SYSADMIN;

-- The "Data protection" section tries to read a projection-protected column
-- from SILVER, so the app must also run with the viewer's SILVER privileges.
-- Without these grants the attempt would fail on privileges instead of on the
-- projection policy, and the demo would prove nothing.
GRANT CALLER USAGE ON SCHEMA PROD_ACME.SILVER TO ROLE SYSADMIN;
GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.SILVER
    TO ROLE SYSADMIN;

-- The caller's rights session runs its queries on the app's query warehouse,
-- so the app must also be allowed to use the viewer's warehouse privilege.
GRANT CALLER USAGE ON WAREHOUSE WH_ACME_BI TO ROLE SYSADMIN;


/*-----------------------------------------------------------------------------
  3. Demo persona users

  A restricted caller's rights session uses the viewer's DEFAULT role, not the
  role picked in Snowsight, and secondary roles are not active unless the app
  runs USE SECONDARY ROLES. So a viewer only demonstrates the branch filter if
  FR_BRANCH_MANAGER is their default role and they carry no secondary roles.

  This matters for the account owner: RISILVA has DEFAULT_ROLE = ACCOUNTADMIN
  and DEFAULT_SECONDARY_ROLES = ALL, which would not exercise RAP_BRANCH the
  way a real branch manager does. Hence two dedicated personas.

  Set your own password below. Do not commit a real password to the repo.
-----------------------------------------------------------------------------*/

USE ROLE USERADMIN;

SET DEMO_PASSWORD = 'ReplaceThisBeforeRunning_1';

CREATE USER IF NOT EXISTS ANA_BOGOTA
    PASSWORD = $DEMO_PASSWORD
    DEFAULT_ROLE = FR_BRANCH_MANAGER
    DEFAULT_SECONDARY_ROLES = ()
    DEFAULT_WAREHOUSE = WH_ACME_BI
    MUST_CHANGE_PASSWORD = FALSE
    COMMENT = 'ACME demo persona - branch manager, Bogota';

CREATE USER IF NOT EXISTS CARLOS_MEDELLIN
    PASSWORD = $DEMO_PASSWORD
    DEFAULT_ROLE = FR_BRANCH_MANAGER
    DEFAULT_SECONDARY_ROLES = ()
    DEFAULT_WAREHOUSE = WH_ACME_BI
    MUST_CHANGE_PASSWORD = FALSE
    COMMENT = 'ACME demo persona - branch manager, Medellin';

USE ROLE SECURITYADMIN;

GRANT ROLE FR_BRANCH_MANAGER TO USER ANA_BOGOTA;
GRANT ROLE FR_BRANCH_MANAGER TO USER CARLOS_MEDELLIN;

USE ROLE SYSADMIN;


/*-----------------------------------------------------------------------------
  4. Map the personas to branches

  This is the whole demo: two users, one app, different rows. Ana gets the
  Bogota branches, Carlos gets the Medellin ones, and neither can reach the
  other's. Mapping by city rather than by row number keeps the persona names
  and the branches they manage consistent.
-----------------------------------------------------------------------------*/

DELETE FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS
WHERE USER_NAME IN ('ANA_BOGOTA', 'CARLOS_MEDELLIN');

INSERT INTO GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS (USER_NAME, ALLOWED_BRANCH_ID, COMMENT_)
SELECT CASE CITY WHEN 'Bogota' THEN 'ANA_BOGOTA' ELSE 'CARLOS_MEDELLIN' END,
       BRANCH_ID,
       'demo persona: ' || BRANCH_NAME
FROM PROD_ACME.GOLD.DIM_BRANCH
WHERE COUNTRY_CODE = 'CO'
  AND CITY IN ('Bogota', 'Medellin');


/*-----------------------------------------------------------------------------
  5. Grant the app to its viewers        -- RUN AFTER `snow streamlit deploy`

  Viewers need USAGE on the app object. They already hold USAGE on PROD_ACME
  and the GOLD schema through RL_SC_GOLD_RO_AR, and USAGE on WH_ACME_BI
  through RL_WH_ACME_BI_USAGE_AR. They do not need any privilege on the
  compute pool, which belongs to the app owner.
-----------------------------------------------------------------------------*/

GRANT USAGE ON STREAMLIT PROD_ACME.GOLD.ACME_BRANCH_MANAGER
    TO ROLE FR_BRANCH_MANAGER;

-- Optional: let the country directors open the same app. RAP_COUNTRY narrows
-- them by country instead of by branch, with no change to the app.
-- GRANT USAGE ON STREAMLIT PROD_ACME.GOLD.ACME_BRANCH_MANAGER
--     TO ROLE FR_COUNTRY_DIRECTOR;


/*-----------------------------------------------------------------------------
  6. Verification                        -- RUN AFTER `snow streamlit deploy`
-----------------------------------------------------------------------------*/

-- 6.1 The app object exists, on the container runtime, with a compute pool.
SHOW STREAMLITS LIKE 'ACME_BRANCH_MANAGER' IN ACCOUNT;

-- 6.2 The caller grants are in place for the owner role.
SHOW CALLER GRANTS TO ROLE SYSADMIN;

-- 6.3 Each persona is mapped to the branches it should see.
SELECT m.USER_NAME,
       COUNT(*)                                      AS BRANCHES_ALLOWED,
       LISTAGG(b.BRANCH_NAME, ', ') WITHIN GROUP (ORDER BY b.BRANCH_NAME) AS BRANCH_NAMES
FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS m
JOIN PROD_ACME.GOLD.DIM_BRANCH b ON b.BRANCH_ID = m.ALLOWED_BRANCH_ID
WHERE m.USER_NAME IN ('ANA_BOGOTA', 'CARLOS_MEDELLIN')
GROUP BY m.USER_NAME
ORDER BY m.USER_NAME;

-- 6.4 The personas resolve to the right default context. DEFAULT_SECONDARY_ROLES
--     must be empty, or the caller session could pick up a bypass role.
SHOW USERS LIKE 'ANA_BOGOTA';
SHOW USERS LIKE 'CARLOS_MEDELLIN';

/*-----------------------------------------------------------------------------
  How to demo

  0. Warm the app first. It runs as an SPCS service on a pool with
     AUTO_SUSPEND_SECS = 600, so the first open after an idle period must
     provision a node. While that happens Snowsight shows "Unable to connect
     to the Snowflake backend. The SPCS service for this app may have been
     deleted." Nothing is wrong - wait for the pool to reach ACTIVE with
     active_nodes = 1, or run the ALTER below well before presenting.

         SHOW COMPUTE POOLS LIKE 'SYSTEM_COMPUTE_POOL_CPU';
         -- optional, and note the pool is shared and ACCOUNTADMIN-owned:
         -- ALTER COMPUTE POOL SYSTEM_COMPUTE_POOL_CPU SET AUTO_SUSPEND_SECS = 3600;

  1. Open the app as yourself. The "Access evidence" section shows 150 branches
     on the owner's rights connection and your mapped branches on the caller's
     rights connection, for the table and for the semantic view.
  2. Open the app in a private window as ANA_BOGOTA. Two Bogota branches, and
     every KPI in the executive summary is already scoped to them.
  3. Same URL as CARLOS_MEDELLIN. Two Medellin branches, and Ana's customers
     are not reachable - not hidden by the UI, absent from the result set.
  4. Point out that streamlit_app.py has no branch predicate anywhere that
     controls access. Remove RAP_BRANCH and all three viewers see all 150.

  To prove which identity the queries actually carried:

      SELECT START_TIME, USER_NAME, ROLE_NAME, LEFT(QUERY_TEXT, 60)
      FROM TABLE(INFORMATION_SCHEMA.QUERY_HISTORY(RESULT_LIMIT => 200))
      WHERE QUERY_TEXT ILIKE '%DIM_BRANCH%'
      ORDER BY START_TIME DESC;

  Teardown
  --------
  -- DROP STREAMLIT PROD_ACME.GOLD.ACME_BRANCH_MANAGER;
  -- REVOKE INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.GOLD FROM ROLE SYSADMIN;
  -- REVOKE INHERITED CALLER SELECT ON ALL SEMANTIC VIEWS IN SCHEMA PROD_ACME.GOLD FROM ROLE SYSADMIN;
  -- REVOKE INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.SILVER FROM ROLE SYSADMIN;
  -- REVOKE CALLER USAGE ON SCHEMA PROD_ACME.SILVER FROM ROLE SYSADMIN;
  -- REVOKE CALLER USAGE ON SCHEMA PROD_ACME.GOLD FROM ROLE SYSADMIN;
  -- REVOKE CALLER USAGE ON DATABASE PROD_ACME FROM ROLE SYSADMIN;
  -- REVOKE CALLER USAGE ON WAREHOUSE WH_ACME_BI FROM ROLE SYSADMIN;
  -- DROP USER ANA_BOGOTA;
  -- DROP USER CARLOS_MEDELLIN;
-----------------------------------------------------------------------------*/
