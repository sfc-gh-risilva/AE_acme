# ACME Banking demo - technical information

Technical design for the ACME banking demo on `PROD_ACME`. For the business context, personas, synthetic sources and consumer definitions, see [acme_context.md](acme_context.md). Spanish version: [technical_info_es.md](technical_info_es.md).

## 1. Architecture

```
Synthetic generator (Snowpark + GENERATOR)
        │
        ▼
PROD_ACME.RAW ──stream+task──▶ PROD_ACME.BRONZE ──DT──▶ PROD_ACME.SILVER ──DT──▶ PROD_ACME.GOLD
                                                                                          │
                                  ┌───────────────────────────────────────────────────────┤
                                  ▼                 ▼                ▼               ▼          ▼
                           AI/BI dashboards    HTML report    Streamlit (SiS)   SAR app   Cortex Agent
                                                                                          ML model / UDF
```

| Layer | Schema | Purpose | Build mechanism |
|---|---|---|---|
| Raw | `RAW` | Data as received, original column names, batch-loaded | Generator writes, stream and task append |
| Bronze | `BRONZE` | Upper-case column names, typed columns, `_LOADED_AT`, `_SOURCE_BATCH`, UTC timestamps, `*_USD` amounts | Tables, fed by streams and tasks |
| Silver | `SILVER` | Joins, cleansing, derived business rules | Dynamic tables, `TARGET_LAG = DOWNSTREAM` |
| Gold | `GOLD` | Facts, dimensions, marts, KPIs, feature table | Dynamic tables, `TARGET_LAG = '1 hour'` |
| Semantic | `GOLD` | 46 native semantic views `SV_<AREA>_<TOPIC>` over the GOLD tables (section 7) | `CREATE SEMANTIC VIEW`, `sql/07_semantic_views.sql` |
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
| `WH_ACME_ETL` | SMALL | Streams, tasks and dynamic table refreshes |
| `WH_ACME_BI` | XSMALL | Dashboards, Streamlit, app queries (auto-suspend 60s) |

- Warehouse access goes through account roles, never direct grants to functional roles. Per warehouse: `RL_WH_ACME_<GEN|ETL|BI>_USAGE_AR` (USAGE) and `RL_WH_ACME_<GEN|ETL|BI>_FULL_AR` (USAGE, OPERATE, MONITOR, MODIFY). `FR_DATA_ENGINEER` gets FULL on GEN and ETL and USAGE on BI; `FR_BANK_ADMIN` gets FULL on all three; every other functional role gets USAGE on BI. Created in section 7 of `sql/00_platform_setup.sql`.

## 3. Tables

Row counts are targets. "RAW" holds the original shape, and "BRONZE" adds the standardized name and metadata columns.

### 3.1 Reference and master data (RAW)

| Table | Rows | Key | Notes |
|---|---|---|---|
| `REF_GEO_ZONES` | ~120 | `ZONE_ID` | 10 LATAM countries, about 12 cities each, with region (Brazil, Mexico and Central America, Andean, Southern Cone). Source of the RLS mapping. |
| `REF_BRANCHES` | 150 | `BRANCH_ID` | FK `ZONE_ID`. Type-1 dimension in SILVER. |
| `REF_EMPLOYEES` | ~2,000 | `EMPLOYEE_ID` | FK `BRANCH_ID`, `MANAGER_ID` (self). |
| `REF_PRODUCTS` | ~45 | `PRODUCT_ID` | Family and category. Includes the currency exchange family (spot exchange, any pair of the 10 currencies). |
| `REF_FX_RATES` | ~19,400 | `(CURRENCY, RATE_DATE)` | Daily rates vs USD for 9 currencies (COP, BRL, ARS, CLP, MXN, CRC, UYU, PEN, HNL), 2021 to 2026. Panama uses USD. |
| `CUS_CUSTOMERS` | ~100,000 | `CUSTOMER_ID` | FK `BRANCH_ID`, `ZONE_ID`. Full PII. Type-1 dimension in SILVER. |
| `CUS_CUSTOMER_ADDRESSES` | ~110,000 | `ADDRESS_ID` | FK `CUSTOMER_ID`. Sensitive PII. |
| `CUS_CONSENT` | ~250,000 | `CONSENT_ID` | FK `CUSTOMER_ID`. Channel, status, valid_from, valid_to. |

### 3.2 Finance

| Table | Rows | Key | Notes |
|---|---|---|---|
| `FIN_ACCOUNTS` | ~180,000 | `ACCOUNT_ID` | FK `CUSTOMER_ID`, `PRODUCT_ID`, `BRANCH_ID`. Local account key (CLABE, CBU, CCI, account number) as identifier PII; `CURRENCY` is the country's local currency, except the multi-currency wallets of FX-active customers (see 4.3). `ACCOUNT_ID` equals `CUSTOMER_ID` for each customer's main account. |
| `FIN_TRANSACTIONS` | ~1,000,000 | `TRANSACTION_ID` | FK `ACCOUNT_ID`. Signed amount, currency, channel, category. |
| `FIN_GL_ENTRIES` | ~1,000,000 | `GL_ENTRY_ID` | FK `ACCOUNT_CODE` to chart of accounts; reconciled daily to FIN_TRANSACTIONS. |
| `FIN_FX_CONVERSIONS` | ~200,000 | `CONVERSION_ID` | Currency exchange product. FK `CUSTOMER_ID`, `FROM_ACCOUNT_ID`, `TO_ACCOUNT_ID`, `PRODUCT_ID`. Columns: `FROM_CURRENCY`, `TO_CURRENCY`, `FROM_AMOUNT`, `TO_AMOUNT`, `RATE_APPLIED`, `SPREAD_BPS`, `CONVERSION_TS`, `CHANNEL`. Covers all 90 directional pairs among the 10 currencies; each conversion posts two rows in FIN_TRANSACTIONS (debit and credit). |
| `FIN_BUDGETS` | ~10,500 | `(BRANCH_ID, PERIOD)` | Monthly revenue and opex budget per branch in USD. Reset to the branch run rate by `07b_data_fixes.sql`. |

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

**Where the checks live.** `GOVERNANCE.UTILS.VALIDATE_ACME()` implements checks 1 to 7 (data consistency over RAW) and reports 8 to 12 as PENDING. `GOVERNANCE.UTILS.VALIDATE_ACME_GOVERNANCE()`, created in `sql/06_rls_and_policies.sql`, implements 8 to 12 and returns a DETAIL column naming the offending objects. Both write to `GOVERNANCE.LOGS.VALIDATION_RESULTS`.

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

### 5.2 BRONZE to SILVER and GOLD (dynamic tables)

SILVER and GOLD are built entirely with dynamic tables, so there is no transformation tool to deploy and no schedule to maintain: Snowflake works out the dependency order and refreshes only what changed.

