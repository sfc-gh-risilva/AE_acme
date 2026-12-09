/*=============================================================================
  ACME Bank demo - 06 Row access, aggregation and join policies

  Attaches the remaining tag-based policies to SILVER and GOLD, seeds the RLS
  mapping tables, and adds the governance validation checks 8 to 12.

  Prerequisites: everything through sql/05_gold_dynamic_tables.sql, with
  SILVER and GOLD populated.

  What this adds (masking and projection are already live from
  00_governance_setup.sql, propagated from RAW):

  | Policy      | Tag                       | Set on              | Restricts                        |
  |-------------|---------------------------|---------------------|----------------------------------|
  | Row access  | RLS_BRANCH_SCOPE          | SILVER, GOLD schema | FR_BRANCH_MANAGER                |
  | Row access  | RLS_COUNTRY_SCOPE         | SILVER, GOLD schema | FR_COUNTRY_DIRECTOR              |
  | Aggregation | AGG_CUSTOMER_LEVEL        | GOLD schema         | FR_CUSTOMER_SERVICE_JUNIOR       |
  | Join        | JOIN_CUSTOMER_AUDIENCE    | 2 GOLD tables       | FR_MARKETING_ANALYST, FR_APP_CONSUMER |

  Read this before running
  - Tagging a schema applies the policy to every table and dynamic table in
    it, including ones created later. That is the point: dbt-style rebuilds or
    a CREATE OR REPLACE DYNAMIC TABLE stay protected without re-tagging.
  - It may also reinitialise the dynamic tables, and a row access policy that
    reads a mapping table can stop a dynamic table from refreshing
    incrementally. Incremental refresh tolerates base-table policies only
    when they are pass-through for the refresh role. The refreshes run as
    FR_DATA_ENGINEER, which holds neither restricted functional role and is
    granted RL_PII_GEO_FULL_AR in section 1, so both policies short-circuit
    to TRUE for it. Verified on 2026-12-02: after attaching the policies all
    19 SILVER tables and the 9 GOLD facts were still INCREMENTAL, so the
    mapping-table lookup did not block incremental refresh. Section 8
    re-checks it, and section 9 has the rollback if a later change regresses.
  - The policies test IS_DATABASE_ROLE_IN_SESSION and IS_ROLE_IN_SESSION,
    which consider secondary roles. With DEFAULT_SECONDARY_ROLES = ALL a user
    who also holds SYSADMIN sees everything regardless of their primary role.
    Demo with USE SECONDARY ROLES NONE, or with users that hold exactly one
    functional role.
=============================================================================*/


/*-----------------------------------------------------------------------------
  1. RLS tags

  Separate tags per policy: a tag can carry only one row access policy, and a
  tag holding a masking policy cannot also take one, so these are distinct
  from PII_CATEGORY.
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

-- The dynamic table refreshes must read every row to build SILVER and GOLD.
-- They run as FR_DATA_ENGINEER, which does not hold FR_BRANCH_MANAGER and so
-- already passes the policy, but granting the bypass role makes the intent
-- explicit and keeps the pipeline working if it is ever given one of the
-- restricted roles.
GRANT DATABASE ROLE PROD_ACME.RL_PII_GEO_FULL_AR TO ROLE FR_DATA_ENGINEER;

USE ROLE FR_BANK_ADMIN;
USE WAREHOUSE WH_ACME_BI;

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.RLS_BRANCH_SCOPE
    ALLOWED_VALUES 'branch'
    COMMENT = 'Data filtered by branch for FR_BRANCH_MANAGER';

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE
    ALLOWED_VALUES 'country'
    COMMENT = 'Data filtered by country for FR_COUNTRY_DIRECTOR';


/*-----------------------------------------------------------------------------
  2. Mapping tables

  The mapping is by user, not by role, because many managers share one
  functional role. The policy body runs with the policy owner's rights, so
  the querying role needs no privilege on these tables.
-----------------------------------------------------------------------------*/

CREATE TABLE IF NOT EXISTS GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS (
    USER_NAME         VARCHAR,
    ALLOWED_BRANCH_ID NUMBER,
    COMMENT_          VARCHAR,
    PRIMARY KEY (USER_NAME, ALLOWED_BRANCH_ID)
) COMMENT = 'Which branches each branch manager may see';

CREATE TABLE IF NOT EXISTS GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS (
    USER_NAME            VARCHAR,
    ALLOWED_COUNTRY_CODE VARCHAR(2),
    COMMENT_             VARCHAR,
    PRIMARY KEY (USER_NAME, ALLOWED_COUNTRY_CODE)
) COMMENT = 'Which countries each country director may see';

