# Demo bancaria ACME - información técnica

Diseño técnico de la demo bancaria de ACME sobre `PROD_ACME`. Para el contexto de negocio, las personas, las fuentes sintéticas y la definición de consumidores, consulta [acme_context_es.md](acme_context_es.md).

## 1. Arquitectura

```
Generador sintético (Snowpark + GENERATOR)
        │
        ▼
PROD_ACME.RAW ──stream+task──▶ PROD_ACME.BRONZE ──DT──▶ PROD_ACME.SILVER ──DT──▶ PROD_ACME.GOLD
                                                                                          │
                                  ┌───────────────────────────────────────────────────────┤
                                  ▼                 ▼                ▼               ▼          ▼
                           Dashboards AI/BI    Informe HTML   Streamlit (SiS)   App SAR   Agente Cortex
                                                                                          Modelo ML / UDF
```

| Capa | Esquema | Propósito | Mecanismo de construcción |
|---|---|---|---|
| Raw | `RAW` | Datos tal como llegan, nombres de columna originales, carga por lotes | El generador escribe; stream y task agregan |
| Bronze | `BRONZE` | Nombres de columna en mayúsculas, columnas tipadas, `_LOADED_AT`, `_SOURCE_BATCH`, timestamps en UTC, importes `*_USD` | Tablas, alimentadas por streams y tasks |
| Silver | `SILVER` | Joins, depuración, reglas de negocio derivadas | Dynamic tables, `TARGET_LAG = DOWNSTREAM` |
| Gold | `GOLD` | Hechos, dimensiones, marts, KPI, tabla de features | Dynamic tables, `TARGET_LAG = '1 hour'` |
| Gobierno | `GOVERNANCE` | Políticas, tags, mapeo RLS, procedimientos | Scripts SQL, propiedad de `SYSADMIN` |

Nomenclatura:
- Los esquemas son `RAW`, `BRONZE`, `SILVER`, `GOLD`, `GOVERNANCE`.
- Las tablas usan `UPPER_SNAKE_CASE`.
- Las tablas RAW llevan un prefijo por área de negocio seguido del nombre de origen: `REF_` datos de referencia, `CUS_` clientes, `FIN_` finanzas, `LND_` préstamos, `CRD_` tarjetas, `SLS_` ventas, `MKT_` marketing, `RSK_` riesgo y cumplimiento, `SUP_` soporte al cliente (por ejemplo `FIN_TRANSACTIONS`, `SLS_LEADS`). Los nombres de columna no cambian.
- Las columnas usan `UPPER_SNAKE_CASE` desde BRONZE. RAW también usa nombres `UPPER_SNAKE_CASE` sin comillas, para que los tags y políticas se apliquen sin comillas; BRONZE agrega `_LOADED_AT` y `_SOURCE_BATCH`.
- Los hechos llevan el prefijo `FCT_`, las dimensiones `DIM_`, los marts `MART_` y las tablas de features `FEAT_`.

## 2. Base de datos y aprovisionamiento

- Base de datos `PROD_ACME`, creada con `GOVERNANCE.UTILS.CREATE_DATABASE('PROD_ACME', 1)` desde `demos/account_setup_best_practices/02_database_schema_provisioning.sql`. Esto crea los roles de base de datos `RL_DB_RO_AR`, `RL_DB_RW_AR`, `RL_DB_DDM_FULL_AR` y `RL_DB_PART_AR`.
- Los esquemas se crean con `GOVERNANCE.UTILS.CREATE_SCHEMA('PROD_ACME', '<ESQUEMA>')`, lo que da a cada esquema sus roles `RL_SC_<ESQUEMA>_RO_AR` y `RL_SC_<ESQUEMA>_RW_AR`.
- Warehouses:

| Warehouse | Tamaño | Uso |
|---|---|---|
| `WH_ACME_GEN` | MEDIUM | Generación sintética, una sola vez |
| `WH_ACME_ETL` | SMALL | Streams, tasks y refrescos de dynamic tables |
| `WH_ACME_BI` | XSMALL | Dashboards, Streamlit, consultas de las apps (auto-suspend 60 s) |

- El acceso a los warehouses se da con roles de cuenta, nunca con grants directos a roles funcionales. Por warehouse: `RL_WH_ACME_<GEN|ETL|BI>_USAGE_AR` (USAGE) y `RL_WH_ACME_<GEN|ETL|BI>_FULL_AR` (USAGE, OPERATE, MONITOR, MODIFY). `FR_DATA_ENGINEER` recibe FULL en GEN y ETL y USAGE en BI; `FR_BANK_ADMIN` recibe FULL en los tres; el resto de roles funcionales recibe USAGE en BI. Se crean en la sección 7 de `sql/00_platform_setup.sql`.

## 3. Tablas

Las cantidades de filas son objetivos. RAW conserva la forma original y BRONZE agrega los nombres estandarizados y las columnas de metadatos.

### 3.1 Datos de referencia y maestros (RAW)

| Tabla | Filas | Clave | Notas |
|---|---|---|---|
| `REF_GEO_ZONES` | ~120 | `ZONE_ID` | 10 países de LATAM, unas 12 ciudades por país, con región (Brasil, México y Centroamérica, Andina, Cono Sur). Fuente del mapeo RLS. |
| `REF_BRANCHES` | 150 | `BRANCH_ID` | FK `ZONE_ID`. Dimensión tipo 1 en SILVER. |
| `REF_EMPLOYEES` | ~2,000 | `EMPLOYEE_ID` | FK `BRANCH_ID`, `MANAGER_ID` (autorreferencia). |
| `REF_PRODUCTS` | ~45 | `PRODUCT_ID` | Familia y categoría. Incluye la familia de cambio de divisas (cambio spot, cualquier par de las 10 monedas). |
| `REF_FX_RATES` | ~19,400 | `(CURRENCY, RATE_DATE)` | Tipos de cambio diarios contra USD para 9 monedas (COP, BRL, ARS, CLP, MXN, CRC, UYU, PEN, HNL), 2021 a 2026. Panamá usa USD. |
| `CUS_CUSTOMERS` | ~100,000 | `CUSTOMER_ID` | FK `BRANCH_ID`, `ZONE_ID`. PII completo. Dimensión tipo 1 en SILVER. |
| `CUS_CUSTOMER_ADDRESSES` | ~110,000 | `ADDRESS_ID` | FK `CUSTOMER_ID`. PII sensible. |
| `CUS_CONSENT` | ~250,000 | `CONSENT_ID` | FK `CUSTOMER_ID`. Canal, estado, valid_from, valid_to. |

### 3.2 Finanzas

| Tabla | Filas | Clave | Notas |
|---|---|---|---|
| `FIN_ACCOUNTS` | ~180,000 | `ACCOUNT_ID` | FK `CUSTOMER_ID`, `PRODUCT_ID`, `BRANCH_ID`. Clave de cuenta local (CLABE, CBU, CCI, número de cuenta) como PII identificador; `CURRENCY` es la moneda local del país, salvo en las billeteras multimoneda de los clientes activos en divisas (ver 4.3). `ACCOUNT_ID` es igual a `CUSTOMER_ID` en la cuenta principal de cada cliente. |
| `FIN_TRANSACTIONS` | ~1,000,000 | `TRANSACTION_ID` | FK `ACCOUNT_ID`. Monto con signo, moneda, canal, categoría. |
| `FIN_GL_ENTRIES` | ~1,000,000 | `GL_ENTRY_ID` | FK `ACCOUNT_CODE` al plan de cuentas; conciliado a diario con FIN_TRANSACTIONS. |
| `FIN_FX_CONVERSIONS` | ~200,000 | `CONVERSION_ID` | Producto de cambio de divisas. FK `CUSTOMER_ID`, `FROM_ACCOUNT_ID`, `TO_ACCOUNT_ID`, `PRODUCT_ID`. Columnas: `FROM_CURRENCY`, `TO_CURRENCY`, `FROM_AMOUNT`, `TO_AMOUNT`, `RATE_APPLIED`, `SPREAD_BPS`, `CONVERSION_TS`, `CHANNEL`. Cubre los 90 pares direccionales entre las 10 monedas; cada conversión registra dos filas en FIN_TRANSACTIONS (débito y crédito). |
| `FIN_BUDGETS` | ~1,800 | `(BRANCH_ID, PERIOD)` | Presupuesto mensual de ingresos y gastos por sucursal para los últimos 12 meses, en USD. |

### 3.3 Préstamos

