# ACME (dummy customer)

## Account
- Type: internal demo account, not a real customer (no Salesforce account, no use case, no PS Comments)
- Purpose: sandbox where Ricardo builds POCs and demos to explain Snowflake capabilities to real customers
- Owner: Ricardo Silva (Account Engineer)

## Demos and POCs
- (none yet) - add one line per demo: name, folder under `demos/`, what it shows, which real customers it was used for
- Account setup best practices - `demos/account_setup_best_practices/` - 2 Workspace notebooks (Spanish docs): 01 GOVERNANCE db (UTILS/RULES/POLICIES managed access), network rule + hybrid policy (not applied), account password policy, CREATE_USER_PERSONA SP (owner USERADMIN); 02 CREATE_DATABASE / CREATE_SCHEMA SPs (owner SYSADMIN) with RL_<DB>_RO|RW_AR and RL_<DB>_<SCHEMA>_RO|RW_AR database roles. Not yet used with customers.

## Session History
- 2026-11-23: Built account setup best-practices notebooks (local only - Workspace upload failed: SALES_RISILVA connection auth method not allowed by org policy, needs EXTERNALBROWSER/OAuth). Not tested - Ricardo will test on SALES_RISILVA.
- 2026-11-23: Notebook 01 revised per Ricardo: no extra privileges for system roles (ACCOUNTADMIN creates/applies network and password policies), added NP_ACCOUNTADMIN_ANYWHERE (0.0.0.0/0) applied at user level to ACCOUNTADMIN users, added SSO best-practice section (Entra ID/Okta/SAML + SCIM) and per-parameter password policy explanation.
- 2026-11-23: Added `00_github_integration.sql` (GOVERNANCE.INTEGRATIONS schema, read-only PAT secret, API integration limited to github.com/sfc-gh-risilva, git repo REPO_AE_ACME). All created by ACCOUNTADMIN, no grants to system roles. Not tested.
- 2026-11-23: Added SQL script versions `01_account_foundation.sql` and `02_database_schema_provisioning.sql` (generated from the notebooks; markdown as comments). Not tested.
- 2026-11-23: Renamed database roles: DB-level RL_DB_RO|RW_AR, schema-level RL_SC_<SCHEMA>_RO|RW_AR (database roles are scoped to the DB, so the DB name is not repeated). Notebook 02 and its .sql regenerated.
- 2026-11-30: Banking demo `sql/00_platform_setup.sql` section 7 reworked: per-warehouse account roles RL_WH_ACME_<GEN|ETL|BI>_USAGE_AR / _FULL_AR granted to FR_ roles (FR_BANK_ADMIN now FULL on all three). Updated acme_context(_es).md 4.3 and technical_info(_es).md section 2. Not tested.
- 2026-11-30: Wrote banking demo scripts sql/00_governance_setup.sql (seed/log tables, tags, masking, projection, aggregation, join policies), sql/01_raw_ddl.sql (30 RAW tables with PII tags) and sql/02_generate_data.sql (Snowpark GEN_ACME_DATA with P_SCALE, VALIDATE_ACME). Not run or compiled: Ricardo executes all SQL himself. RLS policies/mapping tables and schema tagging deferred to 06_rls_and_policies.sql. Next: run the 2% test, then full load, then 03_bronze_streams_tasks.sql.
- 2026-11-30: Ricardo ran 00_governance_setup.sql successfully (one fix: alias ROWS is reserved, renamed ROWS_ in the final seed-count query). Applied an area prefix convention to the 30 RAW tables (REF_, CUS_, FIN_, LND_, CRD_, SLS_, MKT_, RSK_, SUP_) in 01_raw_ddl.sql, 02_generate_data.sql and the demo docs. 01 and 02 not run yet.
- 2026-11-30: Full ACME banking demo data load completed on PROD_ACME.RAW (30 tables, area prefixes). VALIDATE_ACME() = 0 violations for checks 1-7; checks 8-12 PENDING until SILVER/GOLD. Run fixes applied to 02_generate_data.sql: COMMENT before EXECUTE AS, '...'::TIMESTAMP_NTZ instead of TIMESTAMP_NTZ literal, and MKT_CAMPAIGN_EVENTS rewritten from a BETWEEN range join to an equi-join on (channel, campaign rank) - 2% test went from 16 min to 2 min. Next: 03_bronze_streams_tasks.sql.
- 2026-11-30: BRONZE layer done (30 tables, 30 append-only streams, root + 9 domain tasks, *_USD derived from REF_FX_RATES). Lessons: streams must exist BEFORE loading the source or the history needs a backfill (re-ran the generator instead); BRONZE money columns realigned to RAW NUMBER(18,2); CREATE TASK needs COMMENT before AFTER/WHEN. Next decision: where the dbt project for SILVER/GOLD lives.
