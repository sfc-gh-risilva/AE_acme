/*=============================================================================
  ACME Bank demo - 09 Create a viewer user and grant demo access

  Reusable: edit ONLY section 0 and run the whole file. Safe to re-run.

  What the user gets
    1. The Executive Ledger App Runtime app (ACME_EXECUTIVE_ANALYST_SAR).
    2. The floating chat with all 8 department agents (AGT_*).
    3. Data for ONE country only. The row filter is RAP_BRANCH, which acts on
       FR_BRANCH_MANAGER and reads GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS, so
       the script maps the user to every branch of V_COUNTRY.
    4. A temporary password that must be changed at first sign-in.

  How it is built
    - A dedicated role V_ROLE inherits FR_BRANCH_MANAGER (SILVER and GOLD read,
      PII partial, WH_ACME_BI usage, branch row filter) and adds the agent and
      app grants. Because it inherits FR_BRANCH_MANAGER, IS_ROLE_IN_SESSION
      sees it and the row filter applies. Do NOT also grant RL_PII_GEO_FULL_AR
      or SYSADMIN: either one removes the filter.
    - The app runs every query as the signed-in user's DEFAULT role, so the
      default role is V_ROLE and secondary roles are off.

  Prerequisites: 00_platform_setup.sql, 06_rls_and_policies.sql,
  08_agents_setup.sql, and the SAR app deployed (executive_analyst/setup_sar.sql).
=============================================================================*/


/*-----------------------------------------------------------------------------
  0. Variables  -- the only section to edit
-----------------------------------------------------------------------------*/

SET V_USER      = 'NEW_USER_NAME';             -- Snowflake login name, upper case
SET V_EMAIL     = 'new.user@company.com';
SET V_FULL_NAME = 'First Last';
SET V_TEMP_PWD  = 'ChangeMe-Temp#2026!';       -- one-time; replace it, never commit a real one
SET V_ROLE      = 'FR_BR_AGENT_VIEWER';        -- role created for this audience
SET V_COUNTRY   = 'BR';                        -- ISO-2 code in GOLD.DIM_BRANCH.COUNTRY_CODE
SET V_WAREHOUSE = 'WH_ACME_BI';


/*-----------------------------------------------------------------------------
  1. Role: inherits the branch-manager access, adds agents and the app
-----------------------------------------------------------------------------*/

USE ROLE USERADMIN;

CREATE ROLE IF NOT EXISTS IDENTIFIER($V_ROLE)
    COMMENT = 'ACME demo viewer: app + 8 agents, rows limited to one country via RLS_BRANCH_ACCESS';

GRANT ROLE FR_BRANCH_MANAGER TO ROLE IDENTIFIER($V_ROLE);

USE ROLE SYSADMIN;

-- Same pattern as 08_agents_setup.sql: SYSADMIN owns the agents.
GRANT USAGE ON AGENT PROD_ACME.GOLD.AGT_FINANCE           TO ROLE IDENTIFIER($V_ROLE);
GRANT USAGE ON AGENT PROD_ACME.GOLD.AGT_LENDING           TO ROLE IDENTIFIER($V_ROLE);
GRANT USAGE ON AGENT PROD_ACME.GOLD.AGT_CARDS             TO ROLE IDENTIFIER($V_ROLE);
GRANT USAGE ON AGENT PROD_ACME.GOLD.AGT_SALES             TO ROLE IDENTIFIER($V_ROLE);
GRANT USAGE ON AGENT PROD_ACME.GOLD.AGT_MARKETING         TO ROLE IDENTIFIER($V_ROLE);
GRANT USAGE ON AGENT PROD_ACME.GOLD.AGT_RISK_COMPLIANCE   TO ROLE IDENTIFIER($V_ROLE);
GRANT USAGE ON AGENT PROD_ACME.GOLD.AGT_CUSTOMER_SUPPORT  TO ROLE IDENTIFIER($V_ROLE);
GRANT USAGE ON AGENT PROD_ACME.GOLD.AGT_CUSTOMER_INSIGHTS TO ROLE IDENTIFIER($V_ROLE);

-- The App Runtime app (sections 3 of executive_analyst/setup_sar.sql).
GRANT USAGE ON APPLICATION SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR TO ROLE IDENTIFIER($V_ROLE);

-- Container-service variant of the same app, only if you deploy it too:
-- GRANT SERVICE ROLE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST!APP_USAGE TO ROLE IDENTIFIER($V_ROLE);

-- Only if the agent run fails with a missing-privilege error. CORTEX_USER is
-- normally inherited from PUBLIC; check with SHOW GRANTS OF DATABASE ROLE SNOWFLAKE.CORTEX_USER.
-- USE ROLE ACCOUNTADMIN;
-- GRANT DATABASE ROLE SNOWFLAKE.CORTEX_AGENT_USER TO ROLE IDENTIFIER($V_ROLE);