| Tabla | Filas | Clave | Notas |
|---|---|---|---|
| `LND_LOANS` | ~60,000 | `LOAN_ID` | FK `CUSTOMER_ID`, `ACCOUNT_ID`, `PRODUCT_ID`. Principal, tasa, plazo, estado. |
| `LND_LOAN_SCHEDULE` | ~1,000,000 | `(LOAN_ID, INSTALLMENT_NO)` | Cuotas planificadas; desglose de principal e intereses. |
| `LND_LOAN_PAYMENTS` | ~1,000,000 | `PAYMENT_ID` | FK `LOAN_ID`. Pagos reales; concilia con el plan. |
| `LND_CREDIT_SCORES` | ~180,000 | `SCORE_ID` | FK `CUSTOMER_ID`. Score, fecha del buró, banda. |

### 3.4 Tarjetas

| Tabla | Filas | Clave | Notas |
|---|---|---|---|
| `CRD_CARDS` | ~120,000 | `CARD_ID` | FK `CUSTOMER_ID`, `ACCOUNT_ID`. PAN (PII identificador, restringido por proyección). |
| `CRD_CARD_TRANSACTIONS` | ~1,000,000 | `CARD_TXN_ID` | FK `CARD_ID`. Comercio, MCC, monto, estado. |
| `CRD_DISPUTES` | ~12,000 | `DISPUTE_ID` | FK `CARD_TXN_ID`. Motivo, estado, días de resolución. |

### 3.5 Ventas

| Tabla | Filas | Clave | Notas |
|---|---|---|---|
| `SLS_LEADS` | ~150,000 | `LEAD_ID` | FK `EMPLOYEE_ID` (responsable), `CAMPAIGN_ID` (origen). |
| `SLS_OPPORTUNITIES` | ~40,000 | `OPPORTUNITY_ID` | FK `LEAD_ID`, `PRODUCT_ID`. Etapa, monto, probabilidad. |
| `SLS_PRODUCT_CONTRACTS` | ~70,000 | `CONTRACT_ID` | FK `OPPORTUNITY_ID` (NULL en contratos directos y digitales), `CUSTOMER_ID`, `PRODUCT_ID`. Monto en USD y fecha de firma. |
| `SLS_SALES_TARGETS` | ~2,400 | `(EMPLOYEE_ID, PERIOD)` | Meta mensual de los últimos 12 meses: total de contratos de la región dividido entre los oficiales de venta de la región. |

### 3.6 Marketing

| Tabla | Filas | Clave | Notas |
|---|---|---|---|
| `MKT_CAMPAIGNS` | ~300 | `CAMPAIGN_ID` | Canal, presupuesto, fecha de inicio y fin. |
| `MKT_CAMPAIGN_EVENTS` | ~1,000,000 | `EVENT_ID` | FK `CAMPAIGN_ID`, `CUSTOMER_ID`. Impresión, clic, conversión. Solo con consentimiento activo. |

### 3.7 Riesgo, cumplimiento y servicio

| Tabla | Filas | Clave | Notas |
|---|---|---|---|
| `RSK_KYC_REVIEWS` | ~100,000 | `KYC_ID` | FK `CUSTOMER_ID`, `EMPLOYEE_ID`. Calificación de riesgo, resultado. |
| `RSK_AML_ALERTS` | ~8,000 | `ALERT_ID` | FK `CUSTOMER_ID`, `TRANSACTION_ID` opcional. Regla, score, estado. |
| `RSK_COMPLAINTS` | ~9,000 | `COMPLAINT_ID` | FK `CUSTOMER_ID`, `BRANCH_ID`. Categoría, días de resolución. |
| `SUP_SUPPORT_TICKETS` | ~60,000 | `TICKET_ID` | FK `CUSTOMER_ID`. Canal, prioridad, indicador de SLA cumplido. |

## 4. Generación de datos sintéticos

### 4.1 Método

- El procedimiento Snowpark Python `GOVERNANCE.UTILS.GEN_ACME_DATA(P_SEED NUMBER, P_START_DATE DATE, P_END_DATE DATE, P_SCALE FLOAT DEFAULT 1.0)` escribe las tablas RAW en orden de dependencia. `P_SCALE` multiplica los objetivos de filas (usar 0.02 para una prueba rápida). Cada paso se registra en `GOVERNANCE.LOGS.GENERATOR_RUNS`.
- Las tablas grandes se construyen con `GENERATOR(ROWCOUNT => n)` de Snowflake más `SEQ4()`, `HASH(seed, seq)` y `UNIFORM()`. Así se evita generar filas en el cliente.
- Las listas de referencia (nombres, apellidos, calles, comercios, nombres de producto) viven en tablas `GOVERNANCE.SEED.*` y se eligen con `HASH` módulo su longitud.
- La semilla es fija por ejecución, por lo que volver a ejecutar produce los mismos datos.
- Si algo falla, se revierte el lote. Cada ejecución trunca y recarga todas las tablas.

### 4.2 Orden de generación

1. Referencia: `REF_GEO_ZONES`, `REF_PRODUCTS`, `REF_FX_RATES`, `REF_BRANCHES`, `REF_EMPLOYEES`.
2. Clientes: `CUS_CUSTOMERS`, `CUS_CUSTOMER_ADDRESSES`, `CUS_CONSENT`, `LND_CREDIT_SCORES`.
3. Cuentas: `FIN_ACCOUNTS`, `CRD_CARDS`, `LND_LOANS`.
4. Actividad: `FIN_TRANSACTIONS`, `FIN_FX_CONVERSIONS` (con sus filas pareadas de FIN_TRANSACTIONS), `FIN_GL_ENTRIES`, `CRD_CARD_TRANSACTIONS`, `CRD_DISPUTES`, `LND_LOAN_SCHEDULE`, `LND_LOAN_PAYMENTS`.
5. Ventas y marketing: `MKT_CAMPAIGNS`, `SLS_LEADS`, `SLS_OPPORTUNITIES`, `SLS_PRODUCT_CONTRACTS`, `SLS_SALES_TARGETS`, `MKT_CAMPAIGN_EVENTS`, `FIN_BUDGETS`.
6. Riesgo y servicio: `RSK_KYC_REVIEWS`, `RSK_AML_ALERTS`, `RSK_COMPLAINTS`, `SUP_SUPPORT_TICKETS`.

### 4.3 Cómo se garantiza la consistencia

| Regla | Cómo se garantiza |
|---|---|
| Sin claves foráneas huérfanas | Las claves hijas se obtienen como `HASH(seed, seq) mod cantidad_de_padres` dentro del rango de claves del padre. |
| El saldo es igual a la suma de transacciones | `FIN_ACCOUNTS.CURRENT_BALANCE` se calcula como saldo inicial más una suma con ventana de FIN_TRANSACTIONS. Lo verifica `GOVERNANCE.UTILS.CHECK_BALANCES()`. |
| El saldo pendiente del préstamo es igual al principal menos los pagos | `LND_LOANS.OUTSTANDING` se deriva de LND_LOAN_PAYMENTS. |
| El libro mayor es igual a las transacciones por día | FIN_GL_ENTRIES se genera como partida doble a partir de FIN_TRANSACTIONS, con los mismos montos con signo en moneda local. `AMOUNT_USD` se agrega en BRONZE con la fila diaria de `REF_FX_RATES`, y la conciliación compara los totales locales y en USD por país. |
| Control de consentimiento | El cliente de `MKT_CAMPAIGN_EVENTS` se muestrea entre clientes cuyo registro de CUS_CONSENT está activo en el momento del evento. |
| País y sucursal coinciden | La dirección del cliente y la sucursal se toman del mismo `ZONE_ID`. |
| Consistencia de metas de venta | `SLS_SALES_TARGETS` es el total regional dividido entre los empleados de esa región. |
| Consistencia del cambio de divisas | Solo convierten los clientes activos en divisas (8 % de los clientes). Cada uno tiene una cuenta principal en moneda local y 3 billeteras en 3 monedas distintas, así que cada conversión usa dos de sus 4 cuentas y las monedas siempre difieren. Ambas cuentas pertenecen al cliente y sus monedas coinciden con `FROM_CURRENCY` y `TO_CURRENCY`. `RATE_APPLIED` es el tipo cruzado de `REF_FX_RATES` del día (`tasa(destino) / tasa(origen)` a través de USD, porque `RATE_VS_USD` son unidades de moneda local por 1 USD) ajustado por `SPREAD_BPS`. `TO_AMOUNT = FROM_AMOUNT * RATE_APPLIED`. Cada conversión crea una fila de débito y una de crédito en FIN_TRANSACTIONS, por lo que la regla de saldos se sigue cumpliendo. |

