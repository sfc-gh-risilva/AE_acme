# NEW_ACME Lab — Architecture & Workflow Guide

## Overview

The NEW_ACME lab is a Snowflake demo environment that showcases a **medallion data pipeline** with **tag-based Dynamic Data Masking (DDM)**, **Row Level Security (RLS)**, and an **Aggregation Policy** layered on a structured **role-based access control (RBAC)** framework. It is built across three databases and uses Snowflake-native dbt for the transformation pipeline.

---

## Architecture

### Databases

| Database | Purpose |
|----------|---------|
| `NEW_ACME_PRO` | Production data — RAW → BRONZE → SILVER → GOLD |
| `NEW_ACME_UTILS` | Utility objects — RBAC stored procedure, dbt project |
| `NEW_ACME_GOVERNANCE` | Governance — PII tags, masking policies, RLS policy, aggregation policy |

### Warehouse

| Warehouse | Size | Auto-suspend |
|-----------|------|-------------|
| `NEW_ACME_LAB_WH` | X-Small | 60 seconds |

---

## RBAC Model

### Account Roles Hierarchy

```mermaid
graph TD
    SYSADMIN([SYSADMIN])

    FULL[RL_NEW_ACME_FULL_ACCESS_FR
Owner of all NEW_ACME objects]
    COMPLIANCE[RL_NEW_ACME_COMPLIANCE_FR
Full PII + Read access]
    ENGINEER[RL_NEW_ACME_DATA_ENGINEER_FR
Partial PII + Read-Write]
    ANALYST[RL_NEW_ACME_DATA_ANALYST_FR
No PII + Read-only]
    JUNIOR[RL_NEW_ACME_DATA_ANALYST_JUNIOR_FR
GOLD aggregated view only]

    WH_FULL[RL_WH_NEW_ACME_LAB_FULL_AR
Warehouse full control]
    WH_U[RL_WH_NEW_ACME_LAB_U_AR
Warehouse usage only]

    SYSADMIN --> FULL
    SYSADMIN --> COMPLIANCE
    SYSADMIN --> ENGINEER
    SYSADMIN --> ANALYST
    ANALYST --> JUNIOR
    FULL --> WH_FULL
    COMPLIANCE --> WH_U
    ANALYST --> WH_U
    ENGINEER --> WH_FULL
    JUNIOR --> WH_U

    style SYSADMIN fill:#e8d5f5,stroke:#7b1ac9
    style FULL fill:#fbd3d3,stroke:#c91a1a
    style COMPLIANCE fill:#d3f0d3,stroke:#1a9c1a
    style ENGINEER fill:#d3e8fb,stroke:#1a6fc9
    style ANALYST fill:#fbf3d3,stroke:#c9a81a
    style JUNIOR fill:#f5e8d3,stroke:#c96f1a
    style WH_FULL fill:#f0d3fb,stroke:#9c1ac9
    style WH_U fill:#f0d3fb,stroke:#9c1ac9
```

> `RL_NEW_ACME_DATA_ANALYST_JUNIOR_FR` is nested inside `RL_NEW_ACME_DATA_ANALYST_FR`, so when DATA_ANALYST is active, the JUNIOR role is also in session. This means both roles are subject to the aggregation policy on `GOLD_MART_CLIENT_360`.

### Warehouse Role Assignments

| Functional Role | Warehouse Role |
|----------------|----------------|
| `RL_NEW_ACME_FULL_ACCESS_FR` | `RL_WH_NEW_ACME_LAB_FULL_AR` |
| `RL_NEW_ACME_DATA_ENGINEER_FR` | `RL_WH_NEW_ACME_LAB_FULL_AR` |
| `RL_NEW_ACME_COMPLIANCE_FR` | `RL_WH_NEW_ACME_LAB_U_AR` |
| `RL_NEW_ACME_DATA_ANALYST_FR` | `RL_WH_NEW_ACME_LAB_U_AR` |
| `RL_NEW_ACME_DATA_ANALYST_JUNIOR_FR` | `RL_WH_NEW_ACME_LAB_U_AR` |

### Database Roles — NEW_ACME_PRO

The `SP_MANAGE_SCHEMA_RBAC` stored procedure (in `NEW_ACME_UTILS.RBAC`) creates and wires all database roles automatically for each schema layer.

**DB-level aggregation roles** (one set per database):

