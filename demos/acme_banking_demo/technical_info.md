# ACME Banking demo - technical information

Technical design for the ACME banking demo on `PROD_ACME`. For the business context, personas, synthetic sources and consumer definitions, see [acme_context.md](acme_context.md). Spanish version: [technical_info_es.md](technical_info_es.md).

## 1. Architecture

```
Synthetic generator (Snowpark + GENERATOR)
        │
        ▼
PROD_ACME.RAW ──stream+task──▶ PROD_ACME.BRONZE ──dbt──▶ PROD_ACME.SILVER ──dbt / DT──▶ PROD_ACME.GOLD
                                                                                          │
                                  ┌───────────────────────────────────────────────────────┤
                                  ▼                 ▼                ▼               ▼          ▼
                           AI/BI dashboards    HTML report    Streamlit (SiS)   SAR app   Cortex Agent
                                                                                          ML model / UDF
```

| Layer | Schema | Purpose | Build mechanism |
|---|---|---|---|
| Raw | `RAW` | Data as received, original column names, batch-loaded | Generator writes, stream and task append |
| Bronze | `BRONZE` | Upper-case column names, typed columns, `_LOADED_AT`, `_SOURCE_BATCH`, UTC timestamps | dbt incremental views/tables, fed by stream |
| Silver | `SILVER` | Joins, cleansing, SCD2 dimensions, business rules | dbt models and snapshots |
| Gold | `GOLD` | Facts, dimensions, marts, KPIs, feature table | dbt tables, dynamic tables for near-real-time marts |
| Governance | `GOVERNANCE` | Policies, tags, RLS mapping, procedures | SQL scripts, owned by `SYSADMIN` |

Naming:
- Schemas are `RAW`, `BRONZE`, `SILVER`, `GOLD`, `GOVERNANCE`.
- Tables are `UPPER_SNAKE_CASE`.
- RAW tables are prefixed by business area, followed by the source name: `REF_` reference data, `CUS_` customers, `FIN_` finance, `LND_` lending, `CRD_` cards, `SLS_` sales, `MKT_` marketing, `RSK_` risk and compliance, `SUP_` customer support (for example `FIN_TRANSACTIONS`, `SLS_LEADS`). Column names do not change.
- Columns are `UPPER_SNAKE_CASE` from BRONZE onwards. RAW tables also use `UPPER_SNAKE_CASE` unquoted names, so the tag and policy statements work without quoting; BRONZE adds `_LOADED_AT` and `_SOURCE_BATCH`.
- Facts are prefixed `FCT_`, dimensions `DIM_`, marts `MART_`, and feature tables `FEAT_`.

## 2. Database and provisioning

- Database `PROD_ACME`, created with `GOVERNANCE.UTILS.CREATE_DATABASE('PROD_ACME', 1)` from `demos/account_setup_best_practices/02_database_schema_provisioning.sql`. This creates the `RL_DB_RO_AR`, `RL_DB_RW_AR`, `RL_DB_DDM_FULL_AR` and `RL_DB_PART_AR` database roles.
- Schemas are created with `GOVERNANCE.UTILS.CREATE_SCHEMA('PROD_ACME', '<SCHEMA>')`, giving each schema its `RL_SC_<SCHEMA>_RO_AR` and `RL_SC_<SCHEMA>_RW_AR` roles.
- Warehouses:

| Warehouse | Size | Use |
|---|---|---|
| `WH_ACME_GEN` | MEDIUM | Synthetic generation, one-off |
| `WH_ACME_ETL` | SMALL | Streams, tasks, dbt runs |
| `WH_ACME_BI` | XSMALL | Dashboards, Streamlit, app queries (auto-suspend 60s) |

- Warehouse access goes through account roles, never direct grants to functional roles. Per warehouse: `RL_WH_ACME_<GEN|ETL|BI>_USAGE_AR` (USAGE) and `RL_WH_ACME_<GEN|ETL|BI>_FULL_AR` (USAGE, OPERATE, MONITOR, MODIFY). `FR_DATA_ENGINEER` gets FULL on GEN and ETL and USAGE on BI; `FR_BANK_ADMIN` gets FULL on all three; every other functional role gets USAGE on BI. Created in section 7 of `sql/00_platform_setup.sql`.

## 3. Tables

Row counts are targets. "RAW" holds the original shape, and "BRONZE" adds the standardized name and metadata columns.

### 3.1 Reference and master data (RAW)

| Table | Rows | Key | Notes |
|---|---|---|---|
| `REF_GEO_ZONES` | ~120 | `ZONE_ID` | 10 LATAM countries, about 12 cities each, with region (Brazil, Mexico and Central America, Andean, Southern Cone). Source of the RLS mapping. |
| `REF_BRANCHES` | 150 | `BRANCH_ID` | FK `ZONE_ID`. SCD2 in SILVER. |
| `REF_EMPLOYEES` | ~2,000 | `EMPLOYEE_ID` | FK `BRANCH_ID`, `MANAGER_ID` (self). |
| `REF_PRODUCTS` | ~45 | `PRODUCT_ID` | Family and category. Includes the currency exchange family (spot exchange, any pair of the 10 currencies). |
| `REF_FX_RATES` | ~19,400 | `(CURRENCY, RATE_DATE)` | Daily rates vs USD for 9 currencies (COP, BRL, ARS, CLP, MXN, CRC, UYU, PEN, HNL), 2021 to 2026. Panama uses USD. |
| `CUS_CUSTOMERS` | ~100,000 | `CUSTOMER_ID` | FK `BRANCH_ID`, `ZONE_ID`. Full PII. SCD2 in SILVER. |
| `CUS_CUSTOMER_ADDRESSES` | ~110,000 | `ADDRESS_ID` | FK `CUSTOMER_ID`. Sensitive PII. |
| `CUS_CONSENT` | ~250,000 | `CONSENT_ID` | FK `CUSTOMER_ID`. Channel, status, valid_from, valid_to. |

