/*=============================================================================
  ACME banking demo - Executive Ledger (Next.js) on Snowpark Container Services

  What this is
  ------------
  A Next.js + React app with an "Ask Cortex Analyst" panel on each of its seven
  pages. It runs as a container service in the SAME compute pool as the
  Streamlit app ACME_BRANCH_MANAGER: SYSTEM_COMPUTE_POOL_CPU.

  Why a container service and not a Snowflake App Runtime app
  -----------------------------------------------------------
  Snowflake App Runtime lets the platform choose the compute: the snowflake-app
  manifest in Snowflake CLI 3.33 has no compute pool field, so the pool cannot
  be pinned to SYSTEM_COMPUTE_POOL_CPU. The same Next.js code (it uses
  @snowflake/sar-sdk, which supports SPCS) therefore runs as a plain SPCS
  service here. To move it to App Runtime later, drop the Dockerfile, add the
  App Runtime manifest and deploy with `snow app deploy`; the code is unchanged.

  Order
  -----
  Sections 1 and 2 first (SQL), then section 3 (shell commands on your machine),
  then sections 4 to 6 (SQL). Docker must be running for section 3.

  Caller's rights
  ---------------
  The service spec sets capabilities.securityContext.executeAsCaller. Snowflake
  then adds the signed-in user's token to every request, and the app runs each
  query AND each Cortex Analyst call as that user. RAP_BRANCH, the masking
  policies and the projection policy therefore apply to every answer.
=============================================================================*/

USE ROLE SYSADMIN;
USE WAREHOUSE WH_ACME_BI;


/*-----------------------------------------------------------------------------
  1. Prerequisites for the owner role (SYSADMIN here)

  The caller grants are the same ones the Streamlit app needs; they are repeated
  because GRANT is idempotent and this app can be deployed on its own.
-----------------------------------------------------------------------------*/

USE ROLE ACCOUNTADMIN;

GRANT MANAGE CALLER GRANTS ON ACCOUNT TO ROLE SYSADMIN;
-- Needed to open a public endpoint. Most accounts already inherit it from PUBLIC.
GRANT BIND SERVICE ENDPOINT ON ACCOUNT TO ROLE SYSADMIN;
-- The pool is shared and owned by ACCOUNTADMIN. The Streamlit app already runs on it as SYSADMIN.
GRANT USAGE ON COMPUTE POOL SYSTEM_COMPUTE_POOL_CPU TO ROLE SYSADMIN;

USE ROLE SYSADMIN;

GRANT CALLER USAGE ON DATABASE PROD_ACME    TO ROLE SYSADMIN;
GRANT CALLER USAGE ON SCHEMA PROD_ACME.GOLD   TO ROLE SYSADMIN;
GRANT CALLER USAGE ON SCHEMA PROD_ACME.SILVER TO ROLE SYSADMIN;
GRANT CALLER USAGE ON WAREHOUSE WH_ACME_BI    TO ROLE SYSADMIN;

GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.GOLD   TO ROLE SYSADMIN;
GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.SILVER TO ROLE SYSADMIN;
-- Pages and Cortex Analyst both read the SV_* semantic views.
GRANT INHERITED CALLER SELECT ON ALL SEMANTIC VIEWS IN SCHEMA PROD_ACME.GOLD   TO ROLE SYSADMIN;
-- The floating multi-agent chat (components/agent-chat.tsx) runs the 8 department
-- agents from sql/08_agents_setup.sql (AGT_FINANCE, AGT_LENDING, ...).
GRANT INHERITED CALLER USAGE ON ALL AGENTS IN SCHEMA PROD_ACME.GOLD           TO ROLE SYSADMIN;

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
  2. Cortex Analyst access for the viewer roles

  The Analyst REST API needs the SNOWFLAKE.CORTEX_USER database role, which
  Snowflake grants to PUBLIC by default. Check that it was not revoked:

      SHOW GRANTS OF DATABASE ROLE SNOWFLAKE.CORTEX_USER;

  If PUBLIC is not in the list, grant it to each viewer role, for example:
-----------------------------------------------------------------------------*/

-- USE ROLE ACCOUNTADMIN;
-- GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE FR_BRANCH_MANAGER;
-- GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE FR_COUNTRY_DIRECTOR;
-- USE ROLE SYSADMIN;

-- The viewer's own role must also be able to SELECT the semantic views. The
-- app uses only the user's DEFAULT role, so an admin user whose default role is
-- ACCOUNTADMIN gets 403 until a role holding RL_SC_GOLD_RO_AR is the default.
-- RL_SC_GOLD_RO_AR already
-- carries that grant (07_semantic_views.sql, section 0). This should list
-- SELECT on each of the 46 views:
SHOW GRANTS TO DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR;


/*-----------------------------------------------------------------------------
  3. Build and push the image                 -- RUN ON YOUR MACHINE, NOT IN SQL

  First create the repository (below), then:

      cd demos/acme_banking_demo/executive_analyst
      snow spcs image-registry login -c SALES_RISILVA
      REGISTRY=$(snow spcs image-registry url -c SALES_RISILVA)
      docker build --platform linux/amd64 \
          -t $REGISTRY/prod_acme/gold/acme_images/acme_executive_analyst:v1 .
      docker push $REGISTRY/prod_acme/gold/acme_images/acme_executive_analyst:v1

  Bump the tag (v2, v3 ...) for each change, and change the image line in the
  spec in section 4 to match; SPCS does not re-pull a tag it already has.
-----------------------------------------------------------------------------*/

