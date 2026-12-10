# ACME Bank - contexto de negocio

Este documento describe el negocio detrás de la demo bancaria de ACME: qué hace el banco, quiénes usan sus datos, las fuentes sintéticas que los alimentan y los consumidores que los leen. Para el diseño técnico (esquemas, pipelines, políticas, lógica de generación) consulta [technical_info_es.md](technical_info_es.md).

## 1. El negocio

ACME Bank es un banco ficticio de tamaño medio, de banca minorista y pymes, que opera en América Latina (LATAM) en 10 países, con 150 sucursales agrupadas en cuatro regiones. Ofrece cuentas corrientes y de ahorro, tarjetas de débito y crédito, préstamos personales y empresariales, y un catálogo de productos de ahorro y seguros.

| Concepto | Valor |
|---|---|
| Entidad legal | ACME Bank Holding (ficticia), con una filial local por país |
| Mercados | Colombia (CO), Brasil (BR), Argentina (AR), Chile (CL), México (MX), Costa Rica (CR), Uruguay (UY), Panamá (PA), Perú (PE), Honduras (HN) |
| Idiomas | Español (todos los mercados excepto Brasil), portugués (Brasil) |
| Sucursales | 150 (BR 28, MX 28, CO 22, AR 18, CL 16, PE 14, CR 8, UY 6, PA 6, HN 4) |
| Clientes | ~100,000 (personas 85%, pymes 15%) |
| Cuentas | ~180,000 |
| Moneda de reporte | USD. Las monedas locales se conservan en cada cuenta y se convierten con tipos de cambio diarios |
| Historial de datos | 2021-01-01 a 2026-11-25 |

### 1.0 Mercados y regiones

| Región | Países | Moneda local |
|---|---|---|
| Brasil | Brasil | BRL |
| México y Centroamérica | México, Costa Rica, Panamá, Honduras | MXN, CRC, USD (Panamá), HNL |
| Andina | Colombia, Perú | COP, PEN |
| Cono Sur | Argentina, Chile, Uruguay | ARS, CLP, UYU |

Panamá está dolarizado, por lo que sus cuentas están en USD y no tienen conversión cambiaria. El peso argentino tiene un perfil de alta inflación en la serie de tipos de cambio generada, lo que lo hace útil para demos de divisas e inflación.

| País | Documento de identidad (PII identificador) | Clave de cuenta local (PII financiero) | Régimen de protección de datos (consentimiento) |
|---|---|---|---|
| Colombia | Cédula de ciudadanía (CC) | Número de cuenta | Habeas Data (Ley 1581) |
| Brasil | CPF | Agência y conta | LGPD |
| Argentina | DNI | CBU | Ley 25.326 |
| Chile | RUT | Número de cuenta | Ley 19.628 |
| México | CURP / RFC | CLABE | LFPDPPP |
| Costa Rica | Cédula de identidad | IBAN CR | Ley 8968 |
| Uruguay | Cédula de identidad | Número de cuenta | Ley 18.331 |
| Panamá | Cédula | Número de cuenta | Ley 81 |
| Perú | DNI | CCI | Ley 29733 |
| Honduras | DNI (Tarjeta de identidad) | Número de cuenta | Normativa local |

Los identificadores se generan con el formato correcto de cada país, pero no son documentos reales válidos.

### 1.1 Áreas de negocio

| Área | Qué hace | Pregunta clave que responde |
|---|---|---|
| Clientes | Alta, KYC, perfil, segmentación | ¿Quiénes son nuestros clientes y qué tan riesgosos son? |
| Finanzas | Cuentas, transacciones, libro mayor, presupuestos | ¿Por dónde se mueve el dinero y cuadran los libros? |
| Préstamos | Préstamos personales, de auto y de pymes, planes de pago | ¿Cómo se comporta la cartera? ¿Quién está en mora? |
| Tarjetas | Tarjetas de débito y crédito, transacciones, disputas | ¿Cómo se usan las tarjetas y de dónde vienen las disputas? |
| Ventas | Leads, oportunidades, contratos de producto, metas de venta | ¿El pipeline va en camino de cumplir la meta? |
| Marketing | Campañas, impresiones, clics, consentimiento (ley de privacidad por país) | ¿Qué campañas devuelven más valor por dólar invertido? |
| Riesgo y cumplimiento | Revisiones KYC, alertas AML, reclamos | ¿Dónde están los riesgos de cumplimiento y de conducta? |
| Atención al cliente | Tickets de soporte y resolución | ¿Qué tan rápido y qué tan bien resolvemos los problemas? |

