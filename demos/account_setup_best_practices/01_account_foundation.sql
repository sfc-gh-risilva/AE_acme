/*=============================================================================
  01_account_foundation.sql
  SQL script version of 01_account_foundation.ipynb (same content and order).
  Run top to bottom with a user that has ACCOUNTADMIN.
=============================================================================*/


/*-----------------------------------------------------------------------------
  # 01 - Fundamentos de la cuenta Snowflake (Governance baseline)

  Este notebook prepara una cuenta Snowflake nueva siguiendo buenas prácticas de seguridad y gobierno. Crea la base técnica que usarán todos los demás procesos:

  | Paso | Objeto | Propósito |
  |---|---|---|
  | 1 | `GOVERNANCE` + `GOVERNANCE.UTILS` | Procedimientos almacenados y funciones estándar de la plataforma |
  | 2 | `GOVERNANCE.RULES` | Network rules (listas de IPs) y ejemplo de network policy |
  | 3 | `GOVERNANCE.POLICIES` + password policy | Política de contraseñas para usuarios sin SSO |
  | 4 | `GOVERNANCE.UTILS.CREATE_USER_PERSONA` | Alta estandarizada de usuarios humanos |

  El aprovisionamiento de bases de datos y esquemas (`CREATE_DATABASE`, `CREATE_SCHEMA`) está en el notebook **02**.

  ## Modelo de roles de sistema (recordatorio)

  | Rol | Responsabilidad en este diseño |
  |---|---|
  | `ACCOUNTADMIN` | Controles de cuenta: network policies y password policy. Pocos usuarios, con MFA; no usarlo en el día a día. |
  | `SECURITYADMIN` | Gestión global de grants. No recibe privilegios adicionales en este diseño. |
  | `USERADMIN` | Crea y es propietario de usuarios y roles de cuenta. |
  | `SYSADMIN` | Propietario de bases de datos, esquemas, warehouses y procedimientos de plataforma. |

  **Buenas prácticas generales**
  - Todo rol custom debe terminar en la jerarquía de `SYSADMIN` para que nada quede "huérfano".
  - Usar esquemas **MANAGED ACCESS**: solo el propietario del esquema (o `MANAGE GRANTS`) puede otorgar privilegios, así se evita que los creadores de objetos repartan accesos por su cuenta.
  - No otorgar privilegios adicionales a los roles de sistema: cada uno usa solo los que trae por defecto.
  - Separar código (`UTILS`), reglas de red (`RULES`) y políticas (`POLICIES`) en esquemas distintos para delegar permisos con precisión.

  > **Requisito:** ejecutar con un usuario que tenga `ACCOUNTADMIN` (y por herencia `SECURITYADMIN`, `USERADMIN`, `SYSADMIN`). Cada celda cambia explícitamente al rol correcto con `USE ROLE`.
-----------------------------------------------------------------------------*/

/*-----------------------------------------------------------------------------
  ## Paso 1 - Base de datos `GOVERNANCE` y esquema `UTILS`

  `GOVERNANCE` es la base de datos de **plataforma**: no guarda datos de negocio, solo objetos de administración. Se crea con `SYSADMIN` para que sea su propietario.

  `UTILS` se crea con `WITH MANAGED ACCESS` y guardará los procedimientos almacenados y las funciones globales (por ejemplo `CREATE_USER_PERSONA`, `CREATE_DATABASE`, `CREATE_SCHEMA`).
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

CREATE DATABASE IF NOT EXISTS GOVERNANCE
    DATA_RETENTION_TIME_IN_DAYS = 7
    COMMENT = 'Platform governance: standard procedures, functions, network rules and policies. Owner: SYSADMIN';

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.UTILS
    WITH MANAGED ACCESS
    COMMENT = 'Standard stored procedures and global functions. Managed access. Owner: SYSADMIN';

/*-----------------------------------------------------------------------------
  ### Eliminar el esquema `PUBLIC`

  Cada base de datos nueva trae un esquema `PUBLIC` que **no** es managed access. Lo eliminamos para que nadie cree objetos fuera del modelo controlado.
-----------------------------------------------------------------------------*/

