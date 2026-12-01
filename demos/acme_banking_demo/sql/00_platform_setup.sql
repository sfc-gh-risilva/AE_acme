/*=============================================================================
  ACME Bank demo - 00 Platform setup

  Creates the PROD_ACME database, its schemas, the demo warehouses, the
  functional roles and the PII database roles, and wires the grants.

  Prerequisites
  - demos/account_setup_best_practices/01_account_foundation.sql
    (GOVERNANCE database, GOVERNANCE.UTILS schema)
  - demos/account_setup_best_practices/02_database_schema_provisioning.sql
    (GOVERNANCE.UTILS.CREATE_DATABASE / CREATE_SCHEMA)
  - Enterprise Edition or higher (tag-based policies, tag propagation)

  Roles used: USERADMIN, SYSADMIN, ACCOUNTADMIN (each section switches role).
  Idempotent: safe to re-run. CREATE_DATABASE / CREATE_SCHEMA return an
  ERROR status (not an exception) when the object already exists.
=============================================================================*/


/*-----------------------------------------------------------------------------
  1. Database and schemas (standard provisioning procedures)

  CREATE_DATABASE creates RL_DB_RO_AR, RL_DB_RW_AR, RL_DB_DDM_FULL_AR and
  RL_DB_PART_AR. CREATE_SCHEMA creates managed-access schemas with
  RL_SC_<SCHEMA>_RO_AR / RL_SC_<SCHEMA>_RW_AR and current + future grants.
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

CALL GOVERNANCE.UTILS.CREATE_DATABASE('PROD_ACME', 1);

CALL GOVERNANCE.UTILS.CREATE_SCHEMA('PROD_ACME', 'RAW');
CALL GOVERNANCE.UTILS.CREATE_SCHEMA('PROD_ACME', 'BRONZE');
CALL GOVERNANCE.UTILS.CREATE_SCHEMA('PROD_ACME', 'SILVER');
CALL GOVERNANCE.UTILS.CREATE_SCHEMA('PROD_ACME', 'GOLD');
CALL GOVERNANCE.UTILS.CREATE_SCHEMA('PROD_ACME', 'ML');


/*-----------------------------------------------------------------------------
  2. Governance schemas for the demo (platform database GOVERNANCE)

  TAGS     : object tags (PII, projection, RLS, aggregation, join)
  POLICIES : data protection policies and RLS mapping tables
  SEED     : reference lists used by the synthetic generator
  LOGS     : generator run log, validation results, ETL errors
-----------------------------------------------------------------------------*/

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.TAGS
    WITH MANAGED ACCESS
    COMMENT = 'Object tags for PROD_ACME (PII, projection, RLS, aggregation, join). Owner: SYSADMIN';

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.POLICIES
    WITH MANAGED ACCESS
    COMMENT = 'Data protection policies and RLS mapping tables for PROD_ACME. Owner: SYSADMIN';

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.SEED
    WITH MANAGED ACCESS
    COMMENT = 'Reference lists for the ACME synthetic data generator. Owner: SYSADMIN';

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.LOGS
    WITH MANAGED ACCESS
    COMMENT = 'Generator run log, validation results and ETL errors for PROD_ACME. Owner: SYSADMIN';


/*-----------------------------------------------------------------------------
  3. Warehouses
-----------------------------------------------------------------------------*/

CREATE WAREHOUSE IF NOT EXISTS WH_ACME_GEN
    WAREHOUSE_SIZE = 'MEDIUM'
    AUTO_SUSPEND = 5
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'ACME demo - synthetic data generation (one-off)';

CREATE WAREHOUSE IF NOT EXISTS WH_ACME_ETL
    WAREHOUSE_SIZE = 'SMALL'
    AUTO_SUSPEND = 5
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'ACME demo - streams, tasks and dbt runs';

CREATE WAREHOUSE IF NOT EXISTS WH_ACME_BI
    WAREHOUSE_SIZE = 'XSMALL'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'ACME demo - dashboards, Streamlit, apps and ad-hoc queries';