### 1.2 Productos (catálogo)

| Familia | Ejemplos |
|---|---|
| Cuentas | Cuenta corriente (básica, plus), cuenta de ahorro, cuenta empresarial |
| Tarjetas | Tarjeta de débito, tarjeta de crédito clásica, tarjeta de crédito gold, tarjeta empresarial |
| Préstamos | Préstamo personal, préstamo de auto, capital de trabajo pyme, equipamiento pyme |
| Ahorro e inversión | Depósito a plazo (3, 6, 12 meses), plan de ahorro |
| Seguros | Seguro de hogar, protección de tarjeta, seguro de vida |
| Cambio de divisas | Cambio spot entre cualquier par de las 10 monedas de operación (COP, BRL, ARS, CLP, MXN, CRC, UYU, PEN, HNL, USD), para los 10 países. Se realiza entre cuentas del propio cliente, en sucursal, en línea o en la app. Los tipos cruzados se derivan a través del USD a partir del tipo diario más un spread |

Los productos son datos de referencia en la tabla `REF_PRODUCTS` (unas 45 filas).

El cambio de divisas funciona así: el cliente elige una cuenta de origen y una de destino en monedas distintas, el banco aplica el tipo de cambio diario del par más un spread en puntos básicos (menor para segmentos premium), y la conversión se registra como un débito en la cuenta de origen y un crédito en la cuenta de destino. Panamá está dolarizado, por lo que los clientes panameños cambian entre USD y las demás monedas.

## 2. Personas

Cada persona se asigna a un rol funcional de Snowflake (ver sección 4). Las personas determinan qué puede ver cada una: PII enmascarado o sin enmascarar, todas las sucursales o una sola, datos a nivel de fila o agregados.

| Persona | Pregunta típica | Qué ve | Rol funcional |
|---|---|---|---|
| Administrador del banco (dueño de la plataforma) | ¿Quién tiene acceso a qué? | Solo metadatos de gobierno; sin PII de clientes | `FR_BANK_ADMIN` |
| Ingeniero de datos | ¿Los pipelines cargan bien? | RAW y BRONZE completos (PII enmascarado por defecto en SILVER/GOLD salvo permiso) | `FR_DATA_ENGINEER` |
| Oficial de riesgo y cumplimiento | ¿Qué clientes tienen alertas AML abiertas? | Identificadores sin enmascarar y datos KYC | `FR_RISK_COMPLIANCE` |
| CFO y controller financiero | ¿Los totales del libro mayor cuadran con las transacciones? ¿El P&L va según lo previsto? | Datos financieros agregados; PII de clientes enmascarado | `FR_CFO_FINANCE` |
| Gerente de sucursal | ¿Cómo va mi sucursal? ¿Quiénes son mis mejores clientes? | Solo clientes y cuentas de su propia sucursal (RLS basado en tags) | `FR_BRANCH_MANAGER` |
| Director de país | ¿Cómo va mi país en todas sus sucursales? | Solo los datos de su propio país (RLS basado en tags) | `FR_COUNTRY_DIRECTOR` |
| Gerente comercial | ¿El pipeline va según la meta? ¿Qué leads convierten mejor? | Leads, oportunidades y contratos; PII enmascarado | `FR_SALES_MANAGER` |
| Analista de marketing | ¿Qué campaña tiene el mejor ROI? | Eventos de campaña y estado de consentimiento; sin identificadores | `FR_MARKETING_ANALYST` |
| Agente de atención al cliente (junior) | ¿Cuál es el estado de este ticket? | Solo vistas agregadas (política de agregación) | `FR_CUSTOMER_SERVICE_JUNIOR` |
| Oficial de préstamos | ¿Cómo va la cartera de préstamos? ¿Quién está en mora? | Cartera de préstamos, repago, calidad de activos; PII enmascarado | `FR_LENDING_OFFICER` |
| Analista de tarjetas | ¿Dónde crece el gasto con tarjeta? ¿Cuál es la tasa de disputas? | Gasto con tarjeta, disputas, comercios y cartera; PII enmascarado | `FR_CARDS_ANALYST` |
| Analista de insights de clientes | ¿Qué clientes están en fuga? ¿Cómo difieren los segmentos? | Customer 360, fuga, segmentación, consentimiento; PII enmascarado | `FR_CUSTOMER_INSIGHTS_ANALYST` |
| Científico de datos | ¿Qué clientes tienen probabilidad de fuga o impago? | Tablas de features con claves seudonimizadas | `FR_DATA_SCIENTIST` |
| Ejecutivo (solo lectura) | Muéstrame los KPI para el directorio | Solo KPI de GOLD y dashboards | `FR_APP_CONSUMER` |