CREATE IMAGE REPOSITORY IF NOT EXISTS PROD_ACME.GOLD.ACME_IMAGES;

SHOW IMAGES IN IMAGE REPOSITORY PROD_ACME.GOLD.ACME_IMAGES;


/*-----------------------------------------------------------------------------
  4. Create the service in the shared pool       -- RUN AFTER THE PUSH

  The spec is the whole runtime contract:
    - port 8080, health checked on /status (it does no work, by design)
    - one public endpoint, reachable only through Snowflake sign-in
    - SNOWFLAKE_WAREHOUSE: caller sessions use the caller's default warehouse,
      and the demo personas have WH_ACME_BI as default; this covers any user
      that has none
    - executeAsCaller: true, so every query and Analyst call carries the viewer
-----------------------------------------------------------------------------*/

CREATE SERVICE IF NOT EXISTS PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST
    IN COMPUTE POOL SYSTEM_COMPUTE_POOL_CPU
    MIN_INSTANCES = 1
    MAX_INSTANCES = 1
    QUERY_WAREHOUSE = WH_ACME_BI
    COMMENT = 'ACME executive ledger: Next.js app with Cortex Analyst on every page'
    FROM SPECIFICATION $$
spec:
  containers:
  - name: app
    image: /prod_acme/gold/acme_images/acme_executive_analyst:v1
    env:
      SNOWFLAKE_WAREHOUSE: WH_ACME_BI
    readinessProbe:
      port: 8080
      path: /status
    resources:
      requests:
        cpu: 0.5
        memory: 1Gi
      limits:
        cpu: 1
        memory: 2Gi
  endpoints:
  - name: app
    port: 8080
    public: true
capabilities:
  securityContext:
    executeAsCaller: true
serviceRoles:
- name: app_usage
  endpoints:
  - app
$$;

-- To ship a new image tag: edit the image line above, then
--   ALTER SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST FROM SPECIFICATION $$ ... $$;


/*-----------------------------------------------------------------------------
  5. Let the viewers open it

  Viewers need the service role on the endpoint. Their data access comes from
  the roles they already hold (RL_SC_GOLD_RO_AR and RL_WH_ACME_BI_USAGE_AR).
-----------------------------------------------------------------------------*/

GRANT SERVICE ROLE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST!APP_USAGE TO ROLE FR_BRANCH_MANAGER;
-- GRANT SERVICE ROLE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST!APP_USAGE TO ROLE FR_COUNTRY_DIRECTOR;
-- GRANT SERVICE ROLE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST!APP_USAGE TO ROLE FR_RISK_COMPLIANCE;
-- GRANT SERVICE ROLE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST!APP_USAGE TO ROLE FR_CFO_FINANCE;


/*-----------------------------------------------------------------------------
  6. Verification
-----------------------------------------------------------------------------*/

-- 6.1 The service is READY and runs in the shared pool.
SHOW SERVICES LIKE 'ACME_EXECUTIVE_ANALYST' IN SCHEMA PROD_ACME.GOLD;
SELECT SYSTEM$GET_SERVICE_STATUS('PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST');

-- 6.2 The public URL (the ingress_url column). The first call can take a minute
--     while the pool provisions a node, as with the Streamlit app.
SHOW ENDPOINTS IN SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST;

-- 6.3 Logs, if the service does not become READY.
SELECT SYSTEM$GET_SERVICE_LOGS('PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST', 0, 'app', 200);

-- 6.4 THE GATE (it needs the CORTEX_USER caller grant in section 1; without it Analyst answers 403). Open https://<ingress_url>/api/analyst/check in the browser,
--     signed in as ANA_BOGOTA. It must answer:
--       {"ok":true,"callersRightsActive":true,"user":"ANA_BOGOTA","role":"FR_BRANCH_MANAGER",...}
--     If it answers ok:false, the message and hint say which of these failed:
--       - cannot reach the endpoint: the service needs an external access
--         integration for the account host
--       - refused (401 or 403): the caller grants in section 1 (above all
--         GRANT CALLER DATABASE ROLE SNOWFLAKE.CORTEX_USER), or the viewer's
--         role lacking SELECT on the semantic views (RL_SC_GOLD_RO_AR)
--     Nothing else in the app depends on this check except the Ask panel.

-- 6.5 Prove whose identity the Analyst SQL carried.
-- SELECT START_TIME, USER_NAME, ROLE_NAME, LEFT(QUERY_TEXT, 80)
-- FROM TABLE(INFORMATION_SCHEMA.QUERY_HISTORY(RESULT_LIMIT => 200))
-- WHERE QUERY_TEXT ILIKE '%SV_FIN_BRANCH_BUDGET%'
-- ORDER BY START_TIME DESC;

/*-----------------------------------------------------------------------------
  Teardown
  -- DROP SERVICE PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST;
  -- DROP IMAGE REPOSITORY PROD_ACME.GOLD.ACME_IMAGES;
-----------------------------------------------------------------------------*/