- **SILVER** (`sql/04_silver_dynamic_tables.sql`), 19 tables, `TARGET_LAG = DOWNSTREAM`: `INT_CUSTOMERS`, `INT_BRANCHES`, `INT_EMPLOYEES`, `INT_ACCOUNTS`, `INT_TRANSACTIONS`, `INT_GL_ENTRIES`, `INT_FX_CONVERSIONS`, `INT_CARDS`, `INT_CARD_TRANSACTIONS`, `INT_LOANS`, `INT_LOAN_PAYMENTS`, `INT_CONSENT`, `INT_CAMPAIGN_EVENTS`, `INT_OPPORTUNITIES`, `INT_CONTRACTS`, `INT_SUPPORT_TICKETS`, `INT_COMPLAINTS`, `INT_AML_ALERTS`, `INT_KYC_REVIEWS`.
- **GOLD** (`sql/05_gold_dynamic_tables.sql`), 20 tables, `TARGET_LAG = '1 hour'`: dimensions `DIM_CUSTOMER`, `DIM_BRANCH`, `DIM_PRODUCT`, `DIM_EMPLOYEE`; facts `FCT_TRANSACTIONS`, `FCT_CARD_TRANSACTIONS`, `FCT_FX_CONVERSIONS`, `FCT_GL_ENTRIES`, `FCT_LOAN_PAYMENTS`, `FCT_CAMPAIGN_EVENTS`, `FCT_OPPORTUNITIES`, `FCT_SUPPORT_TICKETS`, `FCT_AML_ALERTS`; marts `MART_DAILY_KPIS`, `MART_BRANCH_PERFORMANCE`, `MART_FINANCE_PL`, `MART_SALES_PIPELINE`, `MART_MARKETING_ROI`, `MART_RISK_COMPLIANCE`; and `FEAT_CUSTOMER_FEATURES`.
- **Lag strategy.** GOLD is the last layer, and nothing downstream of it is a dynamic table, so the GOLD lags are what drive the graph. SILVER is `DOWNSTREAM` and refreshes only when GOLD needs it. A `DOWNSTREAM` table with no downstream consumer never refreshes and Snowflake issues no warning, which is why GOLD does not use `DOWNSTREAM`.
- `refresh_mode_reason` in `INFORMATION_SCHEMA.DYNAMIC_TABLES` explains the mode Snowflake resolved for each table.
- **`REFRESH_MODE` is explicit, not `AUTO`.** `AUTO` resolves to FULL in cases incremental refresh does support, silently. SILVER and the GOLD facts are `INCREMENTAL`; the GOLD dimensions that derive "as of today" values, the marts and the feature table stay `AUTO`. As deployed, `AUTO` resolved to FULL for most of them and to ADAPTIVE for `MART_FINANCE_PL` and `MART_SALES_PIPELINE`, which Snowflake maintains incrementally but reinitialises when a cycle's changes are large. Either is fine because these are the small tables. Setting it explicitly also fails fast: an unsupported definition raises an error at `CREATE` instead of degrading quietly.
- **Determinism decides the refresh mode.** Incremental refresh needs deterministic expressions in the SELECT list; `CURRENT_DATE` and `CURRENT_TIMESTAMP` are only supported inside `WHERE`, `HAVING` and `QUALIFY`. A single such column makes a table FULL, and a FULL dynamic table exposes no change tracking, so every table downstream of it is forced to FULL too. SILVER therefore contains no `CURRENT_DATE()` at all and stays incremental, which matters because it holds the million-row tables. The "as of" columns (`AGE_YEARS`, `TENURE_MONTHS`, `DAYS_SINCE_LAST_TRANSACTION`, `IS_CHURNED`) are derived in the GOLD dimensions, which run FULL by design and are small. Since 2026-12-04 they are measured from the last transaction day of the data set (the `ref_date` CTE in `DIM_CUSTOMER`, and the 90-day windows of `FEAT_CUSTOMER_FEATURES`), not from `CURRENT_DATE()`, so churn does not drift as the demo ages; `YEARS_OPEN` and employee tenure still use `CURRENT_DATE()`. A customer is churned when closed or inactive for 365 days (about 22 percent; the original 90-day window flagged 55 percent because customers transact about ten times in six years), and at risk at 180 to 365 days. `IS_NON_PERFORMING` reads the loan status the generator already set, instead of recomputing arrears against today.
- **Row access policies and incremental refresh.** A dynamic table that reads a policy-protected table inlines the policy into its own query. Policies that look up a table (here the RLS mapping tables) keep that query incremental only when they are pass-through for the refresh role, and Snowflake recognises that through allow-listed functions such as `IS_ROLE_IN_SESSION`, not through `IS_DATABASE_ROLE_IN_SESSION`. Incident of 2026-12-02: with a correlated `EXISTS` lookup and only the database-role bypass, `INT_CUSTOMERS` and `INT_EMPLOYEES` failed (`Change tracking is not supported on queries with correlated subquery expressions`), the other 17 SILVER tables were auto-suspended and SILVER stayed frozen until 2026-12-04. The policies now start with `IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')`, the refresh role, and use an uncorrelated `IN (SELECT ...)` lookup. Verified on 2026-12-04: all 19 SILVER tables are `INCREMENTAL` and active, with the 9 GOLD facts and `DIM_PRODUCT` also incremental (29 incremental, 8 FULL by design, 2 ADAPTIVE). After changing a policy, check `DYNAMIC_TABLE_REFRESH_HISTORY` with `ERROR_ONLY => TRUE`: `refresh_mode` stays `INCREMENTAL` on a table that can no longer refresh.
- **Four GOLD tables are terminal and nothing downstream consumes them:** `DIM_PRODUCT`, `DIM_EMPLOYEE`, and the marts. They refresh on their own 1-hour lag, so they fill by themselves, but a manual full build must refresh them explicitly or they stay empty. `DIM_PRODUCT` also feeds nothing, so `SILVER.INT_CONTRACTS` (its only upstream that no other table reads) stays empty until `DIM_PRODUCT` refreshes.
- **Geography on every table.** Each SILVER and GOLD table carries `BRANCH_ID` and `COUNTRY_CODE` so the tag-based row access policies resolve (section 6.4). `DIM_PRODUCT` is the one exception, since a product has no geography; validation check 8 exempts it.
- **Dimensions are type-1.** The generator truncates and reloads rather than updating rows, so there is no change history to build versions from. SCD2 would be possible with a custom-incrementalization dynamic table (`REFRESH USING (MERGE INTO SELF ...)`) once the source produces changes.
- **Refresh identity.** Dynamic tables refresh as their owner, `FR_DATA_ENGINEER`, which holds `RL_DB_DDM_FULL_AR`. SILVER and GOLD therefore store unmasked values, and the propagated PII tags mask them at query time.
- **Currency.** SILVER keeps both the local amount and the USD amount; GOLD is USD only, because totals across countries are meaningless in mixed currencies. `INT_LOAN_PAYMENTS` derives its USD amounts here, since `LND_LOAN_PAYMENTS` carries no currency column of its own.
- **Reconciliation.** The rules in section 4.3 are verified by `VALIDATE_ACME()` on RAW; the verification queries at the end of each script compare SILVER and GOLD counts and USD totals back to BRONZE.

### 5.3 Snowpark

- `GOVERNANCE.UTILS.GEN_ACME_DATA` (generator, Python handler).
- `GOLD.FEAT_CUSTOMER_FEATURES` (feature table, built as a dynamic table in `sql/05_gold_dynamic_tables.sql`).
- **Planned, not yet implemented:** `ML.CHURN_MODEL` (model registry entry trained by a Snowpark ML notebook), `GOVERNANCE.UTILS.SCORE_CUSTOMERS(P_AS_OF DATE)` (procedure that would write `GOLD.MART_CUSTOMER_SCORES`), and UDF `GOVERNANCE.UTILS.MASK_ACCOUNT_NUMBER(VARCHAR)`. None of these exist in the SQL scripts yet.

## 6. Governance

### 6.1 Roles