-- Seed the current user so the demo is testable straight away: two Colombian
-- branches, and Colombia plus Brazil as a country director.
DELETE FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS  WHERE USER_NAME = CURRENT_USER();
DELETE FROM GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS WHERE USER_NAME = CURRENT_USER();

INSERT INTO GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS (USER_NAME, ALLOWED_BRANCH_ID, COMMENT_)
SELECT CURRENT_USER(), BRANCH_ID, 'demo: ' || BRANCH_NAME
FROM PROD_ACME.GOLD.DIM_BRANCH
WHERE COUNTRY_CODE = 'CO'
ORDER BY BRANCH_ID
LIMIT 2;

INSERT INTO GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS (USER_NAME, ALLOWED_COUNTRY_CODE, COMMENT_)
VALUES (CURRENT_USER(), 'CO', 'demo'),
       (CURRENT_USER(), 'BR', 'demo');

-- Template for the real persona users, once they exist:
-- INSERT INTO GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS VALUES ('ANA_BOGOTA', 12, 'Bogota Chapinero');
-- INSERT INTO GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS VALUES ('MARCELO_SP', 'BR', 'Brazil director');


/*-----------------------------------------------------------------------------
  3. Row access policies

  The bypass is RL_PII_GEO_FULL_AR, the database role created for exactly
  this ("Geographic: bypasses the branch and country row filters"). Row scope
  and column masking are separate concerns, so the policies deliberately do
  NOT test RL_DB_DDM_FULL_AR: that role governs whether PII is readable, and
  using it here would mean granting someone unmasked PII silently also
  removes their row filter. RL_DB_RW_AR is likewise about write access.

  A session sees every row when it carries RL_PII_GEO_FULL_AR, or when it
  does not hold the restricted functional role at all. The second clause is
  what lets the CFO, sales, marketing and the dynamic table refreshes through
  unfiltered; the bypass role only matters for a session that DOES hold
  FR_BRANCH_MANAGER or FR_COUNTRY_DIRECTOR. A branch manager with no mapping
  row sees nothing, which is the safe default.

  Database role names are relative: inside a policy they resolve against the
  database of the protected table.

  The first clause names the refresh role explicitly. A dynamic table that
  reads a protected table stays incremental only when the policy is
  pass-through for its refresh role, and a policy that looks up a table is
  only recognised as pass-through through an allow-listed function such as
  IS_ROLE_IN_SESSION. IS_DATABASE_ROLE_IN_SESSION is not on that list, so
  with the database role alone the lookup subquery stayed in the plan and
  incremental refresh failed.

  The mapping lookup is an uncorrelated IN (SELECT ...), not a correlated
  EXISTS that mentions the policy column. A dynamic table that reads a
  protected table inlines the policy into its own query, and a correlated
  subquery makes that query impossible to refresh incrementally: SILVER
  stopped refreshing on 2026-12-02 with "Change tracking is not supported on
  queries with correlated subquery expressions" until the policies were
  rewritten (07b_data_fixes.sql, section 0).
-----------------------------------------------------------------------------*/

CREATE OR REPLACE ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH
AS (BRANCH_ID NUMBER) RETURNS BOOLEAN ->
    IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')
    OR IS_DATABASE_ROLE_IN_SESSION('RL_PII_GEO_FULL_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_BRANCH_MANAGER')
    OR BRANCH_ID IN (
        SELECT m.ALLOWED_BRANCH_ID FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER());
SELECT * FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS;
CREATE OR REPLACE ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY
AS (COUNTRY_CODE VARCHAR) RETURNS BOOLEAN ->
    IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')
    OR IS_DATABASE_ROLE_IN_SESSION('RL_PII_GEO_FULL_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_COUNTRY_DIRECTOR')
    OR COUNTRY_CODE IN (
        SELECT m.ALLOWED_COUNTRY_CODE FROM GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER());


/*-----------------------------------------------------------------------------
  4. Attach the policies to their tags

  The signature must match a column on the table or the policy is silently
  not enforced there, which is what validation check 8 looks for. The second
  signature in each list is an alias for tables that name the column
  differently. Both are RESTRICTIVE, so a user must pass both filters.
-----------------------------------------------------------------------------*/

ALTER TAG GOVERNANCE.TAGS.RLS_BRANCH_SCOPE
    SET ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH
    ON (BRANCH_ID NUMBER), (HOME_BRANCH_ID NUMBER) RESTRICTIVE;

ALTER TAG GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE
    SET ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY
    ON (COUNTRY_CODE VARCHAR), (COUNTRY VARCHAR) RESTRICTIVE;


