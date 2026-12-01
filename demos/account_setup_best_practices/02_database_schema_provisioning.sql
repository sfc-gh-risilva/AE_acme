/*=============================================================================
  02_database_schema_provisioning.sql
  SQL script version of 02_database_schema_provisioning.ipynb (same content and order).
  Run top to bottom with a user that has ACCOUNTADMIN.
=============================================================================*/


/*-----------------------------------------------------------------------------
  # 02 - Aprovisionamiento estandarizado de bases de datos y esquemas

  Este notebook crea dos procedimientos en `GOVERNANCE.UTILS`, propiedad de `SYSADMIN`:

  | Procedimiento | Qué hace |
  |---|---|
  | `CREATE_DATABASE` | Crea la base de datos (dueño `SYSADMIN`), sus **database roles** `RL_DB_RO_AR` / `RL_DB_RW_AR` y la jerarquía, más los roles DDM `RL_DB_DDM_FULL_AR` / `RL_DB_PART_AR` |
  | `CREATE_SCHEMA` | Crea un esquema **MANAGED ACCESS** (dueño `SYSADMIN`), sus database roles `RL_SC_<SCHEMA>_RO_AR` / `RL_SC_<SCHEMA>_RW_AR`, los privilegios (actuales y **futuros**) y los cuelga de los roles de la base de datos |

  > **Requisito:** haber ejecutado el notebook **01** (existe `GOVERNANCE.UTILS`).

  ## Modelo de acceso: access roles + functional roles

  | Tipo | Nombre | Dónde vive | Para qué |
  |---|---|---|---|
  | **Access role** (`_AR`) | `RL_SC_<SCHEMA>_RO_AR` | Database role dentro de la DB | Privilegios sobre los objetos de un esquema |
  | **Access role** de DB | `RL_DB_RO_AR` | Database role dentro de la DB | Agrupa todos los access roles de esquema de la DB |
  | **Functional role** | p. ej. `FR_ANALYST` | Rol de cuenta (de `USERADMIN`) | Lo que se asigna a usuarios; recibe access roles |

  ```
  SYSADMIN
    └── RL_DB_RW_AR ──────────────┐ (database role)
          ├── RL_DB_RO_AR         │
          │     └── RL_SC_<SCH>_RO_AR
          └── RL_SC_<SCH>_RW_AR ──┘
                └── RL_SC_<SCH>_RO_AR
  ```

  **Convención de nombres:** los database roles viven *dentro* de una base de datos, así que el nombre solo tiene que ser único en esa base de datos. Por eso no se repite el nombre de la DB: siempre se referencian calificados, `<DB>.RL_DB_RO_AR` o `<DB>.RL_SC_<SCHEMA>_RW_AR`.

  | Prefijo | Ámbito |
  |---|---|
  | `RL_DB_` | Toda la base de datos |
  | `RL_SC_<SCHEMA>_` | Un esquema concreto |

  **Por qué database roles:**
  - Viajan con la base de datos (clonación, replicación, data sharing).
  - No ensucian la lista de roles de la cuenta.
  - No pueden asignarse a usuarios directamente: obliga a pasar por un functional role.

  **Por qué esquemas MANAGED ACCESS:** solo el dueño del esquema (`SYSADMIN`) o `MANAGE GRANTS` decide quién accede. Quien crea una tabla no puede compartirla por su cuenta.

  **Por qué `EXECUTE AS OWNER`:** el procedimiento actúa como `SYSADMIN`, así que todo lo que crea queda en propiedad de `SYSADMIN`, sin importar quién lo invoque.
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

/*-----------------------------------------------------------------------------
  ## Paso 1 - Procedimiento `GOVERNANCE.UTILS.CREATE_DATABASE`

  **Parámetros**

  | Parámetro | Obligatorio | Descripción |
  |---|---|---|
  | `P_DATABASE_NAME` | Sí | Nombre de la base de datos |
  | `P_DATA_RETENTION_DAYS` | No | Días de Time Travel (0-90; más de 1 requiere Enterprise). Si es NULL se usa el valor de la cuenta |

  **Qué hace**
  1. Valida el nombre y la retención.
  2. Comprueba que la base de datos no exista.
  3. Crea la base de datos (dueño `SYSADMIN`) y elimina el esquema `PUBLIC` (no es managed access).
  4. Crea `RL_DB_RO_AR` y `RL_DB_RW_AR`, con `USAGE` sobre la DB.
  5. Jerarquía: `RO` → `RW` → `SYSADMIN`.
  6. Crea `RL_DB_DDM_FULL_AR` y `RL_DB_PART_AR` (laboratorio DDM): roles "marcador" sin privilegios y fuera de la jerarquía. Las políticas de masking los evalúan con `IS_DATABASE_ROLE_IN_SESSION`: FULL ve el dato sin enmascarar, PART lo ve parcialmente enmascarado.

  Si algo falla después de crear la base de datos, el procedimiento hace un **rollback** (borra la base de datos) para no dejar objetos a medias.

  **Recomendaciones de retención:** producción 7-30 días según criticidad; desarrollo/staging 1 día; tablas efímeras usar `TRANSIENT`. Más Time Travel significa más almacenamiento.
-----------------------------------------------------------------------------*/