/*-----------------------------------------------------------------------------
  4. Functional roles (account roles, owned by USERADMIN)

  All functional roles roll up to SYSADMIN.
-----------------------------------------------------------------------------*/

USE ROLE USERADMIN;

CREATE ROLE IF NOT EXISTS FR_BANK_ADMIN              COMMENT = 'ACME - governance owner: tags and policies; no data reads';
CREATE ROLE IF NOT EXISTS FR_DATA_ENGINEER           COMMENT = 'ACME - pipelines, dbt, generator; RAW to GOLD read/write; PII full';
CREATE ROLE IF NOT EXISTS FR_RISK_COMPLIANCE         COMMENT = 'ACME - risk and compliance; all schemas read; PII full';
CREATE ROLE IF NOT EXISTS FR_CFO_FINANCE             COMMENT = 'ACME - CFO and controllers; GOLD read; PII partial';
CREATE ROLE IF NOT EXISTS FR_BRANCH_MANAGER          COMMENT = 'ACME - branch managers; SILVER and GOLD read; PII partial; rows by branch';
CREATE ROLE IF NOT EXISTS FR_COUNTRY_DIRECTOR        COMMENT = 'ACME - country directors; SILVER and GOLD read; PII partial; rows by country';
CREATE ROLE IF NOT EXISTS FR_SALES_MANAGER           COMMENT = 'ACME - sales managers; GOLD read; PII partial';
CREATE ROLE IF NOT EXISTS FR_MARKETING_ANALYST       COMMENT = 'ACME - marketing analysts; GOLD read; PII masked; join required on customer tables';
CREATE ROLE IF NOT EXISTS FR_CUSTOMER_SERVICE_JUNIOR COMMENT = 'ACME - junior service agents; GOLD read; aggregated output only';
CREATE ROLE IF NOT EXISTS FR_DATA_SCIENTIST          COMMENT = 'ACME - data scientists; SILVER and GOLD read; ML read/write';
CREATE ROLE IF NOT EXISTS FR_APP_CONSUMER            COMMENT = 'ACME - executives, SAR app and agent identities; GOLD read';

GRANT ROLE FR_BANK_ADMIN              TO ROLE SYSADMIN;
GRANT ROLE FR_DATA_ENGINEER           TO ROLE SYSADMIN;
GRANT ROLE FR_RISK_COMPLIANCE         TO ROLE SYSADMIN;
GRANT ROLE FR_CFO_FINANCE             TO ROLE SYSADMIN;
GRANT ROLE FR_BRANCH_MANAGER          TO ROLE SYSADMIN;
GRANT ROLE FR_COUNTRY_DIRECTOR        TO ROLE SYSADMIN;
GRANT ROLE FR_SALES_MANAGER           TO ROLE SYSADMIN;
GRANT ROLE FR_MARKETING_ANALYST       TO ROLE SYSADMIN;
GRANT ROLE FR_CUSTOMER_SERVICE_JUNIOR TO ROLE SYSADMIN;
GRANT ROLE FR_DATA_SCIENTIST          TO ROLE SYSADMIN;
GRANT ROLE FR_APP_CONSUMER            TO ROLE SYSADMIN;


/*-----------------------------------------------------------------------------
  5. PII database roles (marker roles in PROD_ACME, no privileges)

  Masking policies test them with IS_DATABASE_ROLE_IN_SESSION using the
  RELATIVE name. Inside a policy the name resolves against the database of
  the protected table, so these roles must live in PROD_ACME.
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_PII_IDENTIFIER_FULL_AR COMMENT = 'PII identifier (national ID, passport, account number, PAN): full value';
CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_PII_IDENTIFIER_PART_AR COMMENT = 'PII identifier: last 4 characters';
CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_PII_QUASI_ID_FULL_AR   COMMENT = 'PII quasi-identifier (name, email, phone): full value';
CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_PII_QUASI_ID_PART_AR   COMMENT = 'PII quasi-identifier: initial / masked email';
CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_PII_SENSITIVE_FULL_AR  COMMENT = 'PII sensitive (address, postal code, birth date, income): full value';
CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_PII_SENSITIVE_PART_AR  COMMENT = 'PII sensitive: last 3 characters / year only / rounded';
CREATE DATABASE ROLE IF NOT EXISTS PROD_ACME.RL_PII_GEO_FULL_AR        COMMENT = 'Geographic: bypasses the branch and country row filters';

/*-----------------------------------------------------------------------------
  6. Data access grants (database roles -> functional roles)

  Access is granted per schema, so roles without RAW/BRONZE access cannot
  read unfiltered data underneath the SILVER/GOLD row policies.
-----------------------------------------------------------------------------*/

