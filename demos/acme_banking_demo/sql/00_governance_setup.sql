/*=============================================================================
  ACME Bank demo - 00 Governance setup

  Creates, in the platform database GOVERNANCE:
    - SEED tables with the reference lists used by the synthetic generator
    - LOGS tables (generator runs, validation results, ETL errors)
    - Tags: PII_CATEGORY, SENSITIVITY_LEVEL, PROJ_RESTRICTED,
            AGG_CUSTOMER_LEVEL, JOIN_CUSTOMER_AUDIENCE
    - Masking policies (string, date, number) attached to PII_CATEGORY
    - Projection, aggregation and join policies attached to their tags

  Not in this script (they need SILVER / GOLD tables that do not exist yet):
    - RLS tags, row access policies and mapping tables -> 06_rls_and_policies.sql
    - Tagging the SILVER / GOLD schemas and the GOLD customer tables with
      AGG_CUSTOMER_LEVEL and JOIN_CUSTOMER_AUDIENCE -> 06_rls_and_policies.sql
    - Tagging RAW columns (PII, projection) -> 01_raw_ddl.sql

  Prerequisite: sql/00_platform_setup.sql (roles, schemas, warehouses, grants).
  Roles used: SYSADMIN (seed and log tables), FR_BANK_ADMIN (tags, policies).
  Idempotent: safe to re-run (seed tables are reloaded).
=============================================================================*/


/*-----------------------------------------------------------------------------
  1. Log tables (GOVERNANCE.LOGS)
-----------------------------------------------------------------------------*/

USE ROLE SYSADMIN;
USE WAREHOUSE WH_ACME_GEN;