| Role | Type | Granted to |
|---|---|---|
| `FR_BANK_ADMIN` | Functional | Administrator |
| `FR_DATA_ENGINEER` | Functional | Data engineers, `SVC_ETL_STREAMS`, `SVC_SYNTHETIC_GEN`; owns the dynamic tables |
| `FR_RISK_COMPLIANCE` | Functional | Risk officers |
| `FR_CFO_FINANCE` | Functional | CFO, controllers |
| `FR_BRANCH_MANAGER` | Functional | Branch managers |
| `FR_COUNTRY_DIRECTOR` | Functional | Country directors (one per country) |
| `FR_SALES_MANAGER` | Functional | Sales managers |
| `FR_MARKETING_ANALYST` | Functional | Marketing analysts |
| `FR_CUSTOMER_SERVICE_JUNIOR` | Functional | Service agents |
| `FR_LENDING_OFFICER` | Functional | Loan officers |
| `FR_CARDS_ANALYST` | Functional | Cards analysts |
| `FR_CUSTOMER_INSIGHTS_ANALYST` | Functional | Customer insights analysts |
| `FR_DATA_SCIENTIST` | Functional | Data scientists |
| `FR_APP_CONSUMER` | Functional | Executives, `SVC_SAR_APP`, `SVC_AGENT` |

Grants:

| Functional role | Database roles |
|---|---|
| `FR_RISK_COMPLIANCE` | `RL_DB_DDM_FULL_AR`, `RL_DB_RO_AR`, `RL_PII_GEO_FULL_AR` |
| `FR_CFO_FINANCE` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` |
| `FR_BRANCH_MANAGER` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR`, `RL_SC_SILVER_RO_AR` (rows limited by `RLS_BRANCH_SCOPE`) |
| `FR_COUNTRY_DIRECTOR` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR`, `RL_SC_SILVER_RO_AR` (rows limited by `RLS_COUNTRY_SCOPE`) |
| `FR_SALES_MANAGER` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` |
| `FR_MARKETING_ANALYST` | `RL_SC_GOLD_RO_AR` (no PII roles: masked values) |
| `FR_CUSTOMER_SERVICE_JUNIOR` | `RL_SC_GOLD_RO_AR` |
| `FR_LENDING_OFFICER` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` (new, section 8.1 of `08_agents_setup.sql`) |
| `FR_CARDS_ANALYST` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` (new, section 8.1 of `08_agents_setup.sql`) |
| `FR_CUSTOMER_INSIGHTS_ANALYST` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` (new, section 8.1 of `08_agents_setup.sql`) |
| `FR_DATA_SCIENTIST` | `RL_SC_GOLD_RO_AR`, `RL_SC_SILVER_RO_AR`, `RL_SC_ML_RW_AR` |
| `FR_APP_CONSUMER` | `RL_SC_GOLD_RO_AR` |
| `FR_DATA_ENGINEER` | `RL_DB_RW_AR`, `RL_DB_DDM_FULL_AR` (needed for loads), `RL_PII_GEO_FULL_AR` (granted in `06`) |

Grants verified on 2026-12-04 from `SNOWFLAKE.ACCOUNT_USAGE.GRANTS_TO_ROLES`. Reads of SILVER and GOLD come from the schema roles `RL_SC_<SCHEMA>_RO_AR`, not from `RL_DB_RO_AR`; only `FR_RISK_COMPLIANCE` reads the whole database.

PII full and partial roles are granted per category as well, using `RL_PII_<CATEGORY>_FULL_AR` or `RL_PII_<CATEGORY>_PART_AR`, so a role can see identifiers but not names.

### 6.2 PII tags and masking

- Tags in `GOVERNANCE.TAGS`: `PII_CATEGORY` (`IDENTIFIER`, `QUASI_ID`, `SENSITIVE`, `FINANCIAL`, `GEO`) and `SENSITIVITY_LEVEL` (`RESTRICTED`, `CONFIDENTIAL`, `INTERNAL`, `PUBLIC`).
- Masking policies are attached to tags, so new columns inherit masking automatically:
  - `IDENTIFIER` → full value for `RL_PII_IDENTIFIER_FULL_AR`; last 4 characters for `RL_PII_IDENTIFIER_PART_AR`; otherwise fully masked.
  - `QUASI_ID` → full value for the full role; initial and masked email for the partial role.
  - `SENSITIVE` → full value for the full role; year only for dates of birth on the partial role.
- Tag propagation: table-level `SENSITIVITY_LEVEL = 'RESTRICTED'` is applied in `01_raw_ddl.sql`, before any downstream table is built, so it propagates to BRONZE, SILVER and GOLD with the data movement.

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

- Sessions with `RL_PII_GEO_FULL_AR` see all rows. That database role exists for this purpose: row scope is a separate concern from column masking, so the policies do not test `RL_DB_DDM_FULL_AR` (which governs PII visibility) or `RL_DB_RW_AR` (write access). Testing the masking role here would mean granting unmasked PII silently also lifts the row filter. It is granted to `FR_RISK_COMPLIANCE` and `FR_DATA_ENGINEER`.
- The refresh role is named first: `IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')` makes the policy pass-through for the dynamic table refreshes, which is what keeps SILVER and the GOLD facts incremental (section 5.2). Keep that clause first and keep it on an allow-listed function.
- Roles that hold neither `FR_BRANCH_MANAGER` nor `FR_COUNTRY_DIRECTOR` are unfiltered through the `NOT IS_ROLE_IN_SESSION(...)` clause.
- `FR_BRANCH_MANAGER` sees only the rows whose `BRANCH_ID` is mapped to the current user in `RLS_BRANCH_ACCESS`. A branch manager with no mapping sees no rows.
- `FR_COUNTRY_DIRECTOR` sees only the rows whose `COUNTRY_CODE` is mapped to the current user in `RLS_COUNTRY_ACCESS`. A director with no mapping sees no rows.
- Other functional roles (CFO, sales, marketing, data science, app consumer) are not row-restricted; they are limited by masking, projection, aggregation and join policies instead.
- The mapping is by user, because many managers share one functional role. The roles are tested with `IS_ROLE_IN_SESSION`, so secondary roles do not bypass the filter.