/*-----------------------------------------------------------------------------
  5. Tag the SILVER and GOLD schemas

  RAW and BRONZE are deliberately not tagged: only data engineering and risk
  can read them, and filtering the source of the pipeline would complicate
  the refreshes for no governance gain.
-----------------------------------------------------------------------------*/

ALTER SCHEMA PROD_ACME.SILVER SET TAG
    GOVERNANCE.TAGS.RLS_BRANCH_SCOPE = 'branch',
    GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE = 'country';

ALTER SCHEMA PROD_ACME.GOLD SET TAG
    GOVERNANCE.TAGS.RLS_BRANCH_SCOPE = 'branch',
    GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE = 'country';


/*-----------------------------------------------------------------------------
  6. Aggregation policy on GOLD

  The policy and tag already exist (00_governance_setup.sql); this attaches
  the tag to the schema. Tables with CUSTOMER_ID are enforced, so the junior
  service role must group into at least 10 distinct customers. The marts have
  no CUSTOMER_ID, so they stay freely readable.
-----------------------------------------------------------------------------*/

ALTER SCHEMA PROD_ACME.GOLD SET TAG
    GOVERNANCE.TAGS.AGG_CUSTOMER_LEVEL = 'customer_level';


/*-----------------------------------------------------------------------------
  7. Join policy on the customer-level GOLD tables

  Tagged table by table, not at schema level, so the marts are unaffected.
  Marketing and the app identities must join these on CUSTOMER_ID rather than
  list the customer base.
-----------------------------------------------------------------------------*/

ALTER TABLE PROD_ACME.GOLD.DIM_CUSTOMER
    SET TAG GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE = 'audience';

ALTER TABLE PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES
    SET TAG GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE = 'audience';