### 2.1 Historias de personas

- **Ana, gerente de sucursal, Bogotá (Colombia).** Abre la app de Streamlit cada mañana y ve sus dos sucursales de Bogotá, sus clientes y sus saldos. No ve clientes de otras sucursales, aunque las mismas tablas los contengan. Su colega Carlos abre la misma app y solo ve Medellín. Desplegados como los usuarios `ANA_BOGOTA` y `CARLOS_MEDELLIN`.
- **Marcelo, oficial de riesgo, São Paulo (Brasil).** Revisa alertas AML de todos los países. Necesita el documento de identidad y el nombre completo para investigar, por eso su rol tiene los roles de base de datos de visibilidad completa del PII.
- **Lucía, analista junior de atención al cliente.** Puede consultar cuántos tickets se abrieron la semana pasada por canal. No puede extraer tickets individuales ni nombres de clientes; la política de agregación bloquea las consultas a nivel de fila sobre datos de clientes.
- **Priya, científica de datos.** Entrena un modelo de fuga de clientes sobre la tabla de features. Las claves de cliente están seudonimizadas y las columnas de PII enmascaradas.
- **El directorio.** Lee los dashboards AI/BI y el informe HTML trimestral. Ambos usan solo GOLD.

### 2.2 Usuarios de servicio

| Usuario de servicio | Propósito | Autenticación | Rol |
|---|---|---|---|
| `SVC_ETL_STREAMS` | Ejecuta las tareas RAW → BRONZE | Par de claves | `FR_DATA_ENGINEER` |
| `SVC_SYNTHETIC_GEN` | Ejecuta el generador de datos sintéticos | Par de claves | `FR_DATA_ENGINEER` (solo generación) |
| `SVC_SAR_APP` | Identidad de ejecución de la app SAR | Gestionada por Snowflake | `FR_APP_CONSUMER` |
| `SVC_AGENT` | Identidad de ejecución del agente Cortex | Gestionada por Snowflake | `FR_APP_CONSUMER` |

Los usuarios de servicio nunca tienen un rol que vea PII sin enmascarar, salvo el usuario de ingeniería de datos que ejecuta los pipelines, y solo durante la carga.

## 3. Fuentes sintéticas

No se usan datos reales de clientes. Todos los datos se generan y son reproducibles (semilla fija). Tienen la forma de los sistemas que tendría un banco real:

| Sistema fuente (simulado) | Alimenta las tablas | Formato en RAW |
|---|---|---|
| CRM (maestro de clientes) | CUS_CUSTOMERS, CUS_CUSTOMER_ADDRESSES, CUS_CONSENT | Tabla, con los nombres de columna originales del CRM |
| Core bancario | FIN_ACCOUNTS, FIN_TRANSACTIONS, CRD_CARDS | Tabla, por lotes según fecha de negocio |
| Tesorería y mesa de cambios | FIN_FX_CONVERSIONS | Tabla, por lotes según fecha de negocio |
| Sistema de originación de préstamos | LND_LOANS, LND_LOAN_SCHEDULE, LND_LOAN_PAYMENTS | Tabla, por lotes |
| Procesador de tarjetas | CRD_CARD_TRANSACTIONS, CRD_DISPUTES | Tabla, por lotes |
| Libro mayor | FIN_GL_ENTRIES, FIN_BUDGETS | Tabla, diario |
| CRM de ventas | SLS_LEADS, SLS_OPPORTUNITIES, SLS_PRODUCT_CONTRACTS, SLS_SALES_TARGETS | Tabla |
| Automatización de marketing | MKT_CAMPAIGNS, MKT_CAMPAIGN_EVENTS | Tabla, flujo de eventos |
| Plataforma de cumplimiento | RSK_KYC_REVIEWS, RSK_AML_ALERTS, RSK_COMPLAINTS | Tabla |
| Mesa de ayuda | SUP_SUPPORT_TICKETS | Tabla |
| Datos de referencia | REF_BRANCHES, REF_EMPLOYEES, REF_PRODUCTS, REF_GEO_ZONES, REF_FX_RATES | Tabla |