| Role | Description |
|------|-------------|
| `NEW_ACME_DB_PRO_RO_AR` | Read-only across all schemas |
| `NEW_ACME_DB_PRO_RW_AR` | Read-write across all schemas |
| `NEW_ACME_DB_PRO_FULL_AR` | Full control across all schemas |

**Schema-level roles** (one set per schema × 4 schemas = 12 roles):

| Role pattern | Created for |
|---|---|
| `NEW_ACME_SC_<SCHEMA>_RO_AR` | SELECT on tables/views |
| `NEW_ACME_SC_<SCHEMA>_RW_AR` | SELECT + DML (inherits RO) |
| `NEW_ACME_SC_<SCHEMA>_FULL_AR` | ALL PRIVILEGES (inherits RW) |

### Database Roles Hierarchy — NEW_ACME_PRO

```mermaid
graph TD
    subgraph ACC["Account Roles"]
        FR_FULL[RL_NEW_ACME_FULL_ACCESS_FR]
        FR_COMP[RL_NEW_ACME_COMPLIANCE_FR]
        FR_ENG[RL_NEW_ACME_DATA_ENGINEER_FR]
        FR_ANA[RL_NEW_ACME_DATA_ANALYST_FR]
    end

    subgraph DB["DB-level Aggregation Roles"]
        DB_FULL[NEW_ACME_DB_PRO_FULL_AR]
        DB_RW[NEW_ACME_DB_PRO_RW_AR]
        DB_RO[NEW_ACME_DB_PRO_RO_AR]
    end

    subgraph SC["Schema-level Roles (pattern per schema: RAW · BRONZE · SILVER · GOLD)"]
        SC_FULL[NEW_ACME_SC_&lt;SCHEMA&gt;_FULL_AR
ALL PRIVILEGES on schema]
        SC_RW[NEW_ACME_SC_&lt;SCHEMA&gt;_RW_AR
SELECT + DML on tables]
        SC_RO[NEW_ACME_SC_&lt;SCHEMA&gt;_RO_AR
SELECT on tables and views]
    end

    subgraph PII["PII Access Roles (NEW_ACME_PRO)"]
        PII_ID_F[PII_CLIENTE_IDENTIFIER_FULL_AR]
        PII_ID_P[PII_CLIENTE_IDENTIFIER_PART_AR]
        PII_QI_F[PII_CLIENTE_QUASI_ID_FULL_AR]
        PII_QI_P[PII_CLIENTE_QUASI_ID_PART_AR]
        PII_SE_F[PII_CLIENTE_SENSITIVE_FULL_AR]
        PII_SE_P[PII_CLIENTE_SENSITIVE_PART_AR]
        GEO[PII_GEO_FULL_AR]
    end

    FR_ANA  --> DB_RO
    FR_COMP --> DB_RO
    FR_ENG  --> DB_RW
    FR_FULL --> DB_FULL

    DB_RO   --> SC_RO
    DB_RW   --> SC_RW
    DB_FULL --> SC_FULL

    SC_FULL --> SC_RW --> SC_RO

    FR_COMP --> PII_ID_F
    FR_COMP --> PII_QI_F
    FR_COMP --> PII_SE_F
    FR_COMP --> GEO
    FR_ENG  --> PII_ID_P
    FR_ENG  --> PII_QI_P
    FR_ENG  --> PII_SE_P
    FR_ENG  --> GEO
    FR_ANA  --> GEO
    FR_FULL --> GEO

    style ACC fill:#e8d5f5,stroke:#7b1ac9
    style DB fill:#fbe8d3,stroke:#c96f1a
    style SC fill:#d3e8f5,stroke:#1a6fc9
    style PII fill:#d3f5d8,stroke:#1ac93f
```

**PII database roles** (for masking policy decisions):

| Role | PII Access |
|------|-----------|
| `PII_CLIENTE_IDENTIFIER_FULL_AR` | Full — see NIF/NIE/Passport |
| `PII_CLIENTE_IDENTIFIER_PART_AR` | Partial — last 4 chars |
| `PII_CLIENTE_QUASI_ID_FULL_AR` | Full — see name/email/phone |
| `PII_CLIENTE_QUASI_ID_PART_AR` | Partial — first initial / masked email |
| `PII_CLIENTE_SENSITIVE_FULL_AR` | Full — see address/postal/DOB |
| `PII_CLIENTE_SENSITIVE_PART_AR` | Partial — last 3 chars / year only |
| `PII_GEO_FULL_AR` | Bypasses geographic RLS for all rows |