DROP SCHEMA IF EXISTS GOVERNANCE.PUBLIC;

/*-----------------------------------------------------------------------------
  ## Paso 2 - Esquema `GOVERNANCE.RULES` para network rules

  Un **network rule** es un objeto de esquema que agrupa IPs o CIDRs. Una **network policy** es un objeto de cuenta que referencia uno o más network rules para permitir o bloquear tráfico.

  Buenas prácticas:
  - Gestionar las IPs con network rules, no con `ALLOWED_IP_LIST` directamente en la policy: son reutilizables y auditables.
  - Usar **políticas híbridas**: reglas propias (VPN corporativa, oficinas) + reglas gestionadas por Snowflake en `SNOWFLAKE.NETWORK_SECURITY` para SaaS (dbt, Tableau, Power BI, etc.), que Snowflake actualiza automáticamente.
  - **Evaluar antes de activar** con `SNOWFLAKE.NETWORK_SECURITY.EVALUATE_CANDIDATE_NETWORK_POLICY` para no bloquear a nadie, incluido el propio administrador.
-----------------------------------------------------------------------------*/

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.RULES
    WITH MANAGED ACCESS
    COMMENT = 'Network rules (IP allow/block lists). Managed access. Owner: SYSADMIN';

/*-----------------------------------------------------------------------------
  ### Quién crea las políticas

  Las network policies y password policies son controles de seguridad **a nivel cuenta**. En este diseño las crea y aplica `ACCOUNTADMIN` directamente, **sin otorgar privilegios adicionales a otros roles de sistema** (`SECURITYADMIN`, `SYSADMIN`).

  `ACCOUNTADMIN` hereda `SYSADMIN`, así que ya tiene acceso a `GOVERNANCE.RULES` y `GOVERNANCE.POLICIES` sin grants extra.
-----------------------------------------------------------------------------*/

USE ROLE ACCOUNTADMIN;

/*-----------------------------------------------------------------------------
  ### 2.1 Network rule y network policy para usuarios `ACCOUNTADMIN` (acceso desde cualquier IP)

  **Qué es:** una policy que permite el acceso desde cualquier IP (`0.0.0.0/0`), aplicada **a nivel usuario** a los administradores con `ACCOUNTADMIN`.

  **Por qué:** una network policy a nivel usuario **tiene prioridad** sobre la de nivel cuenta. Así los administradores no se quedan bloqueados si la policy de cuenta tiene un error o la IP de la VPN cambia. Es la cuenta "break-glass" para corregir la policy de cuenta.

  **Importante:**
  - Las network policies se aplican a **usuarios** (o a la cuenta), no a roles. Hay que aplicarla a cada usuario con `ACCOUNTADMIN`, y también a los que reciban el rol en el futuro.
  - Como no hay restricción de IP, estos usuarios **deben** tener MFA activo (o SSO con MFA) y ser pocos (recomendado: 2 o 3 personas con nombre propio).
  - Revisar periódicamente quién tiene `ACCOUNTADMIN` (`SHOW GRANTS OF ROLE ACCOUNTADMIN`).
-----------------------------------------------------------------------------*/

CREATE NETWORK RULE IF NOT EXISTS GOVERNANCE.RULES.NR_ACCOUNTADMIN_ANY_INGRESS
    TYPE = IPV4
    MODE = INGRESS
    VALUE_LIST = ('0.0.0.0/0')
    COMMENT = 'Allow any IPv4 - only for ACCOUNTADMIN break-glass users (MFA required)';

CREATE NETWORK POLICY IF NOT EXISTS NP_ACCOUNTADMIN_ANYWHERE
    ALLOWED_NETWORK_RULE_LIST = ('GOVERNANCE.RULES.NR_ACCOUNTADMIN_ANY_INGRESS')
    COMMENT = 'User-level policy for ACCOUNTADMIN users: access from anywhere. Overrides the account policy';