### 3.1 Reglas de consistencia

El generador garantiza estas invariantes y los scripts de validación las comprueban:

1. Toda clave foránea resuelve (cero huérfanos).
2. El saldo de una cuenta es igual al saldo inicial más la suma de sus transacciones.
3. El saldo pendiente de un préstamo es igual al principal menos el principal pagado según LND_LOAN_PAYMENTS.
4. Los totales del libro mayor de cada día son iguales a los totales de transacciones de ese día, por tipo de cuenta.
5. Los eventos de campaña existen solo para clientes con consentimiento activo en el momento del evento.
6. La dirección de un cliente es válida para su país y la sucursal pertenece al mismo país.
7. Las metas de venta de los empleados son consistentes con los totales de venta de la región de su sucursal.
8. Todo cambio de divisas tiene un débito y un crédito registrados en las cuentas del propio cliente, en las monedas correspondientes, y el tipo aplicado está dentro del spread permitido respecto al tipo cruzado diario.

### 3.2 Volúmenes

| Capa | Tablas más grandes | Filas aprox. |
|---|---|---|
| RAW | FIN_TRANSACTIONS, CRD_CARD_TRANSACTIONS, LND_LOAN_PAYMENTS, MKT_CAMPAIGN_EVENTS, FIN_GL_ENTRIES | 1,000,000 cada una |
| RAW | Tablas maestras y medianas | 1,000 a 200,000 |
| GOLD | Marts (resúmenes) | miles a decenas de miles |

## 4. Roles y accesos

### 4.1 Roles funcionales (lo que se asigna a las personas)

| Rol funcional | Persona | Acceso a la base de datos |
|---|---|---|
| `FR_BANK_ADMIN` | Administrador del banco | Dueño de los objetos de gobierno; sin lectura de datos |
| `FR_DATA_ENGINEER` | Ingeniero de datos, usuarios de servicio | RAW, BRONZE, SILVER, GOLD lectura/escritura; PII completo durante la carga |
| `FR_RISK_COMPLIANCE` | Oficial de riesgo | GOLD y SILVER; PII completo (`RL_DB_DDM_FULL_AR`) |
| `FR_CFO_FINANCE` | CFO | GOLD; PII parcial (`RL_DB_PART_AR`) |
| `FR_BRANCH_MANAGER` | Gerentes de sucursal | GOLD y SILVER; PII parcial; filas limitadas a su sucursal |
| `FR_COUNTRY_DIRECTOR` | Directores de país | GOLD y SILVER; PII parcial; filas limitadas a su país |
| `FR_SALES_MANAGER` | Ventas | GOLD; PII parcial |
| `FR_MARKETING_ANALYST` | Marketing | GOLD; sin identificadores |
| `FR_CUSTOMER_SERVICE_JUNIOR` | Agentes de atención | Solo agregados de GOLD (política de agregación) |
| `FR_LENDING_OFFICER` | Oficiales de préstamos | GOLD; PII parcial |
| `FR_CARDS_ANALYST` | Analistas de tarjetas | GOLD; PII parcial |
| `FR_CUSTOMER_INSIGHTS_ANALYST` | Analistas de insights de clientes | GOLD; PII parcial |
| `FR_DATA_SCIENTIST` | Ciencia de datos | Tablas de features de SILVER y GOLD, claves seudonimizadas |
| `FR_APP_CONSUMER` | Ejecutivos, identidades de apps y agentes | GOLD solo lectura |

### 4.2 Roles de base de datos (lo que reciben los roles funcionales)