### 4.4 Validación

`GOVERNANCE.UTILS.VALIDATE_ACME()` devuelve una fila por control con la cantidad de violaciones. Todos los controles deben devolver 0.

| Control | Esperado |
|---|---|
| FK huérfanas en todas las relaciones declaradas | 0 |
| Cuentas cuyo saldo difiere de las transacciones | 0 |
| Préstamos cuyo saldo pendiente difiere de los pagos | 0 |
| Días en que el libro mayor y las transacciones difieren | 0 |
| Eventos de campaña sin consentimiento activo | 0 |
| Clientes cuyo país de dirección difiere del país de la sucursal | 0 |
| Cambios de divisas con moneda de cuenta distinta, débito o crédito faltante, o tipo fuera del spread permitido | 0 |
| Tablas de un esquema etiquetado (SILVER, GOLD) sin columna que coincida con la firma de la política RLS o con un alias | 0 |
| Gerentes de sucursal o directores de país sin fila en las tablas de mapeo RLS | 0 |
| Columnas llamadas `NATIONAL_ID`, `PASSPORT_NUMBER` o `PAN` sin el tag `PROJ_RESTRICTED` | 0 |
| Tablas GOLD con columna `CUSTOMER_ID` que no muestran la política de agregación en `POLICY_REFERENCES` | 0 |
| `DIM_CUSTOMER` o `FEAT_CUSTOMER_FEATURES` sin el tag `JOIN_CUSTOMER_AUDIENCE` | 0 |

**Dónde viven los controles.** `GOVERNANCE.UTILS.VALIDATE_ACME()` implementa los controles 1 a 7 (consistencia de datos sobre RAW) y reporta del 8 al 12 como PENDING. `GOVERNANCE.UTILS.VALIDATE_ACME_GOVERNANCE()`, creado en `sql/06_rls_and_policies.sql`, implementa del 8 al 12 y devuelve una columna DETAIL con los objetos que fallan. Ambos escriben en `GOVERNANCE.LOGS.VALIDATION_RESULTS`.

## 5. Pipelines

### 5.1 RAW a BRONZE (streams y tasks)

- Un stream por tabla RAW con `APPEND_ONLY = TRUE` (RAW solo agrega).
- Una task por dominio, `AFTER` la task raíz del dominio. La raíz se ejecuta cada 30 minutos en la demo, y se puede lanzar un lote manualmente con `EXECUTE TASK ... AWAIT`.
- Cada task:
  1. Lee el stream.
  2. Renombra las columnas a snake case en mayúsculas.
  3. Convierte tipos y normaliza timestamps a UTC.
  4. Agrega `_LOADED_AT` y `_SOURCE_BATCH`.
  5. Inserta en la tabla BRONZE.
- Los errores van a `GOVERNANCE.LOGS.ETL_ERRORS` y la task falla, de modo que la siguiente ejecución reintenta.
- Los privilegios del pipeline que `RL_DB_RW_AR` no cubre (leer streams, `CREATE TASK`) viven en roles de base de datos por esquema, otorgados a `FR_DATA_ENGINEER`: `RL_SC_RAW_STREAM_RO_AR`, `RL_SC_BRONZE_STREAM_RO_AR` y `RL_SC_BRONZE_TASK_AR`. Nada se otorga directamente al rol funcional y los grants `FUTURE STREAMS` cubren los streams que se creen después.

### 5.2 BRONZE a SILVER y GOLD (dynamic tables)

SILVER y GOLD se construyen por completo con dynamic tables, así que no hay herramienta de transformación que desplegar ni programación que mantener: Snowflake resuelve el orden de dependencias y refresca solo lo que cambió.

- **SILVER** (`sql/04_silver_dynamic_tables.sql`), 19 tablas, `TARGET_LAG = DOWNSTREAM`: `INT_CUSTOMERS`, `INT_BRANCHES`, `INT_EMPLOYEES`, `INT_ACCOUNTS`, `INT_TRANSACTIONS`, `INT_GL_ENTRIES`, `INT_FX_CONVERSIONS`, `INT_CARDS`, `INT_CARD_TRANSACTIONS`, `INT_LOANS`, `INT_LOAN_PAYMENTS`, `INT_CONSENT`, `INT_CAMPAIGN_EVENTS`, `INT_OPPORTUNITIES`, `INT_CONTRACTS`, `INT_SUPPORT_TICKETS`, `INT_COMPLAINTS`, `INT_AML_ALERTS`, `INT_KYC_REVIEWS`.
- **GOLD** (`sql/05_gold_dynamic_tables.sql`), 20 tablas, `TARGET_LAG = '1 hour'`: dimensiones `DIM_CUSTOMER`, `DIM_BRANCH`, `DIM_PRODUCT`, `DIM_EMPLOYEE`; hechos `FCT_TRANSACTIONS`, `FCT_CARD_TRANSACTIONS`, `FCT_FX_CONVERSIONS`, `FCT_GL_ENTRIES`, `FCT_LOAN_PAYMENTS`, `FCT_CAMPAIGN_EVENTS`, `FCT_OPPORTUNITIES`, `FCT_SUPPORT_TICKETS`, `FCT_AML_ALERTS`; marts `MART_DAILY_KPIS`, `MART_BRANCH_PERFORMANCE`, `MART_FINANCE_PL`, `MART_SALES_PIPELINE`, `MART_MARKETING_ROI`, `MART_RISK_COMPLIANCE`; y `FEAT_CUSTOMER_FEATURES`.
- **Estrategia de lag.** GOLD es la última capa y nada de lo que la consume es una dynamic table, así que los lags de GOLD son los que mueven todo el grafo. SILVER es `DOWNSTREAM` y se refresca solo cuando GOLD lo necesita. Una tabla `DOWNSTREAM` sin consumidores downstream nunca se refresca y Snowflake no emite ninguna advertencia; por eso GOLD no usa `DOWNSTREAM`.
- `refresh_mode_reason` en `INFORMATION_SCHEMA.DYNAMIC_TABLES` explica el modo que Snowflake resolvió para cada tabla.
- **`REFRESH_MODE` es explícito, no `AUTO`.** `AUTO` se resuelve como FULL en casos que el refresco incremental sí admite, y lo hace en silencio. SILVER y los hechos de GOLD son `INCREMENTAL`; las dimensiones de GOLD que derivan valores «a día de hoy», los marts y la tabla de features quedan en `AUTO`. Tal como quedó desplegado, `AUTO` se resolvió como FULL en la mayoría y como ADAPTIVE en `MART_FINANCE_PL` y `MART_SALES_PIPELINE`, que Snowflake mantiene de forma incremental pero reinicializa cuando los cambios de un ciclo son grandes. Cualquiera de los dos está bien porque son las tablas pequeñas. Ponerlo explícito además falla rápido: una definición no admitida da error en el `CREATE` en lugar de degradarse sin avisar.
- **El determinismo decide el modo de refresco.** El refresco incremental exige expresiones deterministas en la lista SELECT; `CURRENT_DATE` y `CURRENT_TIMESTAMP` solo se admiten dentro de `WHERE`, `HAVING` y `QUALIFY`. Una sola columna así pasa la tabla a FULL y, como una dynamic table en FULL no expone change tracking, todas las tablas downstream también quedan en FULL. Por eso SILVER no contiene ningún `CURRENT_DATE()` y se mantiene incremental, lo cual importa porque ahí están las tablas de millones de filas. Las columnas «a día de hoy» (`AGE_YEARS`, `TENURE_MONTHS`, `YEARS_OPEN`, `DAYS_SINCE_LAST_TRANSACTION`, `IS_CHURNED`) se derivan en las dimensiones de GOLD, que corren en FULL por diseño y son pequeñas. `IS_NON_PERFORMING` lee el estado del préstamo que el generador ya fijó, en lugar de recalcular la morosidad contra hoy.
- **Adjuntar las políticas de acceso a filas no cuesta el refresco incremental.** Verificado el 2026-12-02: con `RLS_BRANCH_SCOPE` y `RLS_COUNTRY_SCOPE` puestos en ambos esquemas, las 19 tablas de SILVER y los 9 hechos de GOLD siguieron en `INCREMENTAL` (29 incrementales, 8 FULL por diseño, 2 ADAPTIVE). Las políticas leen una tabla de mapeo, lo que puede bloquear el refresco incremental, pero se resuelven como TRUE para `FR_DATA_ENGINEER`, así que Snowflake las trata como pass-through para el rol de refresco.
- **Cuatro tablas de GOLD son terminales y nada downstream las consume:** `DIM_PRODUCT`, `DIM_EMPLOYEE` y los marts. Se refrescan con su propio lag de 1 hora, así que se llenan solas, pero una construcción manual completa debe refrescarlas de forma explícita o quedan vacías. `DIM_PRODUCT` tampoco alimenta nada, por lo que `SILVER.INT_CONTRACTS` (su única entrada que ninguna otra tabla lee) queda vacía hasta que `DIM_PRODUCT` se refresque.
- **Geografía en todas las tablas.** Cada tabla de SILVER y GOLD lleva `BRANCH_ID` y `COUNTRY_CODE` para que las políticas de acceso a filas basadas en tags resuelvan (sección 6.4). `DIM_PRODUCT` es la única excepción, porque un producto no tiene geografía; el control 8 de validación la exime.
- **Las dimensiones son tipo 1.** El generador trunca y recarga en lugar de actualizar filas, así que no hay historial de cambios con el que construir versiones. SCD2 sería posible con una dynamic table de incrementalización personalizada (`REFRESH USING (MERGE INTO SELF ...)`) cuando la fuente produzca cambios.
- **Identidad del refresco.** Las dynamic tables se refrescan con su propietario, `FR_DATA_ENGINEER`, que tiene `RL_DB_DDM_FULL_AR`. Por eso SILVER y GOLD almacenan valores sin enmascarar y los tags de PII propagados los enmascaran en el momento de la consulta.
- **Moneda.** SILVER conserva el importe local y el importe en USD; GOLD es solo USD, porque los totales entre países no significan nada en monedas mezcladas. `INT_LOAN_PAYMENTS` deriva aquí sus importes en USD, ya que `LND_LOAN_PAYMENTS` no tiene columna de moneda propia.
- **Conciliación.** Las reglas de la sección 4.3 las verifica `VALIDATE_ACME()` sobre RAW; las consultas de verificación al final de cada script comparan los conteos y totales en USD de SILVER y GOLD contra BRONZE.