/*-----------------------------------------------------------------------------
  #### Usuarios con `ACCOUNTADMIN`

  Revisar la lista antes de aplicar la policy.
-----------------------------------------------------------------------------*/

SHOW GRANTS OF ROLE ACCOUNTADMIN;

/*-----------------------------------------------------------------------------
  #### Aplicar la policy a todos los usuarios con `ACCOUNTADMIN` directo

  El bloque recorre los usuarios que tienen `ACCOUNTADMIN` otorgado directamente y les aplica `NP_ACCOUNTADMIN_ANYWHERE`. Volver a ejecutarlo cada vez que se otorgue `ACCOUNTADMIN` a alguien nuevo.
-----------------------------------------------------------------------------*/

EXECUTE IMMEDIATE $$
DECLARE
    v_stmt  VARCHAR;
    v_users ARRAY DEFAULT ARRAY_CONSTRUCT();
    c_users CURSOR FOR
        SELECT "grantee_name" AS user_name
        FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
        WHERE "granted_to" = 'USER';
BEGIN
    SHOW GRANTS OF ROLE ACCOUNTADMIN;
    FOR r IN c_users DO
        v_stmt := 'ALTER USER "' || r.user_name || '" SET NETWORK_POLICY = NP_ACCOUNTADMIN_ANYWHERE';
        EXECUTE IMMEDIATE :v_stmt;
        v_users := ARRAY_APPEND(v_users, r.user_name);
    END FOR;
    RETURN OBJECT_CONSTRUCT('network_policy', 'NP_ACCOUNTADMIN_ANYWHERE', 'users', v_users);
END;
$$;

/*-----------------------------------------------------------------------------
  ### 2.2 Network rule y network policy de cuenta (ejemplo)

  Reemplazar las IPs de ejemplo (rangos de documentación RFC 5737) por las IPs públicas reales de la VPN y las oficinas del cliente.
-----------------------------------------------------------------------------*/

CREATE NETWORK RULE IF NOT EXISTS GOVERNANCE.RULES.NR_CORPORATE_INGRESS
    TYPE = IPV4
    MODE = INGRESS
    VALUE_LIST = ('203.0.113.0/24', '198.51.100.10/32')
    COMMENT = 'Corporate VPN and office public IPs - REPLACE example values';

/*-----------------------------------------------------------------------------
  #### Reglas SaaS gestionadas por Snowflake

  Esta consulta lista las reglas disponibles en `SNOWFLAKE.NETWORK_SECURITY`. Elegir las de las herramientas que use el cliente y añadirlas a la policy.
-----------------------------------------------------------------------------*/

SHOW NETWORK RULES IN SCHEMA SNOWFLAKE.NETWORK_SECURITY;

/*-----------------------------------------------------------------------------
  #### Network policy de cuenta (creada, NO aplicada)

  La policy se **crea** pero no se activa. Activarla sin evaluar puede bloquear el acceso a la cuenta.
-----------------------------------------------------------------------------*/

CREATE NETWORK POLICY IF NOT EXISTS NP_ACCOUNT_DEFAULT
    ALLOWED_NETWORK_RULE_LIST = ('GOVERNANCE.RULES.NR_CORPORATE_INGRESS')
    -- Add Snowflake-managed SaaS rules as needed, e.g.:
    -- 'SNOWFLAKE.NETWORK_SECURITY.<SAAS_RULE_NAME>'
    COMMENT = 'Account-level hybrid network policy (custom rules + Snowflake SaaS rules)';

/*-----------------------------------------------------------------------------
  #### Evaluar y activar (manual)

  1. Confirmar que los usuarios `ACCOUNTADMIN` ya tienen `NP_ACCOUNTADMIN_ANYWHERE` (paso 2.1).
  2. Evaluar contra los últimos 30 días de accesos reales:

  ```sql
  CALL SNOWFLAKE.NETWORK_SECURITY.EVALUATE_CANDIDATE_NETWORK_POLICY('NP_ACCOUNT_DEFAULT', NULL, 30);
  ```

  3. Si no hay accesos legítimos bloqueados, activarla a nivel cuenta:

  ```sql
  ALTER ACCOUNT SET NETWORK_POLICY = NP_ACCOUNT_DEFAULT;
  ```

  Para usuarios de servicio (ETL, BI) se recomienda una policy **a nivel usuario** con solo las IPs de esa herramienta: `ALTER USER <svc_user> SET NETWORK_POLICY = <policy>;`
-----------------------------------------------------------------------------*/