### PII Role → Account Role Mapping

| Account Role | DB Access | PII Masking | RLS Geo |
|---|---|---|---|
| `RL_NEW_ACME_COMPLIANCE_FR` | `NEW_ACME_DB_PRO_RO_AR` | All FULL roles | `PII_GEO_FULL_AR` ✅ |
| `RL_NEW_ACME_DATA_ENGINEER_FR` | `NEW_ACME_DB_PRO_RW_AR` | All PART roles | `PII_GEO_FULL_AR` ✅ |
| `RL_NEW_ACME_DATA_ANALYST_FR` | `NEW_ACME_DB_PRO_RO_AR` | None (full mask) | `PII_GEO_FULL_AR` ✅ |
| `RL_NEW_ACME_FULL_ACCESS_FR` | `NEW_ACME_DB_PRO_FULL_AR` | All FULL roles | `PII_GEO_FULL_AR` ✅ |

> All functional roles have `PII_GEO_FULL_AR` — the geographic RLS filter applies only to explicit geographic roles (COUNTRY_*/CITY_*) that do not have `PII_GEO_FULL_AR`.

---

## Data Pipeline — Medallion Architecture

```mermaid
flowchart TD
    subgraph SRC["NEW_ACME_PRO.RAW (Source — populated from NEW_ACME_RAW_DATA.SQL)"]
        R1[TCL01_BASICOS
Client Master]
        R2[TCL02_COMPLEM
MiFID]
        R3[TCL05_COMPLEM2
Profile]
        R4[TCLIP_RELACLI
Relationships]
        R5[T01IP_BASICOS
Contracts]
        R6[TGTCR_GESTLOG
Managers]
        R7[TGT52_SUJETO
Subjects]
        R8[TGT73_TCODIGOS
Org Codes]
        R9[T01TI_CODIGOS
Type Codes]
        R10[TCLSE_CODIGOS
Sector Codes]
    end

    subgraph BRZ["NEW_ACME_PRO.BRONZE (Incremental Tables — dbt)"]
        B1[bronze_tcl01_basicos]
        B2[bronze_tcl02_complem]
        B3[bronze_tcl05_complem2]
        B4[bronze_tclip_relacli]
        B5[bronze_t01ip_basicos]
        B6[bronze_tgtcr_gestlog]
        B7[bronze_tgt52_sujeto]
        B8[bronze_tgt73_tcodigos]
        B9[bronze_t01ti_codigos]
        B10[bronze_tclse_codigos]
    end

    subgraph SLV["NEW_ACME_PRO.SILVER (Views — dbt)"]
        S1[silver_clients]
        S2[silver_client_mifid]
        S3[silver_client_profile]
        S4[silver_client_relations]
        S5[silver_contracts]
        S6[silver_managers]
        S7[silver_subjects]
        S8[silver_ref_codes]
    end

    subgraph GLD["NEW_ACME_PRO.GOLD (Incremental Tables — dbt)"]
        G1[gold_dim_clients]
        G2[gold_dim_contracts]
        G3[gold_fact_client_contracts]
        G4[gold_mart_client_360]
    end

    R1 --> B1
    R2 --> B2
    R3 --> B3
    R4 --> B4
    R5 --> B5
    R6 --> B6
    R7 --> B7
    R8 --> B8
    R9 --> B9
    R10 --> B10

    B1 --> S1
    B2 --> S2
    B3 --> S3
    B4 --> S4
    B5 --> S5
    B6 --> S6
    B7 --> S7
    B8 --> S8
    B9 --> S8
    B10 --> S8

    S1 --> G1
    S2 --> G1
    S3 --> G1
    S6 --> G1
    S5 --> G2
    S6 --> G2
    S4 --> G3
    G1 --> G3
    G2 --> G3
    G1 --> G4
    G3 --> G4

    style SRC fill:#f5f0e8,stroke:#c9a84c
    style BRZ fill:#fbe8d3,stroke:#c96f1a
    style SLV fill:#d3e8f5,stroke:#1a6fc9
    style GLD fill:#d3f5d8,stroke:#1ac93f
```

### Source Tables (NEW_ACME_PRO.RAW)