### 3.2 Finance

| Table | Rows | Key | Notes |
|---|---|---|---|
| `FIN_ACCOUNTS` | ~180,000 | `ACCOUNT_ID` | FK `CUSTOMER_ID`, `PRODUCT_ID`, `BRANCH_ID`. Local account key (CLABE, CBU, CCI, account number) as identifier PII; `CURRENCY` is the country's local currency, except the multi-currency wallets of FX-active customers (see 4.3). `ACCOUNT_ID` equals `CUSTOMER_ID` for each customer's main account. |
| `FIN_TRANSACTIONS` | ~1,000,000 | `TRANSACTION_ID` | FK `ACCOUNT_ID`. Signed amount, currency, channel, category. |
| `FIN_GL_ENTRIES` | ~1,000,000 | `GL_ENTRY_ID` | FK `ACCOUNT_CODE` to chart of accounts; reconciled daily to FIN_TRANSACTIONS. |
| `FIN_FX_CONVERSIONS` | ~200,000 | `CONVERSION_ID` | Currency exchange product. FK `CUSTOMER_ID`, `FROM_ACCOUNT_ID`, `TO_ACCOUNT_ID`, `PRODUCT_ID`. Columns: `FROM_CURRENCY`, `TO_CURRENCY`, `FROM_AMOUNT`, `TO_AMOUNT`, `RATE_APPLIED`, `SPREAD_BPS`, `CONVERSION_TS`, `CHANNEL`. Covers all 90 directional pairs among the 10 currencies; each conversion posts two rows in FIN_TRANSACTIONS (debit and credit). |
| `FIN_BUDGETS` | ~1,800 | `(BRANCH_ID, PERIOD)` | Monthly revenue and opex budget per branch for the last 12 months, in USD. |

### 3.3 Lending

| Table | Rows | Key | Notes |
|---|---|---|---|
| `LND_LOANS` | ~60,000 | `LOAN_ID` | FK `CUSTOMER_ID`, `ACCOUNT_ID`, `PRODUCT_ID`. Principal, rate, term, status. |
| `LND_LOAN_SCHEDULE` | ~1,000,000 | `(LOAN_ID, INSTALLMENT_NO)` | Planned installments; principal and interest split. |
| `LND_LOAN_PAYMENTS` | ~1,000,000 | `PAYMENT_ID` | FK `LOAN_ID`. Actual payments; reconciles to schedule. |
| `LND_CREDIT_SCORES` | ~180,000 | `SCORE_ID` | FK `CUSTOMER_ID`. Score, bureau date, band. |

### 3.4 Cards

| Table | Rows | Key | Notes |
|---|---|---|---|
| `CRD_CARDS` | ~120,000 | `CARD_ID` | FK `CUSTOMER_ID`, `ACCOUNT_ID`. PAN (identifier PII, projection-restricted). |
| `CRD_CARD_TRANSACTIONS` | ~1,000,000 | `CARD_TXN_ID` | FK `CARD_ID`. Merchant, MCC, amount, status. |
| `CRD_DISPUTES` | ~12,000 | `DISPUTE_ID` | FK `CARD_TXN_ID`. Reason, status, resolution days. |

### 3.5 Sales

| Table | Rows | Key | Notes |
|---|---|---|---|
| `SLS_LEADS` | ~150,000 | `LEAD_ID` | FK `EMPLOYEE_ID` (owner), `CAMPAIGN_ID` (source). |
| `SLS_OPPORTUNITIES` | ~40,000 | `OPPORTUNITY_ID` | FK `LEAD_ID`, `PRODUCT_ID`. Stage, amount, probability. |
| `SLS_PRODUCT_CONTRACTS` | ~70,000 | `CONTRACT_ID` | FK `OPPORTUNITY_ID` (NULL for direct and digital contracts), `CUSTOMER_ID`, `PRODUCT_ID`. Signed amount in USD and date. |
| `SLS_SALES_TARGETS` | ~2,400 | `(EMPLOYEE_ID, PERIOD)` | Monthly target for the last 12 months: regional contract total divided by the sales officers in the region. |

### 3.6 Marketing

| Table | Rows | Key | Notes |
|---|---|---|---|
| `MKT_CAMPAIGNS` | ~300 | `CAMPAIGN_ID` | Channel, budget, start and end date. |
| `MKT_CAMPAIGN_EVENTS` | ~1,000,000 | `EVENT_ID` | FK `CAMPAIGN_ID`, `CUSTOMER_ID`. Impression, click, conversion. Only with active consent. |

### 3.7 Risk, compliance and service

| Table | Rows | Key | Notes |
|---|---|---|---|
| `RSK_KYC_REVIEWS` | ~100,000 | `KYC_ID` | FK `CUSTOMER_ID`, `EMPLOYEE_ID`. Risk rating, outcome. |
| `RSK_AML_ALERTS` | ~8,000 | `ALERT_ID` | FK `CUSTOMER_ID`, optional `TRANSACTION_ID`. Rule, score, status. |
| `RSK_COMPLAINTS` | ~9,000 | `COMPLAINT_ID` | FK `CUSTOMER_ID`, `BRANCH_ID`. Category, resolution days. |
| `SUP_SUPPORT_TICKETS` | ~60,000 | `TICKET_ID` | FK `CUSTOMER_ID`. Channel, priority, SLA met flag. |

## 4. Synthetic data generation

### 4.1 Method