/*-----------------------------------------------------------------------------
  ## Paso 3 - Autenticación de usuarios: primero SSO, luego password policy

  ### 3.1 Buena práctica: SSO con el proveedor de identidad corporativo

  Para los **usuarios persona** (humanos), la buena práctica es **no usar contraseñas de Snowflake**. El login se hace por **SSO (SAML 2.0)** con el proveedor de identidad (IdP) de la empresa:

  | IdP | Integración |
  |---|---|
  | Microsoft Entra ID (Azure AD) | `SECURITY INTEGRATION` tipo `SAML2` + aprovisionamiento SCIM |
  | Okta | `SECURITY INTEGRATION` tipo `SAML2` + SCIM (Okta tiene app de Snowflake en su catálogo) |
  | Otros (Ping, ADFS, Google, custom SAML 2.0) | `SECURITY INTEGRATION` tipo `SAML2`; SCIM si el IdP lo soporta |

  **Por qué es la buena práctica para usuarios persona:**
  - **Una sola identidad:** el usuario entra con su cuenta corporativa; no hay otra contraseña que recordar, rotar o que se pueda filtrar.
  - **MFA y acceso condicional centralizados:** el IdP aplica MFA, dispositivo gestionado, ubicación, riesgo de login, etc., igual que en el resto de aplicaciones.
  - **Alta y baja automáticas (SCIM):** cuando una persona entra o sale de la empresa, el IdP crea o **desactiva** el usuario en Snowflake al momento. Sin SCIM, las bajas dependen de un proceso manual y quedan usuarios huérfanos activos.
  - **Roles desde grupos:** con SCIM, los grupos del IdP se crean como roles en Snowflake (relación 1:1) y su membresía se sincroniza automáticamente: quién pertenece a cada rol se gestiona en el IdP. Los privilegios de esos roles (por ejemplo, otorgarles los access roles `RL_..._AR` y colgarlos de `SYSADMIN`) se siguen gestionando en Snowflake. Los usuarios y roles importados quedan en propiedad del rol de aprovisionamiento SCIM (p. ej. `OKTA_PROVISIONER` / `AAD_PROVISIONER`), que debe seguir siendo su dueño para que la sincronización funcione.
  - **Auditoría y cumplimiento:** un solo punto de control para auditorías (SOX, ISO 27001, GDPR).

  **Recomendaciones complementarias:**
  - Una vez configurado SSO, crear usuarios **sin contraseña** (en `CREATE_USER_PERSONA`, no pasar `P_PASSWORD`).
  - Mantener 1 o 2 usuarios `ACCOUNTADMIN` "break-glass" con contraseña fuerte + MFA, por si el IdP falla.
  - Usuarios de servicio (ETL, BI, aplicaciones): `TYPE = SERVICE` con **key-pair** u **OAuth**, nunca contraseña.
  - Usar **authentication policies** para restringir los métodos de login por tipo de usuario (por ejemplo, solo SAML para personas).

  Guía: [Federated authentication & SSO](https://docs.snowflake.com/en/user-guide/admin-security-fed-auth-overview) y [SCIM](https://docs.snowflake.com/en/user-guide/scim-intro).

  ### 3.2 Password policy para usuarios que todavía usan contraseña

  Mientras no haya SSO (o para los break-glass), la **password policy** define la fortaleza de las contraseñas. Solo afecta a quien entra con contraseña; los usuarios SSO no se ven afectados, así que puede aplicarse a nivel cuenta sin impacto en ellos. Se guarda en `GOVERNANCE.POLICIES` y la crea y aplica `ACCOUNTADMIN`.

  | Parámetro | Valor | Qué controla | Por qué este valor |
  |---|---|---|---|
  | `PASSWORD_MIN_LENGTH` | 14 | Número mínimo de caracteres (8-256) | La longitud es lo que más dificulta los ataques de fuerza bruta. 14 sigue las recomendaciones actuales (NIST / CIS) |
  | `PASSWORD_MAX_LENGTH` | 256 | Número máximo de caracteres | Permite frases de contraseña y contraseñas generadas por gestores de contraseñas |
  | `PASSWORD_MIN_UPPER_CASE_CHARS` | 1 | Mínimo de letras mayúsculas | Complejidad mínima; evita contraseñas solo en minúsculas |
  | `PASSWORD_MIN_LOWER_CASE_CHARS` | 1 | Mínimo de letras minúsculas | Complejidad mínima |
  | `PASSWORD_MIN_NUMERIC_CHARS` | 1 | Mínimo de dígitos | Complejidad mínima |
  | `PASSWORD_MIN_SPECIAL_CHARS` | 1 | Mínimo de caracteres especiales | Complejidad mínima; amplía el espacio de búsqueda |
  | `PASSWORD_MIN_AGE_DAYS` | 1 | Días que deben pasar antes de poder cambiar la contraseña otra vez | Evita cambiarla varias veces seguidas para volver a la contraseña anterior y saltarse el historial |
  | `PASSWORD_MAX_AGE_DAYS` | 90 | Días hasta que la contraseña caduca y hay que cambiarla (0 = nunca) | Limita el tiempo de uso de una contraseña comprometida. Exigido por muchas normativas (PCI DSS) |
  | `PASSWORD_MAX_RETRIES` | 5 | Intentos fallidos antes de bloquear el usuario | Frena ataques de fuerza bruta sin bloquear por un error de tecleo |
  | `PASSWORD_LOCKOUT_TIME_MINS` | 30 | Minutos que el usuario queda bloqueado tras superar los intentos | Hace inviable probar contraseñas de forma masiva |
  | `PASSWORD_HISTORY` | 12 | Número de contraseñas anteriores que no se pueden reutilizar (0-24) | Evita alternar entre las mismas contraseñas |

  Ajustar los valores a la política corporativa del cliente (ISO 27001, PCI DSS, etc.).

  **Recordatorio:** la contraseña sola no basta. Los usuarios persona con contraseña deben tener **MFA** activado.
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.POLICIES
    WITH MANAGED ACCESS
    COMMENT = 'Security policies (password, authentication, session, masking...). Managed access. Owner: SYSADMIN';

USE ROLE ACCOUNTADMIN;

CREATE PASSWORD POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PP_ACCOUNT_DEFAULT
    PASSWORD_MIN_LENGTH = 14
    PASSWORD_MAX_LENGTH = 256
    PASSWORD_MIN_UPPER_CASE_CHARS = 1
    PASSWORD_MIN_LOWER_CASE_CHARS = 1
    PASSWORD_MIN_NUMERIC_CHARS = 1
    PASSWORD_MIN_SPECIAL_CHARS = 1
    PASSWORD_MIN_AGE_DAYS = 1
    PASSWORD_MAX_AGE_DAYS = 90
    PASSWORD_MAX_RETRIES = 5
    PASSWORD_LOCKOUT_TIME_MINS = 30
    PASSWORD_HISTORY = 12
    COMMENT = 'Account default password policy for users without SSO';

/*-----------------------------------------------------------------------------
  ### Aplicar a nivel cuenta

  Solo puede haber una password policy por cuenta. Si ya hay otra, primero `ALTER ACCOUNT UNSET PASSWORD POLICY;`. Las contraseñas existentes se validan contra la policy en el siguiente cambio de contraseña.
-----------------------------------------------------------------------------*/