| Table | Rows | Description |
|-------|------|-------------|
| `TCL01_BASICOS` | 20 | Client master (name, email, phone, document — PII) |
| `TCL02_COMPLEM` | 20 | Client MiFID classification |
| `TCL05_COMPLEM2` | 20 | Client profile (education, profession, civil status) |
| `TCLIP_RELACLI` | 39 | Client-contract relationship mapping |
| `TCLSE_CODIGOS` | 22 | Client sector codes |
| `T01IP_BASICOS` | 30 | Contract/account basics |
| `T01TI_CODIGOS` | 18 | Type codes reference |
| `TGT52_SUJETO` | 10 | System subjects / users (employees + clients) |
| `TGT73_TCODIGOS` | 44 | Organisational / branch center codes |
| `TGTCR_GESTLOG` | 6 | Account managers |

### Gold Layer Objects

| Object | Type | Description |
|--------|------|-------------|
| `GOLD_DIM_CLIENTS` | Table | Full client dimension (basics + MiFID + profile + manager) |
| `GOLD_DIM_CONTRACTS` | Table | Contract/product dimension |
| `GOLD_FACT_CLIENT_CONTRACTS` | Table | Fact: client ↔ contract relationships |
| `GOLD_MART_CLIENT_360` | Table | One row per client with portfolio summary aggregates |

### dbt Project

- **Project name:** `NEW_ACME_DBT`
- **Project location in Snowflake:** `NEW_ACME_UTILS.DBT.NEW_ACME_DBT`
- **Source files:** `new_acme_dbt/` (alongside this file)
- **Execution role:** `RL_NEW_ACME_FULL_ACCESS_FR` (must have PII FULL_AR roles to read unmasked RAW data)
- **Materialization:** Bronze = incremental (MERGE), Silver = view, Gold = incremental (MERGE)

```bash
# Initial deploy + full-refresh (run once per environment)
snow dbt deploy NEW_ACME_DBT \
  --source ./new_acme_dbt \
  --database NEW_ACME_UTILS --schema DBT \
  -c RICARDOSILVA_RISILVA

snow dbt execute -c RICARDOSILVA_RISILVA \
  --database NEW_ACME_UTILS --schema DBT \
  NEW_ACME_DBT run --full-refresh

# Subsequent incremental runs
snow dbt execute -c RICARDOSILVA_RISILVA \
  --database NEW_ACME_UTILS --schema DBT \
  NEW_ACME_DBT run
```

> **Important:** The dbt role must have all `PII_CLIENTE_*_FULL_AR` database roles granted to it. Without them, the masking policy fires when dbt reads RAW data, and BRONZE/SILVER/GOLD receive masked values instead of real data.

---

## Dynamic Data Masking

### Tag Design

Tags are stored in `NEW_ACME_GOVERNANCE.TAG` and propagate via `PROPAGATE = ON_DEPENDENCY_AND_DATA_MOVEMENT`.

| Tag | Values | Role |
|-----|--------|------|
| `PI_CATEGORY` | `IDENTIFIER` \| `QUASI_ID` \| `SENSITIVE` | **Masking trigger** — masking policy is attached to this tag |
| `PI_DOMAIN` | `CLIENTE` \| `CONTRATO` | Governance / discoverability only |
| `SENSITIVITY_LEVEL` | `PUBLIC` \| `CONFIDENTIAL` \| `RESTRICTED` | Governance + RLS trigger (table-level) |

> `PI_DOMAIN` is set for classification purposes but is **not** read inside the masking policy. The masking policy reads only `PI_CATEGORY` (the trigger tag). Reading other tags inside a tag-based masking policy returns NULL for propagated tags.

### How Masking Works

