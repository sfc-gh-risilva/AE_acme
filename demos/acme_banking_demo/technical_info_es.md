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
| Semántica | `GOLD` | 46 vistas semánticas nativas `SV_<ÁREA>_<TEMA>` sobre las tablas de GOLD (sección 7) | `CREATE SEMANTIC VIEW`, `sql/07_semantic_views.sql` |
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
| `FIN_BUDGETS` | ~10,500 | `(BRANCH_ID, PERIOD)` | Presupuesto mensual de ingresos y gastos por sucursal, en USD. Reiniciado según el ritmo de la sucursal por `07b_data_fixes.sql`. |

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
- **El determinismo decide el modo de refresco.** El refresco incremental exige expresiones deterministas en la lista SELECT; `CURRENT_DATE` y `CURRENT_TIMESTAMP` solo se admiten dentro de `WHERE`, `HAVING` y `QUALIFY`. Una sola columna así pasa la tabla a FULL y, como una dynamic table en FULL no expone change tracking, todas las tablas downstream también quedan en FULL. Por eso SILVER no contiene ningún `CURRENT_DATE()` y se mantiene incremental, lo cual importa porque ahí están las tablas de millones de filas. Las columnas «a la fecha» (`AGE_YEARS`, `TENURE_MONTHS`, `DAYS_SINCE_LAST_TRANSACTION`, `IS_CHURNED`) se derivan en las dimensiones de GOLD, que corren en FULL por diseño y son pequeñas. Desde el 2026-12-04 se miden desde el último día de transacciones del conjunto de datos (el CTE `ref_date` de `DIM_CUSTOMER` y las ventanas de 90 días de `FEAT_CUSTOMER_FEATURES`), no desde `CURRENT_DATE()`, para que la fuga no se desplace con el tiempo; `YEARS_OPEN` y la antigüedad de empleados siguen usando `CURRENT_DATE()`. Un cliente está en fuga si está cerrado o inactivo 365 días (cerca de 22 por ciento; la ventana original de 90 días marcaba 55 por ciento porque los clientes transaccionan unas diez veces en seis años), y en riesgo entre 180 y 365 días. `IS_NON_PERFORMING` lee el estado del préstamo que el generador ya fijó, en lugar de recalcular la morosidad contra hoy.
- **Políticas de acceso a filas y refresco incremental.** Una dynamic table que lee una tabla protegida incorpora la política en su propia consulta. Las políticas que consultan una tabla (aquí las tablas de mapeo RLS) mantienen incremental esa consulta solo si son transparentes (pass-through) para el rol de refresco, y Snowflake lo reconoce a través de funciones permitidas como `IS_ROLE_IN_SESSION`, no de `IS_DATABASE_ROLE_IN_SESSION`. Incidente del 2026-12-02: con una búsqueda `EXISTS` correlacionada y solo el bypass por rol de base de datos, `INT_CUSTOMERS` e `INT_EMPLOYEES` fallaron (`Change tracking is not supported on queries with correlated subquery expressions`), las otras 17 tablas de SILVER se suspendieron automáticamente y SILVER quedó congelado hasta el 2026-12-04. Las políticas ahora empiezan con `IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')`, el rol de refresco, y usan una búsqueda `IN (SELECT ...)` no correlacionada. Verificado el 2026-12-04: las 19 tablas de SILVER están `INCREMENTAL` y activas, junto con los 9 hechos de GOLD y `DIM_PRODUCT` (29 incrementales, 8 FULL por diseño, 2 ADAPTIVE). Tras cambiar una política, revisa `DYNAMIC_TABLE_REFRESH_HISTORY` con `ERROR_ONLY => TRUE`: `refresh_mode` sigue en `INCREMENTAL` en una tabla que ya no puede refrescarse.
- **Cuatro tablas de GOLD son terminales y nada downstream las consume:** `DIM_PRODUCT`, `DIM_EMPLOYEE` y los marts. Se refrescan con su propio lag de 1 hora, así que se llenan solas, pero una construcción manual completa debe refrescarlas de forma explícita o quedan vacías. `DIM_PRODUCT` tampoco alimenta nada, por lo que `SILVER.INT_CONTRACTS` (su única entrada que ninguna otra tabla lee) queda vacía hasta que `DIM_PRODUCT` se refresque.
- **Geografía en todas las tablas.** Cada tabla de SILVER y GOLD lleva `BRANCH_ID` y `COUNTRY_CODE` para que las políticas de acceso a filas basadas en tags resuelvan (sección 6.4). `DIM_PRODUCT` es la única excepción, porque un producto no tiene geografía; el control 8 de validación la exime.
- **Las dimensiones son tipo 1.** El generador trunca y recarga en lugar de actualizar filas, así que no hay historial de cambios con el que construir versiones. SCD2 sería posible con una dynamic table de incrementalización personalizada (`REFRESH USING (MERGE INTO SELF ...)`) cuando la fuente produzca cambios.
- **Identidad del refresco.** Las dynamic tables se refrescan con su propietario, `FR_DATA_ENGINEER`, que tiene `RL_DB_DDM_FULL_AR`. Por eso SILVER y GOLD almacenan valores sin enmascarar y los tags de PII propagados los enmascaran en el momento de la consulta.
- **Moneda.** SILVER conserva el importe local y el importe en USD; GOLD es solo USD, porque los totales entre países no significan nada en monedas mezcladas. `INT_LOAN_PAYMENTS` deriva aquí sus importes en USD, ya que `LND_LOAN_PAYMENTS` no tiene columna de moneda propia.
- **Conciliación.** Las reglas de la sección 4.3 las verifica `VALIDATE_ACME()` sobre RAW; las consultas de verificación al final de cada script comparan los conteos y totales en USD de SILVER y GOLD contra BRONZE.