-- Data engineering: read/write everything, PII full (needed by pipelines)
GRANT DATABASE ROLE PROD_ACME.RL_DB_RW_AR        TO ROLE FR_DATA_ENGINEER;
GRANT DATABASE ROLE PROD_ACME.RL_DB_DDM_FULL_AR  TO ROLE FR_DATA_ENGINEER;

-- Risk and compliance: read everything, PII full, all geographies
GRANT DATABASE ROLE PROD_ACME.RL_DB_RO_AR        TO ROLE FR_RISK_COMPLIANCE;
GRANT DATABASE ROLE PROD_ACME.RL_DB_DDM_FULL_AR  TO ROLE FR_RISK_COMPLIANCE;
GRANT DATABASE ROLE PROD_ACME.RL_PII_GEO_FULL_AR TO ROLE FR_RISK_COMPLIANCE;

-- CFO: GOLD, PII partial
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR   TO ROLE FR_CFO_FINANCE;
GRANT DATABASE ROLE PROD_ACME.RL_DB_PART_AR      TO ROLE FR_CFO_FINANCE;

-- Branch managers and country directors: SILVER and GOLD, PII partial (rows filtered by RLS)
GRANT DATABASE ROLE PROD_ACME.RL_SC_SILVER_RO_AR TO ROLE FR_BRANCH_MANAGER;
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR   TO ROLE FR_BRANCH_MANAGER;
GRANT DATABASE ROLE PROD_ACME.RL_DB_PART_AR      TO ROLE FR_BRANCH_MANAGER;

GRANT DATABASE ROLE PROD_ACME.RL_SC_SILVER_RO_AR TO ROLE FR_COUNTRY_DIRECTOR;
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR   TO ROLE FR_COUNTRY_DIRECTOR;
GRANT DATABASE ROLE PROD_ACME.RL_DB_PART_AR      TO ROLE FR_COUNTRY_DIRECTOR;

-- Sales: GOLD, PII partial
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR   TO ROLE FR_SALES_MANAGER;
GRANT DATABASE ROLE PROD_ACME.RL_DB_PART_AR      TO ROLE FR_SALES_MANAGER;

-- Marketing, junior service, apps: GOLD only, no PII roles (fully masked)
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR   TO ROLE FR_MARKETING_ANALYST;
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR   TO ROLE FR_CUSTOMER_SERVICE_JUNIOR;
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR   TO ROLE FR_APP_CONSUMER;

-- Data science: SILVER and GOLD read, ML read/write, no PII roles
GRANT DATABASE ROLE PROD_ACME.RL_SC_SILVER_RO_AR TO ROLE FR_DATA_SCIENTIST;
GRANT DATABASE ROLE PROD_ACME.RL_SC_GOLD_RO_AR   TO ROLE FR_DATA_SCIENTIST;
GRANT DATABASE ROLE PROD_ACME.RL_SC_ML_RW_AR     TO ROLE FR_DATA_SCIENTIST;


/*-----------------------------------------------------------------------------
  7. Warehouse grants (access roles -> functional roles)

  Per warehouse, two account roles carry the privileges:
    RL_WH_<NAME>_USAGE_AR  USAGE (run queries)
    RL_WH_<NAME>_FULL_AR   USAGE, OPERATE, MONITOR, MODIFY (full management)
  Functional roles receive these access roles, never direct warehouse grants.
-----------------------------------------------------------------------------*/