```mermaid
flowchart TD
    Q[Query on PII column] --> T{PI_CATEGORY tag set?}
    T -- No --> PLAIN[Plain value returned]
    T -- Yes --> POL[PII_STRING_MSK fires]
    POL --> V{val IS NULL?}
    V -- Yes --> NULL[NULL returned]
    V -- No --> CAT{PI_CATEGORY value?}
    CAT -- IDENTIFIER --> ID{IDENTIFIER_FULL_AR
in session?}
    CAT -- QUASI_ID --> QI{QUASI_ID_FULL_AR
in session?}
    CAT -- SENSITIVE --> SE{SENSITIVE_FULL_AR
in session?}
    ID -- Yes --> PLAIN2[Plain value]
    ID -- No --> PART_ID{IDENTIFIER_PART_AR
in session?}
    PART_ID -- Yes --> MASK_ID[last 4 chars visible]
    PART_ID -- No --> FULL_MASK[All masked]
    QI -- Yes --> PLAIN3[Plain value]
    QI -- No --> PART_QI{QUASI_ID_PART_AR
in session?}
    PART_QI -- Yes --> MASK_QI[Format-aware partial mask]
    PART_QI -- No --> FULL_MASK2[All masked]
    SE -- Yes --> PLAIN4[Plain value]
    SE -- No --> PART_SE{SENSITIVE_PART_AR
in session?}
    PART_SE -- Yes --> MASK_SE[last 3 chars visible]
    PART_SE -- No --> FULL_MASK3[All masked]

    style Q fill:#e8d5f5,stroke:#7b1ac9
    style POL fill:#fbe8d3,stroke:#c96f1a
    style PLAIN fill:#d3f5d8,stroke:#1ac93f
    style PLAIN2 fill:#d3f5d8,stroke:#1ac93f
    style PLAIN3 fill:#d3f5d8,stroke:#1ac93f
    style PLAIN4 fill:#d3f5d8,stroke:#1ac93f
    style FULL_MASK fill:#fbd3d3,stroke:#c91a1a
    style FULL_MASK2 fill:#fbd3d3,stroke:#c91a1a
    style FULL_MASK3 fill:#fbd3d3,stroke:#c91a1a
```

### Masking Behaviour by Role

| Column type | No PII role (DATA_ANALYST) | PART role (DATA_ENGINEER) | FULL role (COMPLIANCE) |
|---|---|---|---|
| IDENTIFIER (NUM_DOCUMENTO) | `+++++++++` | `+++++678A` (last 4) | `12345678A` |
| QUASI_ID — name | `++++++` | `A+++++` (initial) | `Antoni` |
| QUASI_ID — email | `+++++++++++++++++` | `ag++++@demo.test` | `agarcia@demo.test` |
| QUASI_ID — phone | `+++++++++` | `+++++1234` (last 4) | `+34612341234` |
| SENSITIVE — address | `+++++++++++++++` | `++++++++++++ 42` (last 3) | `Av. Meritxell 42` |
| SENSITIVE — date (DATE type) | `NULL` | `2000-01-01` (year only) | `2000-03-15` |
| `NULL` value (any category) | `NULL` | `NULL` | `NULL` |

> The masking character is `+` in this lab (instead of `*`). `REPEAT('+', LENGTH(val))` produces the same length as the original, preserving column width.

### Key Design Note — SYSTEM$GET_TAG_ON_CURRENT_COLUMN

`SYSTEM$GET_TAG_ON_CURRENT_COLUMN` inside a tag-based masking policy (one triggered via a tag, not directly assigned) **can only read the value of the trigger tag itself**. It returns NULL for any other tag on the column. This is why:

- `PI_CATEGORY` is the trigger tag → its value (`IDENTIFIER`, `QUASI_ID`, `SENSITIVE`) is readable inside the policy ✅
- `PI_DOMAIN` is a different tag → would return NULL → cannot be used as a condition ❌

This is why `PI_DOMAIN` is removed from the masking policy WHEN clauses and is used for governance only.

### Tagged Columns

Tags are applied to `NEW_ACME_PRO.RAW` source columns and propagate automatically to BRONZE, SILVER, and GOLD after each dbt run.

| Table | Column | PI_CATEGORY | PI_DOMAIN | SENSITIVITY_LEVEL |
|-------|--------|------------|-----------|-------------------|
| `TCL01_BASICOS` | `NUM_DOCUMENTO` | IDENTIFIER | CLIENTE | RESTRICTED |
| `TCL01_BASICOS` | `NOMBRE` | QUASI_ID | CLIENTE | CONFIDENTIAL |
| `TCL01_BASICOS` | `APELLIDO1` | QUASI_ID | CLIENTE | CONFIDENTIAL |
| `TCL01_BASICOS` | `APELLIDO2` | QUASI_ID | CLIENTE | CONFIDENTIAL |
| `TCL01_BASICOS` | `TELEFONO` | QUASI_ID | CLIENTE | CONFIDENTIAL |
| `TCL01_BASICOS` | `EMAIL` | QUASI_ID | CLIENTE | CONFIDENTIAL |
| `TCL01_BASICOS` | `DIRECCION` | SENSITIVE | CLIENTE | CONFIDENTIAL |
| `TCL01_BASICOS` | `CODIGO_POSTAL` | SENSITIVE | CLIENTE | CONFIDENTIAL |
| `TGT52_SUJETO` | `NUMCLIEN` | IDENTIFIER | CLIENTE | RESTRICTED |
| `TGT52_SUJETO` | `USUARIO` | QUASI_ID | CLIENTE | CONFIDENTIAL |
| `TGT52_SUJETO` | `NOMBRE` | QUASI_ID | CLIENTE | CONFIDENTIAL |
| `TGT52_SUJETO` | `APELLIDO1` | QUASI_ID | CLIENTE | CONFIDENTIAL |
| `TGT52_SUJETO` | `APELLIDO2` | QUASI_ID | CLIENTE | CONFIDENTIAL |