### 5.3 Snowpark

- `GOVERNANCE.UTILS.GEN_ACME_DATA` (generador, handler Python).
- `GOLD.FEAT_CUSTOMER_FEATURES` (tabla de features, construida como dynamic table en `sql/05_gold_dynamic_tables.sql`).
- **Planeado, aún no implementado:** `ML.CHURN_MODEL` (entrada en el model registry entrenada con un notebook de Snowpark ML), `GOVERNANCE.UTILS.SCORE_CUSTOMERS(P_AS_OF DATE)` (procedimiento que escribiría `GOLD.MART_CUSTOMER_SCORES`), y la UDF `GOVERNANCE.UTILS.MASK_ACCOUNT_NUMBER(VARCHAR)`. Ninguno existe todavía en los scripts SQL.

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
| `FR_LENDING_OFFICER` | Funcional | Oficiales de préstamos |
| `FR_CARDS_ANALYST` | Funcional | Analistas de tarjetas |
| `FR_CUSTOMER_INSIGHTS_ANALYST` | Funcional | Analistas de insights de clientes |
| `FR_DATA_SCIENTIST` | Funcional | Científicos de datos |
| `FR_APP_CONSUMER` | Funcional | Ejecutivos, `SVC_SAR_APP`, `SVC_AGENT` |

Otorgamientos:

| Rol funcional | Roles de base de datos |
|---|---|
| `FR_RISK_COMPLIANCE` | `RL_DB_DDM_FULL_AR`, `RL_DB_RO_AR`, `RL_PII_GEO_FULL_AR` |
| `FR_CFO_FINANCE` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` |
| `FR_BRANCH_MANAGER` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR`, `RL_SC_SILVER_RO_AR` (filas limitadas por `RLS_BRANCH_SCOPE`) |
| `FR_COUNTRY_DIRECTOR` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR`, `RL_SC_SILVER_RO_AR` (filas limitadas por `RLS_COUNTRY_SCOPE`) |
| `FR_SALES_MANAGER` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` |
| `FR_MARKETING_ANALYST` | `RL_SC_GOLD_RO_AR` (sin roles PII: valores enmascarados) |
| `FR_CUSTOMER_SERVICE_JUNIOR` | `RL_SC_GOLD_RO_AR` |
| `FR_LENDING_OFFICER` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` (nuevo, sección 8.1 de `08_agents_setup.sql`) |
| `FR_CARDS_ANALYST` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` (nuevo, sección 8.1 de `08_agents_setup.sql`) |
| `FR_CUSTOMER_INSIGHTS_ANALYST` | `RL_DB_PART_AR`, `RL_SC_GOLD_RO_AR` (nuevo, sección 8.1 de `08_agents_setup.sql`) |
| `FR_DATA_SCIENTIST` | `RL_SC_GOLD_RO_AR`, `RL_SC_SILVER_RO_AR`, `RL_SC_ML_RW_AR` |
| `FR_APP_CONSUMER` | `RL_SC_GOLD_RO_AR` |
| `FR_DATA_ENGINEER` | `RL_DB_RW_AR`, `RL_DB_DDM_FULL_AR` (necesario para las cargas), `RL_PII_GEO_FULL_AR` (otorgado en `06`) |

Los permisos se verificaron el 2026-12-04 con `SNOWFLAKE.ACCOUNT_USAGE.GRANTS_TO_ROLES`. Las lecturas de SILVER y GOLD se otorgan con los roles de esquema `RL_SC_<ESQUEMA>_RO_AR`, no con `RL_DB_RO_AR`; solo `FR_RISK_COMPLIANCE` lee toda la base.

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
- El rol de refresco va primero: `IS_ROLE_IN_SESSION('FR_DATA_ENGINEER')` hace la política transparente para los refrescos de las dynamic tables, lo que mantiene incrementales a SILVER y a los hechos de GOLD (sección 5.2). Mantén esa cláusula primera y sobre una función permitida.
- Los roles que no tienen ni `FR_BRANCH_MANAGER` ni `FR_COUNTRY_DIRECTOR` quedan sin filtrar por la cláusula `NOT IS_ROLE_IN_SESSION(...)`.
- `FR_BRANCH_MANAGER` solo ve las filas cuyo `BRANCH_ID` está mapeado al usuario actual en `RLS_BRANCH_ACCESS`. Un gerente sin mapeo no ve ninguna fila.
- `FR_COUNTRY_DIRECTOR` solo ve las filas cuyo `COUNTRY_CODE` está mapeado al usuario actual en `RLS_COUNTRY_ACCESS`. Un director sin mapeo no ve ninguna fila.
- Los demás roles funcionales (CFO, ventas, marketing, ciencia de datos, consumidor de apps) no tienen restricción de filas; se limitan con enmascaramiento, proyección, agregación y política de joins.
- El mapeo es por usuario, porque muchos gerentes comparten un mismo rol funcional. Los roles se evalúan con `IS_ROLE_IN_SESSION`, de modo que los roles secundarios no eluden el filtro.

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