USE ROLE USERADMIN;

CREATE ROLE IF NOT EXISTS RL_WH_ACME_GEN_USAGE_AR COMMENT = 'ACME - USAGE on WH_ACME_GEN';
CREATE ROLE IF NOT EXISTS RL_WH_ACME_GEN_FULL_AR  COMMENT = 'ACME - full management of WH_ACME_GEN';
CREATE ROLE IF NOT EXISTS RL_WH_ACME_ETL_USAGE_AR COMMENT = 'ACME - USAGE on WH_ACME_ETL';
CREATE ROLE IF NOT EXISTS RL_WH_ACME_ETL_FULL_AR  COMMENT = 'ACME - full management of WH_ACME_ETL';
CREATE ROLE IF NOT EXISTS RL_WH_ACME_BI_USAGE_AR COMMENT = 'ACME - USAGE on WH_ACME_BI';
CREATE ROLE IF NOT EXISTS RL_WH_ACME_BI_FULL_AR  COMMENT = 'ACME - full management of WH_ACME_BI';

GRANT ROLE RL_WH_ACME_GEN_USAGE_AR TO ROLE SYSADMIN;
GRANT ROLE RL_WH_ACME_GEN_FULL_AR  TO ROLE SYSADMIN;
GRANT ROLE RL_WH_ACME_ETL_USAGE_AR TO ROLE SYSADMIN;
GRANT ROLE RL_WH_ACME_ETL_FULL_AR  TO ROLE SYSADMIN;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE SYSADMIN;
GRANT ROLE RL_WH_ACME_BI_FULL_AR  TO ROLE SYSADMIN;

USE ROLE SYSADMIN;

GRANT USAGE ON WAREHOUSE WH_ACME_GEN TO ROLE RL_WH_ACME_GEN_USAGE_AR;
GRANT USAGE, OPERATE, MONITOR, MODIFY ON WAREHOUSE WH_ACME_GEN TO ROLE RL_WH_ACME_GEN_FULL_AR;
GRANT USAGE ON WAREHOUSE WH_ACME_ETL TO ROLE RL_WH_ACME_ETL_USAGE_AR;
GRANT USAGE, OPERATE, MONITOR, MODIFY ON WAREHOUSE WH_ACME_ETL TO ROLE RL_WH_ACME_ETL_FULL_AR;
GRANT USAGE ON WAREHOUSE WH_ACME_BI TO ROLE RL_WH_ACME_BI_USAGE_AR;
GRANT USAGE, OPERATE, MONITOR, MODIFY ON WAREHOUSE WH_ACME_BI TO ROLE RL_WH_ACME_BI_FULL_AR;

-- Data engineering: operate generator and ETL warehouses, use BI
GRANT ROLE RL_WH_ACME_GEN_FULL_AR  TO ROLE FR_DATA_ENGINEER;
GRANT ROLE RL_WH_ACME_ETL_FULL_AR  TO ROLE FR_DATA_ENGINEER;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR  TO ROLE FR_DATA_ENGINEER;

-- Bank admin: full management of all warehouses (governance owner)
GRANT ROLE RL_WH_ACME_GEN_FULL_AR  TO ROLE FR_BANK_ADMIN;
GRANT ROLE RL_WH_ACME_ETL_FULL_AR  TO ROLE FR_BANK_ADMIN;
GRANT ROLE RL_WH_ACME_BI_FULL_AR   TO ROLE FR_BANK_ADMIN;

-- All other functional roles: BI warehouse usage only
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_RISK_COMPLIANCE;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_CFO_FINANCE;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_BRANCH_MANAGER;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_COUNTRY_DIRECTOR;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_SALES_MANAGER;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_MARKETING_ANALYST;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_CUSTOMER_SERVICE_JUNIOR;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_DATA_SCIENTIST;
GRANT ROLE RL_WH_ACME_BI_USAGE_AR TO ROLE FR_APP_CONSUMER;