Additionally, `NEW_ACME_PRO.RAW.TCL01_BASICOS` has a **table-level** tag:

| Table | Tag | Value | Purpose |
|-------|-----|-------|---------|
| `TCL01_BASICOS` | `SENSITIVITY_LEVEL` | `RESTRICTED` | Triggers the geographic RLS policy on downstream tables |

---

## Row Level Security

Row access policy `RLS_GEO_POLICY` is applied to **BRONZE and GOLD** tables in the `TCL01_BASICOS` lineage on columns `(PAIS_RESIDENCIA, CIUDAD)`. RAW is intentionally excluded.

### How It Works

1. A mapping table `NEW_ACME_GOVERNANCE.DDM.RLS_GEO_ROLES` stores `(PAIS_RESIDENCIA, CIUDAD) → ROLE_NAME`.
2. `NEW_ACME_PRO.RAW.TCL01_BASICOS` is tagged at TABLE level with `SENSITIVITY_LEVEL = 'RESTRICTED'`. This propagates to BRONZE/GOLD via dbt data movement.
3. The policy evaluates three branches in order:
   - **`PII_GEO_FULL_AR` database role active** → `TRUE` (full bypass — all rows visible)
   - **Table tagged `SENSITIVITY_LEVEL = RESTRICTED`** → EXISTS check in `RLS_GEO_ROLES` using `IS_ROLE_IN_SESSION`
   - **Else** → `FALSE` (zero rows — deny by default)

```mermaid
flowchart TD
    Q[Row evaluated by policy] --> GEO{IS_DATABASE_ROLE_IN_SESSION
PII_GEO_FULL_AR?}
    GEO -- Yes --> PASS[TRUE — row visible]
    GEO -- No --> TAG{SYSTEM$GET_TAG_ON_CURRENT_TABLE
SENSITIVITY_LEVEL = RESTRICTED?}
    TAG -- No --> DENY[FALSE — row hidden]
    TAG -- Yes --> MAP{EXISTS in RLS_GEO_ROLES
where IS_ROLE_IN_SESSION
matches CIUDAD?}
    MAP -- Yes --> PASS2[TRUE — row visible]
    MAP -- No --> DENY2[FALSE — row hidden]

    style PASS fill:#d3f5d8,stroke:#1ac93f
    style PASS2 fill:#d3f5d8,stroke:#1ac93f
    style DENY fill:#fbd3d3,stroke:#c91a1a
    style DENY2 fill:#fbd3d3,stroke:#c91a1a
```

> `SYSTEM$GET_TAG_ON_CURRENT_TABLE` reads **table-level** tags reliably, even when the tag was propagated from a source table. This is different from `SYSTEM$GET_TAG_ON_CURRENT_COLUMN` which only reads the trigger tag's own value.

### Geographic Role Hierarchy

```mermaid
graph TD
    SYSADMIN([SYSADMIN])
    RISILVA([USER: RISILVA])

    AND[RL_NEW_ACME_COUNTRY_AND_FR
All Andorra clients]
    FRA[RL_NEW_ACME_COUNTRY_FRA_FR
All France clients]

    C1[RL_NEW_ACME_CITY_ANDORRA_LA_VELLA_FR]
    C2[RL_NEW_ACME_CITY_ENCAMP_FR]
    C3[RL_NEW_ACME_CITY_ESCALDES_FR]
    C4[RL_NEW_ACME_CITY_LA_MASSANA_FR]
    C5[RL_NEW_ACME_CITY_PARIS_FR]

    JUNIOR[RL_NEW_ACME_DATA_ANALYST_JUNIOR_FR]

    SYSADMIN --> AND
    SYSADMIN --> FRA
    RISILVA  --> AND
    RISILVA  --> FRA
    JUNIOR   --> AND

    AND --> C1
    AND --> C2
    AND --> C3
    AND --> C4
    FRA --> C5

    style AND fill:#d3e8fb,stroke:#1a6fc9
    style FRA fill:#d3e8fb,stroke:#1a6fc9
    style C1 fill:#e8f5d3,stroke:#5a9c1a
    style C2 fill:#e8f5d3,stroke:#5a9c1a
    style C3 fill:#e8f5d3,stroke:#5a9c1a
    style C4 fill:#e8f5d3,stroke:#5a9c1a
    style C5 fill:#e8f5d3,stroke:#5a9c1a
    style JUNIOR fill:#f5e8d3,stroke:#c96f1a
```