- Snowpark Python procedure `GOVERNANCE.UTILS.GEN_ACME_DATA(P_SEED NUMBER, P_START_DATE DATE, P_END_DATE DATE, P_SCALE FLOAT DEFAULT 1.0)` writes RAW tables in dependency order. `P_SCALE` multiplies the row targets (use 0.02 for a quick test). Each step is logged in `GOVERNANCE.LOGS.GENERATOR_RUNS`.
- Large tables are built with Snowflake `GENERATOR(ROWCOUNT => n)` plus `SEQ4()`, `HASH(seed, seq)` and `UNIFORM()`. This avoids client-side row generation.
- Reference lists (first names, last names, streets, merchants, product names) live in `GOVERNANCE.SEED.*` tables and are selected with `HASH` modulo their length.
- The seed is fixed per run, so re-running yields the same data.
- Failures roll back the batch. Every table is truncated and reloaded on each run.

### 4.2 Generation order

1. Reference: `REF_GEO_ZONES`, `REF_PRODUCTS`, `REF_FX_RATES`, `REF_BRANCHES`, `REF_EMPLOYEES`.
2. Customers: `CUS_CUSTOMERS`, `CUS_CUSTOMER_ADDRESSES`, `CUS_CONSENT`, `LND_CREDIT_SCORES`.
3. Accounts: `FIN_ACCOUNTS`, `CRD_CARDS`, `LND_LOANS`.
4. Activity: `FIN_TRANSACTIONS`, `FIN_FX_CONVERSIONS` (with its paired FIN_TRANSACTIONS rows), `FIN_GL_ENTRIES`, `CRD_CARD_TRANSACTIONS`, `CRD_DISPUTES`, `LND_LOAN_SCHEDULE`, `LND_LOAN_PAYMENTS`.
5. Sales and marketing: `MKT_CAMPAIGNS`, `SLS_LEADS`, `SLS_OPPORTUNITIES`, `SLS_PRODUCT_CONTRACTS`, `SLS_SALES_TARGETS`, `MKT_CAMPAIGN_EVENTS`, `FIN_BUDGETS`.
6. Risk and service: `RSK_KYC_REVIEWS`, `RSK_AML_ALERTS`, `RSK_COMPLAINTS`, `SUP_SUPPORT_TICKETS`.

### 4.3 Consistency enforcement

| Rule | How it is enforced |
|---|---|
| No orphan foreign keys | Child keys are drawn as `HASH(seed, seq) mod parent_count` from the parent's key range. |
| Balance equals sum of transactions | `FIN_ACCOUNTS.CURRENT_BALANCE` is computed as opening balance plus a windowed sum of FIN_TRANSACTIONS. Checked by `GOVERNANCE.UTILS.CHECK_BALANCES()`. |
| Loan outstanding equals principal less payments | `LND_LOANS.OUTSTANDING` is derived from LND_LOAN_PAYMENTS. |
| GL equals transactions per day | FIN_GL_ENTRIES are generated one per transaction, with the same signed amount in local currency. `AMOUNT_USD` is added in BRONZE using the daily `REF_FX_RATES` row, and the reconciliation compares both local and USD totals per country. |
| Consent gating | `MKT_CAMPAIGN_EVENTS` customer is sampled from customers whose CUS_CONSENT row is active at the event timestamp. |
| Country and branch match | Customer address and branch are drawn from the same `ZONE_ID`. |
| Sales target consistency | `SLS_SALES_TARGETS` is the regional total divided by employees in that region. |
| Currency exchange consistency | Only FX-active customers (8% of customers) convert. Each owns a main local-currency account plus 3 wallet accounts in 3 other currencies, so every conversion uses two of their 4 accounts and the currencies always differ. Both accounts belong to the customer and their currencies match `FROM_CURRENCY` and `TO_CURRENCY`. `RATE_APPLIED` is the cross rate from `REF_FX_RATES` for the day (`rate(to) / rate(from)`, because `RATE_VS_USD` is local units per 1 USD) adjusted by `SPREAD_BPS`. `TO_AMOUNT = FROM_AMOUNT * RATE_APPLIED`. Each conversion creates one debit and one credit row in FIN_TRANSACTIONS, so the balance rule still holds. |

### 4.4 Validation

`GOVERNANCE.UTILS.VALIDATE_ACME()` returns one row per check with the count of violations. Every check must return 0.

| Check | Expected |
|---|---|
| Orphan FKs across all declared relationships | 0 |
| Accounts whose balance differs from transactions | 0 |
| Loans whose outstanding differs from payments | 0 |
| Days where GL and transactions differ | 0 |
| Campaign events without active consent | 0 |
| Customers whose address country differs from branch country | 0 |
| Currency exchanges with mismatched account currency, missing debit or credit, or a rate outside the allowed spread | 0 |
| Tables in a tagged schema (SILVER, GOLD) with no column matching the RLS policy signature or an alias | 0 |
| Branch managers or country directors with no row in the RLS mapping tables | 0 |
| Columns named `NATIONAL_ID`, `PASSPORT_NUMBER` or `PAN` without the `PROJ_RESTRICTED` tag | 0 |
| GOLD tables with a `CUSTOMER_ID` column that do not show the aggregation policy in `POLICY_REFERENCES` | 0 |
| `DIM_CUSTOMER` or `FEAT_CUSTOMER_FEATURES` without the `JOIN_CUSTOMER_AUDIENCE` tag | 0 |

## 5. Pipelines

### 5.1 RAW to BRONZE (streams and tasks)

- One stream per RAW table with `APPEND_ONLY = TRUE` (RAW is append-only).
- One task per domain, `AFTER` the domain root task. The root runs every 30 minutes in the demo, and a batch can be triggered manually with `EXECUTE TASK ... AWAIT`.
- Each task:
  1. Reads the stream.
  2. Renames columns to upper snake case.
  3. Casts types and normalizes timestamps to UTC.
  4. Adds `_LOADED_AT` and `_SOURCE_BATCH`.
  5. Inserts into the BRONZE table.