/*-----------------------------------------------------------------------------
  2. User: temporary password, forced change, default role and warehouse

  CREATE USER takes the password as a literal, so this one statement is built
  as a string from the variables. Secondary roles are off so a role the user
  gets later (for example SYSADMIN) cannot lift the row filter by accident.
-----------------------------------------------------------------------------*/

USE ROLE USERADMIN;

EXECUTE IMMEDIATE
    'CREATE USER IF NOT EXISTS IDENTIFIER(''' || $V_USER || ''')'
 || ' PASSWORD = ''' || $V_TEMP_PWD || ''''
 || ' MUST_CHANGE_PASSWORD = TRUE'
 || ' LOGIN_NAME = ''' || $V_USER || ''''
 || ' DISPLAY_NAME = ''' || $V_FULL_NAME || ''''
 || ' EMAIL = ''' || $V_EMAIL || ''''
 || ' DEFAULT_ROLE = ''' || $V_ROLE || ''''
 || ' DEFAULT_WAREHOUSE = ''' || $V_WAREHOUSE || ''''
 || ' DEFAULT_SECONDARY_ROLES = ()'
 || ' COMMENT = ''ACME demo viewer''';

-- Re-run on an existing user: restore the defaults and force a new password change.
ALTER USER IDENTIFIER($V_USER) SET
    DEFAULT_ROLE = $V_ROLE,
    DEFAULT_WAREHOUSE = $V_WAREHOUSE,
    DEFAULT_SECONDARY_ROLES = (),
    MUST_CHANGE_PASSWORD = TRUE;

GRANT ROLE IDENTIFIER($V_ROLE) TO USER IDENTIFIER($V_USER);

-- To issue a new temporary password later:
-- EXECUTE IMMEDIATE 'ALTER USER ' || $V_USER || ' SET PASSWORD = ''' || $V_TEMP_PWD || ''' MUST_CHANGE_PASSWORD = TRUE';


/*-----------------------------------------------------------------------------
  3. Row scope: every branch of V_COUNTRY, nothing else

  RAP_BRANCH lets a FR_BRANCH_MANAGER session see only branches listed here, so
  a user with no row sees nothing. Replaces any previous mapping for the user.
-----------------------------------------------------------------------------*/

USE ROLE FR_BANK_ADMIN;
USE WAREHOUSE IDENTIFIER($V_WAREHOUSE);

DELETE FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS
WHERE USER_NAME = $V_USER;

INSERT INTO GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS (USER_NAME, ALLOWED_BRANCH_ID, COMMENT_)
SELECT $V_USER, BRANCH_ID, 'viewer ' || $V_COUNTRY || ': ' || BRANCH_NAME
FROM PROD_ACME.GOLD.DIM_BRANCH
WHERE COUNTRY_CODE = $V_COUNTRY;

-- Country-level tables use RAP_COUNTRY, which only restricts FR_COUNTRY_DIRECTOR.
-- This role does not hold it, so country-level facts are not filtered by it.
-- If you need that too, grant FR_COUNTRY_DIRECTOR to V_ROLE and add the country:
-- GRANT ROLE FR_COUNTRY_DIRECTOR TO ROLE IDENTIFIER($V_ROLE);   -- run as USERADMIN
-- INSERT INTO GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS VALUES ($V_USER, $V_COUNTRY, 'viewer');


/*-----------------------------------------------------------------------------
  4. Verification  (read-only)
-----------------------------------------------------------------------------*/

USE ROLE USERADMIN;
SHOW GRANTS TO USER IDENTIFIER($V_USER);

USE ROLE SECURITYADMIN;
SHOW GRANTS TO ROLE IDENTIFIER($V_ROLE);

USE ROLE FR_BANK_ADMIN;
-- Branch count must equal the number of branches in V_COUNTRY.
SELECT USER_NAME, COUNT(*) AS BRANCHES_MAPPED
FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS
WHERE USER_NAME = $V_USER
GROUP BY USER_NAME;

-- Proof as the user (run signed in as the new user, after the password change):
--   SELECT CURRENT_ROLE();                                     -- V_ROLE
--   SELECT COUNTRY_CODE, COUNT(*) FROM PROD_ACME.GOLD.DIM_BRANCH GROUP BY 1;  -- only V_COUNTRY


/*-----------------------------------------------------------------------------
  Teardown
  -- USE ROLE USERADMIN;  DROP USER IF EXISTS IDENTIFIER($V_USER);
  -- USE ROLE FR_BANK_ADMIN;  DELETE FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS WHERE USER_NAME = $V_USER;
  -- USE ROLE USERADMIN;  DROP ROLE IF EXISTS IDENTIFIER($V_ROLE);   -- only if no other user holds it
-----------------------------------------------------------------------------*/