### Role-to-City Mapping (`NEW_ACME_GOVERNANCE.DDM.RLS_GEO_ROLES`)

| PAIS_RESIDENCIA | CIUDAD | ROLE_NAME | Access Level |
|---|---|---|---|
| AND | ANDORRA LA VELLA | `RL_NEW_ACME_CITY_ANDORRA_LA_VELLA_FR` | City |
| AND | ENCAMP | `RL_NEW_ACME_CITY_ENCAMP_FR` | City |
| AND | ESCALDES | `RL_NEW_ACME_CITY_ESCALDES_FR` | City |
| AND | LA MASSANA | `RL_NEW_ACME_CITY_LA_MASSANA_FR` | City |
| FRA | PARIS | `RL_NEW_ACME_CITY_PARIS_FR` | City |

> To add a new country or city: (1) create the account role, (2) grant city role to country role, (3) insert a row into `RLS_GEO_ROLES`. No policy DDL changes needed.

### Policy Scope

| Layer | Object | RLS Applied | Notes |
|-------|--------|-------------|-------|
| RAW | `TCL01_BASICOS` | No | Excluded by design |
| BRONZE | `BRONZE_TCL01_BASICOS` | Yes | Direct |
| SILVER | `SILVER_CLIENTS` | Yes | Inherited from BRONZE (view) |
| GOLD | `GOLD_DIM_CLIENTS` | Yes | Direct |
| GOLD | `GOLD_FACT_CLIENT_CONTRACTS` | Yes | Direct |
| GOLD | `GOLD_MART_CLIENT_360` | Yes | Direct |

### Expected RLS Behaviour

| Role active in session | Rows visible (BRONZE) |
|---|---|
| `RL_NEW_ACME_COMPLIANCE_FR` (has `PII_GEO_FULL_AR`) | All 20 rows |
| `RL_NEW_ACME_DATA_ENGINEER_FR` (has `PII_GEO_FULL_AR`) | All 20 rows |
| `RL_NEW_ACME_DATA_ANALYST_FR` (has `PII_GEO_FULL_AR`) | All 20 rows |
| `RL_NEW_ACME_COUNTRY_AND_FR` | 19 rows (4 Andorran cities) |
| `RL_NEW_ACME_CITY_ESCALDES_FR` | 4 rows (Escaldes only) |
| `RL_NEW_ACME_COUNTRY_FRA_FR` | 1 row (Paris only) |
| Geographic role without `PII_GEO_FULL_AR` + no city match | 0 rows |

---

## Aggregation Policy

An aggregation policy restricts `RL_NEW_ACME_DATA_ANALYST_JUNIOR_FR` (and by inheritance, `RL_NEW_ACME_DATA_ANALYST_FR`) to aggregated queries only on `GOLD_MART_CLIENT_360`. All other roles are unaffected.

### Role: RL_NEW_ACME_DATA_ANALYST_JUNIOR_FR

| Grant | Detail |
|-------|--------|
| Database access | Via `RL_NEW_ACME_COUNTRY_AND_FR` → `NEW_ACME_DB_PRO_RO_AR` (all schemas) |
| Geographic access | `RL_NEW_ACME_COUNTRY_AND_FR` — Andorra only (inherits all 4 city roles) |
| Warehouse | `RL_WH_NEW_ACME_LAB_U_AR` |
| Granted to | `RL_NEW_ACME_DATA_ANALYST_FR` (nested — DATA_ANALYST also restricted) |

> Because JUNIOR is nested inside DATA_ANALYST, `IS_ROLE_IN_SESSION('RL_NEW_ACME_DATA_ANALYST_JUNIOR_FR')` returns TRUE whenever DATA_ANALYST is active. Both roles are subject to the aggregation constraint. This is **by design**.