/*-----------------------------------------------------------------------------
  8. Governance schema grants

  FR_BANK_ADMIN creates tags, policies and RLS mapping tables. It gets USAGE
  on PROD_ACME and its schemas only so it can set tags; USAGE gives no data
  access.
  FR_DATA_ENGINEER reads the seed lists and writes the logs.
-----------------------------------------------------------------------------*/

GRANT USAGE ON DATABASE GOVERNANCE        TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON SCHEMA   GOVERNANCE.TAGS   TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON SCHEMA   GOVERNANCE.POLICIES    TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON SCHEMA   GOVERNANCE.LOGS   TO ROLE FR_BANK_ADMIN;

GRANT CREATE TAG ON SCHEMA GOVERNANCE.TAGS TO ROLE FR_BANK_ADMIN;
GRANT CREATE MASKING POLICY,
      CREATE ROW ACCESS POLICY,
      CREATE PROJECTION POLICY,
      CREATE AGGREGATION POLICY,
      CREATE JOIN POLICY,
      CREATE TABLE
   ON SCHEMA GOVERNANCE.POLICIES TO ROLE FR_BANK_ADMIN;

GRANT USAGE ON DATABASE PROD_ACME        TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON SCHEMA   PROD_ACME.RAW    TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON SCHEMA   PROD_ACME.BRONZE TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON SCHEMA   PROD_ACME.SILVER TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON SCHEMA   PROD_ACME.GOLD   TO ROLE FR_BANK_ADMIN;

GRANT USAGE ON DATABASE GOVERNANCE      TO ROLE FR_DATA_ENGINEER;
GRANT USAGE ON SCHEMA   GOVERNANCE.SEED TO ROLE FR_DATA_ENGINEER;
GRANT USAGE ON SCHEMA   GOVERNANCE.LOGS TO ROLE FR_DATA_ENGINEER;
GRANT USAGE ON SCHEMA   GOVERNANCE.UTILS TO ROLE FR_DATA_ENGINEER;
GRANT SELECT ON ALL TABLES    IN SCHEMA GOVERNANCE.SEED TO ROLE FR_DATA_ENGINEER;
GRANT SELECT ON FUTURE TABLES IN SCHEMA GOVERNANCE.SEED TO ROLE FR_DATA_ENGINEER;
GRANT SELECT, INSERT ON ALL TABLES    IN SCHEMA GOVERNANCE.LOGS TO ROLE FR_DATA_ENGINEER;
GRANT SELECT, INSERT ON FUTURE TABLES IN SCHEMA GOVERNANCE.LOGS TO ROLE FR_DATA_ENGINEER;


/*-----------------------------------------------------------------------------
  9. Account-level privileges (ACCOUNTADMIN)
-----------------------------------------------------------------------------*/

USE ROLE ACCOUNTADMIN;

-- Tasks for the RAW -> BRONZE pipeline and scheduled dbt runs
GRANT EXECUTE TASK, EXECUTE MANAGED TASK ON ACCOUNT TO ROLE FR_DATA_ENGINEER;

-- Tag-based policies: set policies on tags and set tags on objects
GRANT APPLY MASKING POLICY,
      APPLY ROW ACCESS POLICY,
      APPLY PROJECTION POLICY,
      APPLY AGGREGATION POLICY,
      APPLY JOIN POLICY,
      APPLY TAG
   ON ACCOUNT TO ROLE FR_BANK_ADMIN;

-- Governance views (TAG_REFERENCES, POLICY_REFERENCES) for coverage checks
GRANT DATABASE ROLE SNOWFLAKE.GOVERNANCE_VIEWER TO ROLE FR_BANK_ADMIN;


/*-----------------------------------------------------------------------------
  10. Verification
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

SHOW SCHEMAS IN DATABASE PROD_ACME;
SHOW DATABASE ROLES IN DATABASE PROD_ACME;
SHOW WAREHOUSES LIKE 'WH_ACME%';
SHOW ROLES LIKE 'FR_%';
SHOW ROLES LIKE 'RL_WH_%';
SHOW GRANTS TO ROLE FR_BRANCH_MANAGER;