| Rol de base de datos | Significado |
|---|---|
| `RL_DB_DDM_FULL_AR` | Ve el PII sin enmascarar en la base de datos |
| `RL_DB_PART_AR` | Ve el PII parcialmente enmascarado en la base de datos |
| `RL_DB_RO_AR` / `RL_DB_RW_AR` | Solo lectura / lectura-escritura en la base de datos (del aprovisionamiento estándar) |
| `RL_PII_*_FULL_AR` / `RL_PII_*_PART_AR` | Acceso a PII por categoría (identificador, cuasi-identificador, sensible) |
| `RL_PII_GEO_FULL_AR` | Evita los filtros de fila por sucursal y país; las políticas de acceso a filas evalúan este rol, no los de enmascaramiento |
| `RL_SC_RAW_STREAM_RO_AR` / `RL_SC_BRONZE_STREAM_RO_AR` | Leer los streams de un esquema (pipeline) |
| `RL_SC_BRONZE_TASK_AR` | Crear y ser dueño de las tasks en BRONZE |

### 4.3 Roles de acceso a warehouses (roles de cuenta)

| Rol | Significado |
|---|---|
| `RL_WH_ACME_<GEN\|ETL\|BI>_USAGE_AR` | Ejecutar consultas en el warehouse |
| `RL_WH_ACME_<GEN\|ETL\|BI>_FULL_AR` | Administración completa: usage, operate, monitor, modify |

Ingeniería de datos administra por completo los warehouses de generación y ETL; el administrador del banco administra los tres; el resto puede usar el warehouse BI.

## 5. Inventario de PII

| Categoría | Columnas (ejemplos) | Política por defecto | Rol completo | Rol parcial |
|---|---|---|---|---|
| Identificador | Documento de identidad por país (CC, CPF, DNI, RUT, CURP, cédula), pasaporte | Enmascarado | `RL_PII_IDENTIFIER_FULL_AR` | `RL_PII_IDENTIFIER_PART_AR` (últimos 4) |
| Cuasi-identificador | Nombre y apellido, correo, teléfono | Enmascarado | `RL_PII_QUASI_ID_FULL_AR` | `RL_PII_QUASI_ID_PART_AR` (inicial, correo enmascarado) |
| Sensible | Dirección, código postal, fecha de nacimiento, salario | Enmascarado | `RL_PII_SENSITIVE_FULL_AR` | `RL_PII_SENSITIVE_PART_AR` (solo año) |
| Financiero | Número de cuenta, CLABE, CBU, CCI, PAN de tarjeta | Enmascarado o restringido por proyección | `RL_PII_IDENTIFIER_FULL_AR` | `RL_PII_IDENTIFIER_PART_AR` |
| Geográfico | País, ciudad, sucursal | Visible; usado por RLS | `RL_PII_GEO_FULL_AR` | ninguno |

El PAN de la tarjeta, los documentos de identidad y los números de pasaporte están además protegidos por una política de proyección basada en tags, de modo que solo riesgo y cumplimiento e ingeniería de datos pueden seleccionarlos. Las tablas GOLD a nivel de cliente llevan una política de agregación basada en tags (los agentes junior de atención ven grupos de al menos 10 clientes) y una política de join basada en tags (los roles de marketing y de apps deben unir las tablas de clientes, por lo que la base de clientes no puede listarse en bloque).

## 6. Consumidores