### Policy: AGGR_JUNIOR_ANALYST_POL (`NEW_ACME_GOVERNANCE.DDM`)

| Setting | Value |
|---------|-------|
| Applied to | `NEW_ACME_PRO.GOLD.GOLD_MART_CLIENT_360` |
| Entity Key | `NUMCLIEN` (distinct clients counted per group) |
| For `RL_NEW_ACME_DATA_ANALYST_JUNIOR_FR` (or DATA_ANALYST) | `AGGREGATION_CONSTRAINT(MIN_GROUP_SIZE => 3)` |
| For all other roles | `NO_AGGREGATION_CONSTRAINT()` (no restriction) |

### Behaviour

| Query type | Junior / Analyst result | Engineer / Compliance |
|---|---|---|
| `SELECT ... GROUP BY PROFESION, CIUDAD` (groups ≥ 3 clients) | ✅ Rows shown | ✅ Rows shown |
| `SELECT ... GROUP BY PROFESION, CIUDAD` (groups < 3 clients) | ⚠️ Suppressed into `NULL` row | ✅ Rows shown |
| `SELECT * FROM ... LIMIT 5` (no GROUP BY) | ❌ Error 506045 | ✅ Rows shown |

---

## Setup Order

Run `NEW_ACME.SQL` **section by section** in this order:

| # | Section | Required Role | Notes |
|---|---------|--------------|-------|
| 1 | Account roles | `USERADMIN` | |
| 2 | Warehouse | `SYSADMIN` → transfer to `RL_NEW_ACME_FULL_ACCESS_FR` | |
| 3 | Databases | `SYSADMIN` → transfer to `RL_NEW_ACME_FULL_ACCESS_FR` | |
| 4 | Account-level privileges | `ACCOUNTADMIN` + `SECURITYADMIN` | |
| 5 | NEW_ACME_UTILS schemas + stored procedure | `RL_NEW_ACME_FULL_ACCESS_FR` | |
| 6 | NEW_ACME_PRO schemas + database roles | `RL_NEW_ACME_FULL_ACCESS_FR` | |
| ★ | **Populate RAW tables** | `RL_NEW_ACME_FULL_ACCESS_FR` | **Run `NEW_ACME_RAW_DATA.SQL` before continuing** |
| 7 | NEW_ACME_GOVERNANCE tags + masking policies | `RL_NEW_ACME_FULL_ACCESS_FR` | |
| 8 | Grant database roles to account roles | `RL_NEW_ACME_FULL_ACCESS_FR` | |
| 9 | Tag PII columns in RAW (column + table level) | `RL_NEW_ACME_FULL_ACCESS_FR` | Includes table-level `SENSITIVITY_LEVEL = RESTRICTED` for RLS |
| 10 | Deploy + run dbt pipeline (`--full-refresh`) | CLI (`snow dbt`) | Tags propagate to BRONZE/SILVER/GOLD during this step |
| 11 | Verify tag propagation | `RL_NEW_ACME_FULL_ACCESS_FR` | |
| 12 | Verify masking policy | per-role | |
| 13 | RLS: geographic roles, mapping table, row access policy | `USERADMIN` + `RL_NEW_ACME_FULL_ACCESS_FR` | |
| 14 | Aggregation policy: Junior Analyst role + policy | `USERADMIN` + `RL_NEW_ACME_FULL_ACCESS_FR` | |

> **Section 9 applies the table-level `SENSITIVITY_LEVEL = 'RESTRICTED'` tag before dbt runs.** This ensures the tag propagates to BRONZE/SILVER/GOLD during the dbt `--full-refresh` CTAS. If dbt runs before this tag is applied, the RLS policy will not activate on downstream tables until the tag propagates asynchronously.

---

## Files

```
NEW_ACME.SQL                              ← Setup script (run in order)
NEW_ACME_lab.md                           ← This documentation file
NEW_ACME_RAW_DATA.SQL                     ← RAW table DDL + data (run after Section 6)
new_acme_dbt/                             ← dbt project source
  dbt_project.yml                         ← project: new_acme_dbt, role: RL_NEW_ACME_FULL_ACCESS_FR
  profiles.yml
  macros/generate_schema_name.sql
  models/
    sources.yml                           ← database: NEW_ACME_PRO
    bronze/   (10 incremental table models)
    silver/   (8 view models)
    gold/     (4 incremental table models)
```