CREATE OR REPLACE PROCEDURE GOVERNANCE.UTILS.CREATE_DATABASE(
    P_DATABASE_NAME        VARCHAR,
    P_DATA_RETENTION_DAYS  NUMBER DEFAULT NULL
)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Standard database creation with RO/RW and DDM (FULL/PART) database roles. Owner: SYSADMIN'
EXECUTE AS OWNER
AS
$$
DECLARE
    v_db       VARCHAR;
    v_ro       VARCHAR;
    v_rw       VARCHAR;
    v_ddm_full VARCHAR;
    v_ddm_part VARCHAR;
    v_count    INTEGER DEFAULT 0;
    v_stmt     VARCHAR;
    v_created  BOOLEAN DEFAULT FALSE;
    v_err      VARCHAR;
BEGIN
    -- 1. Validate input -----------------------------------------------------
    v_db := UPPER(TRIM(P_DATABASE_NAME));
    IF (v_db IS NULL OR NOT REGEXP_LIKE(v_db, '^[A-Z][A-Z0-9_]{0,200}$')) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR',
            'message', 'Invalid database name. Must start with a letter and contain only letters, numbers and _');
    END IF;
    IF (P_DATA_RETENTION_DAYS IS NOT NULL AND (P_DATA_RETENTION_DAYS < 0 OR P_DATA_RETENTION_DAYS > 90)) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'database', v_db, 'message', 'P_DATA_RETENTION_DAYS must be between 0 and 90');
    END IF;

    v_ro := 'RL_DB_RO_AR';
    v_rw := 'RL_DB_RW_AR';
    v_ddm_full := 'RL_DB_DDM_FULL_AR';
    v_ddm_part := 'RL_DB_PART_AR';

    -- 2. Check the database does not exist ---------------------------------
    v_stmt := 'SHOW DATABASES LIKE ''' || REPLACE(v_db, '_', '\\_') || '''';
    EXECUTE IMMEDIATE :v_stmt;
    SELECT COUNT(*) INTO :v_count FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" = :v_db;
    IF (v_count > 0) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'database', v_db, 'message', 'Database already exists');
    END IF;

    BEGIN
        -- 3. Create database ------------------------------------------------
        v_stmt := 'CREATE DATABASE ' || v_db;
        IF (P_DATA_RETENTION_DAYS IS NOT NULL) THEN
            v_stmt := v_stmt || ' DATA_RETENTION_TIME_IN_DAYS = ' || P_DATA_RETENTION_DAYS::INTEGER;
        END IF;
        v_stmt := v_stmt || ' COMMENT = ''Created by GOVERNANCE.UTILS.CREATE_DATABASE. Owner: SYSADMIN''';
        EXECUTE IMMEDIATE :v_stmt;
        v_created := TRUE;

        v_stmt := 'DROP SCHEMA IF EXISTS ' || v_db || '.PUBLIC';
        EXECUTE IMMEDIATE :v_stmt;

        -- 4. Database roles -------------------------------------------------
        v_stmt := 'CREATE DATABASE ROLE ' || v_db || '.' || v_ro || ' COMMENT = ''Read-only access to all schemas of ' || v_db || '''';
        EXECUTE IMMEDIATE :v_stmt;
        v_stmt := 'CREATE DATABASE ROLE ' || v_db || '.' || v_rw || ' COMMENT = ''Read-write access to all schemas of ' || v_db || '''';
        EXECUTE IMMEDIATE :v_stmt;

        v_stmt := 'GRANT USAGE ON DATABASE ' || v_db || ' TO DATABASE ROLE ' || v_db || '.' || v_ro;
        EXECUTE IMMEDIATE :v_stmt;

        -- 5. Hierarchy: RO -> RW -> SYSADMIN -------------------------------
        v_stmt := 'GRANT DATABASE ROLE ' || v_db || '.' || v_ro || ' TO DATABASE ROLE ' || v_db || '.' || v_rw;
        EXECUTE IMMEDIATE :v_stmt;
        v_stmt := 'GRANT DATABASE ROLE ' || v_db || '.' || v_rw || ' TO ROLE SYSADMIN';
        EXECUTE IMMEDIATE :v_stmt;

        -- 6. DDM marker roles (standalone: no privileges, not in the RO/RW hierarchy)
        v_stmt := 'CREATE DATABASE ROLE ' || v_db || '.' || v_ddm_full || ' COMMENT = ''DDM: full (unmasked) visibility of masked columns in ' || v_db || '''';
        EXECUTE IMMEDIATE :v_stmt;
        v_stmt := 'CREATE DATABASE ROLE ' || v_db || '.' || v_ddm_part || ' COMMENT = ''DDM: partial (partially masked) visibility of masked columns in ' || v_db || '''';
        EXECUTE IMMEDIATE :v_stmt;
    EXCEPTION
        WHEN OTHER THEN
            v_err := SQLERRM;
            IF (v_created) THEN
                v_stmt := 'DROP DATABASE IF EXISTS ' || v_db;
                EXECUTE IMMEDIATE :v_stmt;
            END IF;
            RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'database', v_db,
                'message', 'Database creation failed and was rolled back: ' || v_err,
                'failed_statement', v_stmt);
    END;

    RETURN OBJECT_CONSTRUCT(
        'status', 'SUCCESS',
        'database', v_db,
        'data_retention_days', COALESCE(P_DATA_RETENTION_DAYS::VARCHAR, 'account default'),
        'owner', 'SYSADMIN',
        'database_roles', ARRAY_CONSTRUCT(v_ro, v_rw, v_ddm_full, v_ddm_part),
        'hierarchy', v_ro || ' -> ' || v_rw || ' -> SYSADMIN',
        'next_step', 'CALL GOVERNANCE.UTILS.CREATE_SCHEMA(''' || v_db || ''', ''<SCHEMA>'')');
END;
$$;

/*-----------------------------------------------------------------------------
  ## Paso 2 - Procedimiento `GOVERNANCE.UTILS.CREATE_SCHEMA`

  **Parámetros**

  | Parámetro | Obligatorio | Descripción |
  |---|---|---|
  | `P_DATABASE_NAME` | Sí | Base de datos creada con `CREATE_DATABASE` |
  | `P_SCHEMA_NAME` | Sí | Nombre del esquema |

  **Validaciones previas:** la base de datos existe, tiene sus roles `RL_DB_RO_AR` / `RL_DB_RW_AR` (es decir, se creó con el estándar) y el esquema no existe.

  **Privilegios del rol `RL_SC_<SCHEMA>_RO_AR` (lectura)**

  | Privilegio | Objetos | Actuales | Futuros |
  |---|---|---|---|
  | `USAGE` | Esquema | Sí | - |
  | `SELECT` | Tablas, vistas | Sí | Sí |
  | `SELECT` | Vistas materializadas, dynamic tables, external tables | Sí | Sí |
  | `SELECT` | Streams | - | Sí |
  | `USAGE` | Funciones (UDF) | - | Sí |

  **Privilegios del rol `RL_SC_<SCHEMA>_RW_AR` (escritura)** - hereda todo lo de RO y además:

  | Privilegio | Objetos |
  |---|---|
  | `INSERT, UPDATE, DELETE, TRUNCATE` | Tablas actuales y futuras |
  | `CREATE TABLE, VIEW, MATERIALIZED VIEW, DYNAMIC TABLE, STAGE, FILE FORMAT, SEQUENCE, FUNCTION, PROCEDURE, STREAM, TASK, PIPE` | Esquema |
  | `USAGE` + `READ, WRITE` | Stages futuros |
  | `USAGE` | File formats, sequences y procedimientos futuros |
  | `OPERATE, MONITOR` | Tasks futuras |

  **Notas importantes**
  - Los **future grants a nivel esquema tienen prioridad** sobre los de nivel base de datos. Por eso se definen siempre a nivel esquema.
  - En un esquema managed access, el dueño de una tabla nueva es el rol que la crea, pero **los grants solo los gestiona `SYSADMIN`**; los future grants garantizan que RO/RW tengan acceso automáticamente.
  - Para ejecutar tasks, el rol funcional también necesita `EXECUTE TASK` a nivel cuenta (lo otorga `ACCOUNTADMIN`).
  - `OWNERSHIP` nunca se da a los access roles.

  **Jerarquía creada**
  - `RL_SC_<SCHEMA>_RO_AR` → `RL_SC_<SCHEMA>_RW_AR`
  - `RL_SC_<SCHEMA>_RO_AR` → `RL_DB_RO_AR`
  - `RL_SC_<SCHEMA>_RW_AR` → `RL_DB_RW_AR`

  Si algo falla, el procedimiento borra el esquema y sus database roles para no dejarlos a medias.
-----------------------------------------------------------------------------*/

CREATE OR REPLACE PROCEDURE GOVERNANCE.UTILS.CREATE_SCHEMA(
    P_DATABASE_NAME  VARCHAR,
    P_SCHEMA_NAME    VARCHAR
)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Standard managed-access schema creation with RO/RW database roles. Owner: SYSADMIN'
EXECUTE AS OWNER
AS
$$
DECLARE
    v_db       VARCHAR;
    v_sch      VARCHAR;
    v_fq       VARCHAR;
    v_db_ro    VARCHAR;
    v_db_rw    VARCHAR;
    v_ro       VARCHAR;
    v_rw       VARCHAR;
    v_count    INTEGER DEFAULT 0;
    v_stmt     VARCHAR;
    v_created  BOOLEAN DEFAULT FALSE;
    v_grants   ARRAY;
    v_err      VARCHAR;
    v_failed   VARCHAR;
BEGIN
    -- 1. Validate input -----------------------------------------------------
    v_db  := UPPER(TRIM(P_DATABASE_NAME));
    v_sch := UPPER(TRIM(P_SCHEMA_NAME));
    IF (v_db IS NULL OR NOT REGEXP_LIKE(v_db, '^[A-Z][A-Z0-9_]{0,200}$')) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'message', 'Invalid database name');
    END IF;
    IF (v_sch IS NULL OR NOT REGEXP_LIKE(v_sch, '^[A-Z][A-Z0-9_]{0,200}$')) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR',
            'message', 'Invalid schema name. Must start with a letter and contain only letters, numbers and _');
    END IF;
    IF (v_sch IN ('PUBLIC', 'INFORMATION_SCHEMA')) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'message', 'Schema name ' || v_sch || ' is reserved');
    END IF;

    v_fq    := v_db || '.' || v_sch;
    v_db_ro := v_db || '.RL_DB_RO_AR';
    v_db_rw := v_db || '.RL_DB_RW_AR';
    v_ro    := v_db || '.RL_SC_' || v_sch || '_RO_AR';
    v_rw    := v_db || '.RL_SC_' || v_sch || '_RW_AR';

    -- 2. Pre-checks ---------------------------------------------------------
    v_stmt := 'SHOW DATABASES LIKE ''' || REPLACE(v_db, '_', '\\_') || '''';
    EXECUTE IMMEDIATE :v_stmt;
    SELECT COUNT(*) INTO :v_count FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" = :v_db;
    IF (v_count = 0) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'database', v_db,
            'message', 'Database does not exist or is not accessible by SYSADMIN. Create it with GOVERNANCE.UTILS.CREATE_DATABASE');
    END IF;

    v_stmt := 'SHOW DATABASE ROLES IN DATABASE ' || v_db;
    EXECUTE IMMEDIATE :v_stmt;
    SELECT COUNT(*) INTO :v_count FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
        WHERE "name" IN ('RL_DB_RO_AR', 'RL_DB_RW_AR');
    IF (v_count < 2) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'database', v_db,
            'message', 'Database roles RL_DB_RO_AR / RL_DB_RW_AR not found in ' || v_db || '. Was the database created with GOVERNANCE.UTILS.CREATE_DATABASE?');
    END IF;

    v_stmt := 'SHOW SCHEMAS LIKE ''' || REPLACE(v_sch, '_', '\\_') || ''' IN DATABASE ' || v_db;
    EXECUTE IMMEDIATE :v_stmt;
    SELECT COUNT(*) INTO :v_count FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" = :v_sch;
    IF (v_count > 0) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'schema', v_fq, 'message', 'Schema already exists');
    END IF;

    BEGIN
        -- 3. Schema + database roles ---------------------------------------
        v_stmt := 'CREATE SCHEMA ' || v_fq || ' WITH MANAGED ACCESS COMMENT = ''Created by GOVERNANCE.UTILS.CREATE_SCHEMA. Owner: SYSADMIN''';
        EXECUTE IMMEDIATE :v_stmt;
        v_created := TRUE;

        v_stmt := 'CREATE DATABASE ROLE ' || v_ro || ' COMMENT = ''Read-only access to schema ' || v_fq || '''';
        EXECUTE IMMEDIATE :v_stmt;
        v_stmt := 'CREATE DATABASE ROLE ' || v_rw || ' COMMENT = ''Read-write access to schema ' || v_fq || '''';
        EXECUTE IMMEDIATE :v_stmt;

        -- 4. RO privileges (placeholder #S = schema, #R = role) ------------
        v_grants := ARRAY_CONSTRUCT(
            'GRANT USAGE ON DATABASE ' || v_db || ' TO DATABASE ROLE #R',
            'GRANT USAGE ON SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON ALL TABLES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON FUTURE TABLES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON ALL VIEWS IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON FUTURE VIEWS IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON ALL MATERIALIZED VIEWS IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON FUTURE MATERIALIZED VIEWS IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON ALL DYNAMIC TABLES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON FUTURE DYNAMIC TABLES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON ALL EXTERNAL TABLES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON FUTURE EXTERNAL TABLES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT SELECT ON FUTURE STREAMS IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT USAGE ON FUTURE FUNCTIONS IN SCHEMA #S TO DATABASE ROLE #R'
        );
        FOR v_i IN 0 TO ARRAY_SIZE(v_grants) - 1 DO
            v_stmt := REPLACE(REPLACE(GET(v_grants, v_i)::VARCHAR, '#S', v_fq), '#R', v_ro);
            EXECUTE IMMEDIATE :v_stmt;
        END FOR;

        -- 5. RW privileges (RO is inherited) -------------------------------
        v_grants := ARRAY_CONSTRUCT(
            'GRANT INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT INSERT, UPDATE, DELETE, TRUNCATE ON FUTURE TABLES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT CREATE TABLE, CREATE VIEW, CREATE MATERIALIZED VIEW, CREATE DYNAMIC TABLE, CREATE STAGE, CREATE FILE FORMAT, CREATE SEQUENCE, CREATE FUNCTION, CREATE PROCEDURE, CREATE STREAM, CREATE TASK, CREATE PIPE ON SCHEMA #S TO DATABASE ROLE #R',
            'GRANT USAGE, READ, WRITE ON FUTURE STAGES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT USAGE ON FUTURE FILE FORMATS IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT USAGE ON FUTURE SEQUENCES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT USAGE ON FUTURE PROCEDURES IN SCHEMA #S TO DATABASE ROLE #R',
            'GRANT OPERATE, MONITOR ON FUTURE TASKS IN SCHEMA #S TO DATABASE ROLE #R'
        );
        FOR v_i IN 0 TO ARRAY_SIZE(v_grants) - 1 DO
            v_stmt := REPLACE(REPLACE(GET(v_grants, v_i)::VARCHAR, '#S', v_fq), '#R', v_rw);
            EXECUTE IMMEDIATE :v_stmt;
        END FOR;

        -- 6. Hierarchy ------------------------------------------------------
        v_stmt := 'GRANT DATABASE ROLE ' || v_ro || ' TO DATABASE ROLE ' || v_rw;
        EXECUTE IMMEDIATE :v_stmt;
        v_stmt := 'GRANT DATABASE ROLE ' || v_ro || ' TO DATABASE ROLE ' || v_db_ro;
        EXECUTE IMMEDIATE :v_stmt;
        v_stmt := 'GRANT DATABASE ROLE ' || v_rw || ' TO DATABASE ROLE ' || v_db_rw;
        EXECUTE IMMEDIATE :v_stmt;
    EXCEPTION
        WHEN OTHER THEN
            v_err := SQLERRM;
            v_failed := v_stmt;
            IF (v_created) THEN
                v_stmt := 'DROP DATABASE ROLE IF EXISTS ' || v_rw;
                EXECUTE IMMEDIATE :v_stmt;
                v_stmt := 'DROP DATABASE ROLE IF EXISTS ' || v_ro;
                EXECUTE IMMEDIATE :v_stmt;
                v_stmt := 'DROP SCHEMA IF EXISTS ' || v_fq;
                EXECUTE IMMEDIATE :v_stmt;
            END IF;
            RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'schema', v_fq,
                'message', 'Schema creation failed and was rolled back: ' || v_err,
                'failed_statement', v_failed);
    END;

    RETURN OBJECT_CONSTRUCT(
        'status', 'SUCCESS',
        'schema', v_fq,
        'managed_access', TRUE,
        'owner', 'SYSADMIN',
        'database_roles', ARRAY_CONSTRUCT(v_ro, v_rw),
        'hierarchy', ARRAY_CONSTRUCT(
            v_ro || ' -> ' || v_rw,
            v_ro || ' -> ' || v_db_ro,
            v_rw || ' -> ' || v_db_rw));
END;
$$;

/*-----------------------------------------------------------------------------
  ## Paso 3 - Quién puede usar los procedimientos

  Los procedimientos son de `SYSADMIN`. Para delegar el aprovisionamiento (por ejemplo a un rol `FR_PLATFORM_ENGINEER`) basta con darle `USAGE` sobre la base de datos, el esquema y el procedimiento; **no** necesita `CREATE DATABASE`.

  ```sql
  GRANT USAGE ON DATABASE GOVERNANCE TO ROLE FR_PLATFORM_ENGINEER;
  GRANT USAGE ON SCHEMA GOVERNANCE.UTILS TO ROLE FR_PLATFORM_ENGINEER;
  GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.CREATE_DATABASE(VARCHAR, NUMBER) TO ROLE FR_PLATFORM_ENGINEER;
  GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.CREATE_SCHEMA(VARCHAR, VARCHAR) TO ROLE FR_PLATFORM_ENGINEER;
  ```
-----------------------------------------------------------------------------*/

/*-----------------------------------------------------------------------------
  ## Paso 4 - Ejemplo de uso

  Crea `DEMO_DB` con 7 días de Time Travel y dos esquemas.
-----------------------------------------------------------------------------*/

CALL GOVERNANCE.UTILS.CREATE_DATABASE('ACME_DB', 1);
SHOW DATABASE ROLES IN DATABASE ACME_DB;
CALL GOVERNANCE.UTILS.CREATE_SCHEMA('ACME_DB', 'RAW');
CALL GOVERNANCE.UTILS.CREATE_SCHEMA('ACME_DB', 'BRONZE');
CALL GOVERNANCE.UTILS.CREATE_SCHEMA('ACME_DB', 'SILVER');
CALL GOVERNANCE.UTILS.CREATE_SCHEMA('ACME_DB', 'GOLD');

SHOW GRANTS TO DATABASE ROLE ACME_DB.RL_SC_RAW_RO_AR;
/*-----------------------------------------------------------------------------
  ## Paso 5 - Verificación
-----------------------------------------------------------------------------*/

SHOW DATABASE ROLES IN DATABASE ACME_DB;

SHOW SCHEMAS IN DATABASE ACME_DB;

SHOW GRANTS TO DATABASE ROLE ACME_DB.RL_SC_RAW_RO_AR;

SHOW GRANTS TO DATABASE ROLE ACME_DB.RL_SC_RAW_RW_AR;

SHOW FUTURE GRANTS IN SCHEMA ACME_DB.RAW;

/*-----------------------------------------------------------------------------
  ## Siguiente paso: conectar con roles funcionales

  Los database roles no se asignan a usuarios. Se otorgan a un **functional role** (rol de cuenta creado por `USERADMIN`), que a su vez se asigna a usuarios y se cuelga de `SYSADMIN`:

  ```sql
  USE ROLE USERADMIN;
  CREATE ROLE IF NOT EXISTS FR_ANALYST;
  GRANT ROLE FR_ANALYST TO ROLE SYSADMIN;

  USE ROLE SYSADMIN;
  GRANT DATABASE ROLE DEMO_DB.RL_SC_ANALYTICS_RO_AR TO ROLE FR_ANALYST;   -- un esquema
  -- GRANT DATABASE ROLE DEMO_DB.RL_DB_RO_AR TO ROLE FR_ANALYST;          -- toda la base de datos
  GRANT USAGE ON WAREHOUSE WH_ANALYTICS TO ROLE FR_ANALYST;
  ```

  Luego: `CALL GOVERNANCE.UTILS.CREATE_USER_PERSONA('JDOE', 'john.doe@acme.com', 'FR_ANALYST', 'WH_ANALYTICS');`

  ## Limpieza del ejemplo (opcional)

  ```sql
  DROP DATABASE IF EXISTS DEMO_DB;   -- también elimina sus database roles
  ```
-----------------------------------------------------------------------------*/