- Errors go to `GOVERNANCE.LOGS.ETL_ERRORS` and the task fails, so the next run retries.
- Pipeline privileges that `RL_DB_RW_AR` does not cover (reading streams, `CREATE TASK`) are held by schema-scoped database roles, granted to `FR_DATA_ENGINEER`: `RL_SC_RAW_STREAM_RO_AR`, `RL_SC_BRONZE_STREAM_RO_AR` and `RL_SC_BRONZE_TASK_AR`. Nothing is granted to the functional role directly, and `FUTURE STREAMS` grants cover streams added later.

### 5.2 BRONZE to SILVER and GOLD (dbt)

- dbt project `acme_banking` is deployed as a dbt project object with `snow dbt deploy`.
- Models:
  - **BRONZE:** views over BRONZE tables, exposed as sources.
  - **SILVER:** `int_*` joins and cleansing; snapshots `snap_customers` and `snap_branches` for SCD2.
  - **GOLD:** `fct_*`, `dim_*`, `mart_*` and `feat_*` tables.
- Dynamic tables in GOLD for the KPIs that need sub-hour freshness: `DT_GOLD_DAILY_KPIS` (TARGET_LAG 1 hour) and `DT_GOLD_BRANCH_PERFORMANCE` (TARGET_LAG 1 hour).
- dbt tests: `unique`, `not_null`, `relationships`, and custom tests for the reconciliation rules in section 4.3.
- Schedule: a Snowflake task runs `EXECUTE DBT PROJECT ... ARGS = 'build --target prod'` daily at 06:00 UTC, after the BRONZE loads.

### 5.3 Snowpark

- `GOVERNANCE.UTILS.GEN_ACME_DATA` (generator, Python handler).
- `GOLD.FEAT_CUSTOMER_FEATURES` (feature table, built in dbt SQL).
- `ML.CHURN_MODEL` (registered in the model registry, trained by a Snowpark ML notebook).
- `GOVERNANCE.UTILS.SCORE_CUSTOMERS(P_AS_OF DATE)` (procedure that writes `GOLD.MART_CUSTOMER_SCORES`).
- UDF `GOVERNANCE.UTILS.MASK_ACCOUNT_NUMBER(VARCHAR)` used in tests of masking behavior.

## 6. Governance

### 6.1 Roles

| Role | Type | Granted to |
|---|---|---|
| `FR_BANK_ADMIN` | Functional | Administrator |
| `FR_DATA_ENGINEER` | Functional | Data engineers, `SVC_DBT_DEPLOY`, `SVC_ETL_STREAMS`, `SVC_SYNTHETIC_GEN` |
| `FR_RISK_COMPLIANCE` | Functional | Risk officers |
| `FR_CFO_FINANCE` | Functional | CFO, controllers |
| `FR_BRANCH_MANAGER` | Functional | Branch managers |
| `FR_COUNTRY_DIRECTOR` | Functional | Country directors (one per country) |
| `FR_SALES_MANAGER` | Functional | Sales managers |
| `FR_MARKETING_ANALYST` | Functional | Marketing analysts |
| `FR_CUSTOMER_SERVICE_JUNIOR` | Functional | Service agents |
| `FR_DATA_SCIENTIST` | Functional | Data scientists |
| `FR_APP_CONSUMER` | Functional | Executives, `SVC_SAR_APP`, `SVC_AGENT` |

Grants:

| Functional role | Database roles |
|---|---|
| `FR_RISK_COMPLIANCE` | `RL_DB_DDM_FULL_AR`, `RL_DB_RO_AR` |
| `FR_CFO_FINANCE` | `RL_DB_PART_AR`, `RL_DB_RO_AR` |
| `FR_BRANCH_MANAGER` | `RL_DB_PART_AR`, `RL_DB_RO_AR` (rows limited by `RLS_BRANCH_SCOPE`) |
| `FR_COUNTRY_DIRECTOR` | `RL_DB_PART_AR`, `RL_DB_RO_AR` (rows limited by `RLS_COUNTRY_SCOPE`) |
| `FR_SALES_MANAGER` | `RL_DB_PART_AR`, `RL_DB_RO_AR` |
| `FR_MARKETING_ANALYST` | `RL_DB_RO_AR` (no PII tags granted) |
| `FR_CUSTOMER_SERVICE_JUNIOR` | `RL_DB_RO_AR` on GOLD only |
| `FR_DATA_SCIENTIST` | `RL_DB_RO_AR` on SILVER and GOLD |
| `FR_APP_CONSUMER` | `RL_DB_RO_AR` on GOLD only |
| `FR_DATA_ENGINEER` | `RL_DB_RW_AR`, `RL_DB_DDM_FULL_AR` (needed for loads) |

PII full and partial roles are granted per category as well, using `RL_PII_<CATEGORY>_FULL_AR` or `RL_PII_<CATEGORY>_PART_AR`, so a role can see identifiers but not names.

### 6.2 PII tags and masking

- Tags in `GOVERNANCE.TAGS`: `PII_CATEGORY` (`IDENTIFIER`, `QUASI_ID`, `SENSITIVE`, `FINANCIAL`, `GEO`) and `SENSITIVITY_LEVEL` (`RESTRICTED`, `CONFIDENTIAL`, `INTERNAL`, `PUBLIC`).
- Masking policies are attached to tags, so new columns inherit masking automatically:
  - `IDENTIFIER` → full value for `RL_PII_IDENTIFIER_FULL_AR`; last 4 characters for `RL_PII_IDENTIFIER_PART_AR`; otherwise fully masked.
  - `QUASI_ID` → full value for the full role; initial and masked email for the partial role.
  - `SENSITIVE` → full value for the full role; year only for dates of birth on the partial role.
- Tag propagation: table-level `SENSITIVITY_LEVEL = 'RESTRICTED'` is applied before dbt runs so it propagates to BRONZE, SILVER and GOLD during the CTAS.

### 6.3 Projection policy - tag-based