### 5.3 Snowpark

- `GOVERNANCE.UTILS.GEN_ACME_DATA` (generador, handler Python).
- `GOLD.FEAT_CUSTOMER_FEATURES` (tabla de features, construida como dynamic table en `sql/05_gold_dynamic_tables.sql`).
- `ML.CHURN_MODEL` (registrado en el model registry, entrenado con un notebook de Snowpark ML).
- `GOVERNANCE.UTILS.SCORE_CUSTOMERS(P_AS_OF DATE)` (procedimiento que escribe `GOLD.MART_CUSTOMER_SCORES`).
- UDF `GOVERNANCE.UTILS.MASK_ACCOUNT_NUMBER(VARCHAR)` usada en pruebas del comportamiento del enmascaramiento.

## 6. Gobierno

### 6.1 Roles

| Rol | Tipo | Otorgado a |
|---|---|---|
| `FR_BANK_ADMIN` | Funcional | Administrador |
| `FR_DATA_ENGINEER` | Funcional | Ingenieros de datos, `SVC_ETL_STREAMS`, `SVC_SYNTHETIC_GEN`; es dueño de las dynamic tables |
| `FR_RISK_COMPLIANCE` | Funcional | Oficiales de riesgo |
| `FR_CFO_FINANCE` | Funcional | CFO, controllers |
| `FR_BRANCH_MANAGER` | Funcional | Gerentes de sucursal |
| `FR_COUNTRY_DIRECTOR` | Funcional | Directores de país (uno por país) |
| `FR_SALES_MANAGER` | Funcional | Gerentes comerciales |
| `FR_MARKETING_ANALYST` | Funcional | Analistas de marketing |
| `FR_CUSTOMER_SERVICE_JUNIOR` | Funcional | Agentes de atención |
| `FR_DATA_SCIENTIST` | Funcional | Científicos de datos |
| `FR_APP_CONSUMER` | Funcional | Ejecutivos, `SVC_SAR_APP`, `SVC_AGENT` |

Otorgamientos:

| Rol funcional | Roles de base de datos |
|---|---|
| `FR_RISK_COMPLIANCE` | `RL_DB_DDM_FULL_AR`, `RL_DB_RO_AR` |
| `FR_CFO_FINANCE` | `RL_DB_PART_AR`, `RL_DB_RO_AR` |
| `FR_BRANCH_MANAGER` | `RL_DB_PART_AR`, `RL_DB_RO_AR` (filas limitadas por `RLS_BRANCH_SCOPE`) |
| `FR_COUNTRY_DIRECTOR` | `RL_DB_PART_AR`, `RL_DB_RO_AR` (filas limitadas por `RLS_COUNTRY_SCOPE`) |
| `FR_SALES_MANAGER` | `RL_DB_PART_AR`, `RL_DB_RO_AR` |
| `FR_MARKETING_ANALYST` | `RL_DB_RO_AR` (sin tags de PII otorgados) |
| `FR_CUSTOMER_SERVICE_JUNIOR` | `RL_DB_RO_AR` solo en GOLD |
| `FR_DATA_SCIENTIST` | `RL_DB_RO_AR` en SILVER y GOLD |
| `FR_APP_CONSUMER` | `RL_DB_RO_AR` solo en GOLD |
| `FR_DATA_ENGINEER` | `RL_DB_RW_AR`, `RL_DB_DDM_FULL_AR` (necesarios para las cargas) |

Los roles de PII completo y parcial también se otorgan por categoría, con `RL_PII_<CATEGORIA>_FULL_AR` o `RL_PII_<CATEGORIA>_PART_AR`, de modo que un rol pueda ver identificadores pero no nombres.

### 6.2 Tags de PII y enmascaramiento

- Tags en `GOVERNANCE.TAGS`: `PII_CATEGORY` (`IDENTIFIER`, `QUASI_ID`, `SENSITIVE`, `FINANCIAL`, `GEO`) y `SENSITIVITY_LEVEL` (`RESTRICTED`, `CONFIDENTIAL`, `INTERNAL`, `PUBLIC`).
- Las políticas de enmascaramiento se asocian a tags, de modo que las columnas nuevas heredan el enmascaramiento automáticamente:
  - `IDENTIFIER` → valor completo para `RL_PII_IDENTIFIER_FULL_AR`; últimos 4 caracteres para `RL_PII_IDENTIFIER_PART_AR`; en otro caso, totalmente enmascarado.
  - `QUASI_ID` → valor completo para el rol completo; inicial y correo enmascarado para el rol parcial.
  - `SENSITIVE` → valor completo para el rol completo; solo el año en fechas de nacimiento para el rol parcial.
- Propagación de tags: `SENSITIVITY_LEVEL = 'RESTRICTED'` a nivel de tabla se aplica en `01_raw_ddl.sql`, antes de construir cualquier tabla downstream, para que se propague a BRONZE, SILVER y GOLD con el movimiento de datos.

### 6.3 Política de proyección - basada en tags