ALTER ACCOUNT SET PASSWORD POLICY GOVERNANCE.POLICIES.PP_ACCOUNT_DEFAULT;

/*-----------------------------------------------------------------------------
  ## Paso 4 - Procedimiento `GOVERNANCE.UTILS.CREATE_USER_PERSONA`

  Estandariza el alta de **usuarios humanos** (`TYPE = PERSON`).

  **Por qué el dueño es `USERADMIN`:** el procedimiento se ejecuta con los derechos de su propietario (`EXECUTE AS OWNER`). Si su dueño es `USERADMIN`:
  - Puede crear usuarios sin dar privilegios extra a `SYSADMIN` (mínimo privilegio).
  - Los usuarios creados quedan automáticamente en propiedad de `USERADMIN`.
  - Quien lo llame solo necesita `USAGE` sobre el procedimiento, no `CREATE USER`.

  El resto de procedimientos de plataforma (notebook 02) sí son de `SYSADMIN`.

  **Parámetros**

  | Parámetro | Obligatorio | Descripción |
  |---|---|---|
  | `P_USER_NAME` | Sí | Nombre del usuario (letras, números, `_ . @ -`) |
  | `P_EMAIL` | Sí | Email del usuario |
  | `P_DEFAULT_ROLE` | No | Rol por defecto. Si existe y `USERADMIN` puede otorgarlo, se le otorga al usuario |
  | `P_DEFAULT_WAREHOUSE` | No | Warehouse por defecto |
  | `P_PASSWORD` | No | Si se indica, el usuario debe cambiarla en el primer login (`MUST_CHANGE_PASSWORD = TRUE`). Si no se indica, el usuario solo podrá entrar por SSO |

  **Validaciones previas** (si alguna falla, el usuario no se crea y se devuelve el motivo):
  - Nombre y email obligatorios y con formato válido.
  - El usuario no debe existir.
  - Si se indica contraseña, debe cumplir la password policy (lo valida Snowflake al crear; el error se devuelve tal cual).

  **Resultado:** un objeto JSON con `status` (`SUCCESS` / `ERROR`), el mensaje y los avisos (por ejemplo, si el rol por defecto no pudo otorgarse).
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

/*-----------------------------------------------------------------------------
  ### Permisos para que `USERADMIN` cree el procedimiento en `UTILS`

  Son los **únicos grants** que recibe un rol de sistema en este notebook, y son grants de objeto (no de cuenta): `USAGE` sobre `GOVERNANCE` / `UTILS` y `CREATE PROCEDURE` en `UTILS`. Son necesarios para que `USERADMIN` sea dueño del procedimiento, y no le dan acceso a datos ni nuevos privilegios de cuenta. Como `UTILS` es managed access, los otorga su dueño (`SYSADMIN`).
-----------------------------------------------------------------------------*/

