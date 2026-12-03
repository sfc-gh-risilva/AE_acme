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
| App de Streamlit en Snowflake | Gerentes de sucursal | GOLD, con RLS aplicado | Selector de sucursal, lista de clientes, detalle de cuentas y transacciones. Se ejecuta con restricted caller's rights sobre un container runtime, de modo que la política de filas filtra según quien mira la app y no según su propietario |
| App SAR (Snowflake App Runtime) | Desarrolladores internos, socios | GOLD vía API REST | API de simulación de elegibilidad de préstamos y recomendación de productos |
| Agente Cortex | Usuarios de negocio | Vista semántica sobre GOLD, Cortex Search sobre FAQs y reclamos | Preguntas y respuestas en lenguaje natural con consultas verificadas |
| Modelo ML (Snowpark ML) | Ciencia de datos, marketing | Tabla de features | Score de fuga y score de impago, registrados en el model registry |
| UDF y procedimiento de scoring | Sistemas operativos | Modelo y tabla de features | Scoring por lotes de clientes activos |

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