La proyección usa [políticas de proyección basadas en tags](https://docs.snowflake.com/en/user-guide/tag-based-projection-policies) (Enterprise Edition o superior). La política se asocia a un tag con `ALTER TAG ... SET PROJECTION POLICY`, y una columna queda protegida cuando tiene el tag. Un rol que no tiene permitido proyectar la columna recibe un error en cualquier consulta que la seleccione, incluido `SELECT *`.

**Reglas de diseño tomadas de la documentación**

| Regla | Consecuencia en esta demo |
|---|---|
| Un tag solo puede tener una política de proyección, y una columna solo puede asociarse a una política de proyección basada en tag. | Un solo tag, `PROJ_RESTRICTED`, para todas las columnas restringidas. |
| Un tag con política de enmascaramiento no puede recibir también una política de proyección. | `PROJ_RESTRICTED` es distinto de `PII_CATEGORY`. Una columna como `CRD_CARDS.PAN` lleva ambos tags, y el resultado de la consulta refleja el efecto acumulado de ambas políticas. |
| Una política de proyección asociada directamente a una columna prevalece sobre la basada en tag. | No se asocian políticas de proyección directamente. |
| El cuerpo de la política puede leer el valor del tag en la columna con `SYSTEM$GET_TAG_ON_CURRENT_COLUMN`, con el nombre completo del tag. | El valor del tag gobierna la regla: `restricted` limita la proyección a roles concretos y `public` la permite a todos. |

**Objetos** (en `GOVERNANCE`, propiedad de `FR_BANK_ADMIN`)

| Objeto | Nombre | Propósito |
|---|---|---|
| Tag | `GOVERNANCE.TAGS.PROJ_RESTRICTED` | Marca las columnas que la mayoría de los roles no debe seleccionar |
| Política | `GOVERNANCE.POLICIES.PP_RESTRICTED_COLUMN` | Permite proyectar solo a `FR_RISK_COMPLIANCE` y `FR_DATA_ENGINEER` cuando el valor es `restricted` |

**Columnas protegidas:** `CUS_CUSTOMERS.NATIONAL_ID`, `CUS_CUSTOMERS.PASSPORT_NUMBER` y `CRD_CARDS.PAN`, etiquetadas con el valor `restricted` en RAW y propagadas a BRONZE y SILVER con el mismo mecanismo que los tags de PII (sección 6.2).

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

**Notas operativas**

- Como una columna bloqueada hace fallar `SELECT *`, las tablas GOLD que sirven a roles amplios no incluyen estas tres columnas. Permanecen en RAW, BRONZE y SILVER, donde solo las necesitan los roles permitidos y los pipelines.
- La política evalúa `CURRENT_ROLE()`, como en los ejemplos de la documentación, por lo que el rol permitido debe ser el rol primario activo de la sesión.
- Privilegios: `FR_BANK_ADMIN` tiene `APPLY PROJECTION POLICY` y `APPLY TAG` sobre la cuenta. Etiquetar una columna requiere `APPLY TAG` o `APPLY` sobre el tag; etiquetar un esquema o una base de datos requiere además `APPLY PROJECTION POLICY`.
- Aplican las reglas operativas comunes de la sección 6.4: un tag con política no se puede eliminar, `FORCE` reemplaza una política sin dejar huecos, y el dueño del esquema no puede cambiar el valor de un tag cuya política pertenece a otro rol.

### 6.4 Políticas de acceso a filas (RLS) - basadas en tags

El RLS usa [políticas de acceso a filas basadas en tags](https://docs.snowflake.com/en/user-guide/tag-based-row-access-policies) (Enterprise Edition o superior). La política se asocia a un tag con `ALTER TAG ... SET ROW ACCESS POLICY`, y toda tabla o vista que tenga el tag, directamente o heredado de su esquema o base de datos, queda protegida. No se ejecuta `ALTER TABLE ... ADD ROW ACCESS POLICY` por tabla, así que las tablas nuevas quedan cubiertas apenas llegan a un esquema etiquetado.

**Reglas de diseño tomadas de la documentación**

| Regla | Consecuencia en esta demo |
|---|---|
| Un tag solo puede tener una política de acceso a filas. | Un tag por política: `RLS_BRANCH_SCOPE` y `RLS_COUNTRY_SCOPE`. |
| Un tag con política de enmascaramiento no puede recibir también una política de acceso a filas. | Los tags de RLS son distintos de `PII_CATEGORY`, que lleva el enmascaramiento. |
| El nombre y el tipo de dato del argumento de la política deben coincidir con una columna de la tabla, salvo que se resuelva un alias de firma. | Los hechos y dimensiones de GOLD y SILVER llevan `BRANCH_ID` y `COUNTRY_CODE`. Los alias cubren tablas que las nombran distinto. |
| Si ninguna columna coincide, la política no se aplica en esa tabla. | Un control de validación lista las tablas etiquetadas donde la política no se resolvió (sección 4.4). |
| Una política de acceso a filas asociada directamente a una tabla prevalece sobre la basada en tag. | En este proyecto no se asocian políticas de acceso a filas directamente. |
| Varios tags con políticas sobre un mismo objeto se combinan. Las `RESTRICTIVE` (por defecto) se unen con AND; las `PERMISSIVE` con OR y luego quedan limitadas por todas las restrictivas. Esta funcionalidad está en Preview. | Ambos tags usan `RESTRICTIVE`, por lo que el usuario debe pasar ambos filtros. |

**Objetos** (todos en `GOVERNANCE`, propiedad de `FR_BANK_ADMIN`)

| Objeto | Nombre | Propósito |
|---|---|---|
| Tag | `GOVERNANCE.TAGS.RLS_BRANCH_SCOPE` | Marca los datos filtrados por sucursal |
| Tag | `GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE` | Marca los datos filtrados por país |
| Política | `GOVERNANCE.POLICIES.RAP_BRANCH (BRANCH_ID NUMBER)` | Filtro por sucursal |
| Política | `GOVERNANCE.POLICIES.RAP_COUNTRY (COUNTRY_CODE VARCHAR)` | Filtro por país |
| Mapeo | `GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS (USER_NAME, ALLOWED_BRANCH_ID)` | Qué sucursales puede ver cada gerente de sucursal |
| Mapeo | `GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS (USER_NAME, ALLOWED_COUNTRY_CODE)` | Qué países puede ver cada director de país |

**Lógica de las políticas**

- Las sesiones con `RL_PII_GEO_FULL_AR` ven todas las filas. Ese rol de base de datos existe para esto: el alcance de filas es un asunto distinto del enmascaramiento de columnas, así que las políticas no evalúan `RL_DB_DDM_FULL_AR` (que gobierna la visibilidad del PII) ni `RL_DB_RW_AR` (acceso de escritura). Evaluar aquí el rol de enmascaramiento significaría que otorgar PII sin enmascarar también levanta en silencio el filtro de filas. Se otorga a `FR_RISK_COMPLIANCE` y `FR_DATA_ENGINEER`.
- Los roles que no tienen ni `FR_BRANCH_MANAGER` ni `FR_COUNTRY_DIRECTOR` quedan sin filtrar por la cláusula `NOT IS_ROLE_IN_SESSION(...)`, que es también lo que permite a los refrescos de las dynamic tables leer todas las filas.
- `FR_BRANCH_MANAGER` solo ve las filas cuyo `BRANCH_ID` está mapeado al usuario actual en `RLS_BRANCH_ACCESS`. Un gerente sin mapeo no ve ninguna fila.
- `FR_COUNTRY_DIRECTOR` solo ve las filas cuyo `COUNTRY_CODE` está mapeado al usuario actual en `RLS_COUNTRY_ACCESS`. Un director sin mapeo no ve ninguna fila.
- Los demás roles funcionales (CFO, ventas, marketing, ciencia de datos, consumidor de apps) no tienen restricción de filas; se limitan con enmascaramiento, proyección, agregación y política de joins.
- El mapeo es por usuario, porque muchos gerentes comparten un mismo rol funcional. Los roles se evalúan con `IS_ROLE_IN_SESSION`, de modo que los roles secundarios no eluden el filtro.

```sql
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.RLS_BRANCH_SCOPE;
CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE;

CREATE OR REPLACE ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH
AS (BRANCH_ID NUMBER) RETURNS BOOLEAN ->
    IS_DATABASE_ROLE_IN_SESSION('RL_PII_GEO_FULL_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_BRANCH_MANAGER')
    OR EXISTS (
        SELECT 1 FROM GOVERNANCE.POLICIES.RLS_BRANCH_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER()
          AND m.ALLOWED_BRANCH_ID = BRANCH_ID
    );

CREATE OR REPLACE ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY
AS (COUNTRY_CODE VARCHAR) RETURNS BOOLEAN ->
    IS_DATABASE_ROLE_IN_SESSION('RL_PII_GEO_FULL_AR')
    OR NOT IS_ROLE_IN_SESSION('FR_COUNTRY_DIRECTOR')
    OR EXISTS (
        SELECT 1 FROM GOVERNANCE.POLICIES.RLS_COUNTRY_ACCESS m
        WHERE m.USER_NAME = CURRENT_USER()
          AND m.ALLOWED_COUNTRY_CODE = COUNTRY_CODE
    );

-- Asocia cada política a su tag. RESTRICTIVE es el valor por defecto; se escribe por claridad.
-- Los alias de firma cubren tablas que nombran la columna de otra forma.
ALTER TAG GOVERNANCE.TAGS.RLS_BRANCH_SCOPE
    SET ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_BRANCH
    ON (BRANCH_ID NUMBER), (HOME_BRANCH_ID NUMBER) RESTRICTIVE;

ALTER TAG GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE
    SET ROW ACCESS POLICY GOVERNANCE.POLICIES.RAP_COUNTRY
    ON (COUNTRY_CODE VARCHAR), (COUNTRY VARCHAR) RESTRICTIVE;

-- Etiqueta los esquemas SILVER y GOLD. Toda tabla y vista de ellos hereda los tags.
ALTER SCHEMA PROD_ACME.SILVER SET TAG GOVERNANCE.TAGS.RLS_BRANCH_SCOPE = 'branch',
                                       GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE = 'country';
ALTER SCHEMA PROD_ACME.GOLD   SET TAG GOVERNANCE.TAGS.RLS_BRANCH_SCOPE = 'branch',
                                       GOVERNANCE.TAGS.RLS_COUNTRY_SCOPE = 'country';
```

**Por qué etiquetar los esquemas.** Los tags puestos en un esquema los heredan las tablas y vistas creadas después, incluidas las dynamic tables recreadas con `CREATE OR REPLACE`. Esto elimina el problema de tiempos de etiquetar las tablas antes de construir las capas. RAW y BRONZE no se etiquetan porque solo los roles de ingeniería de datos y riesgo pueden leerlos.

**Privilegios.** `FR_BANK_ADMIN` tiene `APPLY ROW ACCESS POLICY` y `APPLY TAG` sobre la cuenta, y es dueño de los tags y las políticas. Asociar una política a un tag, o etiquetar un esquema, requiere `APPLY ROW ACCESS POLICY`; etiquetar una tabla requiere `APPLY TAG` o `APPLY` sobre el tag.

**Notas operativas**

- El mismo rol administrador debe asignar los valores de los tags y ser dueño de las políticas. Si otro rol es dueño de la asignación del tag, el dueño del esquema no puede cambiar el valor del tag hasta que se desasocie la política del tag y se vuelva a asociar.
- Un tag no se puede eliminar mientras tenga una política, y una política no se puede eliminar mientras esté asociada a un tag. Primero se ejecuta `ALTER TAG ... UNSET ROW ACCESS POLICY`.
- Para cambiar la política de un tag, es preferible `ALTER TAG ... SET ROW ACCESS POLICY <nueva> FORCE` en lugar de desasociar y asociar, porque entre ambas sentencias los datos quedan sin protección.
- Las políticas de acceso a filas se combinan con las de enmascaramiento, proyección, agregación y joins de las mismas tablas; el resultado de la consulta refleja todas.
- Verifica la cobertura con `SNOWFLAKE.ACCOUNT_USAGE.POLICY_REFERENCES` y con el control de la sección 4.4 que busca tablas etiquetadas sin columna coincidente.

### 6.5 Política de agregación - basada en tags

La agregación usa [políticas de agregación basadas en tags](https://docs.snowflake.com/en/user-guide/tag-based-aggregation-policies) (Enterprise Edition o superior). La política se asocia a un tag con `ALTER TAG ... SET AGGREGATION POLICY`, y toda consulta sobre una tabla protegida debe agrupar las filas en grupos que cumplan el tamaño mínimo de la política. Los grupos más pequeños se suprimen.

**Reglas de diseño tomadas de la documentación**

| Regla | Consecuencia en esta demo |
|---|---|
| Un tag solo puede tener una política de agregación, aunque se use otra clave de entidad. | Un solo tag, `AGG_CUSTOMER_LEVEL`. |
| Un tag con política de enmascaramiento no puede recibir también una política de agregación. | `AGG_CUSTOMER_LEVEL` es distinto de `PII_CATEGORY`. |
| `ENTITY KEY` hace que Snowflake cuente valores distintos de la clave en cada grupo, no filas. Si la tabla no tiene la columna clave, la política no se aplica en esa tabla. | La clave de entidad es `CUSTOMER_ID`, por lo que un grupo necesita al menos 10 clientes distintos. Las tablas sin `CUSTOMER_ID` (los marts ya agregados) no se ven afectadas. |
| Con varias claves de entidad en una misma sentencia, todas las columnas clave deben existir en la tabla. | Solo se usa una clave. |
| La misma política en varios tags con la misma clave de entidad se aplica una sola vez. Políticas distintas con la misma clave de entidad en una tabla producen un error en ejecución. | Solo se usa una política y una clave de entidad. |
| Una política asociada directamente a una tabla prevalece solo si sus claves de entidad son idénticas; en caso contrario se aplican ambas. | No se asocian políticas de agregación directamente. |

**Objetos** (en `GOVERNANCE`, propiedad de `FR_BANK_ADMIN`)

| Objeto | Nombre | Propósito |
|---|---|---|
| Tag | `GOVERNANCE.TAGS.AGG_CUSTOMER_LEVEL` | Marca los datos con una fila por cliente o por evento de cliente |
| Política | `GOVERNANCE.POLICIES.AP_CUSTOMER_MIN10` | Exige 10 clientes distintos por grupo a `FR_CUSTOMER_SERVICE_JUNIOR`; sin restricción para los demás roles |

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

-- Etiqueta todo el esquema GOLD. Se aplica a las tablas con CUSTOMER_ID; los marts sin ella no se ven afectados.
ALTER SCHEMA PROD_ACME.GOLD SET TAG GOVERNANCE.TAGS.AGG_CUSTOMER_LEVEL = 'customer_level';
```

**Notas operativas**

- El ejemplo de la documentación que usa el valor del tag lo lee nombrando una tabla concreta, por eso esta política decide solo por rol. El alcance se controla con el lugar donde se pone el tag y con la clave de entidad.
- La política evalúa `CURRENT_ROLE()`, como en los ejemplos de la documentación.
- Privilegios: `FR_BANK_ADMIN` tiene `APPLY AGGREGATION POLICY` y `APPLY TAG` sobre la cuenta. Aplican las reglas operativas comunes de la sección 6.4.

### 6.6 Política de joins - basada en tags

El control de joins usa [políticas de join basadas en tags](https://docs.snowflake.com/en/user-guide/tag-based-join-policies) (Enterprise Edition o superior). La política se asocia a un tag con `ALTER TAG ... SET JOIN POLICY`. Cuando un rol cubierto por la política consulta una tabla protegida, la consulta debe unir la tabla con otra, y `ALLOWED JOIN KEYS` limita qué columnas pueden usarse como columnas de unión.

**Reglas de diseño tomadas de la documentación**

| Regla | Consecuencia en esta demo |
|---|---|
| Un tag solo puede tener una política de join, y una tabla solo puede asociarse a una política de join basada en tag. | Un solo tag, `JOIN_CUSTOMER_AUDIENCE`. |
| Un tag con política de enmascaramiento no puede recibir también una política de join. | `JOIN_CUSTOMER_AUDIENCE` es distinto de `PII_CATEGORY`. |
| Una política de join asociada directamente a una tabla prevalece sobre la basada en tag. | No se asocian políticas de join directamente. |
| `ALLOWED JOIN KEYS (...)` restringe las columnas de unión. | Solo se permiten joins por `CUSTOMER_ID`. |
| El ejemplo de la documentación que usa el valor del tag lo lee nombrando una tabla concreta. | La política decide solo por rol, y el alcance se fija etiquetando tablas individuales. |

**Objetos** (en `GOVERNANCE`, propiedad de `FR_BANK_ADMIN`)

| Objeto | Nombre | Propósito |
|---|---|---|
| Tag | `GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE` | Marca las tablas a nivel de cliente que no deben listarse por sí solas |
| Política | `GOVERNANCE.POLICIES.JP_CUSTOMER_AUDIENCE` | Exige un join a `FR_MARKETING_ANALYST` y `FR_APP_CONSUMER`; sin exigencia para los demás roles |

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

-- Etiqueta las tablas a nivel de cliente una por una (no el esquema), para no afectar a los marts.
ALTER TABLE PROD_ACME.GOLD.DIM_CUSTOMER
    SET TAG GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE = 'audience';
ALTER TABLE PROD_ACME.GOLD.FEAT_CUSTOMER_FEATURES
    SET TAG GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE = 'audience';
```

**Qué significa en la práctica.** Un analista de marketing o una identidad de app no puede ejecutar `SELECT * FROM GOLD.DIM_CUSTOMER`. Debe unir la tabla con otra, por ejemplo una lista de audiencia de campaña, por `CUSTOMER_ID`. Esto impide que los roles que construyen audiencias y sirven la API para socios listen la base de clientes en bloque, sin bloquear el análisis que usa un join.

**Notas operativas**

- Privilegios: `FR_BANK_ADMIN` tiene `APPLY JOIN POLICY` y `APPLY TAG` sobre la cuenta. Aplican las reglas operativas comunes de la sección 6.4.

### 6.7 Cómo se combinan las políticas

Una misma tabla puede tener políticas de distintos tipos a la vez, y el resultado de la consulta refleja su efecto combinado en ejecución. Por ejemplo, `GOLD.DIM_CUSTOMER` está sujeta a enmascaramiento en sus columnas de PII, a filtros de filas por sucursal y país, a un tamaño mínimo de grupo de clientes para el rol junior de atención y a una exigencia de join para los roles de marketing y apps.

| Tipo de política | Tag | Nivel donde se asigna | Roles a los que aplica |
|---|---|---|---|
| Enmascaramiento | `PII_CATEGORY` | Columna | Según el rol de base de datos de PII |
| Acceso a filas | `RLS_BRANCH_SCOPE`, `RLS_COUNTRY_SCOPE` | Esquemas SILVER y GOLD | `FR_BRANCH_MANAGER`, `FR_COUNTRY_DIRECTOR` |
| Proyección | `PROJ_RESTRICTED` | Columna | Todos los roles excepto `FR_RISK_COMPLIANCE`, `FR_DATA_ENGINEER` |
| Agregación | `AGG_CUSTOMER_LEVEL` | Esquema GOLD | `FR_CUSTOMER_SERVICE_JUNIOR` |
| Join | `JOIN_CUSTOMER_AUDIENCE` | Dos tablas GOLD | `FR_MARKETING_ANALYST`, `FR_APP_CONSUMER` |

### 6.8 Clasificación de datos y auditoría

- La clasificación de datos sensibles se ejecuta sobre RAW con `SYSTEM$CLASSIFY` (o con el flujo de clasificación de `data-governance`). Los resultados se guardan en `GOVERNANCE.LOGS.CLASSIFICATION_RESULTS`.
- El historial de accesos se consulta desde `SNOWFLAKE.ACCOUNT_USAGE.ACCESS_HISTORY` en un dashboard de gobierno.

## 7. Capa semántica e IA

- Vista semántica `GOLD.SV_ACME_BANKING` sobre los hechos, dimensiones y marts de GOLD. Las métricas incluyen depósitos totales, margen financiero neto, gasto con tarjeta, ratio de morosidad (NPL), valor del pipeline de ventas, ROI de campañas y tasa de fuga.
- Servicio Cortex Search `GOLD.CS_COMPLAINTS` sobre descripciones de reclamos y artículos de FAQ (`GOVERNANCE.SEED.FAQ`).
- Agente Cortex `AGENT_ACME_BANKING`, que usa la vista semántica para preguntas estructuradas y el servicio de búsqueda para texto de políticas y reclamos. Las consultas verificadas se curan para las 20 preguntas de negocio principales.

## 8. Consumidores

| Consumidor | Tecnología | Fuente | Acceso |
|---|---|---|---|
| Dashboards ejecutivo, finanzas, ventas, marketing, riesgo | Dashboards AI/BI | GOLD | Según rol |
| Informe trimestral para el directorio | HTML autocontenido (reglas de html-authoring) | GOLD exportado a JSON en tiempo de construcción | Se comparte como archivo; sin llamadas de red en ejecución |
| App para gerentes de sucursal | Streamlit en Snowflake, container runtime | GOLD, RLS | `FR_BRANCH_MANAGER` |
| API para socios e interna | App SAR (FastAPI) con `APPLICATION SERVICE` | GOLD | `FR_APP_CONSUMER` |
| Preguntas y respuestas de negocio | Agente Cortex | Vista semántica y Cortex Search | `FR_APP_CONSUMER` |
| Scores de fuga e impago | Modelo Snowpark ML y procedimiento de scoring | Tablas FEAT | `FR_DATA_SCIENTIST` |

### 8.1 Dashboards AI/BI (`sql/dashboards/`)

Un archivo por dashboard, 8 tiles cada uno, escritos como `SELECT` simples. No
hay DDL: un dashboard se arma en Snowsight (**New Dashboard** y luego un tile
por consulta), así que estos archivos son la fuente de los tiles, no un objeto
desplegable. Cada archivo empieza con `USE ROLE` según su audiencia, porque lo
interesante de la mayoría de los tiles es lo que la capa de gobierno le hace al
resultado para ese rol.

| Archivo | Audiencia | Rol | Lee |
|---|---|---|---|
| `executive_kpis.sql` | Ejecutivos, directorio | `FR_APP_CONSUMER` | `MART_DAILY_KPIS`, `MART_BRANCH_PERFORMANCE` |
| `finance_pl.sql` | CFO, controllers | `FR_CFO_FINANCE` | `MART_FINANCE_PL`, `MART_DAILY_KPIS`, `MART_BRANCH_PERFORMANCE` |
| `sales_pipeline.sql` | Gerentes comerciales | `FR_SALES_MANAGER` | `MART_SALES_PIPELINE`, `DIM_EMPLOYEE` |
| `marketing_roi.sql` | Analistas de marketing | `FR_MARKETING_ANALYST` | `MART_MARKETING_ROI` |
| `risk_compliance.sql` | Riesgo y cumplimiento | `FR_RISK_COMPLIANCE` | `MART_RISK_COMPLIANCE`, `FCT_AML_ALERTS`, `DIM_CUSTOMER` |

La demo de gobierno está incorporada en los tiles, no añadida aparte:

- **Filtrado de filas.** Ejecutar cualquier tile de `executive_kpis.sql` como
  `FR_APP_CONSUMER` y luego como `FR_BRANCH_MANAGER`. Los números se reducen a
  las sucursales mapeadas del gerente porque `RAP_BRANCH` filtra el mart. Ningún
  tile menciona una sucursal.
- **Enmascaramiento de columnas.** El tile 7 de `risk_compliance.sql` lista
  clientes con nombre detrás de alertas AML abiertas: `FR_RISK_COMPLIANCE` tiene
  `RL_DB_DDM_FULL_AR` y por eso los lee. El mismo tile como `FR_CFO_FINANCE`
  devuelve las mismas filas con los nombres enmascarados: la política está en la
  columna, no en el dashboard.
- **Cuasi-identificadores.** `sales_pipeline.sql` lee `DIM_EMPLOYEE`, cuyos
  nombres y correos llevan `QUASI_ID`, así que un gerente comercial ve el
  cumplimiento por ejecutivo con nombre y correo parcialmente enmascarados.
- **Política de join.** `marketing_roi.sql` trabaja solo sobre un mart
  preagregado sin `CUSTOMER_ID`. Contrastar el tile 8 con un
  `SELECT * FROM DIM_CUSTOMER` directo con ese rol, que la política de join
  bloquea.

Tres notas de corrección que van en los encabezados de los archivos: todos los
importes de finanzas usan las columnas `*_USD` porque el libro mayor tiene diez
monedas locales; el ROI de marketing se recalcula desde ingresos y presupuesto
al nivel mostrado, ya que el mart reparte el presupuesto de una campaña entre
países y sumar ROI entre filas no significa nada; y el ratio NPL se recalcula
desde las columnas USD para que cada mes quede ponderado por su saldo
pendiente en lugar de promediar un ratio.

### 8.2 App para gerentes de sucursal (`streamlit/branch_manager/`)

`PROD_ACME.GOLD.ACME_BRANCH_MANAGER`, desplegada con `snow streamlit deploy`
a partir de `snowflake.yml`. Archivos: `streamlit_app.py`, `snowflake.yml`,
`setup.sql`.

La app no contiene lógica de control de acceso. Sus consultas leen `GOLD` sin
ningún predicado que limite las sucursales que puede ver quien la abre; el
filtrado lo hacen `RAP_BRANCH` y `RAP_COUNTRY`. El selector de sucursal se
llena desde `DIM_BRANCH`, así que un gerente mapeado a dos sucursales ve dos
opciones.

Esto exige **restricted caller's rights**, con tres restricciones duras:

- **Solo container runtime.** `runtime_name: SYSTEM$ST_CONTAINER_RUNTIME_PY3_11`
  con `compute_pool: SYSTEM_COMPUTE_POOL_CPU`. En un warehouse runtime la app
  corre con los derechos del propietario, `CURRENT_USER()` dentro de la política
  resuelve al propietario de la app y todos ven sus filas. Una versión en
  warehouse runtime de esta app no puede demostrar RLS.
- **Caller grants.** La app no puede usar un privilegio de quien la abre salvo
  que un administrador lo permita: `GRANT CALLER USAGE` sobre la base de datos,
  el esquema y el warehouse, y `GRANT INHERITED CALLER SELECT ON ALL DYNAMIC
  TABLES IN SCHEMA PROD_ACME.GOLD`, todo al rol propietario de la app.
  Otorgarlos requiere `MANAGE CALLER GRANTS ON ACCOUNT`.
- **El rol por defecto del espectador.** Una sesión de caller's rights usa el
  `DEFAULT_ROLE` del usuario, no el rol seleccionado en Snowsight, y los roles
  secundarios quedan inactivos salvo que la app ejecute `USE SECONDARY ROLES`.
  Por eso la demo usa dos usuarios persona creados con
  `DEFAULT_ROLE = FR_BRANCH_MANAGER` y `DEFAULT_SECONDARY_ROLES = ()`:
  `ANA_BOGOTA` (las dos sucursales de Bogotá) y `CARLOS_MEDELLIN` (las dos de
  Medellín).

Las conexiones se crean al inicio del script, antes de cualquier widget: el
token del espectador que respalda la sesión de caller's rights se emite una vez
por sesión de la app y vale dos minutos. Los resultados de las consultas del
espectador **no** se cachean (`ttl=0`); `conn.query` cachea entre sesiones por
defecto, lo que entregaría las filas de un gerente a otro.

La pestaña «Access evidence» ejecuta el mismo `COUNT(*)` por ambas conexiones
en paralelo: con owner's rights devuelve 150 sucursales y con caller's rights
solo las sucursales mapeadas al espectador.

**Arranque en frío.** La app corre como un servicio SPCS sobre un compute pool
con `AUTO_SUSPEND_SECS = 600`. Si el pool quedó inactivo, la primera apertura
tiene que aprovisionar un nodo y arrancar el servicio, y mientras eso ocurre
Snowsight muestra *«Unable to connect to the Snowflake backend. The SPCS service
for this app may have been deleted.»* Ese mensaje engaña: no se borró nada y la
app carga cuando el nodo está listo (el pool pasa de `IDLE` con
`active_nodes = 0` a `ACTIVE` con `active_nodes = 1`). Confirmado el 2026-12-02.
Antes de una demo en vivo, abrir la app unos minutos antes para calentarla, o
ampliar la ventana con
`ALTER COMPUTE POOL SYSTEM_COMPUTE_POOL_CPU SET AUTO_SUSPEND_SECS = 3600`,
teniendo en cuenta que ese pool es compartido y de `ACCOUNTADMIN`, así que un
pool dedicado es la opción más limpia si otras cargas lo usan.

Verificado el 2026-12-02: el historial de consultas muestra las consultas de la
app ejecutándose como `ANA_BOGOTA` con `FR_BRANCH_MANAGER` (caller's rights)
junto al usuario de servicio de la plataforma con `SYSADMIN` (owner's rights)
para la pestaña de evidencia.

## 9. Orquestación

| Trabajo | Mecanismo | Programación |
|---|---|---|
| Generación sintética | `CALL GOVERNANCE.UTILS.GEN_ACME_DATA(...)` | Manual, una vez |
| RAW a BRONZE | Grafo de tasks con streams | Cada 30 minutos (demo) |
| Dynamic tables de SILVER | `TARGET_LAG = DOWNSTREAM`, movidas por GOLD | Bajo demanda |
| Dynamic tables de GOLD | `TARGET_LAG = '1 hour'` | Continuo |
| Scoring de fuga | Task que llama a `SCORE_CUSTOMERS` | Semanal |
| Validación | Task que llama a `VALIDATE_ACME()` y guarda los resultados | Diario |

## 10. Orden de ejecución

0. `00_platform_setup.sql` - base de datos, esquemas, warehouses, roles funcionales, grants.
1. `00_governance_setup.sql` - tablas semilla y de logs, tags, enmascaramiento, políticas de proyección, agregación y join (las políticas RLS y el tagging de esquemas van en el paso 7).
2. `01_raw_ddl.sql` - las 30 tablas RAW, tags de PII y proyección en columnas, tags de sensibilidad por tabla.
3. `02_generate_data.sql` - crea `GEN_ACME_DATA` y `VALIDATE_ACME`, ejecuta una prueba al 2 % y luego la carga completa.
4. `03_bronze_streams_tasks.sql` - streams y tasks de RAW a BRONZE.
5. `04_silver_dynamic_tables.sql` - dynamic tables de SILVER (`DOWNSTREAM`).
6. `05_gold_dynamic_tables.sql` - dimensiones, hechos, marts y tabla de features de GOLD (`1 hour`).
7. `06_rls_and_policies.sql` - tags de RLS, tablas de mapeo, políticas de acceso a filas, asociación de los tags de agregación y join, y `VALIDATE_ACME_GOVERNANCE()`.
8. `07_semantic_view_and_agent.sql` - vista semántica, servicio Cortex Search y agente.
9. `08_ml_churn.ipynb` - entrenamiento y scoring.
10. Consumidores: `dashboards/`, `html_report/`, `streamlit/`, `sar/`. Para la
    app de gerentes de sucursal, ejecutar las secciones 1-4 de
    `streamlit/branch_manager/setup.sql`, luego `snow streamlit deploy --replace`
    desde ese directorio, y después las secciones 5-6.

## 11. Pendientes

- SILVER y GOLD usan dynamic tables en lugar de dbt (decidido el 2026-11-30): menos piezas móviles, sin paso de despliegue y mantenimiento incremental automático de los hechos de un millón de filas. Una versión con dbt de las mismas capas sería una demo aparte.
- Las dimensiones son tipo 1 hasta que el generador produzca cambios en las filas de origen; SCD2 requeriría una dynamic table de incrementalización personalizada.
- El control 8 de validación debe eximir a `DIM_PRODUCT`, que no tiene columna de geografía y por tanto no queda cubierta por las políticas de acceso a filas.
- Conteos de filas tal como quedó desplegado el 2026-12-01 (seed 42, 2021-01-01 a 2026-11-25): RAW y BRONZE 7,218,203 filas en 30 tablas cada uno, SILVER 19 dynamic tables, GOLD 20.
  - Con 1,000,000 cada una: `FCT_TRANSACTIONS`, `FCT_CARD_TRANSACTIONS`, `FCT_GL_ENTRIES`, `FCT_CAMPAIGN_EVENTS`.
  - `FCT_FX_CONVERSIONS` 200,000; `INT_ACCOUNTS` 180,000; `INT_CARDS` 120,000; `FCT_LOAN_PAYMENTS` 569,405; `INT_KYC_REVIEWS` y `DIM_CUSTOMER` 100,000; `INT_CONTRACTS` 70,000; `INT_SUPPORT_TICKETS` e `INT_LOANS` 60,000; `FCT_OPPORTUNITIES` 40,000; `INT_COMPLAINTS` 9,000; `FCT_AML_ALERTS` 8,000; `DIM_EMPLOYEE` 2,000; `DIM_BRANCH` 150; `DIM_PRODUCT` 45.
  - Marts: `MART_DAILY_KPIS` 275,887; `MART_MARKETING_ROI` 44,419; `MART_FINANCE_PL` 39,862; `MART_SALES_PIPELINE` 25,197; `MART_RISK_COMPLIANCE` 10,518; `MART_BRANCH_PERFORMANCE` 150. `FEAT_CUSTOMER_FEATURES` 100,000.
  - Dos desviaciones respecto a los objetivos de la sección 3, ambas esperadas: `FCT_LOAN_PAYMENTS` tiene 569,405 en lugar de 1,000,000 porque solo hay pagos de cuotas vencidas antes de la fecha final, e `INT_CONSENT` tiene 249,923 en lugar de 250,000 porque conserva una fila vigente por cliente y canal.
- Los controles 8 a 12 los implementa `VALIDATE_ACME_GOVERNANCE()` en el paso 7; `VALIDATE_ACME()` los sigue reportando como PENDING por diseño.
- Los pasos 0 a 4 se ejecutaron correctamente el 2026-11-30: plataforma, gobierno, DDL de RAW, la carga completa de datos y la capa BRONZE con sus streams y su task graph. `VALIDATE_ACME()` devuelve 0 violaciones en los controles 1 a 7 y los conteos de filas coinciden con los objetivos.
- Correcciones detectadas en esa primera ejecución, ya aplicadas a los scripts: `ROWS` es palabra reservada y no puede ser alias de columna; `COMMENT` debe ir antes de `EXECUTE AS` en `CREATE PROCEDURE`; `TIMESTAMP_NTZ '...'` no es sintaxis válida de literal con tipo (usar `::TIMESTAMP_NTZ`); el paso de eventos de campaña se reescribió con un equi-join por (canal, posición de campaña) en lugar de un join por rango `BETWEEN`, lo que bajó la prueba al 2 % de 16 a 2 minutos.