Projection uses [tag-based projection policies](https://docs.snowflake.com/en/user-guide/tag-based-projection-policies) (Enterprise Edition or higher). The policy is set on a tag with `ALTER TAG ... SET PROJECTION POLICY`, and a column is protected when the tag is set on it. A role that is not allowed to project the column gets an error on any query that selects it, including `SELECT *`.

**Design rules taken from the documentation**

| Rule | Consequence for this demo |
|---|---|
| A tag can have only one projection policy, and a column can be associated with only one tag-based projection policy. | One tag, `PROJ_RESTRICTED`, for all restricted columns. |
| A tag with a masking policy cannot also take a projection policy. | `PROJ_RESTRICTED` is separate from `PII_CATEGORY`. A column such as `CRD_CARDS.PAN` carries both tags, and query results reflect the cumulative effect of both policies. |
| A projection policy attached directly to a column wins over the tag-based one. | No projection policies are attached directly. |
| The policy body can read the tag value on the column with `SYSTEM$GET_TAG_ON_CURRENT_COLUMN`, using the fully qualified tag name. | The tag value drives the rule: `restricted` limits projection to named roles, `public` allows everyone. |

**Objects** (in `GOVERNANCE`, owned by `FR_BANK_ADMIN`)

| Object | Name | Purpose |
|---|---|---|
| Tag | `GOVERNANCE.TAGS.PROJ_RESTRICTED` | Marks columns that most roles must not select |
| Policy | `GOVERNANCE.POLICIES.PP_RESTRICTED_COLUMN` | Allows projection only for `FR_RISK_COMPLIANCE` and `FR_DATA_ENGINEER` when the value is `restricted` |

**Protected columns:** `CUS_CUSTOMERS.NATIONAL_ID`, `CUS_CUSTOMERS.PASSPORT_NUMBER` and `CRD_CARDS.PAN`, tagged with the value `restricted` at RAW and propagated to BRONZE and SILVER with the same mechanism as the PII tags (section 6.2).

```sql
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.PROJ_RESTRICTED;

CREATE OR REPLACE PROJECTION POLICY GOVERNANCE.POLICIES.PP_RESTRICTED_COLUMN
AS () RETURNS PROJECTION_CONSTRAINT ->
    CASE
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PROJ_RESTRICTED') = 'public'
            THEN PROJECTION_CONSTRAINT(ALLOW => TRUE)
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PROJ_RESTRICTED') = 'restricted'
             AND CURRENT_ROLE() IN ('FR_RISK_COMPLIANCE', 'FR_DATA_ENGINEER')
            THEN PROJECTION_CONSTRAINT(ALLOW => TRUE)
        ELSE PROJECTION_CONSTRAINT(ALLOW => FALSE)
    END;

ALTER TAG GOVERNANCE.TAGS.PROJ_RESTRICTED
    SET PROJECTION POLICY GOVERNANCE.POLICIES.PP_RESTRICTED_COLUMN;

ALTER TABLE PROD_ACME.RAW.CUS_CUSTOMERS MODIFY COLUMN NATIONAL_ID
    SET TAG GOVERNANCE.TAGS.PROJ_RESTRICTED = 'restricted';
ALTER TABLE PROD_ACME.RAW.CUS_CUSTOMERS MODIFY COLUMN PASSPORT_NUMBER
    SET TAG GOVERNANCE.TAGS.PROJ_RESTRICTED = 'restricted';
ALTER TABLE PROD_ACME.RAW.CRD_CARDS MODIFY COLUMN PAN
    SET TAG GOVERNANCE.TAGS.PROJ_RESTRICTED = 'restricted';
```

**Operating notes**

- Because a blocked column makes `SELECT *` fail, the GOLD tables that serve broad roles do not carry these three columns. They stay in RAW, BRONZE and SILVER, where only the allowed roles and the pipelines need them.
- The policy tests `CURRENT_ROLE()`, as in the documentation's examples, so the allowed role must be the active primary role of the session.
- Privileges: `FR_BANK_ADMIN` holds `APPLY PROJECTION POLICY` and `APPLY TAG` on the account. Tagging a column needs `APPLY TAG` or `APPLY` on the tag; tagging a schema or database also needs `APPLY PROJECTION POLICY`.
- The shared operating rules from section 6.4 apply: a tag with a policy cannot be dropped, `FORCE` replaces a policy without a gap, and the schema owner cannot change a tag value that another role's policy is attached to.

### 6.4 Row access policies (RLS) - tag-based

RLS uses [tag-based row access policies](https://docs.snowflake.com/en/user-guide/tag-based-row-access-policies) (Enterprise Edition or higher). The policy is attached to a tag with `ALTER TAG ... SET ROW ACCESS POLICY`, and every table or view that carries the tag, directly or inherited from its schema or database, is protected. No `ALTER TABLE ... ADD ROW ACCESS POLICY` is run per table, so new tables are covered as soon as they land in a tagged schema.

**Design rules taken from the documentation**

| Rule | Consequence for this demo |
|---|---|
| A tag can have only one row access policy. | One tag per policy: `RLS_BRANCH_SCOPE` and `RLS_COUNTRY_SCOPE`. |
| A tag with a masking policy cannot also take a row access policy. | The RLS tags are separate from `PII_CATEGORY`, which carries masking. |
| The policy argument name and data type must match a column on the table, unless a signature alias resolves. | GOLD and SILVER facts and dimensions carry `BRANCH_ID` and `COUNTRY_CODE`. Aliases cover tables that name them differently. |
| If no column matches, the policy is not enforced on that table. | A validation check lists tagged tables where the policy did not resolve (section 4.4). |
| A row access policy attached directly to a table wins over the tag-based one. | No direct row access policies are attached in this project. |
| Several tags with policies on one object are combined. `RESTRICTIVE` (the default) are ANDed; `PERMISSIVE` are ORed, then constrained by every restrictive one. This is a Preview feature. | Both tags use `RESTRICTIVE`, so a user must pass both filters. |

**Objects** (all in `GOVERNANCE`, owned by `FR_BANK_ADMIN`)

| Object | Name | Purpose |
|---|---|---|
| Tag | `GOVERNANCE.TAGS.RLS_BRANCH_SCOPE` | Marks data filtered by branch |
| Tag | `GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE` | Marks data filtered by country |
| Policy | `GOVERNANCE.POLICIES.RAP_BRANCH (BRANCH_ID NUMBER)` | Branch filter |
| Policy | `GOVERNANCE.POLICIES.RAP_COUNTRY (COUNTRY_CODE VARCHAR)` | Country filter |
| Mapping | `GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS (USER_NAME, ALLOWED_BRANCH_ID)` | Which branches each branch manager may see |
| Mapping | `GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS (USER_NAME, ALLOWED_COUNTRY_CODE)` | Which countries each country director may see |

**Policy logic**

- Sessions with `RL_DB_DDM_FULL_AR` or `RL_DB_RW_AR` (risk and compliance, data engineering) see all rows.
- `FR_BRANCH_MANAGER` sees only the rows whose `BRANCH_ID` is mapped to the current user in `RLS_BRANCH_ACCESS`. A branch manager with no mapping sees no rows.
- `FR_COUNTRY_DIRECTOR` sees only the rows whose `COUNTRY_CODE` is mapped to the current user in `RLS_COUNTRY_ACCESS`. A director with no mapping sees no rows.
- Other functional roles (CFO, sales, marketing, data science, app consumer) are not row-restricted; they are limited by masking, projection, aggregation and join policies instead.
- The mapping is by user, because many managers share one functional role. The roles are tested with `IS_ROLE_IN_SESSION`, so secondary roles do not bypass the filter.

```sql
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.RLS_BRANCH_SCOPE;
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE;

CREATE OR REPLACE ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH
AS (BRANCH_ID NUMBER) RETURNS BOOLEAN ->
    IS_DATABASE_ROLE_IN_SESSION('PROD_ACME.RL_DB_DDM_FULL_AR')
    OR IS_DATABASE_ROLE_IN_SESSION('PROD_ACME.RL_DB_RW_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_BRANCH_MANAGER')
    OR EXISTS (
        SELECT 1 FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER()
          AND m.ALLOWED_BRANCH_ID = BRANCH_ID
    );

CREATE OR REPLACE ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY
AS (COUNTRY_CODE VARCHAR) RETURNS BOOLEAN ->
    IS_DATABASE_ROLE_IN_SESSION('PROD_ACME.RL_DB_DDM_FULL_AR')
    OR IS_DATABASE_ROLE_IN_SESSION('PROD_ACME.RL_DB_RW_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_COUNTRY_DIRECTOR')
    OR EXISTS (
        SELECT 1 FROM GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER()
          AND m.ALLOWED_COUNTRY_CODE = COUNTRY_CODE
    );

-- Attach each policy to its tag. RESTRICTIVE is the default; it is written out for clarity.
-- Signature aliases cover tables that name the column differently.
ALTER TAG GOVERNANCE.TAGS.RLS_BRANCH_SCOPE
    SET ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH
    ON (BRANCH_ID NUMBER), (HOME_BRANCH_ID NUMBER) RESTRICTIVE;

ALTER TAG GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE
    SET ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY
    ON (COUNTRY_CODE VARCHAR), (COUNTRY VARCHAR) RESTRICTIVE;

-- Tag the SILVER and GOLD schemas. Every table and view in them inherits the tags.
ALTER SCHEMA PROD_ACME.SILVER SET TAG GOVERNANCE.TAGS.RLS_BRANCH_SCOPE = 'branch',
                                       GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE = 'country';
ALTER SCHEMA PROD_ACME.GOLD   SET TAG GOVERNANCE.TAGS.RLS_BRANCH_SCOPE = 'branch',
                                       GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE = 'country';
```

**Why tag the schemas.** Tags set on a schema are inherited by tables and views created later, including those rebuilt by `dbt build --full-refresh`. This removes the timing problem of tagging tables before dbt runs. RAW and BRONZE are not tagged because only data engineering and risk roles can read them.

**Privileges.** `FR_BANK_ADMIN` holds `APPLY ROW ACCESS POLICY` and `APPLY TAG` on the account, and owns the tags and policies. Setting a policy on a tag, or tagging a schema, needs `APPLY ROW ACCESS POLICY`; tagging a table needs `APPLY TAG` or `APPLY` on the tag.

**Operating notes**

- The same admin role should set the tag values and own the policies. If a different role owns the tag assignment, the owner of the schema cannot change the tag value until the policy is unset from the tag and reassigned.
- A tag cannot be dropped while it has a policy, and a policy cannot be dropped while it is attached to a tag. Run `ALTER TAG ... UNSET ROW ACCESS POLICY` first.
- To change a policy on a tag, prefer `ALTER TAG ... SET ROW ACCESS POLICY <new> FORCE` over unset-then-set, which leaves the data unprotected between the two statements.
- Row access policies combine with the masking, projection, aggregation and join policies on the same tables; query results reflect all of them.
- Check coverage with `SNOWFLAKE.ACCOUNT_USAGE.POLICY_REFERENCES`, and with the section 4.4 check that finds tagged tables without a matching column.

### 6.5 Aggregation policy - tag-based

Aggregation uses [tag-based aggregation policies](https://docs.snowflake.com/en/user-guide/tag-based-aggregation-policies) (Enterprise Edition or higher). The policy is set on a tag with `ALTER TAG ... SET AGGREGATION POLICY`, and any query on a protected table must group rows into groups that meet the policy's minimum size. Smaller groups are suppressed.

**Design rules taken from the documentation**

| Rule | Consequence for this demo |
|---|---|
| A tag can have only one aggregation policy, even with a different entity key. | One tag, `AGG_CUSTOMER_LEVEL`. |
| A tag with a masking policy cannot also take an aggregation policy. | `AGG_CUSTOMER_LEVEL` is separate from `PII_CATEGORY`. |
| `ENTITY KEY` makes Snowflake count distinct values of the key in each group, not rows. If the table lacks the key column, the policy does not enforce on that table. | The entity key is `CUSTOMER_ID`, so a group needs at least 10 distinct customers. Tables with no `CUSTOMER_ID` (the already-aggregated marts) are not affected. |
| With several entity keys in one statement, all key columns must exist on the table. | Only one key is used. |
| The same policy on several tags with the same entity key is enforced once. Different policies with the same entity key on one table raise a runtime error. | Only one policy and one entity key are used. |
| A policy attached directly to a table wins only when its entity keys are identical; otherwise both are enforced. | No aggregation policies are attached directly. |

**Objects** (in `GOVERNANCE`, owned by `FR_BANK_ADMIN`)

| Object | Name | Purpose |
|---|---|---|
| Tag | `GOVERNANCE.TAGS.AGG_CUSTOMER_LEVEL` | Marks data that holds one row per customer or per customer event |
| Policy | `GOVERNANCE.POLICIES.AP_CUSTOMER_MIN10` | Requires 10 distinct customers per group for `FR_CUSTOMER_SERVICE_JUNIOR`; no constraint for other roles |

```sql
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.AGG_CUSTOMER_LEVEL;

CREATE OR REPLACE AGGREGATION POLICY GOVERNANCE.POLICIES.AP_CUSTOMER_MIN10
AS () RETURNS AGGREGATION_CONSTRAINT ->
    CASE
        WHEN CURRENT_ROLE() = 'FR_CUSTOMER_SERVICE_JUNIOR'
            THEN AGGREGATION_CONSTRAINT(MIN_GROUP_SIZE => 10)
        ELSE NO_AGGREGATION_CONSTRAINT()
    END;

ALTER TAG GOVERNANCE.TAGS.AGG_CUSTOMER_LEVEL
    SET AGGREGATION POLICY GOVERNANCE.POLICIES.AP_CUSTOMER_MIN10
    ENTITY KEY (CUSTOMER_ID);

-- Tag the whole GOLD schema. Tables with CUSTOMER_ID are enforced; marts without it are not.
ALTER SCHEMA PROD_ACME.GOLD SET TAG GOVERNANCE.TAGS.AGG_CUSTOMER_LEVEL = 'customer_level';
```

**Operating notes**

- The documentation's tag-value example reads the tag value by naming one table, so this policy decides by role only. Scope is controlled by where the tag is set and by the entity key.
- The policy tests `CURRENT_ROLE()`, as in the documentation's examples.
- Privileges: `FR_BANK_ADMIN` holds `APPLY AGGREGATION POLICY` and `APPLY TAG` on the account. The shared operating rules from section 6.4 apply.

### 6.6 Join policy - tag-based

Join control uses [tag-based join policies](https://docs.snowflake.com/en/user-guide/tag-based-join-policies) (Enterprise Edition or higher). The policy is set on a tag with `ALTER TAG ... SET JOIN POLICY`. When a protected table is queried by a role the policy covers, the query must join the table to another table, and `ALLOWED JOIN KEYS` limits which columns can be the join columns.

**Design rules taken from the documentation**

| Rule | Consequence for this demo |
|---|---|
| A tag can have only one join policy, and a table can be associated with only one tag-based join policy. | One tag, `JOIN_CUSTOMER_AUDIENCE`. |
| A tag with a masking policy cannot also take a join policy. | `JOIN_CUSTOMER_AUDIENCE` is separate from `PII_CATEGORY`. |
| A join policy attached directly to a table wins over the tag-based one. | No join policies are attached directly. |
| `ALLOWED JOIN KEYS (...)` restricts the join columns. | Joins are allowed only on `CUSTOMER_ID`. |
| The documentation's tag-value example reads the tag by naming one table. | The policy decides by role only, and scope is set by tagging individual tables. |

**Objects** (in `GOVERNANCE`, owned by `FR_BANK_ADMIN`)

| Object | Name | Purpose |
|---|---|---|
| Tag | `GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE` | Marks customer-level tables that must not be listed on their own |
| Policy | `GOVERNANCE.POLICIES.JP_CUSTOMER_AUDIENCE` | Requires a join for `FR_MARKETING_ANALYST` and `FR_APP_CONSUMER`; no requirement for other roles |

```sql
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE;

CREATE OR REPLACE JOIN POLICY GOVERNANCE.POLICIES.JP_CUSTOMER_AUDIENCE
AS () RETURNS JOIN_CONSTRAINT ->
    CASE
        WHEN CURRENT_ROLE() IN ('FR_MARKETING_ANALYST', 'FR_APP_CONSUMER')
            THEN JOIN_CONSTRAINT(JOIN_REQUIRED => TRUE)
        ELSE JOIN_CONSTRAINT(JOIN_REQUIRED => FALSE)
    END;

ALTER TAG GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE
    SET JOIN POLICY GOVERNANCE.POLICIES.JP_CUSTOMER_AUDIENCE
    ALLOWED JOIN KEYS (CUSTOMER_ID);

-- Tag the customer-level tables one by one (not the schema), so marts stay unaffected.
ALTER TABLE PROD_ACME.GOLD.DIM_CUSTOMER
    SET TAG GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE = 'audience';
ALTER TABLE PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES
    SET TAG GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE = 'audience';
```

**What it means in practice.** A marketing analyst or an app identity cannot run `SELECT * FROM GOLD.DIM_CUSTOMER`. They must join it to another table, such as a campaign audience list, on `CUSTOMER_ID`. This stops the customer base from being listed in bulk by the roles that build audiences and serve the partner API, without blocking analysis that uses a join.

**Operating notes**

- Privileges: `FR_BANK_ADMIN` holds `APPLY JOIN POLICY` and `APPLY TAG` on the account. The shared operating rules from section 6.4 apply.

### 6.7 How the policies combine

Every table can carry policies of different types at once, and query results reflect their combined effect at runtime. For example, `GOLD.DIM_CUSTOMER` is subject to masking on its PII columns, branch and country row filters, a minimum customer group size for the junior service role, and a join requirement for marketing and app roles.

| Policy type | Tag | Level it is set on | Applies to roles |
|---|---|---|---|
| Masking | `PII_CATEGORY` | Column | By PII database role |
| Row access | `RLS_BRANCH_SCOPE`, `RLS_COUNTRY_SCOPE` | SILVER and GOLD schemas | `FR_BRANCH_MANAGER`, `FR_COUNTRY_DIRECTOR` |
| Projection | `PROJ_RESTRICTED` | Column | All roles except `FR_RISK_COMPLIANCE`, `FR_DATA_ENGINEER` |
| Aggregation | `AGG_CUSTOMER_LEVEL` | GOLD schema | `FR_CUSTOMER_SERVICE_JUNIOR` |
| Join | `JOIN_CUSTOMER_AUDIENCE` | Two GOLD tables | `FR_MARKETING_ANALYST`, `FR_APP_CONSUMER` |

### 6.8 Data classification and audit

- Sensitive data classification runs on RAW with `SYSTEM$CLASSIFY` (or the `data-governance` classification workflow). Results are stored in `GOVERNANCE.LOGS.CLASSIFICATION_RESULTS`.
- Access history is queried from `SNOWFLAKE.ACCOUNT_USAGE.ACCESS_HISTORY` in a governance dashboard.

## 7. Semantic layer and AI

- Semantic view `GOLD.SV_ACME_BANKING` over the GOLD facts, dimensions and marts. Metrics include total deposits, net interest margin, card spend, NPL ratio, sales pipeline value, campaign ROI and churn rate.
- Cortex Search service `GOLD.CS_COMPLAINTS` over complaint descriptions and FAQ articles (`GOVERNANCE.SEED.FAQ`).
- Cortex Agent `AGENT_ACME_BANKING` using the semantic view for structured questions and the search service for policy and complaint text. Verified queries are curated for the top 20 business questions.

## 8. Consumers

| Consumer | Technology | Source | Access |
|---|---|---|---|
| Executive, finance, sales, marketing, risk dashboards | AI/BI dashboards | GOLD | Role-based |
| Quarterly board report | Self-contained HTML (html-authoring rules) | GOLD exported to JSON at build time | Shared as file; no runtime network calls |
| Branch manager app | Streamlit in Snowflake | GOLD, RLS | `FR_BRANCH_MANAGER` |
| Partner and internal API | SAR app (FastAPI) with `APPLICATION SERVICE` | GOLD | `FR_APP_CONSUMER` |
| Business Q&A | Cortex Agent | Semantic view and Cortex Search | `FR_APP_CONSUMER` |
| Churn and default scores | Snowpark ML model and scoring procedure | FEAT tables | `FR_DATA_SCIENTIST` |

## 9. Orchestration

| Job | Mechanism | Schedule |
|---|---|---|
| Synthetic generation | `CALL GOVERNANCE.UTILS.GEN_ACME_DATA(...)` | Manual, once |
| RAW to BRONZE | Task graph with streams | Every 30 minutes (demo) |
| dbt build | `EXECUTE DBT PROJECT` in a task | Daily 06:00 UTC |
| KPI dynamic tables | Target lag 1 hour | Continuous |
| Churn scoring | Task calls `SCORE_CUSTOMERS` | Weekly |
| Validation | Task calls `VALIDATE_ACME()` and writes results | Daily |

## 10. Run order

0. `00_platform_setup.sql` - database, schemas, warehouses, functional roles, grants.
1. `00_governance_setup.sql` - seed and log tables, tags, masking, projection, aggregation and join policies (RLS policies and schema tagging are in step 7).
2. `01_raw_ddl.sql` - the 30 RAW tables, PII and projection column tags, table sensitivity tags.
3. `02_generate_data.sql` - creates `GEN_ACME_DATA` and `VALIDATE_ACME`, runs a 2% test, then the full load.
4. `03_bronze_streams_tasks.sql` - streams and tasks RAW to BRONZE.
5. `04_dbt_project/` - deploy and run dbt for SILVER and GOLD.
6. `05_gold_dynamic_tables.sql` - dynamic tables.
7. `06_rls_and_policies.sql` - row access policy and bindings.
8. `07_semantic_view_and_agent.sql` - semantic view, Cortex Search service and agent.
9. `08_ml_churn.ipynb` - training and scoring.
10. Consumers: `dashboards/`, `html_report/`, `streamlit/`, `sar/`.

## 11. Open items

- Whether the dbt project lives in this repository or is created in a separate workspace.
- Final row counts are targets; they will be confirmed after the first generation run and recorded in `GOVERNANCE.LOGS.GENERATOR_RUNS`. Loan payments depend on how many installments are due by the end date, so they may land below 1,000,000.
- Validation checks 8 to 12 (RLS, projection, aggregation and join coverage) report PENDING until SILVER and GOLD exist.
- Steps 0 to 4 were executed successfully on 2026-11-30: platform, governance, RAW DDL, the full data load, and the BRONZE layer with its streams and task graph. `VALIDATE_ACME()` returns 0 violations for checks 1 to 7, and row counts match the targets.
- Fixes found during that first run, already applied to the scripts: `ROWS` is reserved and cannot be a column alias; `COMMENT` must precede `EXECUTE AS` in `CREATE PROCEDURE`; `TIMESTAMP_NTZ '...'` is not valid typed-literal syntax (cast with `::TIMESTAMP_NTZ` instead); the campaign-events step was rewritten to use an equi-join on (channel, campaign rank) instead of a `BETWEEN` range join, which cut the 2% test from 16 minutes to 2.