- 46 vistas semánticas nativas en `PROD_ACME.GOLD` (`sql/07_semantic_views.sql`, ejecutado el 2026-12-04), con nombre `SV_<ÁREA>_<TEMA>`: cinco por área (REF, CUS, FIN, LND, CRD, SLS, MKT, RSK, SUP) más `SV_EXEC_BANK_360`. Incluyen 64 consultas verificadas. Las crea `FR_DATA_ENGINEER`; `RL_SC_GOLD_RW_AR` tiene `CREATE SEMANTIC VIEW` y `RL_SC_GOLD_RO_AR` tiene `SELECT` sobre vistas semánticas futuras. Las políticas de enmascaramiento, acceso a filas, agregación y unión de las tablas GOLD aplican a toda consulta, por lo que cada rol solo ve lo que le corresponde.
- Cada vista responde preguntas de un tema. Se consulta a Cortex Analyst o al agente en lenguaje natural y la vista aporta métricas, dimensiones y comparaciones de tiempo:

**Referencia** (`REF_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_REF_PRODUCT_CATALOG` | DIM_PRODUCT | Adopción de cada producto: cuentas, saldos, préstamos, tarjetas, contratos y spread promedio, por familia y categoría. |
| `SV_REF_BRANCH_NETWORK` | DIM_BRANCH | Tamaño y salud de cada sucursal: clientes, depósitos, préstamos, relación préstamo/depósito, fuga, productividad del personal y presupuestos, por ciudad, país y región. |
| `SV_REF_PRODUCT_ADOPTION_BY_GEO` | FCT_TRANSACTIONS + DIM_PRODUCT | Dónde y cómo se usa cada producto: cantidad y volumen de transacciones por familia de producto, país, región, canal y mes. |
| `SV_REF_FX_PRICING` | FCT_FX_CONVERSIONS | Precios de cambio de divisas: conversiones, volumen, spread aplicado e ingreso por spread por par de monedas, canal, país y mes, con variación MoM y YoY. |
| `SV_REF_ORG_STRUCTURE` | DIM_EMPLOYEE | Dotación por cargo, departamento, gerente, antigüedad y sucursal, con antigüedad promedio y tamaño de equipo. |

**Clientes** (`CUS_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_CUS_CUSTOMER_360` | DIM_CUSTOMER | Cliente 360: clientes, depósitos, préstamos, productos, score crediticio, antigüedad y fuga por segmento, geografía y sucursal, más concentración de depósitos. |
| `SV_CUS_CHURN` | FEAT_CUSTOMER_FEATURES | Quién se fugó o está en riesgo, según comportamiento a 90 días, profundidad de productos, fricción de servicio y banda de crédito. |
| `SV_CUS_SEGMENTATION` | DIM_CUSTOMER | Niveles de valor del cliente y penetración de venta cruzada (préstamo, tarjeta, moneda extranjera) por banda de ingreso, edad y geografía. |
| `SV_CUS_CONSENT_PRIVACY` | DIM_CUSTOMER | Cobertura de consentimientos: clientes con y sin consentimiento activo por segmento, país e idioma. |
| `SV_CUS_ACQUISITION` | DIM_CUSTOMER | Clientes nuevos por mes, trimestre y año por segmento, país y sucursal, con retención y crecimiento acumulado. |

**Finanzas** (`FIN_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_FIN_PL` | MART_FINANCE_PL | Créditos, débitos y movimiento neto mensual del libro mayor por país, sucursal y cuenta, con MoM y YoY. Solo cuentas de depósitos, no es un estado de resultados completo. |
| `SV_FIN_BRANCH_BUDGET` | MART_BRANCH_PERFORMANCE | Resultados de sucursal contra presupuesto: ingresos, bandas de cumplimiento, costo/ingreso presupuestado, depósitos, préstamos e indicadores de servicio. |
| `SV_FIN_DAILY_KPIS` | MART_DAILY_KPIS | KPIs diarios del banco: flujos, mezcla de ingresos, gasto con tarjeta, divisas, cobros de préstamos y pagos atrasados, con MoM y YoY. |
| `SV_FIN_TRANSACTIONS` | FCT_TRANSACTIONS | Entradas, salidas y mezcla de canales de las transacciones por categoría, moneda, familia de producto, segmento y geografía. |
| `SV_FIN_GL_DETAIL` | FCT_GL_ENTRIES | Vista de contraloría del libro mayor: asientos por cuenta, tipo, lado, moneda, mes y sucursal, con verificación de balance y detección de variaciones. |

**Créditos** (`LND_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_LND_PORTFOLIO` | DIM_CUSTOMER | Cartera de préstamos por segmento, banda de crédito y geografía: deudores, saldo, exposición morosa y relación préstamo/depósito. |
| `SV_LND_REPAYMENT` | FCT_LOAN_PAYMENTS | Comportamiento de pago: capital e intereses pagados, pagos a tiempo y atrasados, tramos de mora y días de atraso. |
| `SV_LND_ASSET_QUALITY` | MART_RISK_COMPLIANCE | Calidad de activos por mes de originación, país y sucursal: originaciones, saldo, exposición morosa y ratio NPL (vista por cosecha). |
| `SV_LND_PRODUCT_PROFITABILITY` | FCT_LOAN_PAYMENTS + DIM_PRODUCT | Desempeño de productos de crédito: intereses y capital recibidos, participación de intereses, tasa de atraso y adopción por producto, segmento y geografía. |
| `SV_LND_CUSTOMER_EXPOSURE` | DIM_CUSTOMER + FEAT_CUSTOMER_FEATURES | Exposición de deudores y prioridad de cobranza: préstamos, préstamos morosos, depósitos e historial de atrasos por cliente. |

**Tarjetas** (`CRD_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_CRD_SPEND` | FCT_CARD_TRANSACTIONS | Gasto con tarjeta por tipo, red, categoría de comercio, estado, país y mes, con tasa de aprobación y ticket promedio. |
| `SV_CRD_DISPUTES` | FCT_CARD_TRANSACTIONS | Disputas de tarjeta: tasa de disputa, valor disputado, motivos, resultados y tiempo de resolución. |
| `SV_CRD_MERCHANT` | FCT_CARD_TRANSACTIONS | Análisis de comercios y categorías: gasto, tickets, clientes, participación del gasto y tasa de disputa. |
| `SV_CRD_PORTFOLIO` | DIM_CUSTOMER + FEAT_CUSTOMER_FEATURES | Penetración de tarjetas, tarjetas por titular y actividad a 90 días por segmento, banda de crédito y geografía. |
| `SV_CRD_COUNTRY_TRENDS` | MART_DAILY_KPIS | Tendencias de tarjetas por país y mes: gasto, transacciones, disputas, ticket y participación del total, con MoM y YoY. |

**Ventas** (`SLS_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_SLS_PIPELINE` | MART_SALES_PIPELINE | Pipeline, pipeline ponderado, ganadas, perdidas, tasa de cierre y tamaño de negocio por mes de cierre, familia de producto, origen del lead y geografía. |
| `SV_SLS_REP_PERFORMANCE` | DIM_EMPLOYEE | Resultados de ejecutivos contra meta: monto ganado, bandas de cumplimiento, tasa de cierre y pipeline abierto por empleado, gerente y sucursal. |
| `SV_SLS_LEAD_FUNNEL` | FCT_OPPORTUNITIES | Embudo de lead a venta: oportunidades por etapa, ganadas, perdidas, conversión y ciclo de venta por origen, producto y mes. |
| `SV_SLS_PRODUCT_WINS` | FCT_OPPORTUNITIES | Negocio ganado por producto: monto firmado, contratos, negocio promedio y participación por familia, producto, mes y geografía. |
| `SV_SLS_BRANCH_SALES` | FCT_OPPORTUNITIES + DIM_BRANCH | Comparación de ventas por sucursal: pipeline, ganadas y tasa de cierre junto al tamaño, personal y clientes de la sucursal. |

**Marketing** (`MKT_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_MKT_CAMPAIGN_ROI` | MART_MARKETING_ROI | Embudo y ROI de campañas: impresiones, clics, conversiones, ingresos, CTR y tasa de conversión. Presupuesto y ROI solo son correctos agrupando por campaign_id. |
| `SV_MKT_FUNNEL` | FCT_CAMPAIGN_EVENTS | Embudo de marketing a nivel de evento por campaña, canal, segmento, país y mes, incluyendo alcance. |
| `SV_MKT_CHANNEL_MIX` | FCT_CAMPAIGN_EVENTS | Mezcla y eficiencia de canales: participación de conversiones e ingresos por canal, con ingreso por conversión por región y mes. |
| `SV_MKT_LEAD_ATTRIBUTION` | FCT_OPPORTUNITIES | Atribución de campaña a ventas: oportunidades, ganadas y monto firmado por id de campaña, origen del lead y familia de producto. |
| `SV_MKT_SEGMENT_RESPONSE` | FCT_CAMPAIGN_EVENTS + DIM_CUSTOMER | Quién responde a las campañas: clics, conversiones e ingresos por segmento, banda de crédito y edad, sin exponer ids de cliente. |

**Riesgo y cumplimiento** (`RSK_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_RSK_AML_ALERTS` | FCT_AML_ALERTS | Alertas AML por regla, estado, banda de score, canal y geografía: volumen, alertas abiertas, SAR presentados, falsos positivos y valor disparador. |
| `SV_RSK_COMPLIANCE_MART` | MART_RISK_COMPLIANCE | Posición mensual de cumplimiento por país y sucursal: alertas AML, SAR, reclamos, escalamientos y revisiones KYC y fallas, con MoM y YoY. |
| `SV_RSK_CREDIT_RISK` | FEAT_CUSTOMER_FEATURES | Riesgo de crédito por banda, segmento y geografía: tasa de incumplimiento, exposición de clientes en default, atrasos de pago y score crediticio. |
| `SV_RSK_HIGH_RISK_CUSTOMERS` | FCT_AML_ALERTS + DIM_CUSTOMER | Clientes detrás de alertas AML: cantidad de alertas, SAR y valor disparador junto al perfil del cliente. Los nombres requieren acceso PII sin enmascarar. |
| `SV_RSK_ALERT_OPERATIONS` | FCT_AML_ALERTS | Operación de alertas AML: antigüedad del backlog, alertas abiertas más antiguas, ingreso por mes y conversión a SAR por regla y sucursal. |

**Soporte al cliente** (`SUP_`)

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_SUP_TICKETS` | FCT_SUPPORT_TICKETS | Tickets de soporte por canal, prioridad, tema, segmento y geografía: volúmenes, tickets abiertos, tiempo de atención y clientes atendidos. |
| `SV_SUP_SLA` | FCT_SUPPORT_TICKETS | Cumplimiento de SLA: tasa de cumplimiento, incumplimientos y tiempo de atención por prioridad, canal, sucursal, país y mes. |
| `SV_SUP_BACKLOG` | FCT_SUPPORT_TICKETS | Backlog de soporte abierto y su antigüedad por prioridad, canal y sucursal. |
| `SV_SUP_CUSTOMER_EXPERIENCE` | FEAT_CUSTOMER_FEATURES | ¿El mal servicio se relaciona con la fuga? Tasa de fuga por cantidad de tickets, incumplimientos de SLA y reclamos por cliente. |
| `SV_SUP_CHANNEL_EFFICIENCY` | FCT_SUPPORT_TICKETS | Eficiencia de canales de soporte: participación de tickets, tiempo de atención y tasa de SLA por canal, región y mes. |

**Ejecutivo**

| Semantic view | Source | Qué se obtiene |
|---|---|---|
| `SV_EXEC_BANK_360` | MART_DAILY_KPIS + MART_BRANCH_PERFORMANCE + MART_RISK_COMPLIANCE | Vista ejecutiva del banco: ingresos, flujos, saldos, cumplimiento de presupuesto, fuga, ratio NPL y cumplimiento normativo por mes, país, región y sucursal. |

- Salvedades conocidas: `MART_MARKETING_ROI` repite el presupuesto de la campaña en cada fila de país y sucursal, por lo que presupuesto y ROI solo son correctos agrupando por `campaign_id`; GOLD no tiene OPEX real, así que costo/ingreso usa `OPEX_BUDGET_USD`; las métricas de antigüedad (`SV_RSK_ALERT_OPERATIONS`, `SV_SUP_BACKLOG`) se miden a la fecha actual al consultar.
- Planificado, aún no construido: servicio Cortex Search `GOLD.CS_COMPLAINTS` sobre descripciones de reclamos y artículos de FAQ (`GOVERNANCE.SEED.FAQ`).

### 7.1 Agentes Cortex (`cortex_project/`, `sql/08_agents_setup.sql`)

Un Cortex Agent por área de negocio, basado solo en `cortex_analyst_text_to_sql`, cada uno limitado a las vistas semánticas de su área más las búsquedas REF_ que necesita, ejecutando en `WH_ACME_BI`. Los specs se escriben con `cortex agent-studio agent-write` y quedan en `cortex_project/*.agent.yaml`; escritos pero **aún no desplegados** (`agent-deploy` necesita una sesión externalbrowser/OAuth que este entorno no puede iniciar - Ricardo despliega y ejecuta `sql/08_agents_setup.sql`).

| Agente | Rol | Herramientas (vistas semánticas) |
|---|---|---|
| `AGT_FINANCE` | `FR_CFO_FINANCE` | SV_FIN_PL, SV_FIN_BRANCH_BUDGET, SV_FIN_DAILY_KPIS, SV_FIN_TRANSACTIONS, SV_FIN_GL_DETAIL, SV_REF_FX_PRICING, SV_REF_BRANCH_NETWORK |
| `AGT_LENDING` | `FR_LENDING_OFFICER` (nuevo) | SV_LND_PORTFOLIO, SV_LND_REPAYMENT, SV_LND_ASSET_QUALITY, SV_LND_PRODUCT_PROFITABILITY, SV_LND_CUSTOMER_EXPOSURE, SV_REF_PRODUCT_CATALOG |
| `AGT_CARDS` | `FR_CARDS_ANALYST` (nuevo) | SV_CRD_SPEND, SV_CRD_DISPUTES, SV_CRD_MERCHANT, SV_CRD_PORTFOLIO, SV_CRD_COUNTRY_TRENDS, SV_REF_PRODUCT_CATALOG |
| `AGT_SALES` | `FR_SALES_MANAGER` | SV_SLS_PIPELINE, SV_SLS_REP_PERFORMANCE, SV_SLS_LEAD_FUNNEL, SV_SLS_PRODUCT_WINS, SV_SLS_BRANCH_SALES, SV_REF_PRODUCT_CATALOG, SV_REF_BRANCH_NETWORK, SV_REF_ORG_STRUCTURE |
| `AGT_MARKETING` | `FR_MARKETING_ANALYST` | SV_MKT_CAMPAIGN_ROI, SV_MKT_FUNNEL, SV_MKT_CHANNEL_MIX, SV_MKT_LEAD_ATTRIBUTION, SV_MKT_SEGMENT_RESPONSE, SV_REF_PRODUCT_ADOPTION_BY_GEO |
| `AGT_RISK_COMPLIANCE` | `FR_RISK_COMPLIANCE` | SV_RSK_AML_ALERTS, SV_RSK_COMPLIANCE_MART, SV_RSK_CREDIT_RISK, SV_RSK_HIGH_RISK_CUSTOMERS, SV_RSK_ALERT_OPERATIONS, SV_REF_BRANCH_NETWORK, SV_REF_ORG_STRUCTURE |
| `AGT_CUSTOMER_SUPPORT` | `FR_CUSTOMER_SERVICE_JUNIOR` | SV_SUP_TICKETS, SV_SUP_SLA, SV_SUP_BACKLOG, SV_SUP_CUSTOMER_EXPERIENCE, SV_SUP_CHANNEL_EFFICIENCY, SV_REF_BRANCH_NETWORK |
| `AGT_CUSTOMER_INSIGHTS` | `FR_CUSTOMER_INSIGHTS_ANALYST` (nuevo) | SV_CUS_CUSTOMER_360, SV_CUS_CHURN, SV_CUS_SEGMENTATION, SV_CUS_CONSENT_PRIVACY, SV_CUS_ACQUISITION, SV_REF_PRODUCT_ADOPTION_BY_GEO, SV_REF_BRANCH_NETWORK |

Los agentes viven en `PROD_ACME.GOLD` junto a sus vistas semánticas (`CREATE AGENT` otorgado a `RL_SC_GOLD_RW_AR`, el mismo rol dueño de las vistas semánticas). `FR_APP_CONSUMER` y `FR_BANK_ADMIN` reciben `USAGE` sobre los 8 para visibilidad entre departamentos.

`executive_analyst/` los expone con un chat flotante (`components/agent-chat.tsx`, en todas las páginas, independiente del panel Ask Cortex Analyst de cada página): el usuario elige uno de los 8 agentes y `lib/agent.ts` llama a `POST /api/v2/databases/PROD_ACME/schemas/GOLD/agents/<NAME>:run` (`stream: false`) a través del cliente de caller's rights, el mismo patrón que la integración con Analyst. Necesita `GRANT INHERITED CALLER USAGE ON ALL AGENTS IN SCHEMA PROD_ACME.GOLD` en `setup.sql`, además de los grants por rol de agente de arriba. Aún no verificado en vivo.

- Planificado, aún no construido: un agente ejecutivo transversal sobre `SV_EXEC_BANK_360`, y una herramienta Cortex Search sobre reclamos/FAQ para los agentes de departamento una vez que exista `GOLD.CS_COMPLAINTS`.

## 8. Consumidores

| Consumidor | Tecnología | Fuente | Acceso |
|---|---|---|---|
| Dashboards ejecutivo, finanzas, ventas, marketing, riesgo | Dashboards AI/BI | GOLD | Según rol |
| Informe trimestral para el directorio | HTML autocontenido (reglas de html-authoring) | GOLD exportado a JSON en tiempo de construcción | Se comparte como archivo; sin llamadas de red en ejecución |
| Vista ejecutiva para gerentes de sucursal | Streamlit en Snowflake, container runtime | Vistas semánticas y tablas de GOLD, RLS | `FR_BRANCH_MANAGER` |
| API para socios e interna | App SAR (FastAPI) con `APPLICATION SERVICE` | GOLD | `FR_APP_CONSUMER` |
| Preguntas y respuestas de negocio | 8 Agentes Cortex por departamento (sección 7.1) | Vistas semánticas | Rol por departamento, `FR_APP_CONSUMER`, `FR_BANK_ADMIN` |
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
`setup.sql`, `.streamlit/config.toml`.

La app no contiene lógica de control de acceso. Sus consultas leen `GOLD` (tablas y
vistas semánticas) sin ningún predicado que limite las sucursales que puede ver quien la abre; el
filtrado lo hacen `RAP_BRANCH` y `RAP_COUNTRY`. El selector de sucursal se
llena desde `DIM_BRANCH`, así que un gerente mapeado a dos sucursales ve dos
opciones.

**Secciones.** La app es una vista ejecutiva con un selector de alcance (todas las
sucursales visibles, o una) y un control de meses mostrados en la barra lateral.
Un control segmentado elige una sección y solo se ejecutan las consultas de esa
sección.

| Sección | Qué muestra | Fuente |
|---|---|---|
| Executive summary | Ingresos, ingresos vs año anterior, flujo neto y volumen con variaciones MoM/YoY y sparklines; clientes, depósitos, préstamos, préstamo/depósito; SLA, ratio NPL, fuga, alertas AML abiertas; hallazgos redactados automáticamente; ingresos vs año anterior, mezcla de ingresos, dinero que entra y sale | `SV_FIN_DAILY_KPIS`, `SV_FIN_BRANCH_BUDGET`, `SV_LND_ASSET_QUALITY`, `SV_RSK_AML_ALERTS`, `SV_SUP_SLA` |
| Growth and revenue | Mezcla de canales, volumen por familia de producto, pipeline de ventas (abierto, ponderado, ganado), gasto con tarjeta y tasa de aprobación, principales categorías de comercio | `SV_FIN_TRANSACTIONS`, `SV_SLS_PIPELINE`, `SV_CRD_SPEND` |
| Risk and compliance | Ratio NPL, tasa de pagos atrasados, tasas de falla KYC y escalamiento, NPL por año de originación, tasa de incumplimiento por banda de crédito, tramos de mora, alertas AML por regla | `SV_LND_ASSET_QUALITY`, `SV_LND_REPAYMENT`, `SV_RSK_CREDIT_RISK`, `SV_RSK_AML_ALERTS`, `SV_RSK_COMPLIANCE_MART` |
| Service and churn | SLA cumplido, tiempo de atención, tickets abiertos y antiguos, fuga por un factor elegido, clientes y depósitos en riesgo por segmento | `SV_SUP_SLA`, `SV_SUP_BACKLOG`, `SV_CUS_CHURN` |
| Customer detail | Principales clientes, detalle de transacciones por cliente, últimos tickets (nivel fila, PII enmascarada por política) | `DIM_CUSTOMER`, `FCT_TRANSACTIONS`, `FCT_SUPPORT_TICKETS` |
| Data protection | Una muestra de clientes tal como los lee este rol (enmascarados), un cliente ficticio visto con los roles completo, parcial y sin acceso, la lista en vivo de políticas sobre `DIM_CUSTOMER` y un botón que intenta leer cédulas y es detenido por la projection policy | `DIM_CUSTOMER`, `INT_CUSTOMERS`, `INFORMATION_SCHEMA.POLICY_REFERENCES` |
| Access evidence | Owner's vs caller's rights, para una tabla y para una vista semántica | `DIM_BRANCH`, `SV_FIN_BRANCH_BUDGET` |

Las vistas semánticas solo agregan, por lo que las listas a nivel de fila siguen
en tablas de GOLD. Una vista semántica lee las mismas tablas protegidas por
políticas, así que `RAP_BRANCH` limita cada KPI a quien mira la app sin ningún
predicado en la app. Una política aún puede bloquear un panel (por ejemplo una
política de agregación sobre un grupo muy pequeño); la app lo muestra como
advertencia en lugar de romper la página. El tema se define en
`.streamlit/config.toml` (incluido en `artifacts`).

Esto exige **restricted caller's rights**, con tres restricciones duras:

- **Solo container runtime.** `runtime_name: SYSTEM$ST_CONTAINER_RUNTIME_PY3_11`
  con `compute_pool: SYSTEM_COMPUTE_POOL_CPU`. En un warehouse runtime la app
  corre con los derechos del propietario, `CURRENT_USER()` dentro de la política
  resuelve al propietario de la app y todos ven sus filas. Una versión en
  warehouse runtime de esta app no puede demostrar RLS.
- **Caller grants.** La app no puede usar un privilegio de quien la abre salvo
  que un administrador lo permita: `GRANT CALLER USAGE` sobre la base de datos,
  el esquema y el warehouse, `GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA PROD_ACME.GOLD`
  y lo mismo sobre `ALL SEMANTIC VIEWS`, más `CALLER USAGE` sobre el esquema SILVER e `INHERITED CALLER SELECT` sobre sus dynamic tables para la demo de projection policy, todo al rol propietario de la app.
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

### 8.3 Executive Ledger con Ask Cortex Analyst (`executive_analyst/`)

App en Next.js y React con las mismas siete secciones de 8.2 y un panel **Ask
Cortex Analyst** en cada página. Se ejecuta como un servicio de Snowpark
Container Services (`PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST`) en el mismo compute
pool que 8.2, `SYSTEM_COMPUTE_POOL_CPU`.

**Por qué un servicio de contenedor y no Snowflake App Runtime.** App Runtime deja
que la plataforma elija el cómputo: el manifiesto `snowflake-app` de Snowflake CLI
3.33 no tiene un campo de compute pool, así que no se puede fijar el pool
compartido. Las apps de Python y Streamlit en App Runtime corren solo en
serverless. El código usa `@snowflake/sar-sdk`, que soporta SPCS, así que pasarlo
a App Runtime después es quitar el Dockerfile y desplegar con `snow app deploy`.

**Identidad.** La especificación del servicio activa
`capabilities.securityContext.executeAsCaller`. Snowflake agrega el token del
usuario autenticado a cada petición y la app ejecuta con él cada consulta y cada
llamada a Cortex Analyst. Por eso la política de filas, el enmascaramiento y la
política de proyección aplican a la página y a las respuestas de Analyst.

**Cómo responde el panel.** El navegador envía el identificador de la página y la
conversación a `/api/analyst`. El servidor asocia la página con sus vistas
semánticas, llama a `POST /api/v2/cortex/analyst/message` con el token del
usuario y ejecuta cada bloque SQL devuelto en la misma conexión del usuario si es
un único `SELECT` o `WITH`. La respuesta trae el texto, sugerencias, las filas
(máximo 500) y el SQL.

| Página | Cortex Analyst lee |
| --- | --- |
| Red de sucursales (página de inicio, mapa) | `SV_FIN_BRANCH_BUDGET`, `SV_EXEC_BANK_360`, `SV_CUS_CHURN` |
| Resumen ejecutivo | `SV_EXEC_BANK_360`, `SV_FIN_BRANCH_BUDGET`, `SV_FIN_DAILY_KPIS` |
| Crecimiento e ingresos | `SV_FIN_TRANSACTIONS`, `SV_SLS_PIPELINE`, `SV_SLS_LEAD_FUNNEL`, `SV_CRD_SPEND` |
| Riesgo y cumplimiento | `SV_LND_ASSET_QUALITY`, `SV_LND_REPAYMENT`, `SV_RSK_CREDIT_RISK`, `SV_RSK_AML_ALERTS`, `SV_RSK_COMPLIANCE_MART` |
| Servicio y fuga | `SV_SUP_SLA`, `SV_SUP_BACKLOG`, `SV_CUS_CHURN`, `SV_SUP_CUSTOMER_EXPERIENCE` |
| Detalle de clientes | `SV_CUS_CUSTOMER_360`, `SV_LND_CUSTOMER_EXPOSURE` |
| Protección de datos | `SV_CUS_CUSTOMER_360`, `SV_RSK_HIGH_RISK_CUSTOMERS` |
| Evidencia de acceso | `SV_FIN_BRANCH_BUDGET` |

**Despliegue.** `executive_analyst/setup.sql` tiene el orden: permisos del
propietario (caller grants sobre GOLD, SILVER, el warehouse y las vistas
semánticas, `BIND SERVICE ENDPOINT`), repositorio de imágenes
`PROD_ACME.GOLD.ACME_IMAGES`, `docker build` y `push`, `CREATE SERVICE`, permisos
del service role y verificación.

**Permisos que necesita Cortex Analyst (confirmado el 2026-12-07).** Además de los caller
grants sobre tablas, vistas semánticas y el warehouse, el propietario de la app necesita
`GRANT CALLER DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE SYSADMIN` (ejecutado como
`ACCOUNTADMIN`, que tiene `MANAGE CALLER GRANTS`). Sin él, Analyst responde HTTP 403 aunque
`PUBLIC` tenga `CORTEX_USER`, porque una sesión restricted caller solo puede usar los
database roles con los que el propietario tiene permitido ejecutar. El rol por defecto del
usuario también debe poder hacer `SELECT` sobre las vistas semánticas
(`RL_SC_GOLD_RO_AR`): la app ignora los roles secundarios, así que un usuario cuyo rol por
defecto es `ACCOUNTADMIN` también recibe 403. `GRANT CALLER USE AI FUNCTIONS ON ACCOUNT`
no fue necesario.

**Verificación de conectividad.** Confirmado el 2026-12-07 en la app de App Runtime: Cortex
Analyst responde con el token del usuario una vez que están los permisos anteriores. Después
de desplegar cualquiera de las dos variantes, abrir
`/api/analyst/check` como `ANA_BOGOTA`: debe devolver `"ok": true`. Si reporta un
error de red, el servicio necesita una external access integration; un 401 o 403
apunta a `SNOWFLAKE.CORTEX_USER`, al `SELECT` sobre la vista semántica o a los
caller grants.

**Mapa (página de inicio).** La app abre con un mapa de las sucursales que el usuario puede ver
(`DIM_BRANCH`, con la política de filas aplicada), dibujado sin tiles ni llamadas externas:
contornos de países del paquete `world-atlas` proyectados en el servidor con `d3-geo`, y posiciones
de sucursales tomadas de una tabla de 98 ciudades en `lib/geo.ts` (no de los datos). Medidas:
depósitos, clientes, préstamos, presupuesto de ingresos y fuga. Al hacer clic en una sucursal se
fija `?branch=` y todas las páginas se acotan a ella. Una vista previa con datos de muestra
(`PREVIEW_FIXTURES=1`) permite revisar el diseño sin cuenta y se rechaza en Snowflake.

**Rendimiento.** El marco de la página (barra lateral, encabezado, botón Ask) se envía
antes de que corra cualquier consulta y cada sección llega después de un esqueleto;
todos los bloques de una página comparten una sesión del usuario; los resultados se
guardan en memoria por usuario (clave `user | role | página | alcance`) durante cinco
minutos, con un botón Refresh, y la página de evidencia de acceso nunca se guarda en
caché. Ver `executive_analyst/README.md`, Performance.

**Segundo despliegue, para comparar.** El mismo código también se despliega como
application service de Snowflake App Runtime,
`PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR` (`executive_analyst/app.yml` y
`setup_sar.sql`, desplegado con `snow app deploy`). La plataforma elige su
cómputo, lo construye desde `app.yml` sin imagen e inyecta el token del usuario
sin especificación. `executive_analyst/README.md` tiene la tabla comparativa
(cómputo, build, despliegue, caller's rights, permiso de acceso, comportamiento
en reposo, logs). Ambos exponen `/api/analyst/check`.

## 9. Orquestación

| Trabajo | Mecanismo | Programación |
|---|---|---|
| Generación sintética | `CALL GOVERNANCE.UTILS.GEN_ACME_DATA(...)` | Manual, una vez |
| Correcciones de datos | `sql/07b_data_fixes.sql` | Manual, una vez, cuando GOLD ya existe |
| RAW a BRONZE | Grafo de tasks con streams | Cada 30 minutos (demo) |
| Dynamic tables de SILVER | `TARGET_LAG = DOWNSTREAM`, movidas por GOLD | Bajo demanda |
| Dynamic tables de GOLD | `TARGET_LAG = '1 hour'` | Continuo |
| Scoring de fuga | Task que llama a `SCORE_CUSTOMERS` | Semanal, *planeado, aún no implementado* |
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
8. `07_semantic_views.sql` - las 46 vistas semánticas (ejecutado). El servicio Cortex Search es un script posterior.
8b. `07b_data_fixes.sql` - la sección 0 descongela SILVER (cuerpos de las políticas de acceso a filas, resume), luego presupuestos reiniciados según el ritmo de cada sucursal, alertas AML y tickets atendidos, la ventana de fuga de 365 días (sentencias de `05`, sección 7 de `06` y `07` que se vuelven a ejecutar) y oficiales de ventas repartidos en todas las sucursales. Se ejecuta como `FR_DATA_ENGINEER` con el esquema definido (`USE SCHEMA PROD_ACME.SILVER` o `GOLD`): las sentencias de `04` y `05` no llevan esquema.
9. `08_agents_setup.sql` - los 3 roles funcionales nuevos y el privilegio `CREATE AGENT` (sección 1), desplegar los 8 agentes de departamento con `cortex agent-studio agent-write`/`agent-deploy` desde `cortex_project/*.agent.yaml` (sección 7.1), y luego las sentencias `GRANT USAGE ON AGENT` (sección 2).
10. Notebook de entrenamiento y scoring de ML (planificado, aún no construido - no existe el archivo).
11. Consumidores: `dashboards/`, `html_report/`, `streamlit/`, `sar/`. Para la
    app de gerentes de sucursal, ejecutar las secciones 1-4 de
    `streamlit/branch_manager/setup.sql`, luego `snow streamlit deploy --replace`
    desde ese directorio, y después las secciones 5-6.

## 11. Pendientes

- Correcciones de datos encontradas el 2026-12-04, aplicadas por `07b_data_fixes.sql` (los scripts fuente ya las incluyen): los presupuestos cubrían 12 meses y eran entre 5 y 30 veces los ingresos de la sucursal, por lo que el cumplimiento marcaba entre 0.5 y 29 por ciento; alertas AML y tickets de 2021 seguían abiertos (el ticket abierto más antiguo, 862 días); la fuga era 55 por ciento porque los clientes transaccionan unas diez veces en seis años y la ventana era de 90 días (ahora 365 días, cerca de 22 por ciento); y edad, antigüedad y fuga se medían desde `CURRENT_DATE()`, por lo que se desplazaban con el tiempo (ahora desde el último día de transacciones).
- Oficiales de ventas: solo 50 de 150 sucursales tenían (artefacto de módulo del generador); `07b_data_fixes.sql` sección 4 los reparte entre las sucursales de su propio país.
- Conocido y se deja así: los ingresos por comisiones son cerca de 0.3 por ciento del total, así que el interés de préstamos domina la mezcla de ingresos; los ingresos casi se duplican año contra año porque la cartera crece durante el período de datos.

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