/*-----------------------------------------------------------------------------
  8. Governance validation (checks 8 to 12)

  VALIDATE_ACME() in 02_generate_data.sql covers the data consistency rules
  (checks 1 to 7) and reports these five as PENDING, because they need SILVER
  and GOLD. They live here as their own procedure instead, so each script
  stays self-contained. Every check must return 0 violations.
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

CREATE OR REPLACE PROCEDURE GOVERNANCE.UTILS.VALIDATE_ACME_GOVERNANCE()
RETURNS TABLE (CHECK_NO NUMBER, CHECK_NAME VARCHAR, VIOLATIONS NUMBER, DETAIL VARCHAR, STATUS VARCHAR)
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
COMMENT = 'ACME banking demo: governance coverage checks 8 to 12; every check must return 0'
EXECUTE AS OWNER
AS
$$
def main(session):
    rows = []

    def scalar(sql):
        return int(session.sql(sql).collect()[0][0] or 0)

    def names(sql):
        return [r[0] for r in session.sql(sql).collect()]

    # 8. A tagged table with no column matching the policy signature or an
    #    alias is silently unprotected. DIM_PRODUCT is the documented
    #    exemption: a product has no geography.
    unprotected = names("""
        SELECT TABLE_SCHEMA || '.' || TABLE_NAME
        FROM PROD_ACME.INFORMATION_SCHEMA.TABLES t
        WHERE t.TABLE_SCHEMA IN ('SILVER', 'GOLD')
          AND t.TABLE_NAME <> 'DIM_PRODUCT'
          AND (NOT EXISTS (SELECT 1 FROM PROD_ACME.INFORMATION_SCHEMA.COLUMNS c
                           WHERE c.TABLE_SCHEMA = t.TABLE_SCHEMA AND c.TABLE_NAME = t.TABLE_NAME
                             AND c.COLUMN_NAME IN ('BRANCH_ID', 'HOME_BRANCH_ID'))
            OR NOT EXISTS (SELECT 1 FROM PROD_ACME.INFORMATION_SCHEMA.COLUMNS c
                           WHERE c.TABLE_SCHEMA = t.TABLE_SCHEMA AND c.TABLE_NAME = t.TABLE_NAME
                             AND c.COLUMN_NAME IN ('COUNTRY_CODE', 'COUNTRY')))
        ORDER BY 1""")
    rows.append((8, 'Tagged SILVER/GOLD tables with no column matching the RLS signature',
                 len(unprotected), ', '.join(unprotected)[:2000] or 'all tables covered'))

    # 9. A branch manager or country director with no mapping row sees no
    #    rows at all, so an empty mapping table means the RLS demo is broken.
    empty_maps = []
    for tbl, who in [('RLS_BRANCH_ACCESS', 'branch managers'),
                     ('RLS_COUNTRY_ACCESS', 'country directors')]:
        if scalar(f"SELECT COUNT(*) FROM GOVERNANCE.POLICIES.{tbl}") == 0:
            empty_maps.append(f'{tbl} is empty ({who} would see nothing)')
    rows.append((9, 'RLS mapping tables with no rows', len(empty_maps),
                 ', '.join(empty_maps) or 'both mappings populated'))

    # 10. The projection-restricted columns must carry PROJ_RESTRICTED
    #     everywhere they exist.
    missing_proj = []
    for layer, table in [('RAW', 'CUS_CUSTOMERS'), ('BRONZE', 'CUS_CUSTOMERS'),
                         ('SILVER', 'INT_CUSTOMERS'), ('RAW', 'CRD_CARDS'),
                         ('BRONZE', 'CRD_CARDS'), ('SILVER', 'INT_CARDS')]:
        fqn = f'PROD_ACME.{layer}.{table}'
        present = set(names(
            f"SELECT COLUMN_NAME FROM PROD_ACME.INFORMATION_SCHEMA.COLUMNS "
            f"WHERE TABLE_SCHEMA = '{layer}' AND TABLE_NAME = '{table}' "
            f"AND COLUMN_NAME IN ('NATIONAL_ID','PASSPORT_NUMBER','PAN')"))
        if not present:
            continue
        tagged = set(names(
            f"SELECT COLUMN_NAME FROM TABLE(PROD_ACME.INFORMATION_SCHEMA."
            f"TAG_REFERENCES_ALL_COLUMNS('{fqn}', 'TABLE')) "
            f"WHERE TAG_NAME = 'PROJ_RESTRICTED'"))
        for col in sorted(present - tagged):
            missing_proj.append(f'{fqn}.{col}')
    rows.append((10, 'NATIONAL_ID / PASSPORT_NUMBER / PAN columns without the PROJ_RESTRICTED tag',
                 len(missing_proj), ', '.join(missing_proj) or 'all restricted columns tagged'))

    # 11. Every GOLD table holding CUSTOMER_ID should show the aggregation
    #     policy, which it inherits from the schema tag.
    gold_cust = names("""
        SELECT TABLE_NAME FROM PROD_ACME.INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = 'GOLD' AND COLUMN_NAME = 'CUSTOMER_ID' ORDER BY 1""")
    no_agg = []
    for t in gold_cust:
        n = scalar(
            f"SELECT COUNT(*) FROM TABLE(PROD_ACME.INFORMATION_SCHEMA.POLICY_REFERENCES("
            f"REF_ENTITY_NAME => 'PROD_ACME.GOLD.{t}', REF_ENTITY_DOMAIN => 'TABLE')) "
            f"WHERE POLICY_KIND ILIKE '%AGGREGATION%'")
        if n == 0:
            no_agg.append(t)
    rows.append((11, 'GOLD tables with CUSTOMER_ID not showing the aggregation policy',
                 len(no_agg), ', '.join(no_agg) or f'{len(gold_cust)} customer-level tables covered'))

    # 12. The two customer-level tables must carry the join tag.
    no_join = []
    for t in ['DIM_CUSTOMER', 'FEAT_CUSTOMER_FEATURES']:
        n = scalar(
            f"SELECT COUNT(*) FROM TABLE(PROD_ACME.INFORMATION_SCHEMA."
            f"TAG_REFERENCES('PROD_ACME.GOLD.{t}', 'TABLE')) "
            f"WHERE TAG_NAME = 'JOIN_CUSTOMER_AUDIENCE'")
        if n == 0:
            no_join.append(t)
    rows.append((12, 'DIM_CUSTOMER / FEAT_CUSTOMER_FEATURES without the JOIN_CUSTOMER_AUDIENCE tag',
                 len(no_join), ', '.join(no_join) or 'both tagged'))

    out = [(no, name, v, detail, 'OK' if v == 0 else 'VIOLATIONS')
           for no, name, v, detail in rows]
    for no, name, v, detail, status in out:
        safe = name.replace("'", "''")
        session.sql(
            "INSERT INTO GOVERNANCE.LOGS.VALIDATION_RESULTS (CHECK_NAME, VIOLATIONS, STATUS) "
            f"SELECT '{safe}', {v}, '{status}'").collect()
    return session.create_dataframe(
        out, schema=['CHECK_NO', 'CHECK_NAME', 'VIOLATIONS', 'DETAIL', 'STATUS'])
$$;

GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.VALIDATE_ACME_GOVERNANCE() TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.VALIDATE_ACME_GOVERNANCE() TO ROLE FR_DATA_ENGINEER;
GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.VALIDATE_ACME_GOVERNANCE() TO ROLE FR_RISK_COMPLIANCE;


/*-----------------------------------------------------------------------------
  9. Verification
-----------------------------------------------------------------------------*/