```sql
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.RLS_BRANCH_SCOPE;
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE;

CREATE OR REPLACE ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH
AS (BRANCH_ID NUMBER) RETURNS BOOLEAN ->
    IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')
    OR IS_DATABASE_ROLE_IN_SESSION('RL_PII_GEO_FULL_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_BRANCH_MANAGER')
    OR BRANCH_ID IN (
        SELECT m.ALLOWED_BRANCH_ID FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER()
    );

CREATE OR REPLACE ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY
AS (COUNTRY_CODE VARCHAR) RETURNS BOOLEAN ->
    IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')
    OR IS_DATABASE_ROLE_IN_SESSION('RL_PII_GEO_FULL_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_COUNTRY_DIRECTOR')
    OR COUNTRY_CODE IN (
        SELECT m.ALLOWED_COUNTRY_CODE FROM GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER()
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

**Why the lookup is an uncorrelated `IN`.** A dynamic table that reads a protected table inlines the policy into its own query. The original correlated `EXISTS` made that query impossible to refresh incrementally, and from 2026-12-02 15:21 SILVER stopped refreshing (`Change tracking is not supported on queries with correlated subquery expressions`). Never write a policy lookup that mentions the policy column inside the subquery.


**Why tag the schemas.** Tags set on a schema are inherited by tables and views created later, including dynamic tables recreated with `CREATE OR REPLACE`. This removes the timing problem of tagging tables before dbt runs. RAW and BRONZE are not tagged because only data engineering and risk roles can read them.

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

- 46 native semantic views in `PROD_ACME.GOLD` (`sql/07_semantic_views.sql`, executed 2026-12-04), named `SV_<AREA>_<TOPIC>`: five per area (REF, CUS, FIN, LND, CRD, SLS, MKT, RSK, SUP) plus `SV_EXEC_BANK_360`. 64 verified queries are embedded in them. Created by `FR_DATA_ENGINEER`; `RL_SC_GOLD_RW_AR` holds `CREATE SEMANTIC VIEW` and `RL_SC_GOLD_RO_AR` holds `SELECT` on future semantic views. Masking, row access, aggregation and join policies of the underlying GOLD tables apply to every query, so each role sees only what it is allowed to see.
- Each view answers questions for one topic. Ask Cortex Analyst or the agent in natural language and the view supplies the metrics, dimensions and time comparisons:

**Reference** (`REF_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_REF_PRODUCT_CATALOG` | DIM_PRODUCT | Take-up of each product: accounts, balances, loans, cards, contracts and average spread, by product family and category. |
| `SV_REF_BRANCH_NETWORK` | DIM_BRANCH | Size and health of each branch: customers, deposits, loans, loan-to-deposit, churn, staff productivity and budgets, by city, country and region. |
| `SV_REF_PRODUCT_ADOPTION_BY_GEO` | FCT_TRANSACTIONS + DIM_PRODUCT | Where and how each product is used: transaction count and volume per product family, country, region, channel and month. |
| `SV_REF_FX_PRICING` | FCT_FX_CONVERSIONS | FX pricing: conversions, volume, applied spread and spread revenue by currency pair, channel, country and month, with MoM and YoY change. |
| `SV_REF_ORG_STRUCTURE` | DIM_EMPLOYEE | Headcount by role, department, manager, tenure and branch, plus average tenure and team size. |

**Customers** (`CUS_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_CUS_CUSTOMER_360` | DIM_CUSTOMER | Customer 360: customers, deposits, loans, products held, credit score, tenure and churn by segment, geography and branch, plus deposit concentration. |
| `SV_CUS_CHURN` | FEAT_CUSTOMER_FEATURES | Who churned or is at risk, by 90-day behaviour, product depth, service friction and credit band. |
| `SV_CUS_SEGMENTATION` | DIM_CUSTOMER | Customer value tiers and cross-sell penetration (loan, card, foreign currency) by income band, age band and geography. |
| `SV_CUS_CONSENT_PRIVACY` | DIM_CUSTOMER | Consent coverage: customers with and without an active consent by segment, country and language. |
| `SV_CUS_ACQUISITION` | DIM_CUSTOMER | New customers per month, quarter and year by segment, country and branch, with retention and cumulative growth. |

**Finance** (`FIN_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_FIN_PL` | MART_FINANCE_PL | Monthly ledger credits, debits and net movement per country, branch and account, with MoM and YoY. Deposit-side accounts only, not a full income statement. |
| `SV_FIN_BRANCH_BUDGET` | MART_BRANCH_PERFORMANCE | Branch results against budget: revenue, attainment bands, budgeted cost-to-income, deposits, loans and service indicators. |
| `SV_FIN_DAILY_KPIS` | MART_DAILY_KPIS | Daily bank KPIs: flows, revenue mix, card spend, FX, loan receipts and late payments, with MoM and YoY. |
| `SV_FIN_TRANSACTIONS` | FCT_TRANSACTIONS | Transaction inflows, outflows and channel mix by category, currency, product family, segment and geography. |
| `SV_FIN_GL_DETAIL` | FCT_GL_ENTRIES | Controller view of the general ledger: entries by account, type, side, currency, month and branch, with a balance check and swing detection. |

**Lending** (`LND_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_LND_PORTFOLIO` | DIM_CUSTOMER | Loan portfolio by segment, credit band and geography: borrowers, outstanding balance, non-performing exposure and loan-to-deposit. |
| `SV_LND_REPAYMENT` | FCT_LOAN_PAYMENTS | Repayment behaviour: principal and interest paid, on-time and late payments, delinquency buckets and days late. |
| `SV_LND_ASSET_QUALITY` | MART_RISK_COMPLIANCE | Asset quality by origination month, country and branch: originations, outstanding, NPL exposure and NPL ratio (vintage view). |
| `SV_LND_PRODUCT_PROFITABILITY` | FCT_LOAN_PAYMENTS + DIM_PRODUCT | Loan product performance: interest and principal received, interest share, late rate and take-up by product, segment and geography. |
| `SV_LND_CUSTOMER_EXPOSURE` | DIM_CUSTOMER + FEAT_CUSTOMER_FEATURES | Borrower exposure and collections priority: loans, non-performing loans, deposits and late-payment history per customer. |

**Cards** (`CRD_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_CRD_SPEND` | FCT_CARD_TRANSACTIONS | Card spend by card type, network, merchant category, status, country and month, with approval rate and ticket size. |
| `SV_CRD_DISPUTES` | FCT_CARD_TRANSACTIONS | Card disputes: dispute rate, disputed value, reasons, outcomes and resolution time. |
| `SV_CRD_MERCHANT` | FCT_CARD_TRANSACTIONS | Merchant and category analysis: spend, tickets, customers, share of spend and dispute rate. |
| `SV_CRD_PORTFOLIO` | DIM_CUSTOMER + FEAT_CUSTOMER_FEATURES | Card penetration, cards per holder and 90-day card activity by segment, credit band and geography. |
| `SV_CRD_COUNTRY_TRENDS` | MART_DAILY_KPIS | Card trends by country and month: spend, transactions, disputes, ticket size and share of total, with MoM and YoY. |

**Sales** (`SLS_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_SLS_PIPELINE` | MART_SALES_PIPELINE | Pipeline, weighted pipeline, wins, losses, win rate and deal size by close month, product family, lead source and geography. |
| `SV_SLS_REP_PERFORMANCE` | DIM_EMPLOYEE | Sales rep results against target: won amount, attainment bands, win rate and open pipeline by employee, manager and branch. |
| `SV_SLS_LEAD_FUNNEL` | FCT_OPPORTUNITIES | Lead-to-win funnel: opportunities by stage, wins, losses, conversion and sales cycle by lead source, product and month. |
| `SV_SLS_PRODUCT_WINS` | FCT_OPPORTUNITIES | Won business by product: signed amount, contracts, average deal and share by family, product, month and geography. |
| `SV_SLS_BRANCH_SALES` | FCT_OPPORTUNITIES + DIM_BRANCH | Branch sales comparison: pipeline, wins and win rate next to branch size, staff and customers. |

**Marketing** (`MKT_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_MKT_CAMPAIGN_ROI` | MART_MARKETING_ROI | Campaign funnel and ROI: impressions, clicks, conversions, revenue, CTR and conversion rate. Budget and ROI are only correct grouped by campaign_id. |
| `SV_MKT_FUNNEL` | FCT_CAMPAIGN_EVENTS | Event-level marketing funnel by campaign, channel, segment, country and month, including reach. |
| `SV_MKT_CHANNEL_MIX` | FCT_CAMPAIGN_EVENTS | Channel mix and efficiency: share of conversions and revenue by channel, with revenue per conversion by region and month. |
| `SV_MKT_LEAD_ATTRIBUTION` | FCT_OPPORTUNITIES | Campaign-to-sales attribution: opportunities, wins and signed amount by campaign id, lead source and product family. |
| `SV_MKT_SEGMENT_RESPONSE` | FCT_CAMPAIGN_EVENTS + DIM_CUSTOMER | Who responds to campaigns: clicks, conversions and revenue by segment, credit band and age band, without exposing customer ids. |

**Risk and compliance** (`RSK_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_RSK_AML_ALERTS` | FCT_AML_ALERTS | AML alerts by rule, status, score band, channel and geography: volumes, open alerts, SAR filings, false positives and triggering value. |
| `SV_RSK_COMPLIANCE_MART` | MART_RISK_COMPLIANCE | Monthly compliance position per country and branch: AML alerts, SARs, complaints, escalations and KYC reviews and failures, with MoM and YoY. |
| `SV_RSK_CREDIT_RISK` | FEAT_CUSTOMER_FEATURES | Credit risk by band, segment and geography: default rate, exposure of defaulted customers, payment lateness and credit score. |
| `SV_RSK_HIGH_RISK_CUSTOMERS` | FCT_AML_ALERTS + DIM_CUSTOMER | Customers behind AML alerts: alert counts, SARs and triggering value next to the customer profile. Names need unmasked PII access. |
| `SV_RSK_ALERT_OPERATIONS` | FCT_AML_ALERTS | AML alert operations: backlog ageing, oldest open alerts, intake by month and SAR conversion by rule and branch. |

**Customer support** (`SUP_`)

| Semantic view | Source | What you get |
|---|---|---|
| `SV_SUP_TICKETS` | FCT_SUPPORT_TICKETS | Support tickets by channel, priority, subject, segment and geography: volumes, open tickets, handling time and customers served. |
| `SV_SUP_SLA` | FCT_SUPPORT_TICKETS | SLA performance: met rate, breaches and handling time by priority, channel, branch, country and month. |
| `SV_SUP_BACKLOG` | FCT_SUPPORT_TICKETS | Open support backlog and its age by priority, channel and branch. |
| `SV_SUP_CUSTOMER_EXPERIENCE` | FEAT_CUSTOMER_FEATURES | Is poor service linked to churn? Churn rate by number of tickets, SLA breaches and complaints per customer. |
| `SV_SUP_CHANNEL_EFFICIENCY` | FCT_SUPPORT_TICKETS | Support channel efficiency: ticket share, handling time and SLA rate by channel, region and month. |

**Executive**

| Semantic view | Source | What you get |
|---|---|---|
| `SV_EXEC_BANK_360` | MART_DAILY_KPIS + MART_BRANCH_PERFORMANCE + MART_RISK_COMPLIANCE | Executive view of the bank: revenue, flows, balances, budget attainment, churn, NPL ratio and compliance by month, country, region and branch. |

- Known caveats: `MART_MARKETING_ROI` repeats the campaign budget on every country and branch row, so budget and ROI are correct only when grouped by `campaign_id`; GOLD holds no actual OPEX, so cost-to-income uses `OPEX_BUDGET_USD`; ageing metrics (`SV_RSK_ALERT_OPERATIONS`, `SV_SUP_BACKLOG`) are measured to the current date when queried.
- Planned, not built yet: Cortex Search service `GOLD.CS_COMPLAINTS` over complaint descriptions and FAQ articles (`GOVERNANCE.SEED.FAQ`).

### 7.1 Cortex Agents (`cortex_project/`, `sql/08_agents_setup.sql`)

One `cortex_analyst_text_to_sql`-only Cortex Agent per business area, each scoped to that area's semantic views plus the REF_ lookups it needs, running on `WH_ACME_BI`. Specs are authored with `cortex agent-studio agent-write` and tracked in `cortex_project/*.agent.yaml`; written but **not yet deployed** (`agent-deploy` needs an externalbrowser/OAuth session this environment cannot start - Ricardo deploys and runs `sql/08_agents_setup.sql`).

| Agent | Role | Tools (semantic views) |
|---|---|---|
| `AGT_FINANCE` | `FR_CFO_FINANCE` | SV_FIN_PL, SV_FIN_BRANCH_BUDGET, SV_FIN_DAILY_KPIS, SV_FIN_TRANSACTIONS, SV_FIN_GL_DETAIL, SV_REF_FX_PRICING, SV_REF_BRANCH_NETWORK |
| `AGT_LENDING` | `FR_LENDING_OFFICER` (new) | SV_LND_PORTFOLIO, SV_LND_REPAYMENT, SV_LND_ASSET_QUALITY, SV_LND_PRODUCT_PROFITABILITY, SV_LND_CUSTOMER_EXPOSURE, SV_REF_PRODUCT_CATALOG |
| `AGT_CARDS` | `FR_CARDS_ANALYST` (new) | SV_CRD_SPEND, SV_CRD_DISPUTES, SV_CRD_MERCHANT, SV_CRD_PORTFOLIO, SV_CRD_COUNTRY_TRENDS, SV_REF_PRODUCT_CATALOG |
| `AGT_SALES` | `FR_SALES_MANAGER` | SV_SLS_PIPELINE, SV_SLS_REP_PERFORMANCE, SV_SLS_LEAD_FUNNEL, SV_SLS_PRODUCT_WINS, SV_SLS_BRANCH_SALES, SV_REF_PRODUCT_CATALOG, SV_REF_BRANCH_NETWORK, SV_REF_ORG_STRUCTURE |
| `AGT_MARKETING` | `FR_MARKETING_ANALYST` | SV_MKT_CAMPAIGN_ROI, SV_MKT_FUNNEL, SV_MKT_CHANNEL_MIX, SV_MKT_LEAD_ATTRIBUTION, SV_MKT_SEGMENT_RESPONSE, SV_REF_PRODUCT_ADOPTION_BY_GEO |
| `AGT_RISK_COMPLIANCE` | `FR_RISK_COMPLIANCE` | SV_RSK_AML_ALERTS, SV_RSK_COMPLIANCE_MART, SV_RSK_CREDIT_RISK, SV_RSK_HIGH_RISK_CUSTOMERS, SV_RSK_ALERT_OPERATIONS, SV_REF_BRANCH_NETWORK, SV_REF_ORG_STRUCTURE |
| `AGT_CUSTOMER_SUPPORT` | `FR_CUSTOMER_SERVICE_JUNIOR` | SV_SUP_TICKETS, SV_SUP_SLA, SV_SUP_BACKLOG, SV_SUP_CUSTOMER_EXPERIENCE, SV_SUP_CHANNEL_EFFICIENCY, SV_REF_BRANCH_NETWORK |
| `AGT_CUSTOMER_INSIGHTS` | `FR_CUSTOMER_INSIGHTS_ANALYST` (new) | SV_CUS_CUSTOMER_360, SV_CUS_CHURN, SV_CUS_SEGMENTATION, SV_CUS_CONSENT_PRIVACY, SV_CUS_ACQUISITION, SV_REF_PRODUCT_ADOPTION_BY_GEO, SV_REF_BRANCH_NETWORK |

Agents live in `PROD_ACME.GOLD` next to their semantic views (`CREATE AGENT` granted to `RL_SC_GOLD_RW_AR`, the same role that owns the semantic views). `FR_APP_CONSUMER` and `FR_BANK_ADMIN` get `USAGE` on all 8 for cross-department visibility.

`executive_analyst/` exposes them through a floating chat (`components/agent-chat.tsx`, every page, independent of the page's own Ask Cortex Analyst panel): the viewer picks one of the 8 agents and `lib/agent.ts` calls `POST /api/v2/databases/PROD_ACME/schemas/GOLD/agents/<NAME>:run` (`stream: false`) through the caller's-rights client, same pattern as the Analyst integration. Needs `GRANT INHERITED CALLER USAGE ON ALL AGENTS IN SCHEMA PROD_ACME.GOLD` in `setup.sql`, in addition to the per-agent role grants above. Not yet verified live.

- Planned, not built yet: a cross-area executive agent over `SV_EXEC_BANK_360`, and a Cortex Search tool over complaints/FAQ for the department agents once `GOLD.CS_COMPLAINTS` exists.

## 8. Consumers

| Consumer | Technology | Source | Access |
|---|---|---|---|
| Executive, finance, sales, marketing, risk dashboards | AI/BI dashboards | GOLD | Role-based |
| Quarterly board report | Self-contained HTML (html-authoring rules) | GOLD exported to JSON at build time | Shared as file; no runtime network calls |
| Branch manager executive view | Streamlit in Snowflake, container runtime | GOLD semantic views and tables, RLS | `FR_BRANCH_MANAGER` |
| Partner and internal API | SAR app (FastAPI) with `APPLICATION SERVICE` | GOLD | `FR_APP_CONSUMER` |
| Business Q&A | 8 department Cortex Agents (section 7.1) | Semantic views | Per-department role, `FR_APP_CONSUMER`, `FR_BANK_ADMIN` |
| Churn and default scores | Snowpark ML model and scoring procedure | FEAT tables | `FR_DATA_SCIENTIST` |

### 8.1 AI/BI dashboards (`sql/dashboards/`)

One file per dashboard, 8 tiles each, written as plain `SELECT`s. There is no
DDL: a dashboard is assembled in Snowsight (**New Dashboard**, then one tile per
query), so these files are the tile source, not a deployable object. Each file
opens with `USE ROLE` for its audience, because the point of most tiles is what
the governance layer does to the result for that role.

| File | Audience | Role | Reads |
|---|---|---|---|
| `executive_kpis.sql` | Executives, board | `FR_APP_CONSUMER` | `MART_DAILY_KPIS`, `MART_BRANCH_PERFORMANCE` |
| `finance_pl.sql` | CFO, controllers | `FR_CFO_FINANCE` | `MART_FINANCE_PL`, `MART_DAILY_KPIS`, `MART_BRANCH_PERFORMANCE` |
| `sales_pipeline.sql` | Sales managers | `FR_SALES_MANAGER` | `MART_SALES_PIPELINE`, `DIM_EMPLOYEE` |
| `marketing_roi.sql` | Marketing analysts | `FR_MARKETING_ANALYST` | `MART_MARKETING_ROI` |
| `risk_compliance.sql` | Risk and compliance | `FR_RISK_COMPLIANCE` | `MART_RISK_COMPLIANCE`, `FCT_AML_ALERTS`, `DIM_CUSTOMER` |

The governance demo is built into the tiles rather than bolted on:

- **Row filtering.** Run any `executive_kpis.sql` tile as `FR_APP_CONSUMER`, then
  as `FR_BRANCH_MANAGER`. The numbers shrink to the manager's mapped branches
  because `RAP_BRANCH` filters the mart. No tile mentions a branch.
- **Column masking.** `risk_compliance.sql` tile 7 lists named customers behind
  open AML alerts — `FR_RISK_COMPLIANCE` holds `RL_DB_DDM_FULL_AR`, so it reads
  them. The same tile as `FR_CFO_FINANCE` returns the same rows with masked
  names: the policy is on the column, not on the dashboard.
- **Quasi-identifiers.** `sales_pipeline.sql` reads `DIM_EMPLOYEE`, whose names
  and emails carry `QUASI_ID`, so a sales manager sees attainment per officer
  with a partially masked name and email.
- **Join policy.** `marketing_roi.sql` works entirely off a pre-aggregated mart
  with no `CUSTOMER_ID`. Contrast tile 8 with a bare
  `SELECT * FROM DIM_CUSTOMER` as that role, which the join policy blocks.

Three correctness notes carried in the file headers: all finance amounts use the
`*_USD` columns because the ledger holds ten local currencies; marketing ROI is
recomputed from revenue and budget at the level shown, since the mart splits a
campaign budget across countries and summing ROI across rows is meaningless; and
NPL ratio is recomputed from the USD columns so each month is weighted by its
outstanding balance rather than averaging a ratio.

### 8.2 Branch manager app (`streamlit/branch_manager/`)

`PROD_ACME.GOLD.ACME_BRANCH_MANAGER`, deployed with `snow streamlit deploy`
from `snowflake.yml`. Files: `streamlit_app.py`, `snowflake.yml`, `setup.sql`,
`.streamlit/config.toml`.

The app contains no access-control logic. Its queries read `GOLD` (tables and
semantic views) with no predicate restricting which branches the viewer may see; `RAP_BRANCH` and
`RAP_COUNTRY` do the filtering. The branch selector is populated from
`DIM_BRANCH`, so a manager mapped to two branches sees two options.

**Sections.** The app is an executive view with a scope selector (all visible
branches, or one) and a months-shown slider in the sidebar. A segmented control
picks one section, and only that section's queries run.

| Section | What it shows | Source |
|---|---|---|
| Executive summary | Revenue, revenue vs prior year, net flow and volume with MoM/YoY deltas and sparklines; customers, deposits, loans, loan to deposit; SLA, NPL ratio, churn, open AML alerts; auto-written highlights; revenue vs prior year, revenue mix, money in and out | `SV_FIN_DAILY_KPIS`, `SV_FIN_BRANCH_BUDGET`, `SV_LND_ASSET_QUALITY`, `SV_RSK_AML_ALERTS`, `SV_SUP_SLA` |
| Growth and revenue | Channel mix, volume by product family, sales pipeline (open, weighted, won), card spend and approval rate, top merchant categories | `SV_FIN_TRANSACTIONS`, `SV_SLS_PIPELINE`, `SV_CRD_SPEND` |
| Risk and compliance | NPL ratio, late payment rate, KYC failure and escalation rates, NPL by origination year, default rate by credit band, delinquency buckets, AML alerts by rule | `SV_LND_ASSET_QUALITY`, `SV_LND_REPAYMENT`, `SV_RSK_CREDIT_RISK`, `SV_RSK_AML_ALERTS`, `SV_RSK_COMPLIANCE_MART` |
| Service and churn | SLA met, handling time, open and aged tickets, churn by a chosen driver, customers and deposits at risk by segment | `SV_SUP_SLA`, `SV_SUP_BACKLOG`, `SV_CUS_CHURN` |
| Customer detail | Top customers, per-customer transaction drill-down, latest tickets (row level, PII masked by policy) | `DIM_CUSTOMER`, `FCT_TRANSACTIONS`, `FCT_SUPPORT_TICKETS` |
| Data protection | A sample of customers as this role reads them (masked), one fictional customer through the full, partial and no-access roles, the live list of policies on `DIM_CUSTOMER`, and a button that tries to read national IDs and is stopped by the projection policy | `DIM_CUSTOMER`, `INT_CUSTOMERS`, `INFORMATION_SCHEMA.POLICY_REFERENCES` |
| Access evidence | Owner's vs caller's rights, for a table and for a semantic view | `DIM_BRANCH`, `SV_FIN_BRANCH_BUDGET` |

Semantic views are aggregate-only, so the row-level lists stay on GOLD tables.
A semantic view reads the same policy-protected tables, so `RAP_BRANCH` scopes
every KPI to the viewer with no predicate in the app. A policy can still block a
panel (for example an aggregation policy on a very small group); the app shows
that as a warning instead of failing the page. The theme is set in
`.streamlit/config.toml` (included in `artifacts`).

This requires **restricted caller's rights**, which carry three hard
constraints:

- **Container runtime only.** `runtime_name: SYSTEM$ST_CONTAINER_RUNTIME_PY3_11`
  with `compute_pool: SYSTEM_COMPUTE_POOL_CPU`. On a warehouse runtime the app
  runs with owner's rights, `CURRENT_USER()` in the policy resolves to the app
  owner, and every viewer sees the owner's rows. A warehouse-runtime version of
  this app cannot demonstrate RLS.
- **Caller grants.** The app cannot use a viewer privilege unless an
  administrator allows it: `GRANT CALLER USAGE` on the database, schema and
  warehouse, `GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.GOLD`
  and the same on `ALL SEMANTIC VIEWS`, plus `CALLER USAGE` on the SILVER schema and `INHERITED CALLER SELECT` on its dynamic tables for the projection demo, all to the app owner role. Granting these needs
  `MANAGE CALLER GRANTS ON ACCOUNT`.
- **The viewer's default role.** A caller's rights session uses the viewer's
  `DEFAULT_ROLE`, not the role selected in Snowsight, and secondary roles stay
  inactive unless the app runs `USE SECONDARY ROLES`. The demo therefore uses
  two persona users created with `DEFAULT_ROLE = FR_BRANCH_MANAGER` and
  `DEFAULT_SECONDARY_ROLES = ()`: `ANA_BOGOTA` (both Bogotá branches) and
  `CARLOS_MEDELLIN` (both Medellín branches).

Connections are created at the top of the script, before any widget: the viewer
token behind the caller's rights session is issued once per app session and is
valid for two minutes. Viewer query results are **not** cached (`ttl=0`) —
`conn.query` caches across sessions by default, which would serve one manager's
rows to another.

The "Access evidence" section runs the same count over both connections side by
side, once on `DIM_BRANCH` and once through `SV_FIN_BRANCH_BUDGET`: owner's
rights returns 150 branches, caller's rights returns the viewer's mapped
branches, and the semantic view agrees with the table.

**Cold start.** The app runs as an SPCS service on a compute pool with
`AUTO_SUSPEND_SECS = 600`. If the pool has gone idle, the first open has to
provision a node and start the service, and while that happens Snowsight shows
*"Unable to connect to the Snowflake backend. The SPCS service for this app may
have been deleted."* That message is misleading: nothing has been deleted, and
the app loads once the node is up (pool goes `IDLE` with `active_nodes = 0` to
`ACTIVE` with `active_nodes = 1`). Confirmed on 2026-12-02. Before a live demo,
open the app a few minutes early to warm it, or raise the window with
`ALTER COMPUTE POOL SYSTEM_COMPUTE_POOL_CPU SET AUTO_SUSPEND_SECS = 3600` —
noting that pool is shared and `ACCOUNTADMIN`-owned, so a dedicated pool is the
cleaner option if other workloads use it.

Verified working on 2026-12-02: query history shows the app's queries executing
as `ANA_BOGOTA` with `FR_BRANCH_MANAGER` (caller's rights) alongside the
platform service user with `SYSADMIN` (owner's rights) for the evidence tab.

### 8.3 Executive Ledger with Ask Cortex Analyst (`executive_analyst/`)

A Next.js and React app with the same seven sections as 8.2 and an **Ask Cortex
Analyst** panel on every page. It runs as a Snowpark Container Services service
(`PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST`) in the same compute pool as 8.2,
`SYSTEM_COMPUTE_POOL_CPU`.

**Why a container service and not Snowflake App Runtime.** App Runtime lets the
platform choose the compute: the `snowflake-app` manifest in Snowflake CLI 3.33
has no compute pool field, so the pool cannot be pinned to the shared one. App
Runtime Python and Streamlit apps run only on serverless compute. The code uses
`@snowflake/sar-sdk`, which supports SPCS, so moving it to App Runtime later
means dropping the Dockerfile and deploying with `snow app deploy`.

**Identity.** The service spec sets `capabilities.securityContext.executeAsCaller`.
Snowflake adds the signed-in user's token to each request, and the app runs every
query and every Cortex Analyst call with it. The row access policy, masking and
projection policies therefore apply to the page and to the Analyst answers.

**How the panel answers.** The browser sends the page slug and the conversation to
`/api/analyst`. The server maps the slug to that page's semantic views, calls
`POST /api/v2/cortex/analyst/message` with the viewer's token, and runs each
returned SQL block on the same caller connection if it is a single `SELECT` or
`WITH`. The reply carries the text, suggestions, the result rows (capped at 500)
and the SQL.

| Page | Cortex Analyst reads |
| --- | --- |
| Branch network (landing page, map) | `SV_FIN_BRANCH_BUDGET`, `SV_EXEC_BANK_360`, `SV_CUS_CHURN` |
| Executive summary | `SV_EXEC_BANK_360`, `SV_FIN_BRANCH_BUDGET`, `SV_FIN_DAILY_KPIS` |
| Growth and revenue | `SV_FIN_TRANSACTIONS`, `SV_SLS_PIPELINE`, `SV_SLS_LEAD_FUNNEL`, `SV_CRD_SPEND` |
| Risk and compliance | `SV_LND_ASSET_QUALITY`, `SV_LND_REPAYMENT`, `SV_RSK_CREDIT_RISK`, `SV_RSK_AML_ALERTS`, `SV_RSK_COMPLIANCE_MART` |
| Service and churn | `SV_SUP_SLA`, `SV_SUP_BACKLOG`, `SV_CUS_CHURN`, `SV_SUP_CUSTOMER_EXPERIENCE` |
| Customer detail | `SV_CUS_CUSTOMER_360`, `SV_LND_CUSTOMER_EXPOSURE` |
| Data protection | `SV_CUS_CUSTOMER_360`, `SV_RSK_HIGH_RISK_CUSTOMERS` |
| Access evidence | `SV_FIN_BRANCH_BUDGET` |

**Deploy.** `executive_analyst/setup.sql` has the order: owner grants (caller
grants on GOLD, SILVER, the warehouse and the semantic views, `BIND SERVICE
ENDPOINT`), image repository `PROD_ACME.GOLD.ACME_IMAGES`, `docker build` and
`push`, `CREATE SERVICE`, service role grants, verification.

**Grants Cortex Analyst needs (confirmed 2026-12-07).** Besides the caller grants on tables,
semantic views and the warehouse, the app owner needs
`GRANT CALLER DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE SYSADMIN` (run as `ACCOUNTADMIN`,
which holds `MANAGE CALLER GRANTS`). Without it Analyst answers HTTP 403 even though
`PUBLIC` holds `CORTEX_USER`, because a restricted caller session can only use database
roles the owner is allowed to run with. The viewer's default role must also be able to
`SELECT` the semantic views (`RL_SC_GOLD_RO_AR`): the app ignores secondary roles, so a user
whose default role is `ACCOUNTADMIN` gets a 403 too. `GRANT CALLER USE AI FUNCTIONS ON
ACCOUNT` was not needed.

**Connectivity check.** Confirmed on 2026-12-07 for the App Runtime app: Cortex Analyst answers
with the viewer's token once the grants above are in place. After deploying either variant, open
`/api/analyst/check` as `ANA_BOGOTA`: it must return `"ok": true`. If it reports a
network error the service needs an external access integration; a 401 or 403
points to `SNOWFLAKE.CORTEX_USER`, the semantic view `SELECT` or the caller grants.

**Map (landing page).** The app opens on a map of the branches the viewer may see (`DIM_BRANCH`,
row access policy applied), drawn without tiles or outside calls: country outlines from the
`world-atlas` package projected on the server with `d3-geo`, and branch positions from a lookup of
the 98 cities in `lib/geo.ts` (not from the data). Measures: deposits, customers, loans, revenue
budget, churn. Clicking a branch sets `?branch=` and scopes every page. A sample-data preview
(`PREVIEW_FIXTURES=1`) lets the design be reviewed without an account and is refused on Snowflake.

**Performance.** The page frame (sidebar, header, Ask button) is sent before any query
runs and each section streams in behind a skeleton; every block of a page shares one
caller session; results are cached in memory per viewer (key `user | role | page |
scope`) for five minutes, with a Refresh button, and the Access evidence page is never
cached. See `executive_analyst/README.md`, Performance.

**Second deployment, for comparison.** The same code also deploys as a Snowflake
App Runtime application service, `PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR`
(`executive_analyst/app.yml` and `setup_sar.sql`, deployed with `snow app deploy`).
The platform chooses its compute, builds it from `app.yml` without an image, and
injects the caller token with no spec. `executive_analyst/README.md` has the
side-by-side table (compute, build, deploy, caller's rights, access grant, idle
behaviour, logs). Both expose `/api/analyst/check`.

## 9. Orchestration

| Job | Mechanism | Schedule |
|---|---|---|
| Synthetic generation | `CALL GOVERNANCE.UTILS.GEN_ACME_DATA(...)` | Manual, once |
| Data corrections | `sql/07b_data_fixes.sql` | Manual, once, after GOLD exists |
| RAW to BRONZE | Task graph with streams | Every 30 minutes (demo) |
| SILVER dynamic tables | `TARGET_LAG = DOWNSTREAM`, driven by GOLD | On demand |
| GOLD dynamic tables | `TARGET_LAG = '1 hour'` | Continuous |
| Churn scoring | Task calls `SCORE_CUSTOMERS` | Weekly, *planned, not yet implemented* |
| Validation | Task calls `VALIDATE_ACME()` and writes results | Daily |

## 10. Run order

0. `00_platform_setup.sql` - database, schemas, warehouses, functional roles, grants.
1. `00_governance_setup.sql` - seed and log tables, tags, masking, projection, aggregation and join policies (RLS policies and schema tagging are in step 7).
2. `01_raw_ddl.sql` - the 30 RAW tables, PII and projection column tags, table sensitivity tags.
3. `02_generate_data.sql` - creates `GEN_ACME_DATA` and `VALIDATE_ACME`, runs a 2% test, then the full load.
4. `03_bronze_streams_tasks.sql` - streams and tasks RAW to BRONZE.
5. `04_silver_dynamic_tables.sql` - SILVER dynamic tables (`DOWNSTREAM`).
6. `05_gold_dynamic_tables.sql` - GOLD dimensions, facts, marts and the feature table (`1 hour`).
7. `06_rls_and_policies.sql` - RLS tags, mapping tables, row access policies, the aggregation and join tag bindings, and `VALIDATE_ACME_GOVERNANCE()`.
8. `07_semantic_views.sql` - the 46 semantic views (executed). The Cortex Search service is a later script.
8b. `07b_data_fixes.sql` - section 0 unfreezes SILVER (row access policy bodies, resume), then budgets reset to the branch run rate, AML alerts and tickets worked down, the 365-day churn window (statements of `05`, `06` section 7 and `07` to re-run), and Sales Officers spread over every branch. Run it as `FR_DATA_ENGINEER` with the schema set (`USE SCHEMA PROD_ACME.SILVER` or `GOLD`): the statements in `04` and `05` carry no schema.
9. `08_agents_setup.sql` - the 3 new functional roles and `CREATE AGENT` privilege (section 1), deploy the 8 department agents with `cortex agent-studio agent-write`/`agent-deploy` from `cortex_project/*.agent.yaml` (section 7.1), then the `GRANT USAGE ON AGENT` statements (section 2).
10. ML training and scoring notebook (planned, not built yet - no file exists).
11. Consumers: `dashboards/`, `html_report/`, `streamlit/`, `sar/`. For the
    branch manager app, run `streamlit/branch_manager/setup.sql` sections 1-4,
    then `snow streamlit deploy --replace` from that directory, then sections
    5-6.

## 11. Open items

- Data fixes found on 2026-12-04, applied by `07b_data_fixes.sql` (source scripts already carry them): budgets were 12 months long and 5 to 30 times a branch's revenue, so attainment read 0.5 to 29 percent; AML alerts and tickets from 2021 were still open (oldest open ticket 862 days); churn was 55 percent because customers transact about ten times in six years and the window was 90 days (now 365 days, about 22 percent); and age, tenure and churn were measured from `CURRENT_DATE()`, so they drifted as the demo aged (now the last transaction day).
- Sales officers existed in only 50 of 150 branches (a modulo artifact of the employee generator); `07b_data_fixes.sql` section 4 spreads them over the branches of their own country.
- Known and left as is: fee revenue is about 0.3 percent of revenue, so loan interest dominates the revenue mix; revenue roughly doubles year on year because the portfolio ramps up over the data set.

- SILVER and GOLD use dynamic tables rather than dbt (decided 2026-11-30): fewer moving parts, no deploy step, and automatic incremental maintenance of the million-row facts. A dbt version of the same layers would be a separate demo.
- Dimensions are type-1 until the generator produces changes to the source rows; SCD2 would need a custom-incrementalization dynamic table.
- Validation check 8 must exempt `DIM_PRODUCT`, which has no geography column and is therefore not covered by the row access policies.
- Row counts as deployed on 2026-12-01 (seed 42, 2021-01-01 to 2026-11-25): RAW and BRONZE 7,218,203 rows over 30 tables each, SILVER 19 dynamic tables, GOLD 20.
  - At 1,000,000 each: `FCT_TRANSACTIONS`, `FCT_CARD_TRANSACTIONS`, `FCT_GL_ENTRIES`, `FCT_CAMPAIGN_EVENTS`.
  - `FCT_FX_CONVERSIONS` 200,000; `INT_ACCOUNTS` 180,000; `INT_CARDS` 120,000; `FCT_LOAN_PAYMENTS` 569,405; `INT_KYC_REVIEWS` and `DIM_CUSTOMER` 100,000; `INT_CONTRACTS` 70,000; `INT_SUPPORT_TICKETS` and `INT_LOANS` 60,000; `FCT_OPPORTUNITIES` 40,000; `INT_COMPLAINTS` 9,000; `FCT_AML_ALERTS` 8,000; `DIM_EMPLOYEE` 2,000; `DIM_BRANCH` 150; `DIM_PRODUCT` 45.
  - Marts: `MART_DAILY_KPIS` 275,887; `MART_MARKETING_ROI` 44,419; `MART_FINANCE_PL` 39,862; `MART_SALES_PIPELINE` 25,197; `MART_RISK_COMPLIANCE` 10,518; `MART_BRANCH_PERFORMANCE` 150. `FEAT_CUSTOMER_FEATURES` 100,000.
  - Two deviations from the targets in section 3, both expected: `FCT_LOAN_PAYMENTS` is 569,405 rather than 1,000,000 because payments exist only for installments due before the end date, and `INT_CONSENT` is 249,923 rather than 250,000 because it keeps one current row per customer and channel.
- Validation checks 8 to 12 are implemented by `VALIDATE_ACME_GOVERNANCE()` in step 7; `VALIDATE_ACME()` still reports them as PENDING by design.
- Steps 0 to 4 were executed successfully on 2026-11-30: platform, governance, RAW DDL, the full data load, and the BRONZE layer with its streams and task graph. `VALIDATE_ACME()` returns 0 violations for checks 1 to 7, and row counts match the targets.
- Fixes found during that first run, already applied to the scripts: `ROWS` is reserved and cannot be a column alias; `COMMENT` must precede `EXECUTE AS` in `CREATE PROCEDURE`; `TIMESTAMP_NTZ '...'` is not valid typed-literal syntax (cast with `::TIMESTAMP_NTZ` instead); the campaign-events step was rewritten to use an equi-join on (channel, campaign rank) instead of a `BETWEEN` range join, which cut the 2% test from 16 minutes to 2.