| Consumidor | Audiencia | Lee de | Notas |
|---|---|---|---|
| Dashboards AI/BI | Ejecutivos, finanzas, ventas, marketing, riesgo | GOLD | Cinco dashboards: KPI ejecutivos, Finanzas y P&L, Pipeline de ventas, ROI de marketing, Riesgo y cumplimiento |
| Informe HTML | Directorio, trimestral | GOLD (prerenderizado) | Archivo autocontenido con datos y gráficos embebidos |
| App de Streamlit en Snowflake | Gerentes de sucursal y ejecutivos | Vistas semánticas y tablas de GOLD, con RLS aplicado | Vista ejecutiva con siete secciones: resumen ejecutivo (ingresos vs año anterior, saldos, KPIs de riesgo y servicio, hallazgos), crecimiento e ingresos, riesgo y cumplimiento, servicio y fuga, detalle de clientes, protección de datos (datos de clientes enmascarados, las políticas que lo hacen y una lectura bloqueada), evidencia de acceso. Selector de alcance para todas las sucursales visibles o una. Se ejecuta con restricted caller's rights sobre un container runtime, de modo que la política de filas filtra según quien mira la app y no según su propietario |
| App Next.js en Snowpark Container Services (`executive_analyst/`) | Gerentes de sucursal y ejecutivos | Las mismas vistas semánticas y tablas, con RLS aplicado | Las mismas siete secciones con un panel Ask Cortex Analyst en cada página: preguntas en lenguaje natural respondidas con las vistas semánticas de esa página, mostrando el SQL. Corre en el mismo compute pool que la app de Streamlit, con los permisos del usuario en cada consulta y cada llamada a Analyst, de modo que filtros de filas y enmascaramiento aplican a las respuestas |
| App SAR (Snowflake App Runtime) | Desarrolladores internos, socios | GOLD vía API REST | API de simulación de elegibilidad de préstamos y recomendación de productos |
| Agentes Cortex (8, uno por departamento) | Usuarios de negocio (rol por departamento) | Vistas semánticas de ese departamento más búsquedas REF_ | Preguntas y respuestas en lenguaje natural, un agente por área (`AGT_FINANCE`, `AGT_LENDING`, `AGT_CARDS`, `AGT_SALES`, `AGT_MARKETING`, `AGT_RISK_COMPLIANCE`, `AGT_CUSTOMER_SUPPORT`, `AGT_CUSTOMER_INSIGHTS`); specs escritos, aún no desplegados. Cortex Search sobre FAQs/reclamos sigue planificado |
| Modelo ML (Snowpark ML) | Ciencia de datos, marketing | Tabla de features | Score de fuga y score de impago, registrados en el model registry |
| UDF y procedimiento de scoring | Sistemas operativos | Modelo y tabla de features | Scoring por lotes de clientes activos |

### 6.1 Vistas semánticas

46 vistas semánticas sobre GOLD permiten a usuarios de negocio preguntar en lenguaje natural (Cortex Analyst, Agente Cortex). Qué entrega cada una:

**Referencia** (`REF_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_REF_PRODUCT_CATALOG` | Adopción de cada producto: cuentas, saldos, préstamos, tarjetas, contratos y spread promedio, por familia y categoría. |
| `SV_REF_BRANCH_NETWORK` | Tamaño y salud de cada sucursal: clientes, depósitos, préstamos, relación préstamo/depósito, fuga, productividad del personal y presupuestos, por ciudad, país y región. |
| `SV_REF_PRODUCT_ADOPTION_BY_GEO` | Dónde y cómo se usa cada producto: cantidad y volumen de transacciones por familia de producto, país, región, canal y mes. |
| `SV_REF_FX_PRICING` | Precios de cambio de divisas: conversiones, volumen, spread aplicado e ingreso por spread por par de monedas, canal, país y mes, con variación MoM y YoY. |
| `SV_REF_ORG_STRUCTURE` | Dotación por cargo, departamento, gerente, antigüedad y sucursal, con antigüedad promedio y tamaño de equipo. |

**Clientes** (`CUS_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_CUS_CUSTOMER_360` | Cliente 360: clientes, depósitos, préstamos, productos, score crediticio, antigüedad y fuga por segmento, geografía y sucursal, más concentración de depósitos. |
| `SV_CUS_CHURN` | Quién se fugó o está en riesgo, según comportamiento a 90 días, profundidad de productos, fricción de servicio y banda de crédito. |
| `SV_CUS_SEGMENTATION` | Niveles de valor del cliente y penetración de venta cruzada (préstamo, tarjeta, moneda extranjera) por banda de ingreso, edad y geografía. |
| `SV_CUS_CONSENT_PRIVACY` | Cobertura de consentimientos: clientes con y sin consentimiento activo por segmento, país e idioma. |
| `SV_CUS_ACQUISITION` | Clientes nuevos por mes, trimestre y año por segmento, país y sucursal, con retención y crecimiento acumulado. |

**Finanzas** (`FIN_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_FIN_PL` | Créditos, débitos y movimiento neto mensual del libro mayor por país, sucursal y cuenta, con MoM y YoY. Solo cuentas de depósitos, no es un estado de resultados completo. |
| `SV_FIN_BRANCH_BUDGET` | Resultados de sucursal contra presupuesto: ingresos, bandas de cumplimiento, costo/ingreso presupuestado, depósitos, préstamos e indicadores de servicio. |
| `SV_FIN_DAILY_KPIS` | KPIs diarios del banco: flujos, mezcla de ingresos, gasto con tarjeta, divisas, cobros de préstamos y pagos atrasados, con MoM y YoY. |
| `SV_FIN_TRANSACTIONS` | Entradas, salidas y mezcla de canales de las transacciones por categoría, moneda, familia de producto, segmento y geografía. |
| `SV_FIN_GL_DETAIL` | Vista de contraloría del libro mayor: asientos por cuenta, tipo, lado, moneda, mes y sucursal, con verificación de balance y detección de variaciones. |

**Créditos** (`LND_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_LND_PORTFOLIO` | Cartera de préstamos por segmento, banda de crédito y geografía: deudores, saldo, exposición morosa y relación préstamo/depósito. |
| `SV_LND_REPAYMENT` | Comportamiento de pago: capital e intereses pagados, pagos a tiempo y atrasados, tramos de mora y días de atraso. |
| `SV_LND_ASSET_QUALITY` | Calidad de activos por mes de originación, país y sucursal: originaciones, saldo, exposición morosa y ratio NPL (vista por cosecha). |
| `SV_LND_PRODUCT_PROFITABILITY` | Desempeño de productos de crédito: intereses y capital recibidos, participación de intereses, tasa de atraso y adopción por producto, segmento y geografía. |
| `SV_LND_CUSTOMER_EXPOSURE` | Exposición de deudores y prioridad de cobranza: préstamos, préstamos morosos, depósitos e historial de atrasos por cliente. |

**Tarjetas** (`CRD_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_CRD_SPEND` | Gasto con tarjeta por tipo, red, categoría de comercio, estado, país y mes, con tasa de aprobación y ticket promedio. |
| `SV_CRD_DISPUTES` | Disputas de tarjeta: tasa de disputa, valor disputado, motivos, resultados y tiempo de resolución. |
| `SV_CRD_MERCHANT` | Análisis de comercios y categorías: gasto, tickets, clientes, participación del gasto y tasa de disputa. |
| `SV_CRD_PORTFOLIO` | Penetración de tarjetas, tarjetas por titular y actividad a 90 días por segmento, banda de crédito y geografía. |
| `SV_CRD_COUNTRY_TRENDS` | Tendencias de tarjetas por país y mes: gasto, transacciones, disputas, ticket y participación del total, con MoM y YoY. |

**Ventas** (`SLS_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_SLS_PIPELINE` | Pipeline, pipeline ponderado, ganadas, perdidas, tasa de cierre y tamaño de negocio por mes de cierre, familia de producto, origen del lead y geografía. |
| `SV_SLS_REP_PERFORMANCE` | Resultados de ejecutivos contra meta: monto ganado, bandas de cumplimiento, tasa de cierre y pipeline abierto por empleado, gerente y sucursal. |
| `SV_SLS_LEAD_FUNNEL` | Embudo de lead a venta: oportunidades por etapa, ganadas, perdidas, conversión y ciclo de venta por origen, producto y mes. |
| `SV_SLS_PRODUCT_WINS` | Negocio ganado por producto: monto firmado, contratos, negocio promedio y participación por familia, producto, mes y geografía. |
| `SV_SLS_BRANCH_SALES` | Comparación de ventas por sucursal: pipeline, ganadas y tasa de cierre junto al tamaño, personal y clientes de la sucursal. |

**Marketing** (`MKT_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_MKT_CAMPAIGN_ROI` | Embudo y ROI de campañas: impresiones, clics, conversiones, ingresos, CTR y tasa de conversión. Presupuesto y ROI solo son correctos agrupando por campaign_id. |
| `SV_MKT_FUNNEL` | Embudo de marketing a nivel de evento por campaña, canal, segmento, país y mes, incluyendo alcance. |
| `SV_MKT_CHANNEL_MIX` | Mezcla y eficiencia de canales: participación de conversiones e ingresos por canal, con ingreso por conversión por región y mes. |
| `SV_MKT_LEAD_ATTRIBUTION` | Atribución de campaña a ventas: oportunidades, ganadas y monto firmado por id de campaña, origen del lead y familia de producto. |
| `SV_MKT_SEGMENT_RESPONSE` | Quién responde a las campañas: clics, conversiones e ingresos por segmento, banda de crédito y edad, sin exponer ids de cliente. |

**Riesgo y cumplimiento** (`RSK_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_RSK_AML_ALERTS` | Alertas AML por regla, estado, banda de score, canal y geografía: volumen, alertas abiertas, SAR presentados, falsos positivos y valor disparador. |
| `SV_RSK_COMPLIANCE_MART` | Posición mensual de cumplimiento por país y sucursal: alertas AML, SAR, reclamos, escalamientos y revisiones KYC y fallas, con MoM y YoY. |
| `SV_RSK_CREDIT_RISK` | Riesgo de crédito por banda, segmento y geografía: tasa de incumplimiento, exposición de clientes en default, atrasos de pago y score crediticio. |
| `SV_RSK_HIGH_RISK_CUSTOMERS` | Clientes detrás de alertas AML: cantidad de alertas, SAR y valor disparador junto al perfil del cliente. Los nombres requieren acceso PII sin enmascarar. |
| `SV_RSK_ALERT_OPERATIONS` | Operación de alertas AML: antigüedad del backlog, alertas abiertas más antiguas, ingreso por mes y conversión a SAR por regla y sucursal. |

**Soporte al cliente** (`SUP_`)

| Semantic view | Qué se obtiene |
|---|---|
| `SV_SUP_TICKETS` | Tickets de soporte por canal, prioridad, tema, segmento y geografía: volúmenes, tickets abiertos, tiempo de atención y clientes atendidos. |
| `SV_SUP_SLA` | Cumplimiento de SLA: tasa de cumplimiento, incumplimientos y tiempo de atención por prioridad, canal, sucursal, país y mes. |
| `SV_SUP_BACKLOG` | Backlog de soporte abierto y su antigüedad por prioridad, canal y sucursal. |
| `SV_SUP_CUSTOMER_EXPERIENCE` | ¿El mal servicio se relaciona con la fuga? Tasa de fuga por cantidad de tickets, incumplimientos de SLA y reclamos por cliente. |
| `SV_SUP_CHANNEL_EFFICIENCY` | Eficiencia de canales de soporte: participación de tickets, tiempo de atención y tasa de SLA por canal, región y mes. |

**Ejecutivo**

| Semantic view | Qué se obtiene |
|---|---|
| `SV_EXEC_BANK_360` | Vista ejecutiva del banco: ingresos, flujos, saldos, cumplimiento de presupuesto, fuga, ratio NPL y cumplimiento normativo por mes, país, región y sucursal. |

## 7. Glosario

| Término | Significado en esta demo |
|---|---|
| RAW | Datos tal como llegan de los sistemas fuente, con nombres de columna originales |
| BRONZE | Nombres y tipos estandarizados y metadatos de carga; sin lógica de negocio |
| SILVER | Entidades depuradas y unidas; fuente de verdad de las reglas de negocio |
| GOLD | Hechos, dimensiones y marts listos para consumo |
| FR_ | Rol funcional; se asigna a usuarios y cuentas de servicio |
| RL_ | Rol de base de datos; se otorga a roles funcionales |
| DDM | Enmascaramiento dinámico de datos |
| RLS | Política de acceso a filas (seguridad a nivel de fila), asociada a un tag para que toda tabla de un esquema etiquetado quede protegida sin configuración por tabla |
| Política de proyección | Bloquea la selección directa de una columna (devuelve un error, no valores enmascarados); se asocia a un tag para proteger toda columna que lo tenga |
| Política de agregación | Obliga a que las consultas agreguen filas en grupos de un mínimo de clientes distintos (sin salida a nivel de fila); se asocia a un tag |
| Política de join | Obliga a que una consulta sobre una tabla protegida la una con otra tabla, solo por las claves de unión permitidas; se asocia a un tag |