USE ROLE FR_BANK_ADMIN;

-- Every check must report 0 violations
CALL GOVERNANCE.UTILS.VALIDATE_ACME_GOVERNANCE();

-- Policies now attached, by kind
SELECT POLICY_KIND, POLICY_NAME, REF_ENTITY_NAME, REF_COLUMN_NAME
FROM TABLE(PROD_ACME.INFORMATION_SCHEMA.POLICY_REFERENCES(
        REF_ENTITY_NAME => 'PROD_ACME.GOLD.DIM_CUSTOMER', REF_ENTITY_DOMAIN => 'TABLE'))
ORDER BY POLICY_KIND, REF_COLUMN_NAME;

-- Refresh modes must not have regressed: SILVER should still be INCREMENTAL.
-- A row access policy that reads a mapping table can block incremental
-- refresh if Snowflake does not treat it as pass-through for the refresh role.
SHOW DYNAMIC TABLES IN DATABASE PROD_ACME;

SELECT "schema_name" || '.' || "name" AS DT, "refresh_mode", "refresh_mode_reason", "rows"
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "refresh_mode" <> 'INCREMENTAL' AND "schema_name" = 'SILVER'
ORDER BY 1;


/*-----------------------------------------------------------------------------
  10. Role tests

  Run each block in a fresh session. USE SECONDARY ROLES NONE matters: the
  policies test role membership across primary and secondary roles, so a user
  who also holds SYSADMIN would otherwise bypass every filter.
-----------------------------------------------------------------------------*/

-- Branch manager: only the mapped branches, PII partially masked
--/* 
 USE SECONDARY ROLES NONE;
 USE ROLE FR_BRANCH_MANAGER;
 SELECT COUNT(*) AS CUSTOMERS, COUNT(DISTINCT BRANCH_ID) AS BRANCHES_VISIBLE
 FROM PROD_ACME.GOLD.DIM_CUSTOMER;              -- expect 2 branches
 SELECT BRANCH_ID, BRANCH_NAME, CUSTOMERS_COUNT FROM PROD_ACME.GOLD.MART_BRANCH_PERFORMANCE;
 

-- Country director: only the mapped countries
 USE ROLE FR_COUNTRY_DIRECTOR;
 SELECT COUNTRY_CODE, COUNT(*) FROM PROD_ACME.GOLD.DIM_CUSTOMER GROUP BY 1;  -- expect CO, BR

-- Risk and compliance: everything, unmasked
 USE ROLE FR_RISK_COMPLIANCE;
 SELECT COUNT(DISTINCT BRANCH_ID) FROM PROD_ACME.GOLD.DIM_CUSTOMER;          -- expect 150
 SELECT * FROM PROD_ACME.GOLD.DIM_CUSTOMER LIMIT 10;                         -- expect UNMASKED


-- Junior service agent: aggregates of 10+ distinct customers only
 USE ROLE FR_CUSTOMER_SERVICE_JUNIOR;
 SELECT COUNTRY_CODE, COUNT(*) FROM PROD_ACME.GOLD.DIM_CUSTOMER GROUP BY 1;  -- allowed
 SELECT * FROM PROD_ACME.GOLD.DIM_CUSTOMER LIMIT 5;                          -- suppressed

-- Marketing analyst: must join DIM_CUSTOMER, cannot list it
 USE ROLE FR_MARKETING_ANALYST;
 SELECT * FROM PROD_ACME.GOLD.DIM_CUSTOMER LIMIT 5;                          -- error: join required
 SELECT c.SEGMENT, COUNT(*) FROM PROD_ACME.GOLD.DIM_CUSTOMER c
   JOIN PROD_ACME.GOLD.FCT_CAMPAIGN_EVENTS e ON e.CUSTOMER_ID = c.CUSTOMER_ID
   GROUP BY 1;                                                               -- allowed
-- */

/*-----------------------------------------------------------------------------
  11. Rollback

  If the row access policies break incremental refresh, unset the schema tags
  first: a tag cannot be dropped while a policy is attached, and a policy
  cannot be dropped while attached to a tag.
-----------------------------------------------------------------------------*/

-- ALTER SCHEMA PROD_ACME.SILVER UNSET TAG
--     GOVERNANCE.TAGS.RLS_BRANCH_SCOPE, GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE;
-- ALTER SCHEMA PROD_ACME.GOLD UNSET TAG
--     GOVERNANCE.TAGS.RLS_BRANCH_SCOPE, GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE;
-- ALTER TAG GOVERNANCE.TAGS.RLS_BRANCH_SCOPE  UNSET ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH;
-- ALTER TAG GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE UNSET ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY;
