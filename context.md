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