GRANT USAGE ON DATABASE GOVERNANCE TO ROLE USERADMIN;

GRANT USAGE ON SCHEMA GOVERNANCE.UTILS TO ROLE USERADMIN;

GRANT CREATE PROCEDURE ON SCHEMA GOVERNANCE.UTILS TO ROLE USERADMIN;

USE ROLE USERADMIN;

CREATE OR REPLACE PROCEDURE GOVERNANCE.UTILS.CREATE_USER_PERSONA(
    P_USER_NAME         VARCHAR,
    P_EMAIL             VARCHAR,
    P_DEFAULT_ROLE      VARCHAR DEFAULT NULL,
    P_DEFAULT_WAREHOUSE VARCHAR DEFAULT NULL,
    P_PASSWORD          VARCHAR DEFAULT NULL
)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Standard creation of human users (TYPE=PERSON). Owner: USERADMIN'
EXECUTE AS OWNER
AS
$$
DECLARE
    v_user      VARCHAR;
    v_email     VARCHAR;
    v_role      VARCHAR;
    v_wh        VARCHAR;
    v_count     INTEGER DEFAULT 0;
    v_stmt      VARCHAR;
    v_warnings  ARRAY DEFAULT ARRAY_CONSTRUCT();
BEGIN
    -- 1. Normalize and validate input --------------------------------------
    v_user  := UPPER(TRIM(P_USER_NAME));
    v_email := LOWER(TRIM(P_EMAIL));
    v_role  := NULLIF(UPPER(TRIM(P_DEFAULT_ROLE)), '');
    v_wh    := NULLIF(UPPER(TRIM(P_DEFAULT_WAREHOUSE)), '');

    IF (v_user IS NULL OR v_user = '') THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'message', 'P_USER_NAME is required');
    END IF;
    IF (NOT REGEXP_LIKE(v_user, '^[A-Z][A-Z0-9_.@-]{0,254}$')) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'user', v_user,
            'message', 'Invalid user name. Must start with a letter and contain only letters, numbers, _ . @ -');
    END IF;
    IF (v_email IS NULL OR NOT REGEXP_LIKE(v_email, '^[a-z0-9._%+-]+@[a-z0-9.-]+\\.[a-z]{2,}$')) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'user', v_user, 'message', 'Invalid or missing email: ' || COALESCE(P_EMAIL, 'NULL'));
    END IF;
    IF (v_role IS NOT NULL AND NOT REGEXP_LIKE(v_role, '^[A-Z_][A-Z0-9_$]{0,254}$')) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'user', v_user, 'message', 'Invalid default role name: ' || P_DEFAULT_ROLE);
    END IF;
    IF (v_wh IS NOT NULL AND NOT REGEXP_LIKE(v_wh, '^[A-Z_][A-Z0-9_$]{0,254}$')) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'user', v_user, 'message', 'Invalid default warehouse name: ' || P_DEFAULT_WAREHOUSE);
    END IF;
    IF (P_PASSWORD IS NOT NULL AND P_PASSWORD = '') THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'user', v_user, 'message', 'P_PASSWORD cannot be an empty string. Use NULL for SSO-only users');
    END IF;

    -- 2. Check the user does not already exist -----------------------------
    v_stmt := 'SHOW USERS LIKE ''' || REPLACE(v_user, '_', '\\_') || '''';
    EXECUTE IMMEDIATE :v_stmt;
    SELECT COUNT(*) INTO :v_count FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" = :v_user;
    IF (v_count > 0) THEN
        RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'user', v_user, 'message', 'User already exists');
    END IF;

    -- 3. Soft checks on default role (warnings only) -----------------------
    IF (v_role IS NOT NULL) THEN
        v_stmt := 'SHOW ROLES LIKE ''' || REPLACE(v_role, '_', '\\_') || '''';
        EXECUTE IMMEDIATE :v_stmt;
        SELECT COUNT(*) INTO :v_count FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" = :v_role;
        IF (v_count = 0) THEN
            v_warnings := ARRAY_APPEND(v_warnings, 'Default role ' || v_role || ' not found or not visible to USERADMIN');
        END IF;
    END IF;

    -- 4. Build and run CREATE USER ------------------------------------------
    v_stmt := 'CREATE USER "' || v_user || '"'
           || ' TYPE = PERSON'
           || ' LOGIN_NAME = ''' || v_user || ''''
           || ' EMAIL = ''' || REPLACE(v_email, '''', '''''') || '''';
    IF (v_role IS NOT NULL) THEN
        v_stmt := v_stmt || ' DEFAULT_ROLE = "' || v_role || '"';
    END IF;
    IF (v_wh IS NOT NULL) THEN
        v_stmt := v_stmt || ' DEFAULT_WAREHOUSE = "' || v_wh || '"';
    END IF;
    IF (P_PASSWORD IS NOT NULL) THEN
        v_stmt := v_stmt || ' PASSWORD = ''' || REPLACE(REPLACE(P_PASSWORD, '\\', '\\\\'), '''', '\\''') || ''''
               || ' MUST_CHANGE_PASSWORD = TRUE';
    END IF;
    v_stmt := v_stmt || ' COMMENT = ''Created by GOVERNANCE.UTILS.CREATE_USER_PERSONA''';

    BEGIN
        EXECUTE IMMEDIATE :v_stmt;
    EXCEPTION
        WHEN OTHER THEN
            -- Typical causes: password does not meet the password policy, name conflict, missing privilege
            RETURN OBJECT_CONSTRUCT('status', 'ERROR', 'user', v_user,
                'message', 'CREATE USER failed: ' || SQLERRM, 'sqlcode', SQLCODE);
    END;

    -- 5. Grant default role (warning if it fails, user is kept) ------------
    IF (v_role IS NOT NULL) THEN
        BEGIN
            v_stmt := 'GRANT ROLE "' || v_role || '" TO USER "' || v_user || '"';
            EXECUTE IMMEDIATE :v_stmt;
        EXCEPTION
            WHEN OTHER THEN
                v_warnings := ARRAY_APPEND(v_warnings,
                    'User created but default role could not be granted (ask SECURITYADMIN): ' || SQLERRM);
        END;
    END IF;

    IF (v_wh IS NOT NULL) THEN
        v_warnings := ARRAY_APPEND(v_warnings,
            'Verify that role ' || COALESCE(v_role, '<default role>') || ' has USAGE on warehouse ' || v_wh);
    END IF;

    RETURN OBJECT_CONSTRUCT(
        'status', 'SUCCESS',
        'user', v_user,
        'email', v_email,
        'default_role', v_role,
        'default_warehouse', v_wh,
        'auth', IFF(P_PASSWORD IS NULL, 'SSO only (no password)', 'Password - must change on first login'),
        'owner', 'USERADMIN',
        'warnings', v_warnings);
END;
$$;

/*-----------------------------------------------------------------------------
  ### Quién puede usarlo

  `USERADMIN` (dueño) y los roles que lo heredan (`SECURITYADMIN`, `ACCOUNTADMIN`) ya pueden ejecutarlo. Para delegar el alta de usuarios a un equipo concreto, otorgar `USAGE` sobre el procedimiento a su **rol funcional** (no a un rol de sistema), en lugar de darle `CREATE USER`. Como `UTILS` es managed access, ese grant lo hace `SYSADMIN`:

  ```sql
  GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.CREATE_USER_PERSONA(VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR) TO ROLE FR_IDENTITY_ADMIN;
  ```
-----------------------------------------------------------------------------*/

/*-----------------------------------------------------------------------------
  ### Ejemplos de uso

  ```sql
  -- Usuario SSO (sin contraseña)
  CALL GOVERNANCE.UTILS.CREATE_USER_PERSONA('JDOE', 'john.doe@acme.com', 'FR_ANALYST', 'WH_ANALYTICS');

  -- Usuario con contraseña temporal (debe cambiarla en el primer login)
  CALL GOVERNANCE.UTILS.CREATE_USER_PERSONA(
      P_USER_NAME => 'MGARCIA', P_EMAIL => 'maria.garcia@acme.com', P_PASSWORD => '<TEMPORARY_PASSWORD>');
  ```

  Nunca dejar contraseñas reales escritas en el notebook. Enviar la contraseña temporal al usuario por un canal seguro.
-----------------------------------------------------------------------------*/

USE ROLE USERADMIN;

CALL GOVERNANCE.UTILS.CREATE_USER_PERSONA('DEMO_USER_SSO', 'demo.user@acme.com');

/*-----------------------------------------------------------------------------
  ## Verificación
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;

SHOW SCHEMAS IN DATABASE GOVERNANCE;

SHOW NETWORK RULES IN SCHEMA GOVERNANCE.RULES;

USE ROLE ACCOUNTADMIN;

SHOW PASSWORD POLICIES IN SCHEMA GOVERNANCE.POLICIES;

SHOW NETWORK POLICIES;

SHOW PROCEDURES IN SCHEMA GOVERNANCE.UTILS;

/*-----------------------------------------------------------------------------
  ## Siguiente paso

  Continuar con el notebook **02 - Aprovisionamiento de bases de datos y esquemas** (`CREATE_DATABASE`, `CREATE_SCHEMA`).
-----------------------------------------------------------------------------*/