CREATE TABLE IF NOT EXISTS GOVERNANCE.LOGS.GENERATOR_RUNS (
    RUN_ID        VARCHAR,
    STEP_NO       NUMBER,
    STEP_NAME     VARCHAR,
    ROWS_AFFECTED NUMBER,
    ELAPSED_SEC   NUMBER(12,2),
    STATUS        VARCHAR,
    MESSAGE       VARCHAR,
    LOGGED_AT     TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'One row per generator step per run (GEN_ACME_DATA)';

CREATE TABLE IF NOT EXISTS GOVERNANCE.LOGS.VALIDATION_RESULTS (
    RUN_TS      TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    CHECK_NAME  VARCHAR,
    VIOLATIONS  NUMBER,
    STATUS      VARCHAR
) COMMENT = 'Results of VALIDATE_ACME(); every check must report 0 violations';

CREATE TABLE IF NOT EXISTS GOVERNANCE.LOGS.ETL_ERRORS (
    ERROR_TS    TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    TASK_NAME   VARCHAR,
    SOURCE_TABLE VARCHAR,
    ERROR_MESSAGE VARCHAR
) COMMENT = 'Errors raised by the RAW to BRONZE tasks';


/*-----------------------------------------------------------------------------
  2. Seed tables (GOVERNANCE.SEED)

  Names and places use ASCII only (no accents) so generated emails and
  identifiers stay clean.
-----------------------------------------------------------------------------*/

CREATE OR REPLACE TABLE GOVERNANCE.SEED.COUNTRIES (
    COUNTRY_CODE VARCHAR(2),
    COUNTRY_NAME VARCHAR,
    REGION       VARCHAR,
    CURRENCY     VARCHAR(3),
    LANGUAGE     VARCHAR(2),
    BRANCHES     NUMBER,
    DIAL_CODE    VARCHAR,
    ID_TYPE      VARCHAR,
    PRIVACY_LAW  VARCHAR
) COMMENT = 'The 10 operating countries; BRANCHES sums to 150';

INSERT INTO GOVERNANCE.SEED.COUNTRIES VALUES
    ('AR','Argentina',  'Southern Cone',               'ARS','ES',18,'+54','DNI',   'Ley 25.326'),
    ('BR','Brazil',     'Brazil',                      'BRL','PT',28,'+55','CPF',   'LGPD'),
    ('CL','Chile',      'Southern Cone',               'CLP','ES',16,'+56','RUT',   'Ley 19.628'),
    ('CO','Colombia',   'Andean',                      'COP','ES',22,'+57','CC',    'Habeas Data (Ley 1581)'),
    ('CR','Costa Rica', 'Mexico and Central America',  'CRC','ES', 8,'+506','Cedula','Ley 8968'),
    ('HN','Honduras',   'Mexico and Central America',  'HNL','ES', 4,'+504','DNI',   'Local regulation'),
    ('MX','Mexico',     'Mexico and Central America',  'MXN','ES',28,'+52','CURP',  'LFPDPPP'),
    ('PA','Panama',     'Mexico and Central America',  'USD','ES', 6,'+507','Cedula','Ley 81'),
    ('PE','Peru',       'Andean',                      'PEN','ES',14,'+51','DNI',   'Ley 29733'),
    ('UY','Uruguay',    'Southern Cone',               'UYU','ES', 6,'+598','Cedula','Ley 18.331');

CREATE OR REPLACE TABLE GOVERNANCE.SEED.CITIES (
    COUNTRY_CODE VARCHAR(2),
    CITY_NO      NUMBER,
    CITY         VARCHAR
) COMMENT = '12 cities per country; ZONE_ID = (country position - 1) * 12 + CITY_NO';

INSERT INTO GOVERNANCE.SEED.CITIES
SELECT 'AR', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Buenos Aires","Cordoba","Rosario","Mendoza","La Plata","Tucuman","Mar del Plata","Salta","Santa Fe","San Juan","Neuquen","Resistencia"]'))) F
UNION ALL
SELECT 'BR', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Sao Paulo","Rio de Janeiro","Brasilia","Salvador","Fortaleza","Belo Horizonte","Curitiba","Recife","Porto Alegre","Manaus","Belem","Goiania"]'))) F
UNION ALL
SELECT 'CL', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Santiago","Valparaiso","Concepcion","La Serena","Antofagasta","Temuco","Rancagua","Talca","Arica","Iquique","Puerto Montt","Punta Arenas"]'))) F
UNION ALL
SELECT 'CO', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Bogota","Medellin","Cali","Barranquilla","Cartagena","Bucaramanga","Pereira","Manizales","Cucuta","Santa Marta","Ibague","Villavicencio"]'))) F
UNION ALL
SELECT 'CR', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["San Jose","Alajuela","Cartago","Heredia","Liberia","Puntarenas","Limon","San Carlos","Escazu","Perez Zeledon","Grecia","Nicoya"]'))) F
UNION ALL
SELECT 'HN', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Tegucigalpa","San Pedro Sula","Choloma","La Ceiba","El Progreso","Comayagua","Choluteca","Danli","Siguatepeque","Juticalpa","Tela","Santa Rosa de Copan"]'))) F
UNION ALL
SELECT 'MX', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Mexico City","Guadalajara","Monterrey","Puebla","Tijuana","Leon","Merida","Cancun","Queretaro","Chihuahua","Toluca","Veracruz"]'))) F
UNION ALL
SELECT 'PA', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Panama City","Colon","David","Santiago","Chitre","La Chorrera","Penonome","Las Tablas","Aguadulce","Bocas del Toro","Boquete","Arraijan"]'))) F
UNION ALL
SELECT 'PE', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Lima","Arequipa","Trujillo","Chiclayo","Cusco","Piura","Iquitos","Huancayo","Tacna","Pucallpa","Ayacucho","Cajamarca"]'))) F
UNION ALL
SELECT 'UY', F.INDEX + 1, F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Montevideo","Salto","Paysandu","Rivera","Maldonado","Punta del Este","Colonia","Tacuarembo","Melo","Mercedes","Artigas","Minas"]'))) F;

CREATE OR REPLACE TABLE GOVERNANCE.SEED.CURRENCIES (
    CURRENCY     VARCHAR(3),
    CURRENCY_IDX NUMBER,
    BASE_RATE    NUMBER(18,6),
    ANNUAL_TREND NUMBER(8,4),
    VOLATILITY   NUMBER(8,4)
) COMMENT = 'Local units per 1 USD at 2021-01-01, yearly log-drift and daily noise; drives RAW.REF_FX_RATES. USD has no rate row';

INSERT INTO GOVERNANCE.SEED.CURRENCIES VALUES
    ('COP', 1, 3900,   0.0300, 0.0120),
    ('BRL', 2,    5.3,  0.0200, 0.0100),
    ('ARS', 3,   85,    0.5000, 0.0150),
    ('CLP', 4,  790,    0.0300, 0.0080),
    ('MXN', 5,   20,    0.0000, 0.0080),
    ('CRC', 6,  615,   -0.0100, 0.0040),
    ('UYU', 7,   42,    0.0300, 0.0040),
    ('PEN', 8,    3.7,  0.0100, 0.0050),
    ('HNL', 9,   24.2,  0.0100, 0.0020),
    ('USD',10,    1,    0.0000, 0.0000);

CREATE OR REPLACE TABLE GOVERNANCE.SEED.FIRST_NAMES (NAME VARCHAR, LANGUAGE VARCHAR(2));
CREATE OR REPLACE TABLE GOVERNANCE.SEED.LAST_NAMES  (NAME VARCHAR, LANGUAGE VARCHAR(2));
CREATE OR REPLACE TABLE GOVERNANCE.SEED.STREETS     (STREET_NAME VARCHAR);

INSERT INTO GOVERNANCE.SEED.FIRST_NAMES
SELECT F.VALUE::VARCHAR, 'ES' FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Maria","Jose","Juan","Carlos","Luis","Ana","Jorge","Carmen","Miguel","Laura","Andres","Sofia","Diego","Valentina","Fernando","Camila","Ricardo","Paula","Daniel","Lucia","Pedro","Isabella","Javier","Daniela","Santiago","Gabriela","Sebastian","Mariana","Alejandro","Natalia","Manuel","Carolina","Rafael","Adriana","Eduardo","Claudia","Pablo","Patricia","Gustavo","Monica"]'))) F
UNION ALL
SELECT F.VALUE::VARCHAR, 'PT' FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Joao","Maria","Pedro","Ana","Lucas","Beatriz","Gabriel","Juliana","Rafael","Fernanda","Bruno","Camila","Thiago","Larissa","Felipe","Mariana","Gustavo","Patricia","Rodrigo","Aline"]'))) F;

INSERT INTO GOVERNANCE.SEED.LAST_NAMES
SELECT F.VALUE::VARCHAR, 'ES' FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Garcia","Rodriguez","Martinez","Lopez","Gonzalez","Hernandez","Perez","Sanchez","Ramirez","Torres","Flores","Rivera","Gomez","Diaz","Reyes","Morales","Cruz","Ortiz","Gutierrez","Chavez","Ramos","Vargas","Castillo","Jimenez","Moreno","Romero","Herrera","Medina","Aguilar","Vega","Mendoza","Rojas","Silva","Castro","Ruiz","Alvarez","Fernandez","Suarez","Delgado","Navarro"]'))) F
UNION ALL
SELECT F.VALUE::VARCHAR, 'PT' FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Silva","Santos","Oliveira","Souza","Pereira","Costa","Rodrigues","Almeida","Nascimento","Lima","Araujo","Fernandes","Carvalho","Gomes","Martins","Rocha","Ribeiro","Alves","Monteiro","Mendes"]'))) F;

INSERT INTO GOVERNANCE.SEED.STREETS
SELECT F.VALUE::VARCHAR FROM TABLE(FLATTEN(INPUT => PARSE_JSON('["Principal","Libertador","Bolivar","San Martin","Independencia","Reforma","Juarez","Sucre","Colon","Constitucion","Mayor","del Sol","Las Flores","Los Andes","Central","Nueva","de la Paz","Real","Mercado","Industrial"]'))) F;

CREATE OR REPLACE TABLE GOVERNANCE.SEED.MERCHANTS (
    MERCHANT_NAME VARCHAR,
    MCC           VARCHAR(4),
    CATEGORY      VARCHAR
) COMMENT = 'Card merchants with merchant category code';

INSERT INTO GOVERNANCE.SEED.MERCHANTS VALUES
    ('SuperMercado Central','5411','Groceries'),   ('Hiper Ahorro','5411','Groceries'),
    ('Mercado del Barrio','5411','Groceries'),     ('Fresh Market','5411','Groceries'),
    ('Gasolinera Petro','5541','Fuel'),            ('Estacion Energia','5541','Fuel'),
    ('Taxi Express','4121','Transport'),           ('Ride Go','4121','Transport'),
    ('Metro Card Recharge','4111','Transport'),    ('AeroSur','4511','Airlines'),
    ('Vuelos Andes','4511','Airlines'),            ('Hotel Plaza','7011','Lodging'),
    ('Resort Caribe','7011','Lodging'),            ('Restaurante El Fogon','5812','Restaurants'),
    ('Pizzeria Napoli','5812','Restaurants'),      ('Cafe Aroma','5814','Fast food'),
    ('Burger Point','5814','Fast food'),           ('Farmacia Salud','5912','Pharmacy'),
    ('Drogaria Bem Estar','5912','Pharmacy'),      ('Electro Hogar','5732','Electronics'),
    ('Tech Store','5732','Electronics'),           ('Moda Urbana','5651','Clothing'),
    ('Zapateria Paso Firme','5661','Clothing'),    ('Libreria Saber','5942','Books'),
    ('Cine Estrella','7832','Entertainment'),      ('Streaming Plus','4899','Entertainment'),
    ('Gimnasio Fit','7997','Fitness'),             ('Ferreteria Constructor','5251','Hardware'),
    ('Muebles Casa Bella','5712','Furniture'),     ('Telefonia Movil','4814','Telecom'),
    ('Internet Hogar','4899','Telecom'),           ('Seguros Proteccion','6300','Insurance'),
    ('Universidad Nacional','8220','Education'),   ('Clinica Santa Maria','8062','Healthcare'),
    ('Veterinaria Mascota Feliz','0742','Pets'),   ('Tienda Online Global','5399','Online retail');

CREATE OR REPLACE TABLE GOVERNANCE.SEED.PRODUCT_CATALOG (
    PRODUCT_ID      NUMBER,
    FAMILY          VARCHAR,
    CATEGORY        VARCHAR,
    PRODUCT_NAME    VARCHAR,
    TARGET_CURRENCY VARCHAR(3),
    BASE_SPREAD_BPS NUMBER
) COMMENT = 'The 45 products of the catalogue; currency exchange products 36-45 are one per target currency';

INSERT INTO GOVERNANCE.SEED.PRODUCT_CATALOG VALUES
    ( 1,'ACCOUNTS','CHECKING','Current Account Basic',NULL,NULL),
    ( 2,'ACCOUNTS','CHECKING','Current Account Plus',NULL,NULL),
    ( 3,'ACCOUNTS','SAVINGS','Savings Account',NULL,NULL),
    ( 4,'ACCOUNTS','BUSINESS','Business Account',NULL,NULL),
    ( 5,'ACCOUNTS','CHECKING','Payroll Account',NULL,NULL),
    ( 6,'ACCOUNTS','WALLET','Multi-Currency Wallet',NULL,NULL),
    ( 7,'ACCOUNTS','SAVINGS','Youth Account',NULL,NULL),
    ( 8,'CARDS','DEBIT','Debit Card',NULL,NULL),
    ( 9,'CARDS','DEBIT','Debit Card Gold',NULL,NULL),
    (10,'CARDS','CREDIT','Classic Credit Card',NULL,NULL),
    (11,'CARDS','CREDIT','Gold Credit Card',NULL,NULL),
    (12,'CARDS','CREDIT','Platinum Credit Card',NULL,NULL),
    (13,'CARDS','BUSINESS','Business Card',NULL,NULL),
    (14,'CARDS','BUSINESS','Business Gold Card',NULL,NULL),
    (15,'CARDS','PREPAID','Prepaid Card',NULL,NULL),
    (16,'LOANS','PERSONAL','Personal Loan',NULL,NULL),
    (17,'LOANS','AUTO','Auto Loan',NULL,NULL),
    (18,'LOANS','MORTGAGE','Mortgage Loan',NULL,NULL),
    (19,'LOANS','SME','SME Working-Capital Loan',NULL,NULL),
    (20,'LOANS','SME','SME Equipment Loan',NULL,NULL),
    (21,'LOANS','PERSONAL','Student Loan',NULL,NULL),
    (22,'LOANS','REVOLVING','Overdraft Line',NULL,NULL),
    (23,'LOANS','SME','SME Credit Line',NULL,NULL),
    (24,'SAVINGS_INVESTMENT','TERM_DEPOSIT','Fixed Deposit 3 Months',NULL,NULL),
    (25,'SAVINGS_INVESTMENT','TERM_DEPOSIT','Fixed Deposit 6 Months',NULL,NULL),
    (26,'SAVINGS_INVESTMENT','TERM_DEPOSIT','Fixed Deposit 12 Months',NULL,NULL),
    (27,'SAVINGS_INVESTMENT','TERM_DEPOSIT','Fixed Deposit 24 Months',NULL,NULL),
    (28,'SAVINGS_INVESTMENT','PLAN','Savings Plan',NULL,NULL),
    (29,'SAVINGS_INVESTMENT','PLAN','Retirement Plan',NULL,NULL),
    (30,'INSURANCE','HOME','Home Insurance',NULL,NULL),
    (31,'INSURANCE','CARD','Card Protection',NULL,NULL),
    (32,'INSURANCE','LIFE','Life Insurance',NULL,NULL),
    (33,'INSURANCE','AUTO','Auto Insurance',NULL,NULL),
    (34,'INSURANCE','HEALTH','Health Insurance',NULL,NULL),
    (35,'INSURANCE','SME','SME Property Insurance',NULL,NULL),
    (36,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to COP','COP',120),
    (37,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to BRL','BRL',120),
    (38,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to ARS','ARS',180),
    (39,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to CLP','CLP',120),
    (40,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to MXN','MXN',100),
    (41,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to CRC','CRC',110),
    (42,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to UYU','UYU',130),
    (43,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to PEN','PEN',100),
    (44,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to HNL','HNL',150),
    (45,'CURRENCY_EXCHANGE','FX_SPOT','Currency Exchange to USD','USD', 80);

CREATE OR REPLACE TABLE GOVERNANCE.SEED.CHART_OF_ACCOUNTS (
    ACCOUNT_CODE VARCHAR,
    ACCOUNT_NAME VARCHAR,
    ACCOUNT_TYPE VARCHAR
) COMMENT = 'Deposit ledger accounts used by RAW.FIN_GL_ENTRIES';

INSERT INTO GOVERNANCE.SEED.CHART_OF_ACCOUNTS VALUES
    ('2110','Current account deposits','LIABILITY'),
    ('2120','Savings deposits','LIABILITY'),
    ('2130','Business deposits','LIABILITY'),
    ('2140','Multi-currency wallet deposits','LIABILITY');

CREATE OR REPLACE TABLE GOVERNANCE.SEED.FAQ (
    FAQ_ID   NUMBER,
    TOPIC    VARCHAR,
    QUESTION VARCHAR,
    ANSWER   VARCHAR
) COMMENT = 'Customer FAQ articles; source for the Cortex Search service on complaints and FAQs';

INSERT INTO GOVERNANCE.SEED.FAQ VALUES
    (1,'Accounts','How do I open a current account?','Visit any branch or use the app with your national ID. Opening takes about 10 minutes and a minimum first deposit may apply.'),
    (2,'Accounts','What is the Multi-Currency Wallet?','A savings account that holds a different currency from your local account, used to exchange money between currencies at the daily rate plus a small spread.'),
    (3,'Cards','What should I do if my card is lost or stolen?','Block the card immediately in the app or call the 24-hour line. A replacement is issued within 5 business days.'),
    (4,'Cards','How do I dispute a card transaction?','Open a dispute in the app within 60 days of the transaction. We resolve most disputes within 15 business days.'),
    (5,'Loans','How is my loan installment calculated?','Each installment has a principal part and an interest part computed on the outstanding balance at the contract rate.'),
    (6,'Loans','What happens if I miss an installment?','A late fee applies and the installment is reported as late. Three missed installments move the loan to default status.'),
    (7,'Currency exchange','How does currency exchange work?','Choose a source and a target account in different currencies. We apply the daily rate for the pair plus a spread that is lower for premium customers.'),
    (8,'Privacy','How is my personal data protected?','Identifiers, contact details and sensitive data are masked by default. Only roles with a business need see full or partial values.'),
    (9,'Privacy','Can I withdraw my marketing consent?','Yes. Change your channel preferences in the app at any time. Withdrawal applies to new communications immediately.'),
    (10,'Support','How fast do you answer support tickets?','Urgent tickets are answered within 4 hours and standard tickets within 2 business days.');


/*-----------------------------------------------------------------------------
  3. Tags (GOVERNANCE.TAGS, owned by FR_BANK_ADMIN)

  ALLOWED_VALUES must come first. PII_CATEGORY, SENSITIVITY_LEVEL and
  PROJ_RESTRICTED propagate to objects built from tagged data (CTAS, dbt), so
  BRONZE, SILVER and GOLD inherit the protection set on RAW.
  A tag with a masking policy cannot also take a projection, aggregation, join
  or row access policy, so each policy type has its own tag.
-----------------------------------------------------------------------------*/

USE ROLE FR_BANK_ADMIN;

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.PII_CATEGORY
    ALLOWED_VALUES 'IDENTIFIER', 'FINANCIAL', 'QUASI_ID', 'SENSITIVE', 'GEO'
    PROPAGATE = ON_DEPENDENCY_AND_DATA_MOVEMENT
    ON_CONFLICT = ALLOWED_VALUES_SEQUENCE
    COMMENT = 'PII category; drives the masking policies';

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.SENSITIVITY_LEVEL
    ALLOWED_VALUES 'RESTRICTED', 'CONFIDENTIAL', 'INTERNAL', 'PUBLIC'
    PROPAGATE = ON_DEPENDENCY_AND_DATA_MOVEMENT
    ON_CONFLICT = ALLOWED_VALUES_SEQUENCE
    COMMENT = 'Data sensitivity level of a table or column';

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.PROJ_RESTRICTED
    ALLOWED_VALUES 'restricted', 'public'
    PROPAGATE = ON_DEPENDENCY_AND_DATA_MOVEMENT
    ON_CONFLICT = ALLOWED_VALUES_SEQUENCE
    COMMENT = 'Columns most roles must not select (national ID, passport, PAN)';

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.AGG_CUSTOMER_LEVEL
    COMMENT = 'Data with one row per customer or customer event; aggregation policy';

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.JOIN_CUSTOMER_AUDIENCE
    COMMENT = 'Customer-level tables that must be joined, not listed; join policy';


/*-----------------------------------------------------------------------------
  4. Masking policies (GOVERNANCE.POLICIES) attached to PII_CATEGORY

  A role sees a full value with RL_DB_DDM_FULL_AR or the category full role,
  a partial value with RL_DB_PART_AR or the category partial role, and a
  fully masked value otherwise. Database role names are relative: inside a
  policy they resolve against the database of the protected table.
  A tag takes one masking policy per data type, so there is one policy each
  for strings, dates and numbers.
-----------------------------------------------------------------------------*/

CREATE OR REPLACE MASKING POLICY GOVERNANCE.POLICIES.MP_PII_STRING
AS (VAL VARCHAR) RETURNS VARCHAR ->
    CASE
        WHEN VAL IS NULL THEN NULL
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PII_CATEGORY') = 'GEO' THEN VAL
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PII_CATEGORY') IN ('IDENTIFIER', 'FINANCIAL') THEN
            CASE
                WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_IDENTIFIER_FULL_AR')
                  OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_DDM_FULL_AR') THEN VAL
                WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_IDENTIFIER_PART_AR')
                  OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_PART_AR')
                    THEN CONCAT(REPEAT('*', GREATEST(LENGTH(VAL) - 4, 0)), RIGHT(VAL, 4))
                ELSE '***MASKED***'
            END
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PII_CATEGORY') = 'QUASI_ID' THEN
            CASE
                WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_QUASI_ID_FULL_AR')
                  OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_DDM_FULL_AR') THEN VAL
                WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_QUASI_ID_PART_AR')
                  OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_PART_AR') THEN
                    CASE
                        WHEN VAL LIKE '%@%' THEN CONCAT(LEFT(VAL, 1), '***@', SPLIT_PART(VAL, '@', 2))
                        WHEN REGEXP_LIKE(VAL, '^[0-9+() .-]+$') THEN CONCAT('***', RIGHT(VAL, 4))
                        ELSE CONCAT(LEFT(VAL, 1), '***')
                    END
                ELSE '***MASKED***'
            END
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PII_CATEGORY') = 'SENSITIVE' THEN
            CASE
                WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_SENSITIVE_FULL_AR')
                  OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_DDM_FULL_AR') THEN VAL
                WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_SENSITIVE_PART_AR')
                  OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_PART_AR') THEN CONCAT('***', RIGHT(VAL, 3))
                ELSE '***MASKED***'
            END
        ELSE '***MASKED***'
    END;

CREATE OR REPLACE MASKING POLICY GOVERNANCE.POLICIES.MP_PII_DATE
AS (VAL DATE) RETURNS DATE ->
    CASE
        WHEN VAL IS NULL THEN NULL
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PII_CATEGORY') = 'GEO' THEN VAL
        WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_SENSITIVE_FULL_AR')
          OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_DDM_FULL_AR') THEN VAL
        WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_SENSITIVE_PART_AR')
          OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_PART_AR') THEN DATE_FROM_PARTS(YEAR(VAL), 1, 1)
        ELSE NULL
    END;

CREATE OR REPLACE MASKING POLICY GOVERNANCE.POLICIES.MP_PII_NUMBER
AS (VAL NUMBER) RETURNS NUMBER ->
    CASE
        WHEN VAL IS NULL THEN NULL
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PII_CATEGORY') = 'GEO' THEN VAL
        WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_SENSITIVE_FULL_AR')
          OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_DDM_FULL_AR') THEN VAL
        WHEN IS_DATABASE_ROLE_IN_SESSION('RL_PII_SENSITIVE_PART_AR')
          OR IS_DATABASE_ROLE_IN_SESSION('RL_DB_PART_AR') THEN ROUND(VAL, -4)
        ELSE NULL
    END;

ALTER TAG GOVERNANCE.TAGS.PII_CATEGORY SET
    MASKING POLICY GOVERNANCE.POLICIES.MP_PII_STRING,
    MASKING POLICY GOVERNANCE.POLICIES.MP_PII_DATE,
    MASKING POLICY GOVERNANCE.POLICIES.MP_PII_NUMBER;


/*-----------------------------------------------------------------------------
  5. Projection policy (tag PROJ_RESTRICTED)

  Blocks SELECT on the tagged columns (query error, not masked values) for
  every role except FR_RISK_COMPLIANCE and FR_DATA_ENGINEER. The policy
  tests CURRENT_ROLE(), so the allowed role must be the primary role.
-----------------------------------------------------------------------------*/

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


/*-----------------------------------------------------------------------------
  6. Aggregation policy (tag AGG_CUSTOMER_LEVEL)

  FR_CUSTOMER_SERVICE_JUNIOR must group rows into groups of at least 10
  distinct customers. The tag is set on the GOLD schema in
  06_rls_and_policies.sql; tables without CUSTOMER_ID are not affected.
-----------------------------------------------------------------------------*/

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


/*-----------------------------------------------------------------------------
  7. Join policy (tag JOIN_CUSTOMER_AUDIENCE)

  FR_MARKETING_ANALYST and FR_APP_CONSUMER must join the tagged tables on
  CUSTOMER_ID. The tag is set on GOLD.DIM_CUSTOMER and
  GOLD.FEAT_CUSTOMER_FEATURES in 06_rls_and_policies.sql.
-----------------------------------------------------------------------------*/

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


/*-----------------------------------------------------------------------------
  8. Verification
-----------------------------------------------------------------------------*/

SHOW TAGS IN SCHEMA GOVERNANCE.TAGS;
SHOW MASKING POLICIES IN SCHEMA GOVERNANCE.POLICIES;
SHOW PROJECTION POLICIES IN SCHEMA GOVERNANCE.POLICIES;
SHOW AGGREGATION POLICIES IN SCHEMA GOVERNANCE.POLICIES;
SHOW JOIN POLICIES IN SCHEMA GOVERNANCE.POLICIES;

USE ROLE SYSADMIN;

SELECT 'COUNTRIES' AS SEED_TABLE, COUNT(*) AS ROWS_ FROM GOVERNANCE.SEED.COUNTRIES
UNION ALL SELECT 'CITIES',           COUNT(*) FROM GOVERNANCE.SEED.CITIES
UNION ALL SELECT 'CURRENCIES',       COUNT(*) FROM GOVERNANCE.SEED.CURRENCIES
UNION ALL SELECT 'FIRST_NAMES',      COUNT(*) FROM GOVERNANCE.SEED.FIRST_NAMES
UNION ALL SELECT 'LAST_NAMES',       COUNT(*) FROM GOVERNANCE.SEED.LAST_NAMES
UNION ALL SELECT 'STREETS',          COUNT(*) FROM GOVERNANCE.SEED.STREETS
UNION ALL SELECT 'MERCHANTS',        COUNT(*) FROM GOVERNANCE.SEED.MERCHANTS
UNION ALL SELECT 'PRODUCT_CATALOG',  COUNT(*) FROM GOVERNANCE.SEED.PRODUCT_CATALOG
UNION ALL SELECT 'CHART_OF_ACCOUNTS',COUNT(*) FROM GOVERNANCE.SEED.CHART_OF_ACCOUNTS
UNION ALL SELECT 'FAQ',              COUNT(*) FROM GOVERNANCE.SEED.FAQ;
