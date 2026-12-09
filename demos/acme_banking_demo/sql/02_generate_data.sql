/*=============================================================================
  ACME Bank demo - 02 Generate synthetic data

  Creates two procedures in GOVERNANCE.UTILS and runs them:

    GEN_ACME_DATA(P_SEED, P_START_DATE, P_END_DATE, P_SCALE)
        Snowpark Python procedure. Truncates and reloads the 30 RAW tables in
        dependency order (technical_info.md section 4.2) with one transaction.
        Every random value is HASH(seed, tag, key), so the same seed gives the
        same data. P_SCALE multiplies the row targets (1.0 = full size; use
        0.05 for a quick test). Each step is logged in
        GOVERNANCE.LOGS.GENERATOR_RUNS.

    VALIDATE_ACME()
        Returns one row per check with the number of violations (must be 0)
        and stores the result in GOVERNANCE.LOGS.VALIDATION_RESULTS.
        Checks 8-12 need SILVER / GOLD and report PENDING until those exist.

  Prerequisites: 00_platform_setup.sql, 00_governance_setup.sql, 01_raw_ddl.sql.
  Procedures run as OWNER (SYSADMIN) and never select the projection-restricted
  columns (NATIONAL_ID, PASSPORT_NUMBER, PAN). The run is executed by
  FR_DATA_ENGINEER on WH_ACME_GEN.

  Design notes (how the consistency rules in section 4.3 are met)
  - ACCOUNT_ID = CUSTOMER_ID for every customer's main account (block A).
    Customers 1..8% of the base are FX-active and also own 3 wallet accounts
    in 3 other currencies (block B), so each FX customer has 4 accounts in 4
    different currencies. Block C adds more local-currency accounts.
  - Conversions pick two different accounts of the same FX customer, so the
    currencies always match FROM_CURRENCY / TO_CURRENCY and all 90 directional
    pairs appear.
  - REF_FX_RATES.RATE_VS_USD is local units per 1 USD, so the cross rate from F to
    T is rate(T) / rate(F). RATE_APPLIED = cross x (1 - SPREAD_BPS / 10000).
  - Balances, loan outstanding and loan status are derived after the activity
    tables are loaded.
  - Ids and row counts are targets; actual counts are in GENERATOR_RUNS.
=============================================================================*/

USE ROLE SYSADMIN;
USE WAREHOUSE WH_ACME_GEN;


/*-----------------------------------------------------------------------------
  1. Generator procedure
-----------------------------------------------------------------------------*/

CREATE OR REPLACE PROCEDURE GOVERNANCE.UTILS.GEN_ACME_DATA(
    P_SEED        NUMBER,
    P_START_DATE  DATE,
    P_END_DATE    DATE,
    P_SCALE       FLOAT DEFAULT 1.0
)
RETURNS VARCHAR
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
COMMENT = 'ACME banking demo: reloads the RAW tables with reproducible synthetic data'
EXECUTE AS OWNER
AS
$$
import time
import uuid

TABLES = [
    'REF_GEO_ZONES', 'REF_BRANCHES', 'REF_EMPLOYEES', 'REF_PRODUCTS', 'REF_FX_RATES', 'CUS_CUSTOMERS',
    'CUS_CUSTOMER_ADDRESSES', 'CUS_CONSENT', 'FIN_ACCOUNTS', 'FIN_TRANSACTIONS', 'FIN_GL_ENTRIES',
    'FIN_FX_CONVERSIONS', 'FIN_BUDGETS', 'LND_LOANS', 'LND_LOAN_SCHEDULE', 'LND_LOAN_PAYMENTS',
    'LND_CREDIT_SCORES', 'CRD_CARDS', 'CRD_CARD_TRANSACTIONS', 'CRD_DISPUTES', 'SLS_LEADS',
    'SLS_OPPORTUNITIES', 'SLS_PRODUCT_CONTRACTS', 'SLS_SALES_TARGETS', 'MKT_CAMPAIGNS',
    'MKT_CAMPAIGN_EVENTS', 'RSK_KYC_REVIEWS', 'RSK_AML_ALERTS', 'RSK_COMPLAINTS', 'SUP_SUPPORT_TICKETS',
]

COMPLAINT_TEXT = {
    'CARD': [
        'My card was declined at a store even though I have enough balance and nobody told me why.',
        'I was charged twice for the same purchase and the merchant says the bank must reverse it.',
        'The replacement card I requested three weeks ago has not arrived at my address.',
    ],
    'FEES': [
        'I was charged a monthly maintenance fee that was not disclosed when I opened the account.',
        'A transfer fee was applied that is higher than the one shown in the app before I confirmed.',
        'I was charged an overdraft fee although the deposit was made before the cut-off time.',
    ],
    'LOAN': [
        'My loan installment was debited after the due date and now I am shown as late.',
        'The interest on my loan statement does not match the rate in my contract.',
        'I paid off my loan early but the system still shows an outstanding balance.',
    ],
    'SERVICE': [
        'I waited more than an hour at the branch and the staff could not solve my request.',
        'Nobody returned my call after I reported a problem with my account three times.',
        'The branch employee gave me wrong information about the documents I needed.',
    ],
    'FRAUD': [
        'There are transactions on my account that I did not make and I need them investigated.',
        'Someone used my card details online and the bank did not block the payments in time.',
        'I received a phone call from a person pretending to be the bank and lost money.',
    ],
    'DIGITAL': [
        'The mobile app closes every time I try to make a transfer to another bank.',
        'I cannot log in to online banking after changing my phone and the reset email never arrives.',
        'The app shows a balance that is different from the one I see at the ATM.',
    ],
}

TICKET_SUBJECTS = [
    'Cannot see my latest transactions', 'Request for account statement',
    'Change of phone number or email', 'Card PIN reset', 'Question about a loan payment',
    'Dispute status inquiry', 'Currency exchange rate question', 'Update of personal data',
]


def main(session, p_seed, p_start_date, p_end_date, p_scale):
    S = int(p_seed)
    sc = float(p_scale) if p_scale is not None else 1.0
    span = (p_end_date - p_start_date).days
    if span < 400:
        raise Exception('The date range must cover at least 400 days')

    R = 'PROD_ACME.RAW'
    SD = "DATE '" + p_start_date.isoformat() + "'"
    ED = "DATE '" + p_end_date.isoformat() + "'"
    EDTS = "'" + p_end_date.isoformat() + " 23:59:59'::TIMESTAMP_NTZ"

    # ---- SQL building helpers (deterministic pseudo-random values) -----------
    def h(tag, key):
        return f"HASH({S}, '{tag}', {key})"

    def ri(tag, key, m, off=0):
        return f"(MOD(ABS({h(tag, key)}), {m}) + {off})"

    def rf(tag, key):
        return f"(MOD(ABS({h(tag, key)}), 1000000) / 1000000.0)"

    def gen(k):
        return f"(SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) AS N FROM TABLE(GENERATOR(ROWCOUNT => {int(k)})))"

    def lit(v):
        return "'" + v + "'" if isinstance(v, str) else str(v)

    def choice(tag, key, opts):
        r = rf(tag, key)
        tot = float(sum(w for _, w in opts))
        cum = 0.0
        parts = []
        for i, (v, w) in enumerate(opts):
            cum += w
            if i == len(opts) - 1:
                parts.append(f"ELSE {lit(v)}")
            else:
                parts.append(f"WHEN {r} < {cum / tot} THEN {lit(v)}")
        return "CASE " + " ".join(parts) + " END"

    def digits(tag, key, k):
        parts = [f"LPAD(TO_VARCHAR(MOD(ABS({h(tag + str(j), key)}), 1000000000)), 9, '0')"
                 for j in range((k + 8) // 9)]
        return f"LEFT({' || '.join(parts)}, {k})"

    def letters(tag, key, k):
        return " || ".join(f"CHR(65 + MOD(ABS({h(tag + str(j), key)}), 26))" for j in range(k))

    def national_id(key, cc):
        d8 = digits('id', key, 8)
        d9 = digits('id', key, 9)
        d11 = digits('id', key, 11)
        d13 = digits('id', key, 13)
        return f"""CASE {cc}
            WHEN 'CO' THEN {digits('id', key, 10)}
            WHEN 'BR' THEN SUBSTR({d11}, 1, 3) || '.' || SUBSTR({d11}, 4, 3) || '.' || SUBSTR({d11}, 7, 3) || '-' || SUBSTR({d11}, 10, 2)
            WHEN 'AR' THEN {d8}
            WHEN 'CL' THEN {d8} || '-' || IFF({ri('idv', key, 11)} = 10, 'K', TO_VARCHAR({ri('idv', key, 11)}))
            WHEN 'MX' THEN {letters('idl', key, 4)} || {digits('idd', key, 6)} || IFF({ri('idg', key, 2)} = 0, 'H', 'M') || {letters('idm', key, 5)} || {digits('ide', key, 2)}
            WHEN 'CR' THEN SUBSTR({d9}, 1, 1) || '-' || SUBSTR({d9}, 2, 4) || '-' || SUBSTR({d9}, 6, 4)
            WHEN 'UY' THEN SUBSTR({d8}, 1, 1) || '.' || SUBSTR({d8}, 2, 3) || '.' || SUBSTR({d8}, 5, 3) || '-' || {digits('idu', key, 1)}
            WHEN 'PA' THEN SUBSTR({d8}, 1, 1) || '-' || SUBSTR({d8}, 2, 3) || '-' || SUBSTR({d8}, 5, 4)
            WHEN 'PE' THEN {d8}
            ELSE SUBSTR({d13}, 1, 4) || '-' || SUBSTR({d13}, 5, 4) || '-' || SUBSTR({d13}, 9, 5)
        END"""

    def account_number(key, cc):
        return f"""CASE {cc}
            WHEN 'CO' THEN {digits('an', key, 11)}
            WHEN 'BR' THEN {digits('an', key, 4)} || '/' || {digits('ao', key, 8)}
            WHEN 'AR' THEN {digits('an', key, 22)}
            WHEN 'CL' THEN {digits('an', key, 10)}
            WHEN 'MX' THEN {digits('an', key, 18)}
            WHEN 'CR' THEN 'CR' || {digits('an', key, 20)}
            WHEN 'UY' THEN {digits('an', key, 10)}
            WHEN 'PA' THEN {digits('an', key, 12)}
            WHEN 'PE' THEN {digits('an', key, 20)}
            ELSE {digits('an', key, 13)}
        END"""

    # ---- seed lookups ---------------------------------------------------------
    def scalar(sql):
        return int(session.sql(sql).collect()[0][0])

    NB = scalar("SELECT SUM(BRANCHES) FROM GOVERNANCE.SEED.COUNTRIES")
    N_STREET = scalar("SELECT COUNT(*) FROM GOVERNANCE.SEED.STREETS")
    N_MERCH = scalar("SELECT COUNT(*) FROM GOVERNANCE.SEED.MERCHANTS")
    CF = {r[0]: int(r[1]) for r in session.sql(
        "SELECT LANGUAGE, COUNT(*) FROM GOVERNANCE.SEED.FIRST_NAMES GROUP BY 1").collect()}
    CL = {r[0]: int(r[1]) for r in session.sql(
        "SELECT LANGUAGE, COUNT(*) FROM GOVERNANCE.SEED.LAST_NAMES GROUP BY 1").collect()}
    if NB <= 0 or N_STREET <= 0 or N_MERCH <= 0 or 'ES' not in CF or 'PT' not in CF:
        raise Exception('Seed tables are empty: run 00_governance_setup.sql first')

    def cnt(counts, lang):
        return f"IFF({lang} = 'PT', {counts['PT']}, {counts['ES']})"

    NAME_CTES = """fnames AS (SELECT NAME, LANGUAGE, ROW_NUMBER() OVER (PARTITION BY LANGUAGE ORDER BY NAME) - 1 AS RN FROM GOVERNANCE.SEED.FIRST_NAMES),
        lnames AS (SELECT NAME, LANGUAGE, ROW_NUMBER() OVER (PARTITION BY LANGUAGE ORDER BY NAME) - 1 AS RN FROM GOVERNANCE.SEED.LAST_NAMES)"""

    def name_joins(key, lang, tag):
        return (f"JOIN fnames fn ON fn.LANGUAGE = {lang} AND fn.RN = {ri(tag + 'f', key, cnt(CF, lang))} "
                f"JOIN lnames ln ON ln.LANGUAGE = {lang} AND ln.RN = {ri(tag + 'l', key, cnt(CL, lang))}")

    # ---- volumes ----------------------------------------------------------------
    def n(x):
        return max(int(round(x * sc)), 10)

    NC = n(100000)
    NFX = max(int(NC * 0.08), 5)
    NACC = n(180000)
    NADDR = n(110000)
    NSCORE = n(180000)
    NTX = n(600000)
    NFXC = n(200000)
    NCARD = n(120000)
    NCT = n(1000000)
    NDISP = n(12000)
    NLOAN = n(60000)
    NLEAD = n(150000)
    NOPP = n(40000)
    NCON = n(70000)
    NCAMP = 300
    NEV = n(1000000)
    NKYC = n(100000)
    NAML = n(8000)
    NCOMP = n(9000)
    NTK = n(60000)
    NEMP = 2000
    MAX_TERM = 36
    if NC + 3 * NFX > NACC:
        raise Exception('Account volume too small for the FX wallets')

    run_id = uuid.uuid4().hex[:12]
    log = []
    cur = {'name': 'init'}

    def run(name, sql):
        cur['name'] = name
        t0 = time.time()
        res = session.sql(sql).collect()
        rows = 0
        if res and len(res[0]) > 0 and res[0][0] is not None:
            rows = int(res[0][0])
        log.append((len(log) + 1, name, rows, round(time.time() - t0, 2), 'OK', ''))
        return rows

    def write_log():
        for step_no, name, rows, secs, status, msg in log:
            m = msg.replace("'", "''")[:2000]
            session.sql(
                "INSERT INTO GOVERNANCE.LOGS.GENERATOR_RUNS "
                "(RUN_ID, STEP_NO, STEP_NAME, ROWS_AFFECTED, ELAPSED_SEC, STATUS, MESSAGE) "
                f"VALUES ('{run_id}', {step_no}, '{name}', {rows}, {secs}, '{status}', '{m}')").collect()

    for t in TABLES:
        session.sql(f"TRUNCATE TABLE IF EXISTS {R}.{t}").collect()

    session.sql("BEGIN").collect()
    try:
        # ---- 1. Reference ----------------------------------------------------------
        run('REF_GEO_ZONES', f"""
        INSERT INTO {R}.REF_GEO_ZONES (ZONE_ID, COUNTRY_CODE, COUNTRY_NAME, REGION, CITY, CURRENCY)
        SELECT (c.CTRY_NO - 1) * 12 + cy.CITY_NO, c.COUNTRY_CODE, c.COUNTRY_NAME, c.REGION, cy.CITY, c.CURRENCY
        FROM (SELECT COUNTRIES.*, ROW_NUMBER() OVER (ORDER BY COUNTRY_CODE) AS CTRY_NO
              FROM GOVERNANCE.SEED.COUNTRIES) c
        JOIN GOVERNANCE.SEED.CITIES cy ON cy.COUNTRY_CODE = c.COUNTRY_CODE""")

        run('REF_PRODUCTS', f"""
        INSERT INTO {R}.REF_PRODUCTS (PRODUCT_ID, FAMILY, CATEGORY, PRODUCT_NAME, TARGET_CURRENCY, BASE_SPREAD_BPS, ACTIVE_FLAG, LAUNCH_DATE)
        SELECT PRODUCT_ID, FAMILY, CATEGORY, PRODUCT_NAME, TARGET_CURRENCY, BASE_SPREAD_BPS, TRUE,
               DATEADD(day, MOD(PRODUCT_ID * 37, 365), {SD})
        FROM GOVERNANCE.SEED.PRODUCT_CATALOG""")

        run('REF_FX_RATES', f"""
        INSERT INTO {R}.REF_FX_RATES (CURRENCY, RATE_DATE, RATE_VS_USD)
        SELECT cu.CURRENCY, d.D,
               ROUND(cu.BASE_RATE * EXP(cu.ANNUAL_TREND * d.DAYNO / 365.0
                     + cu.VOLATILITY * 4 * SIN(d.DAYNO / 45.0 + cu.CURRENCY_IDX)
                     + cu.VOLATILITY * ({rf('fx', 'HASH(cu.CURRENCY_IDX, d.DAYNO)')} - 0.5)), 6)
        FROM GOVERNANCE.SEED.CURRENCIES cu
        CROSS JOIN (SELECT DATEADD(day, N - 1, {SD}) AS D, N - 1 AS DAYNO FROM {gen(span + 1)}) d
        WHERE cu.CURRENCY <> 'USD'""")

        run('REF_BRANCHES', f"""
        INSERT INTO {R}.REF_BRANCHES (BRANCH_ID, BRANCH_NAME, ZONE_ID, COUNTRY_CODE, OPENED_DATE, STATUS)
        WITH c AS (
            SELECT COUNTRY_CODE, BRANCHES,
                   ROW_NUMBER() OVER (ORDER BY COUNTRY_CODE) AS CTRY_NO,
                   SUM(BRANCHES) OVER (ORDER BY COUNTRY_CODE ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS CUM_END
            FROM GOVERNANCE.SEED.COUNTRIES)
        SELECT g.N, 'ACME ' || cy.CITY || ' ' || LPAD(TO_VARCHAR(g.N), 3, '0'),
               (c.CTRY_NO - 1) * 12 + cy.CITY_NO, c.COUNTRY_CODE,
               DATEADD(day, {ri('bopen', 'g.N', 365 * 5)}, DATE '2010-01-01'), 'OPEN'
        FROM {gen(NB)} g
        JOIN c ON g.N > c.CUM_END - c.BRANCHES AND g.N <= c.CUM_END
        JOIN GOVERNANCE.SEED.CITIES cy ON cy.COUNTRY_CODE = c.COUNTRY_CODE
             AND cy.CITY_NO = MOD(g.N - (c.CUM_END - c.BRANCHES) - 1, 12) + 1""")

        run('REF_EMPLOYEES', f"""
        INSERT INTO {R}.REF_EMPLOYEES (EMPLOYEE_ID, BRANCH_ID, MANAGER_ID, FIRST_NAME, LAST_NAME, EMAIL, ROLE_TITLE, DEPARTMENT, HIRE_DATE)
        WITH {NAME_CTES}
        SELECT e.N, b.BRANCH_ID, IFF(e.N <= {NB}, NULL, b.BRANCH_ID), fn.NAME, ln.NAME,
               LOWER(fn.NAME || '.' || ln.NAME || e.N || '@acmebank.example'),
               CASE WHEN e.N <= {NB} THEN 'Branch Manager'
                    -- The second employee of every branch is a Sales Officer; a modulo on its own
                    -- reaches only 50 of 150 branches because 9 and 150 share a factor of 3.
                    WHEN e.N BETWEEN {NB} + 1 AND 2 * {NB} OR MOD(e.N, 9) = 0 THEN 'Sales Officer'
                    WHEN MOD(e.N, 5) = 0 THEN 'Relationship Manager'
                    WHEN MOD(e.N, 3) = 0 THEN 'Teller'
                    ELSE 'Customer Advisor' END,
               CASE WHEN e.N <= {NB} THEN 'Branch Management'
                    WHEN e.N BETWEEN {NB} + 1 AND 2 * {NB} OR MOD(e.N, 9) = 0 THEN 'Sales'
                    WHEN MOD(e.N, 5) = 0 THEN 'Private Banking'
                    ELSE 'Retail Banking' END,
               DATEADD(day, {ri('hire', 'e.N', 365 * 9)}, DATE '2012-01-01')
        FROM {gen(NEMP)} e
        JOIN {R}.REF_BRANCHES b ON b.BRANCH_ID = MOD(e.N - 1, {NB}) + 1
        JOIN GOVERNANCE.SEED.COUNTRIES co ON co.COUNTRY_CODE = b.COUNTRY_CODE
        {name_joins('e.N', 'co.LANGUAGE', 'emp')}""")

        # ---- 2. Customers ------------------------------------------------------------
        run('CUS_CUSTOMERS', f"""
        INSERT INTO {R}.CUS_CUSTOMERS (CUSTOMER_ID, CUSTOMER_TYPE, SEGMENT, FIRST_NAME, LAST_NAME, COMPANY_NAME,
               NATIONAL_ID, PASSPORT_NUMBER, EMAIL, PHONE, BIRTH_DATE, ANNUAL_INCOME, LANGUAGE,
               ONBOARDING_DATE, STATUS, BRANCH_ID, ZONE_ID)
        WITH {NAME_CTES},
        base AS (
            SELECT g.N AS CUSTOMER_ID, b.BRANCH_ID, b.ZONE_ID, b.COUNTRY_CODE, co.LANGUAGE, co.DIAL_CODE,
                   IFF({rf('ctype', 'g.N')} < 0.15, 'SME', 'RETAIL') AS CUSTOMER_TYPE,
                   ROUND(LEAST(500000, 6000 * POWER(1 / (1 - 0.995 * {rf('inc', 'g.N')}), 0.75))) AS INCOME_USD
            FROM {gen(NC)} g
            JOIN {R}.REF_BRANCHES b ON b.BRANCH_ID = {ri('cbr', 'g.N', NB, 1)}
            JOIN GOVERNANCE.SEED.COUNTRIES co ON co.COUNTRY_CODE = b.COUNTRY_CODE)
        SELECT base.CUSTOMER_ID, base.CUSTOMER_TYPE,
               CASE WHEN base.CUSTOMER_TYPE = 'SME' THEN 'SME'
                    WHEN base.INCOME_USD > 120000 THEN 'PRIVATE'
                    WHEN base.INCOME_USD > 40000 THEN 'PREMIUM'
                    ELSE 'MASS' END,
               fn.NAME, ln.NAME,
               IFF(base.CUSTOMER_TYPE = 'SME',
                   ln.NAME || ' ' || {choice('csuf', 'base.CUSTOMER_ID', [('Comercial', 1), ('Servicios', 1), ('Industrias', 1), ('Logistica', 1), ('Tecnologia', 1)])}
                   || IFF(base.COUNTRY_CODE = 'BR', ' Ltda', ' S.A.'), NULL),
               {national_id('base.CUSTOMER_ID', 'base.COUNTRY_CODE')},
               IFF({rf('pp', 'base.CUSTOMER_ID')} < 0.3, {letters('ppl', 'base.CUSTOMER_ID', 2)} || {digits('ppd', 'base.CUSTOMER_ID', 7)}, NULL),
               LOWER(fn.NAME || '.' || ln.NAME || base.CUSTOMER_ID || '@'
                     || {choice('dom', 'base.CUSTOMER_ID', [('mail.example.com', 1), ('inbox.example.com', 1), ('post.example.net', 1)])}),
               base.DIAL_CODE || ' ' || {digits('ph', 'base.CUSTOMER_ID', 9)},
               DATEADD(day, -(18 * 365 + {ri('age', 'base.CUSTOMER_ID', 62 * 365)}), {ED}),
               IFF(base.CUSTOMER_TYPE = 'SME', base.INCOME_USD * 3, base.INCOME_USD),
               base.LANGUAGE,
               DATEADD(day, {ri('onb', 'base.CUSTOMER_ID', span - 30)}, {SD}),
               {choice('cst', 'base.CUSTOMER_ID', [('ACTIVE', 92), ('DORMANT', 5), ('CLOSED', 3)])},
               base.BRANCH_ID, base.ZONE_ID
        FROM base
        {name_joins('base.CUSTOMER_ID', 'base.LANGUAGE', 'cus')}""")

        run('CUS_CUSTOMER_ADDRESSES', f"""
        INSERT INTO {R}.CUS_CUSTOMER_ADDRESSES (ADDRESS_ID, CUSTOMER_ID, ADDRESS_TYPE, IS_PRIMARY, STREET_ADDRESS,
               POSTAL_CODE, CITY, COUNTRY_CODE, ZONE_ID, VALID_FROM)
        WITH ids AS (
            SELECT N AS ADDRESS_ID, IFF(N <= {NC}, N, {ri('adc', 'N', NC, 1)}) AS CUSTOMER_ID, N > {NC} AS SECONDARY
            FROM {gen(NADDR)}),
        street AS (SELECT STREET_NAME, ROW_NUMBER() OVER (ORDER BY STREET_NAME) - 1 AS RN FROM GOVERNANCE.SEED.STREETS)
        SELECT i.ADDRESS_ID, i.CUSTOMER_ID, IFF(i.SECONDARY, 'WORK', 'HOME'), NOT i.SECONDARY,
               IFF(co.LANGUAGE = 'PT', 'Rua ', 'Calle ') || st.STREET_NAME || ' ' || {ri('stn', 'i.ADDRESS_ID', 400, 1)},
               {digits('pc', 'i.ADDRESS_ID', 5)},
               z.CITY, z.COUNTRY_CODE, z.ZONE_ID, c.ONBOARDING_DATE
        FROM ids i
        JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = i.CUSTOMER_ID
        JOIN {R}.REF_GEO_ZONES z ON z.ZONE_ID = c.ZONE_ID
        JOIN GOVERNANCE.SEED.COUNTRIES co ON co.COUNTRY_CODE = z.COUNTRY_CODE
        JOIN street st ON st.RN = {ri('st', 'i.ADDRESS_ID', N_STREET)}""")

        run('CUS_CONSENT', f"""
        INSERT INTO {R}.CUS_CONSENT (CONSENT_ID, CUSTOMER_ID, CHANNEL, STATUS, VALID_FROM, VALID_TO, LEGAL_REGIME)
        WITH s AS (
            SELECT c.CUSTOMER_ID, k.K, c.ONBOARDING_DATE, c.ZONE_ID
            FROM {R}.CUS_CUSTOMERS c
            CROSS JOIN (SELECT 1 AS K UNION ALL SELECT 2 UNION ALL SELECT 3) k
            WHERE k.K < 3 OR {rf('c3', 'c.CUSTOMER_ID')} < 0.5),
        t AS (
            SELECT s.CUSTOMER_ID, s.K, s.ZONE_ID,
                   CASE s.K WHEN 1 THEN 'EMAIL'
                            WHEN 2 THEN IFF({rf('c2', 's.CUSTOMER_ID')} < 0.6, 'SMS', 'PUSH')
                            ELSE 'PHONE' END AS CHANNEL,
                   {choice('cstat', 'HASH(s.CUSTOMER_ID, s.K)', [('ACTIVE', 80), ('REVOKED', 12), ('EXPIRED', 8)])} AS STATUS,
                   DATEADD(second, {ri('cfs', 'HASH(s.CUSTOMER_ID, s.K)', 86400)},
                           DATEADD(day, {ri('cfd', 'HASH(s.CUSTOMER_ID, s.K)', 31)}, s.ONBOARDING_DATE)) AS VALID_FROM
            FROM s)
        SELECT ROW_NUMBER() OVER (ORDER BY t.CUSTOMER_ID, t.K), t.CUSTOMER_ID, t.CHANNEL, t.STATUS, t.VALID_FROM,
               IFF(t.STATUS = 'ACTIVE', NULL,
                   LEAST(DATEADD(day, 30 + {ri('cto', 'HASH(t.CUSTOMER_ID, t.K)', 700)}, t.VALID_FROM), {EDTS})),
               co.PRIVACY_LAW
        FROM t
        JOIN {R}.REF_GEO_ZONES z ON z.ZONE_ID = t.ZONE_ID
        JOIN GOVERNANCE.SEED.COUNTRIES co ON co.COUNTRY_CODE = z.COUNTRY_CODE""")

        run('LND_CREDIT_SCORES', f"""
        INSERT INTO {R}.LND_CREDIT_SCORES (SCORE_ID, CUSTOMER_ID, SCORE, BUREAU_DATE, BAND)
        WITH s AS (
            SELECT g.N AS SCORE_ID, c.CUSTOMER_ID, c.ONBOARDING_DATE,
                   ROUND(300 + 550 * ({rf('cs1', 'g.N')} * 0.5 + {rf('cs2', 'g.N')} * 0.5)) AS SCORE
            FROM {gen(NSCORE)} g
            JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = IFF(g.N <= {NC}, g.N, {ri('csc', 'g.N', NC, 1)}))
        SELECT SCORE_ID, CUSTOMER_ID, SCORE,
               DATEADD(day, {ri('csd', 'SCORE_ID', 'GREATEST(DATEDIFF(day, ONBOARDING_DATE, ' + ED + ') + 1, 1)')}, ONBOARDING_DATE),
               CASE WHEN SCORE < 580 THEN 'POOR' WHEN SCORE < 670 THEN 'FAIR' WHEN SCORE < 740 THEN 'GOOD'
                    WHEN SCORE < 800 THEN 'VERY_GOOD' ELSE 'EXCELLENT' END
        FROM s""")

        # ---- 3. Accounts ---------------------------------------------------------------
        run('FIN_ACCOUNTS', f"""
        INSERT INTO {R}.FIN_ACCOUNTS (ACCOUNT_ID, CUSTOMER_ID, PRODUCT_ID, BRANCH_ID, ACCOUNT_NUMBER, CURRENCY,
               OPENED_DATE, STATUS, OPENING_BALANCE, CURRENT_BALANCE)
        WITH a AS (
            SELECT g.N AS ACCOUNT_ID,
                   CASE WHEN g.N <= {NC} THEN g.N
                        WHEN g.N <= {NC + 3 * NFX} THEN FLOOR((g.N - {NC} - 1) / 3) + 1
                        ELSE {ri('xac', 'g.N', NC, 1)} END AS CUSTOMER_ID,
                   CASE WHEN g.N > {NC} AND g.N <= {NC + 3 * NFX} THEN MOD(g.N - {NC} - 1, 3) END AS WK,
                   CASE WHEN g.N <= {NC} THEN 'A' WHEN g.N <= {NC + 3 * NFX} THEN 'B' ELSE 'C' END AS BLK
            FROM {gen(NACC)} g),
        b AS (
            SELECT a.ACCOUNT_ID, a.CUSTOMER_ID, a.WK, a.BLK, c.CUSTOMER_TYPE, c.BRANCH_ID, c.ONBOARDING_DATE,
                   br.COUNTRY_CODE, lc.CURRENCY_IDX AS LOCAL_IDX
            FROM a
            JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = a.CUSTOMER_ID
            JOIN {R}.REF_BRANCHES br ON br.BRANCH_ID = c.BRANCH_ID
            JOIN GOVERNANCE.SEED.COUNTRIES co ON co.COUNTRY_CODE = br.COUNTRY_CODE
            JOIN GOVERNANCE.SEED.CURRENCIES lc ON lc.CURRENCY = co.CURRENCY),
        d AS (
            SELECT b.*, IFF(b.BLK = 'B',
                            MOD(b.LOCAL_IDX + MOD({ri('fxo', 'b.CUSTOMER_ID', 9)} + 3 * b.WK, 9), 10) + 1,
                            b.LOCAL_IDX) AS CCY_IDX
            FROM b)
        SELECT d.ACCOUNT_ID, d.CUSTOMER_ID,
               CASE WHEN d.BLK = 'B' THEN 6
                    WHEN d.CUSTOMER_TYPE = 'SME' THEN 4
                    ELSE {choice('aprod', 'd.ACCOUNT_ID', [(1, 30), (2, 20), (3, 25), (5, 15), (7, 10)])} END,
               d.BRANCH_ID, {account_number('d.ACCOUNT_ID', 'd.COUNTRY_CODE')}, cu.CURRENCY,
               DATEADD(day, IFF(d.BLK = 'A', 0, {ri('aod', 'd.ACCOUNT_ID', 31)}), d.ONBOARDING_DATE),
               {choice('ast', 'd.ACCOUNT_ID', [('ACTIVE', 95), ('DORMANT', 3), ('CLOSED', 2)])},
               ROUND(100 * POWER(500, {rf('aob', 'd.ACCOUNT_ID')}) * cu.BASE_RATE, 2),
               ROUND(100 * POWER(500, {rf('aob', 'd.ACCOUNT_ID')}) * cu.BASE_RATE, 2)
        FROM d
        JOIN GOVERNANCE.SEED.CURRENCIES cu ON cu.CURRENCY_IDX = d.CCY_IDX""")

        run('CRD_CARDS', f"""
        INSERT INTO {R}.CRD_CARDS (CARD_ID, CUSTOMER_ID, ACCOUNT_ID, PRODUCT_ID, PAN, CARD_TYPE, NETWORK,
               ISSUE_DATE, EXPIRY_DATE, STATUS, CREDIT_LIMIT)
        WITH k AS (
            SELECT g.N AS CARD_ID, c.CUSTOMER_ID, c.CUSTOMER_TYPE, c.ONBOARDING_DATE, a.CURRENCY,
                   IFF({rf('cnet', 'g.N')} < 0.6, '4', '5') AS FIRST_DIGIT,
                   IFF(c.CUSTOMER_TYPE = 'SME',
                       {choice('cprs', 'g.N', [(13, 60), (14, 40)])},
                       {choice('cprr', 'g.N', [(8, 30), (9, 15), (10, 25), (11, 15), (12, 5), (15, 10)])}) AS PRODUCT_ID
            FROM {gen(NCARD)} g
            JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = {ri('ccu', 'g.N', NC, 1)}
            JOIN {R}.FIN_ACCOUNTS a ON a.ACCOUNT_ID = c.CUSTOMER_ID)
        SELECT k.CARD_ID, k.CUSTOMER_ID, k.CUSTOMER_ID, k.PRODUCT_ID,
               k.FIRST_DIGIT || {digits('pan', 'k.CARD_ID', 15)},
               p.CATEGORY, IFF(k.FIRST_DIGIT = '4', 'VISA', 'MASTERCARD'),
               LEAST(DATEADD(day, {ri('cis', 'k.CARD_ID', 180)}, k.ONBOARDING_DATE), {ED}),
               DATEADD(year, 4, LEAST(DATEADD(day, {ri('cis', 'k.CARD_ID', 180)}, k.ONBOARDING_DATE), {ED})),
               {choice('cstt', 'k.CARD_ID', [('ACTIVE', 90), ('BLOCKED', 5), ('EXPIRED', 5)])},
               IFF(p.CATEGORY IN ('CREDIT', 'BUSINESS'),
                   ROUND(500 * POWER(40, {rf('clim', 'k.CARD_ID')}) * cu.BASE_RATE, 2), NULL)
        FROM k
        JOIN {R}.REF_PRODUCTS p ON p.PRODUCT_ID = k.PRODUCT_ID
        JOIN GOVERNANCE.SEED.CURRENCIES cu ON cu.CURRENCY = k.CURRENCY""")

        run('LND_LOANS', f"""
        INSERT INTO {R}.LND_LOANS (LOAN_ID, CUSTOMER_ID, ACCOUNT_ID, PRODUCT_ID, PRINCIPAL, INTEREST_RATE,
               TERM_MONTHS, ORIGINATION_DATE, CURRENCY, STATUS, OUTSTANDING)
        WITH l AS (
            SELECT g.N AS LOAN_ID, c.CUSTOMER_ID, c.CUSTOMER_TYPE, c.ONBOARDING_DATE, a.CURRENCY, cu.BASE_RATE,
                   IFF(c.CUSTOMER_TYPE = 'SME',
                       {choice('lprs', 'g.N', [(19, 40), (20, 30), (23, 30)])},
                       {choice('lprr', 'g.N', [(16, 50), (17, 20), (18, 10), (21, 10), (22, 10)])}) AS PRODUCT_ID,
                   {choice('lterm', 'g.N', [(6, 25), (12, 30), (18, 15), (24, 20), (36, 10)])} AS TERM_MONTHS
            FROM {gen(NLOAN)} g
            JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = {ri('lcu', 'g.N', NC, 1)}
            JOIN {R}.FIN_ACCOUNTS a ON a.ACCOUNT_ID = c.CUSTOMER_ID
            JOIN GOVERNANCE.SEED.CURRENCIES cu ON cu.CURRENCY = a.CURRENCY),
        p AS (
            SELECT l.*, ROUND(IFF(l.CUSTOMER_TYPE = 'SME', 5000 * POWER(40, {rf('lamt', 'l.LOAN_ID')}),
                                  500 * POWER(100, {rf('lamt', 'l.LOAN_ID')})) * l.BASE_RATE, 2) AS PRINCIPAL
            FROM l)
        SELECT p.LOAN_ID, p.CUSTOMER_ID, p.CUSTOMER_ID, p.PRODUCT_ID, p.PRINCIPAL,
               ROUND(IFF(p.CUSTOMER_TYPE = 'SME', 6 + 12 * {rf('lrat', 'p.LOAN_ID')}, 8 + 16 * {rf('lrat', 'p.LOAN_ID')}), 2),
               p.TERM_MONTHS,
               DATEADD(day, {ri('lod', 'p.LOAN_ID', 'GREATEST(DATEDIFF(day, p.ONBOARDING_DATE, ' + ED + ') - 30, 1)')}, p.ONBOARDING_DATE),
               p.CURRENCY, 'ACTIVE', p.PRINCIPAL
        FROM p""")

        # ---- 4. Activity ----------------------------------------------------------------
        run('FIN_TRANSACTIONS', f"""
        INSERT INTO {R}.FIN_TRANSACTIONS (TRANSACTION_ID, ACCOUNT_ID, TRANSACTION_TS, AMOUNT, CURRENCY, CHANNEL,
               CATEGORY, DESCRIPTION, FX_CONVERSION_ID)
        WITH t AS (
            SELECT g.N AS TRANSACTION_ID, {ri('tac', 'g.N', NACC, 1)} AS ACCOUNT_ID,
                   {choice('tcat', 'g.N', [('SALARY', 8), ('DEPOSIT', 10), ('TRANSFER_IN', 14), ('INTEREST', 3), ('TRANSFER_OUT', 18), ('WITHDRAWAL', 15), ('PAYMENT', 27), ('FEE', 5)])} AS CATEGORY,
                   {choice('tchn', 'g.N', [('MOBILE', 30), ('ONLINE', 25), ('ATM', 20), ('POS', 15), ('BRANCH', 10)])} AS CHANNEL,
                   {rf('tamt', 'g.N')} AS R
            FROM {gen(NTX)} g)
        SELECT t.TRANSACTION_ID, t.ACCOUNT_ID,
               DATEADD(second, {ri('tsec', 't.TRANSACTION_ID', 86400)},
                       DATEADD(day, {ri('tday', 't.TRANSACTION_ID', 'DATEDIFF(day, a.OPENED_DATE, ' + ED + ') + 1')}, a.OPENED_DATE)),
               IFF(t.CATEGORY IN ('SALARY', 'DEPOSIT', 'TRANSFER_IN', 'INTEREST'), 1, -1)
                 * ROUND(CASE t.CATEGORY WHEN 'SALARY' THEN 600 * POWER(6, t.R)
                                         WHEN 'FEE' THEN 1 + 9 * t.R
                                         WHEN 'INTEREST' THEN 1 + 49 * t.R
                                         ELSE 5 * POWER(400, t.R) END * cu.BASE_RATE, 2),
               a.CURRENCY, t.CHANNEL, t.CATEGORY, INITCAP(REPLACE(t.CATEGORY, '_', ' ')), NULL
        FROM t
        JOIN {R}.FIN_ACCOUNTS a ON a.ACCOUNT_ID = t.ACCOUNT_ID
        JOIN GOVERNANCE.SEED.CURRENCIES cu ON cu.CURRENCY = a.CURRENCY""")

        run('FIN_FX_CONVERSIONS', f"""
        INSERT INTO {R}.FIN_FX_CONVERSIONS (CONVERSION_ID, CUSTOMER_ID, FROM_ACCOUNT_ID, TO_ACCOUNT_ID, PRODUCT_ID,
               FROM_CURRENCY, TO_CURRENCY, FROM_AMOUNT, TO_AMOUNT, RATE_APPLIED, SPREAD_BPS, CONVERSION_TS, CHANNEL)
        WITH f AS (
            SELECT g.N AS CONVERSION_ID, {ri('fxc', 'g.N', NFX, 1)} AS CUSTOMER_ID,
                   {ri('fxa', 'g.N', 4)} AS I1, {ri('fxb', 'g.N', 3)} AS I2R
            FROM {gen(NFXC)} g),
        h AS (
            SELECT f.CONVERSION_ID, f.CUSTOMER_ID,
                   IFF(f.I1 = 0, f.CUSTOMER_ID, {NC} + 3 * (f.CUSTOMER_ID - 1) + f.I1) AS FROM_ACCOUNT_ID,
                   IFF(MOD(f.I1 + 1 + f.I2R, 4) = 0, f.CUSTOMER_ID,
                       {NC} + 3 * (f.CUSTOMER_ID - 1) + MOD(f.I1 + 1 + f.I2R, 4)) AS TO_ACCOUNT_ID
            FROM f),
        j AS (
            SELECT h.*, fa.CURRENCY AS FROM_CCY, ta.CURRENCY AS TO_CCY,
                   GREATEST(fa.OPENED_DATE, ta.OPENED_DATE) AS MIN_DATE, c.SEGMENT
            FROM h
            JOIN {R}.FIN_ACCOUNTS fa ON fa.ACCOUNT_ID = h.FROM_ACCOUNT_ID
            JOIN {R}.FIN_ACCOUNTS ta ON ta.ACCOUNT_ID = h.TO_ACCOUNT_ID
            JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = h.CUSTOMER_ID),
        k AS (
            SELECT j.*,
                   DATEADD(second, {ri('fxs', 'j.CONVERSION_ID', 86400)},
                           DATEADD(day, {ri('fxd', 'j.CONVERSION_ID', 'DATEDIFF(day, j.MIN_DATE, ' + ED + ') + 1')}, j.MIN_DATE)) AS CONVERSION_TS
            FROM j),
        m AS (
            SELECT k.*, COALESCE(r1.RATE_VS_USD, 1) AS R_FROM, COALESCE(r2.RATE_VS_USD, 1) AS R_TO,
                   p.PRODUCT_ID,
                   ROUND(p.BASE_SPREAD_BPS * CASE k.SEGMENT WHEN 'PRIVATE' THEN 0.4 WHEN 'PREMIUM' THEN 0.6
                                                            WHEN 'SME' THEN 0.8 ELSE 1.0 END) AS SPREAD_BPS
            FROM k
            LEFT JOIN {R}.REF_FX_RATES r1 ON r1.CURRENCY = k.FROM_CCY AND r1.RATE_DATE = k.CONVERSION_TS::DATE
            LEFT JOIN {R}.REF_FX_RATES r2 ON r2.CURRENCY = k.TO_CCY AND r2.RATE_DATE = k.CONVERSION_TS::DATE
            JOIN {R}.REF_PRODUCTS p ON p.FAMILY = 'CURRENCY_EXCHANGE' AND p.TARGET_CURRENCY = k.TO_CCY),
        q AS (
            SELECT m.*,
                   ROUND(20 * POWER(250, {rf('fxm', 'm.CONVERSION_ID')}) * m.R_FROM, 2) AS FROM_AMOUNT,
                   ROUND((m.R_TO / m.R_FROM) * (1 - m.SPREAD_BPS / 10000.0), 12) AS RATE_APPLIED
            FROM m)
        SELECT q.CONVERSION_ID, q.CUSTOMER_ID, q.FROM_ACCOUNT_ID, q.TO_ACCOUNT_ID, q.PRODUCT_ID,
               q.FROM_CCY, q.TO_CCY, q.FROM_AMOUNT, ROUND(q.FROM_AMOUNT * q.RATE_APPLIED, 2), q.RATE_APPLIED,
               q.SPREAD_BPS, q.CONVERSION_TS,
               {choice('fxch', 'q.CONVERSION_ID', [('MOBILE', 45), ('ONLINE', 35), ('BRANCH', 20)])}
        FROM q""")

        run('FIN_TRANSACTIONS_FX', f"""
        INSERT INTO {R}.FIN_TRANSACTIONS (TRANSACTION_ID, ACCOUNT_ID, TRANSACTION_TS, AMOUNT, CURRENCY, CHANNEL,
               CATEGORY, DESCRIPTION, FX_CONVERSION_ID)
        SELECT {NTX} + 2 * (CONVERSION_ID - 1) + 1, FROM_ACCOUNT_ID, CONVERSION_TS, -FROM_AMOUNT, FROM_CURRENCY,
               CHANNEL, 'FX_CONVERSION', 'FX debit to ' || TO_CURRENCY, CONVERSION_ID
        FROM {R}.FIN_FX_CONVERSIONS
        UNION ALL
        SELECT {NTX} + 2 * (CONVERSION_ID - 1) + 2, TO_ACCOUNT_ID, CONVERSION_TS, TO_AMOUNT, TO_CURRENCY,
               CHANNEL, 'FX_CONVERSION', 'FX credit from ' || FROM_CURRENCY, CONVERSION_ID
        FROM {R}.FIN_FX_CONVERSIONS""")

        run('FIN_ACCOUNT_BALANCES', f"""
        UPDATE {R}.FIN_ACCOUNTS a
        SET CURRENT_BALANCE = a.OPENING_BALANCE + s.TOTAL
        FROM (SELECT ACCOUNT_ID, SUM(AMOUNT) AS TOTAL FROM {R}.FIN_TRANSACTIONS GROUP BY ACCOUNT_ID) s
        WHERE a.ACCOUNT_ID = s.ACCOUNT_ID""")

        run('FIN_GL_ENTRIES', f"""
        INSERT INTO {R}.FIN_GL_ENTRIES (GL_ENTRY_ID, ENTRY_DATE, ACCOUNT_CODE, COUNTRY_CODE, TRANSACTION_ID, AMOUNT, CURRENCY, ENTRY_SIDE)
        SELECT t.TRANSACTION_ID, t.TRANSACTION_TS::DATE,
               CASE a.PRODUCT_ID WHEN 4 THEN '2130' WHEN 6 THEN '2140' WHEN 3 THEN '2120' WHEN 7 THEN '2120' ELSE '2110' END,
               br.COUNTRY_CODE, t.TRANSACTION_ID, t.AMOUNT, t.CURRENCY, IFF(t.AMOUNT < 0, 'DEBIT', 'CREDIT')
        FROM {R}.FIN_TRANSACTIONS t
        JOIN {R}.FIN_ACCOUNTS a ON a.ACCOUNT_ID = t.ACCOUNT_ID
        JOIN {R}.REF_BRANCHES br ON br.BRANCH_ID = a.BRANCH_ID""")

        run('CRD_CARD_TRANSACTIONS', f"""
        INSERT INTO {R}.CRD_CARD_TRANSACTIONS (CARD_TXN_ID, CARD_ID, TXN_TS, MERCHANT_NAME, MCC, AMOUNT, CURRENCY, STATUS)
        WITH mer AS (SELECT MERCHANT_NAME, MCC, ROW_NUMBER() OVER (ORDER BY MERCHANT_NAME) - 1 AS RN FROM GOVERNANCE.SEED.MERCHANTS),
        t AS (SELECT g.N AS CARD_TXN_ID, {ri('ctc', 'g.N', NCARD, 1)} AS CARD_ID FROM {gen(NCT)} g)
        SELECT t.CARD_TXN_ID, t.CARD_ID,
               DATEADD(second, {ri('cts', 't.CARD_TXN_ID', 86400)},
                       DATEADD(day, {ri('ctd', 't.CARD_TXN_ID', 'DATEDIFF(day, c.ISSUE_DATE, ' + ED + ') + 1')}, c.ISSUE_DATE)),
               m.MERCHANT_NAME, m.MCC,
               ROUND(5 * POWER(300, {rf('cta', 't.CARD_TXN_ID')}) * cu.BASE_RATE, 2),
               a.CURRENCY,
               {choice('ctst', 't.CARD_TXN_ID', [('APPROVED', 94), ('DECLINED', 4), ('REVERSED', 2)])}
        FROM t
        JOIN {R}.CRD_CARDS c ON c.CARD_ID = t.CARD_ID
        JOIN {R}.FIN_ACCOUNTS a ON a.ACCOUNT_ID = c.ACCOUNT_ID
        JOIN GOVERNANCE.SEED.CURRENCIES cu ON cu.CURRENCY = a.CURRENCY
        JOIN mer m ON m.RN = {ri('cmr', 't.CARD_TXN_ID', N_MERCH)}""")

        run('CRD_DISPUTES', f"""
        INSERT INTO {R}.CRD_DISPUTES (DISPUTE_ID, CARD_TXN_ID, OPENED_DATE, REASON, STATUS, RESOLUTION_DAYS)
        WITH d AS (
            SELECT g.N AS DISPUTE_ID, 1 + (g.N - 1) * {max(NCT // NDISP, 1)} AS CARD_TXN_ID,
                   {choice('dst', 'g.N', [('RESOLVED_CUSTOMER', 45), ('RESOLVED_MERCHANT', 30), ('OPEN', 15), ('REJECTED', 10)])} AS STATUS
            FROM {gen(NDISP)} g)
        SELECT d.DISPUTE_ID, d.CARD_TXN_ID,
               LEAST(DATEADD(day, 1 + {ri('dod', 'd.DISPUTE_ID', 30)}, ct.TXN_TS::DATE), {ED}),
               {choice('drs', 'd.DISPUTE_ID', [('FRAUD', 35), ('NOT_RECEIVED', 25), ('DUPLICATE', 15), ('WRONG_AMOUNT', 15), ('OTHER', 10)])},
               d.STATUS,
               IFF(d.STATUS = 'OPEN', NULL, 3 + {ri('drd', 'd.DISPUTE_ID', 40)})
        FROM d
        JOIN {R}.CRD_CARD_TRANSACTIONS ct ON ct.CARD_TXN_ID = d.CARD_TXN_ID""")

        run('LND_LOAN_SCHEDULE', f"""
        INSERT INTO {R}.LND_LOAN_SCHEDULE (LOAN_ID, INSTALLMENT_NO, DUE_DATE, PRINCIPAL_DUE, INTEREST_DUE)
        SELECT l.LOAN_ID, k.N, DATEADD(month, k.N, l.ORIGINATION_DATE),
               IFF(k.N = l.TERM_MONTHS,
                   l.PRINCIPAL - (l.TERM_MONTHS - 1) * ROUND(l.PRINCIPAL / l.TERM_MONTHS, 2),
                   ROUND(l.PRINCIPAL / l.TERM_MONTHS, 2)),
               ROUND(l.PRINCIPAL * (l.TERM_MONTHS - k.N + 1) / l.TERM_MONTHS * l.INTEREST_RATE / 1200, 2)
        FROM {R}.LND_LOANS l
        JOIN {gen(MAX_TERM)} k ON k.N <= l.TERM_MONTHS""")

        run('LND_LOAN_PAYMENTS', f"""
        INSERT INTO {R}.LND_LOAN_PAYMENTS (PAYMENT_ID, LOAN_ID, INSTALLMENT_NO, PAYMENT_DATE, PRINCIPAL_PAID, INTEREST_PAID, STATUS)
        WITH s AS (
            SELECT ls.LOAN_ID, ls.INSTALLMENT_NO, ls.DUE_DATE, ls.PRINCIPAL_DUE, ls.INTEREST_DUE,
                   {rf('pay', 'HASH(ls.LOAN_ID, ls.INSTALLMENT_NO)')} AS R,
                   IFF({rf('bad', 'ls.LOAN_ID')} < 0.08, 0.40, 0.03) AS MISS_RATE
            FROM {R}.LND_LOAN_SCHEDULE ls
            WHERE ls.DUE_DATE <= {ED}),
        p AS (
            SELECT s.*, IFF(s.R < s.MISS_RATE + 0.10, 'LATE', 'ON_TIME') AS STATUS
            FROM s WHERE s.R >= s.MISS_RATE)
        SELECT ROW_NUMBER() OVER (ORDER BY p.LOAN_ID, p.INSTALLMENT_NO), p.LOAN_ID, p.INSTALLMENT_NO,
               LEAST(IFF(p.STATUS = 'LATE',
                         DATEADD(day, 1 + {ri('plt', 'HASH(p.LOAN_ID, p.INSTALLMENT_NO)', 25)}, p.DUE_DATE),
                         DATEADD(day, -{ri('pon', 'HASH(p.LOAN_ID, p.INSTALLMENT_NO)', 4)}, p.DUE_DATE)), {ED}),
               p.PRINCIPAL_DUE, p.INTEREST_DUE, p.STATUS
        FROM p""")

        run('LND_LOANS_OUTSTANDING', f"""
        UPDATE {R}.LND_LOANS l
        SET OUTSTANDING = l.PRINCIPAL - x.PAID,
            STATUS = CASE WHEN l.PRINCIPAL - x.PAID <= 0 THEN 'CLOSED'
                          WHEN x.DUE_CNT - x.PAID_CNT >= 3 THEN 'DEFAULT'
                          ELSE 'ACTIVE' END
        FROM (SELECT ls.LOAN_ID,
                     COALESCE(SUM(lp.PRINCIPAL_PAID), 0) AS PAID,
                     COUNT_IF(ls.DUE_DATE <= {ED}) AS DUE_CNT,
                     COUNT(lp.PAYMENT_ID) AS PAID_CNT
              FROM {R}.LND_LOAN_SCHEDULE ls
              LEFT JOIN {R}.LND_LOAN_PAYMENTS lp ON lp.LOAN_ID = ls.LOAN_ID AND lp.INSTALLMENT_NO = ls.INSTALLMENT_NO
              GROUP BY ls.LOAN_ID) x
        WHERE l.LOAN_ID = x.LOAN_ID""")

        # ---- 5. Sales and marketing --------------------------------------------------------
        run('MKT_CAMPAIGNS', f"""
        INSERT INTO {R}.MKT_CAMPAIGNS (CAMPAIGN_ID, NAME, CHANNEL, BUDGET_USD, START_DATE, END_DATE)
        WITH c AS (
            SELECT g.N AS CAMPAIGN_ID,
                   {choice('cch', 'g.N', [('EMAIL', 40), ('SMS', 25), ('PUSH', 25), ('PHONE', 10)])} AS CHANNEL,
                   DATEADD(day, {ri('cps', 'g.N', span - 30)}, {SD}) AS START_DATE,
                   30 + {ri('cpl', 'g.N', 91)} AS DURATION
            FROM {gen(NCAMP)} g)
        SELECT c.CAMPAIGN_ID,
               c.CHANNEL || ' ' || {choice('cth', 'c.CAMPAIGN_ID', [('Savings Boost', 1), ('Card Cashback', 1), ('Loan Offer', 1), ('FX Promo', 1), ('Insurance Bundle', 1), ('Welcome', 1), ('Retention', 1), ('Payroll Switch', 1)])}
                   || ' ' || c.CAMPAIGN_ID,
               c.CHANNEL, ROUND(2000 * POWER(40, {rf('cpb', 'c.CAMPAIGN_ID')}), 2),
               c.START_DATE, LEAST(DATEADD(day, c.DURATION, c.START_DATE), {ED})
        FROM c""")

        n_off = scalar(f"SELECT COUNT(*) FROM {R}.REF_EMPLOYEES WHERE ROLE_TITLE = 'Sales Officer'")
        run('SLS_LEADS', f"""
        INSERT INTO {R}.SLS_LEADS (LEAD_ID, EMPLOYEE_ID, CAMPAIGN_ID, FIRST_NAME, LAST_NAME, EMAIL, PHONE, SOURCE, STATUS, CREATED_DATE)
        WITH {NAME_CTES},
        officers AS (
            SELECT e.EMPLOYEE_ID, co.LANGUAGE, co.DIAL_CODE, ROW_NUMBER() OVER (ORDER BY e.EMPLOYEE_ID) - 1 AS RN
            FROM {R}.REF_EMPLOYEES e
            JOIN {R}.REF_BRANCHES b ON b.BRANCH_ID = e.BRANCH_ID
            JOIN GOVERNANCE.SEED.COUNTRIES co ON co.COUNTRY_CODE = b.COUNTRY_CODE
            WHERE e.ROLE_TITLE = 'Sales Officer'),
        l AS (
            SELECT g.N AS LEAD_ID, o.EMPLOYEE_ID, o.LANGUAGE, o.DIAL_CODE,
                   IFF({rf('lcm', 'g.N')} < 0.7, {ri('lcp', 'g.N', NCAMP, 1)}, NULL) AS CAMPAIGN_ID
            FROM {gen(NLEAD)} g
            JOIN officers o ON o.RN = {ri('lof', 'g.N', n_off)})
        SELECT l.LEAD_ID, l.EMPLOYEE_ID, l.CAMPAIGN_ID, fn.NAME, ln.NAME,
               LOWER(fn.NAME || '.' || ln.NAME || 'l' || l.LEAD_ID || '@mail.example.com'),
               l.DIAL_CODE || ' ' || {digits('lph', 'l.LEAD_ID', 9)},
               IFF(l.CAMPAIGN_ID IS NOT NULL, 'CAMPAIGN',
                   {choice('lsr', 'l.LEAD_ID', [('BRANCH', 30), ('WEB', 30), ('REFERRAL', 25), ('CALL_CENTER', 15)])}),
               {choice('lst', 'l.LEAD_ID', [('NEW', 25), ('CONTACTED', 30), ('QUALIFIED', 25), ('LOST', 20)])},
               DATEADD(day, {ri('lcd', 'l.LEAD_ID', span + 1)}, {SD})
        FROM l
        {name_joins('l.LEAD_ID', 'l.LANGUAGE', 'led')}""")

        run('SLS_OPPORTUNITIES', f"""
        INSERT INTO {R}.SLS_OPPORTUNITIES (OPPORTUNITY_ID, LEAD_ID, PRODUCT_ID, STAGE, AMOUNT_USD, PROBABILITY, CREATED_DATE, CLOSE_DATE)
        WITH o AS (
            SELECT g.N AS OPPORTUNITY_ID, ld.LEAD_ID,
                   {ri('opr', 'g.N', 35, 1)} AS PRODUCT_ID,
                   {choice('ost', 'g.N', [('PROSPECTING', 20), ('QUALIFICATION', 20), ('PROPOSAL', 20), ('NEGOTIATION', 10), ('CLOSED_WON', 20), ('CLOSED_LOST', 10)])} AS STAGE,
                   LEAST(DATEADD(day, {ri('ocd', 'g.N', 31)}, ld.CREATED_DATE), {ED}) AS CREATED_DATE
            FROM {gen(NOPP)} g
            JOIN {R}.SLS_LEADS ld ON ld.LEAD_ID = 1 + (g.N - 1) * {max(NLEAD // NOPP, 1)})
        SELECT o.OPPORTUNITY_ID, o.LEAD_ID, o.PRODUCT_ID, o.STAGE,
               ROUND(1000 * POWER(150, {rf('oam', 'o.OPPORTUNITY_ID')}), 2),
               CASE o.STAGE WHEN 'PROSPECTING' THEN 10 WHEN 'QUALIFICATION' THEN 25 WHEN 'PROPOSAL' THEN 50
                            WHEN 'NEGOTIATION' THEN 75 WHEN 'CLOSED_WON' THEN 100 ELSE 0 END,
               o.CREATED_DATE,
               IFF(o.STAGE IN ('CLOSED_WON', 'CLOSED_LOST'),
                   LEAST(DATEADD(day, 15 + {ri('ocl', 'o.OPPORTUNITY_ID', 120)}, o.CREATED_DATE), {ED}),
                   DATEADD(day, 30 + {ri('oce', 'o.OPPORTUNITY_ID', 150)}, o.CREATED_DATE))
        FROM o""")

        run('SLS_PRODUCT_CONTRACTS_WON', f"""
        INSERT INTO {R}.SLS_PRODUCT_CONTRACTS (CONTRACT_ID, OPPORTUNITY_ID, CUSTOMER_ID, PRODUCT_ID, SIGNED_AMOUNT_USD, SIGNED_DATE)
        SELECT ROW_NUMBER() OVER (ORDER BY OPPORTUNITY_ID), OPPORTUNITY_ID,
               {ri('wcu', 'OPPORTUNITY_ID', NC, 1)}, PRODUCT_ID, AMOUNT_USD, CLOSE_DATE
        FROM {R}.SLS_OPPORTUNITIES
        WHERE STAGE = 'CLOSED_WON'""")

        n_won = scalar(f"SELECT COUNT(*) FROM {R}.SLS_PRODUCT_CONTRACTS")
        n_direct = max(NCON - n_won, 0)
        run('SLS_PRODUCT_CONTRACTS_DIRECT', f"""
        INSERT INTO {R}.SLS_PRODUCT_CONTRACTS (CONTRACT_ID, OPPORTUNITY_ID, CUSTOMER_ID, PRODUCT_ID, SIGNED_AMOUNT_USD, SIGNED_DATE)
        SELECT {n_won} + g.N, NULL, c.CUSTOMER_ID, {ri('dpr', 'g.N', 35, 1)},
               ROUND(300 * POWER(200, {rf('dam', 'g.N')}), 2),
               DATEADD(day, {ri('ddt', 'g.N', 'DATEDIFF(day, c.ONBOARDING_DATE, ' + ED + ') + 1')}, c.ONBOARDING_DATE)
        FROM {gen(max(n_direct, 1))} g
        JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = {ri('dcu', 'g.N', NC, 1)}
        WHERE g.N <= {n_direct}""")

        run('SLS_SALES_TARGETS', f"""
        INSERT INTO {R}.SLS_SALES_TARGETS (EMPLOYEE_ID, PERIOD, TARGET_AMOUNT_USD)
        WITH months AS (
            SELECT DATEADD(month, -(N - 1), DATE_TRUNC('month', {ED})) AS PERIOD FROM {gen(12)}),
        rc AS (
            SELECT co.REGION, DATE_TRUNC('month', pc.SIGNED_DATE) AS PERIOD, SUM(pc.SIGNED_AMOUNT_USD) AS TOTAL
            FROM {R}.SLS_PRODUCT_CONTRACTS pc
            JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = pc.CUSTOMER_ID
            JOIN {R}.REF_BRANCHES b ON b.BRANCH_ID = c.BRANCH_ID
            JOIN GOVERNANCE.SEED.COUNTRIES co ON co.COUNTRY_CODE = b.COUNTRY_CODE
            GROUP BY 1, 2),
        officers AS (
            SELECT e.EMPLOYEE_ID, co.REGION
            FROM {R}.REF_EMPLOYEES e
            JOIN {R}.REF_BRANCHES b ON b.BRANCH_ID = e.BRANCH_ID
            JOIN GOVERNANCE.SEED.COUNTRIES co ON co.COUNTRY_CODE = b.COUNTRY_CODE
            WHERE e.ROLE_TITLE = 'Sales Officer'),
        offn AS (SELECT REGION, COUNT(*) AS N_OFF FROM officers GROUP BY REGION)
        SELECT officers.EMPLOYEE_ID, m.PERIOD, ROUND(COALESCE(rc.TOTAL, 0) / offn.N_OFF, 2)
        FROM officers
        CROSS JOIN months m
        JOIN offn ON offn.REGION = officers.REGION
        LEFT JOIN rc ON rc.REGION = officers.REGION AND rc.PERIOD = m.PERIOD""")

        run('FIN_BUDGETS', f"""
        INSERT INTO {R}.FIN_BUDGETS (BRANCH_ID, PERIOD, REVENUE_BUDGET_USD, OPEX_BUDGET_USD)
        WITH months AS (
            SELECT DATEADD(month, -(N - 1), DATE_TRUNC('month', {ED})) AS PERIOD, 12 - N AS MIDX FROM {gen(12)})
        SELECT b.BRANCH_ID, m.PERIOD,
               ROUND((60000 + {ri('bud', 'b.BRANCH_ID', 240000)}) * (1 + 0.01 * m.MIDX), 2),
               ROUND((60000 + {ri('bud', 'b.BRANCH_ID', 240000)}) * (1 + 0.01 * m.MIDX) * 0.55, 2)
        FROM {R}.REF_BRANCHES b
        CROSS JOIN months m""")

        n_consent = scalar(f"SELECT COUNT(*) FROM {R}.CUS_CONSENT")
        run('MKT_CAMPAIGN_EVENTS', f"""
        INSERT INTO {R}.MKT_CAMPAIGN_EVENTS (EVENT_ID, CAMPAIGN_ID, CUSTOMER_ID, EVENT_TYPE, EVENT_TS, CHANNEL, REVENUE_USD)
        WITH cpn AS (
            SELECT CAMPAIGN_ID, CHANNEL, START_DATE, END_DATE,
                   ROW_NUMBER() OVER (PARTITION BY CHANNEL ORDER BY CAMPAIGN_ID) - 1 AS RN
            FROM {R}.MKT_CAMPAIGNS),
        chan AS (SELECT CHANNEL, COUNT(*) AS N_CH FROM cpn GROUP BY CHANNEL),
        cand AS (
            SELECT g.N AS CAND_ID, {ri('evc', 'g.N', n_consent, 1)} AS CONSENT_ID
            FROM {gen(int(NEV * 3))} g),
        ev AS (
            SELECT cand.CAND_ID, cn.CUSTOMER_ID, cn.CHANNEL, cn.VALID_FROM,
                   COALESCE(cn.VALID_TO, {EDTS}) AS VALID_TO,
                   {ri('evp', 'cand.CAND_ID', 'chan.N_CH')} AS TARGET_RN
            FROM cand
            JOIN {R}.CUS_CONSENT cn ON cn.CONSENT_ID = cand.CONSENT_ID
            JOIN chan ON chan.CHANNEL = cn.CHANNEL),
        w AS (
            SELECT ev.CAND_ID, ev.CUSTOMER_ID, ev.CHANNEL, cpn.CAMPAIGN_ID,
                   GREATEST(ev.VALID_FROM, cpn.START_DATE::TIMESTAMP_NTZ) AS LOW_TS,
                   LEAST(ev.VALID_TO, DATEADD(second, 86399, cpn.END_DATE::TIMESTAMP_NTZ)) AS HIGH_TS
            FROM ev
            JOIN cpn ON cpn.CHANNEL = ev.CHANNEL AND cpn.RN = ev.TARGET_RN),
        f AS (
            SELECT * FROM w WHERE LOW_TS <= HIGH_TS ORDER BY CAND_ID LIMIT {NEV})
        SELECT ROW_NUMBER() OVER (ORDER BY f.CAND_ID), f.CAMPAIGN_ID, f.CUSTOMER_ID,
               CASE WHEN {rf('evt', 'f.CAND_ID')} < 0.80 THEN 'IMPRESSION'
                    WHEN {rf('evt', 'f.CAND_ID')} < 0.95 THEN 'CLICK' ELSE 'CONVERSION' END,
               DATEADD(second,
                       {ri('evs', 'f.CAND_ID', 'GREATEST(DATEDIFF(second, f.LOW_TS, f.HIGH_TS), 1)')},
                       f.LOW_TS),
               f.CHANNEL,
               IFF({rf('evt', 'f.CAND_ID')} >= 0.95, ROUND(20 + 480 * {rf('evr', 'f.CAND_ID')}, 2), 0)
        FROM f""")

        # ---- 6. Risk and service --------------------------------------------------------------
        run('RSK_KYC_REVIEWS', f"""
        INSERT INTO {R}.RSK_KYC_REVIEWS (KYC_ID, CUSTOMER_ID, EMPLOYEE_ID, REVIEW_DATE, RISK_RATING, OUTCOME)
        SELECT g.N, c.CUSTOMER_ID, c.BRANCH_ID + {NB} * {ri('kce', 'g.N', 13)},
               LEAST(DATEADD(day, {ri('krd', 'g.N', 365)}, c.ONBOARDING_DATE), {ED}),
               {choice('krr', 'g.N', [('LOW', 70), ('MEDIUM', 22), ('HIGH', 8)])},
               {choice('kro', 'g.N', [('PASSED', 90), ('ESCALATED', 7), ('FAILED', 3)])}
        FROM {gen(NKYC)} g
        JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = IFF(g.N <= {NC}, g.N, {ri('kcu', 'g.N', NC, 1)})""")

        run('RSK_AML_ALERTS', f"""
        INSERT INTO {R}.RSK_AML_ALERTS (ALERT_ID, CUSTOMER_ID, TRANSACTION_ID, RULE_CODE, SCORE, STATUS, CREATED_DATE)
        WITH a AS (
            SELECT g.N AS ALERT_ID, IFF({rf('amt', 'g.N')} < 0.7, {ri('amx', 'g.N', NTX, 1)}, NULL) AS TXN
            FROM {gen(NAML)} g),
        s AS (
            SELECT a.ALERT_ID, COALESCE(ac.CUSTOMER_ID, {ri('amc', 'a.ALERT_ID', NC, 1)}) AS CUSTOMER_ID, a.TXN,
                   {choice('amr', 'a.ALERT_ID', [('STRUCTURING', 25), ('HIGH_VALUE', 25), ('RAPID_MOVEMENT', 20), ('GEO_RISK', 15), ('SANCTIONS_SCREEN', 15)])} AS RULE_CODE,
                   ROUND(40 + 60 * {rf('ams', 'a.ALERT_ID')}, 2) AS SCORE,
                   {choice('amst', 'a.ALERT_ID', [('OPEN', 30), ('UNDER_REVIEW', 25), ('CLOSED_FALSE_POSITIVE', 35), ('SAR_FILED', 10)])} AS STATUS,
                   IFF(t.TRANSACTION_ID IS NOT NULL,
                       LEAST(DATEADD(day, {ri('amd', 'a.ALERT_ID', 4)}, t.TRANSACTION_TS::DATE), {ED}),
                       DATEADD(day, {ri('amg', 'a.ALERT_ID', span + 1)}, {SD})) AS CREATED_DATE
            FROM a
            LEFT JOIN {R}.FIN_TRANSACTIONS t ON t.TRANSACTION_ID = a.TXN
            LEFT JOIN {R}.FIN_ACCOUNTS ac ON ac.ACCOUNT_ID = t.ACCOUNT_ID)
        -- Alerts older than 90 days are worked down: only recent ones keep an
        -- OPEN or UNDER_REVIEW status, so the backlog has a realistic age.
        SELECT s.ALERT_ID, s.CUSTOMER_ID, s.TXN, s.RULE_CODE, s.SCORE,
               IFF(s.STATUS IN ('OPEN', 'UNDER_REVIEW') AND s.CREATED_DATE < DATEADD(day, -90, {ED}),
                   IFF({rf('amz', 's.ALERT_ID')} < 0.92, 'CLOSED_FALSE_POSITIVE', 'SAR_FILED'), s.STATUS),
               s.CREATED_DATE
        FROM s""")

        complaint_cat = [('CARD', 20), ('FEES', 20), ('LOAN', 15), ('SERVICE', 20), ('FRAUD', 10), ('DIGITAL', 15)]
        desc_cases = " ".join(
            f"WHEN q.CATEGORY = '{cat}' AND q.V = {i} THEN '{txt.replace(chr(39), chr(39) * 2)}'"
            for cat, texts in COMPLAINT_TEXT.items() for i, txt in enumerate(texts))
        run('RSK_COMPLAINTS', f"""
        INSERT INTO {R}.RSK_COMPLAINTS (COMPLAINT_ID, CUSTOMER_ID, BRANCH_ID, CATEGORY, DESCRIPTION, OPENED_DATE, STATUS, RESOLUTION_DAYS)
        WITH q AS (
            SELECT g.N AS COMPLAINT_ID, c.CUSTOMER_ID, c.BRANCH_ID, c.ONBOARDING_DATE,
                   {choice('cmc', 'g.N', complaint_cat)} AS CATEGORY, {ri('cmv', 'g.N', 3)} AS V,
                   {choice('cms', 'g.N', [('RESOLVED', 80), ('OPEN', 12), ('ESCALATED', 8)])} AS STATUS
            FROM {gen(NCOMP)} g
            JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = {ri('cmu', 'g.N', NC, 1)})
        SELECT q.COMPLAINT_ID, q.CUSTOMER_ID, q.BRANCH_ID, q.CATEGORY,
               CASE {desc_cases} END,
               DATEADD(day, {ri('cmd', 'q.COMPLAINT_ID', 'GREATEST(DATEDIFF(day, q.ONBOARDING_DATE, ' + ED + ') + 1, 1)')}, q.ONBOARDING_DATE),
               q.STATUS,
               IFF(q.STATUS = 'RESOLVED', 2 + {ri('cmr', 'q.COMPLAINT_ID', 40)}, NULL)
        FROM q""")

        subj = " ".join(f"WHEN {i} THEN '{s}'" for i, s in enumerate(TICKET_SUBJECTS))
        run('SUP_SUPPORT_TICKETS', f"""
        INSERT INTO {R}.SUP_SUPPORT_TICKETS (TICKET_ID, CUSTOMER_ID, CHANNEL, PRIORITY, SUBJECT, OPENED_TS, CLOSED_TS, SLA_MET)
        WITH q AS (
            SELECT g.N AS TICKET_ID, c.CUSTOMER_ID, c.ONBOARDING_DATE,
                   {choice('tkc', 'g.N', [('PHONE', 30), ('EMAIL', 20), ('CHAT', 25), ('APP', 20), ('BRANCH', 5)])} AS CHANNEL,
                   {choice('tkp', 'g.N', [('LOW', 40), ('MEDIUM', 40), ('HIGH', 15), ('URGENT', 5)])} AS PRIORITY
            FROM {gen(NTK)} g
            JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = {ri('tku', 'g.N', NC, 1)}),
        r AS (
            SELECT q.*, CASE q.PRIORITY WHEN 'URGENT' THEN 240 WHEN 'HIGH' THEN 1440 WHEN 'MEDIUM' THEN 2880 ELSE 7200 END AS SLA_MIN,
                   DATEADD(second, {ri('tks', 'q.TICKET_ID', 86400)},
                           DATEADD(day, {ri('tkd', 'q.TICKET_ID', 'GREATEST(DATEDIFF(day, q.ONBOARDING_DATE, ' + ED + '), 1)')}, q.ONBOARDING_DATE)) AS OPENED_TS
            FROM q)
        SELECT r.TICKET_ID, r.CUSTOMER_ID, r.CHANNEL, r.PRIORITY,
               CASE {ri('tkj', 'r.TICKET_ID', len(TICKET_SUBJECTS))} {subj} END,
               r.OPENED_TS,
               -- Tickets older than 30 days are always closed; only recent ones can stay open.
               IFF({rf('tkx', 'r.TICKET_ID')} < IFF(r.OPENED_TS < DATEADD(day, -30, {ED}), 1.01, 0.8),
                   DATEADD(minute, 10 + {ri('tkm', 'r.TICKET_ID', 'ROUND(r.SLA_MIN * 1.2)')}, r.OPENED_TS), NULL),
               IFF({rf('tkx', 'r.TICKET_ID')} < IFF(r.OPENED_TS < DATEADD(day, -30, {ED}), 1.01, 0.8),
                   10 + {ri('tkm', 'r.TICKET_ID', 'ROUND(r.SLA_MIN * 1.2)')} <= r.SLA_MIN, NULL)
        FROM r""")

        session.sql("COMMIT").collect()
    except Exception as e:
        try:
            session.sql("ROLLBACK").collect()
        except Exception:
            pass
        log.append((len(log) + 1, cur['name'], 0, 0, 'FAILED', str(e)))
        write_log()
        raise

    write_log()
    total = sum(r[2] for r in log)
    return f"OK run_id={run_id} steps={len(log)} rows_affected={total}"
$$;


/*-----------------------------------------------------------------------------
  2. Validation procedure
-----------------------------------------------------------------------------*/

CREATE OR REPLACE PROCEDURE GOVERNANCE.UTILS.VALIDATE_ACME()
RETURNS TABLE (CHECK_NO NUMBER, CHECK_NAME VARCHAR, VIOLATIONS NUMBER, STATUS VARCHAR)
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
COMMENT = 'ACME banking demo: data consistency checks; every check must return 0 violations'
EXECUTE AS OWNER
AS
$$
def main(session):
    R = 'PROD_ACME.RAW'

    def scalar(sql):
        return int(session.sql(sql).collect()[0][0] or 0)

    fks = [
        ('REF_BRANCHES', 'ZONE_ID', 'REF_GEO_ZONES', 'ZONE_ID'),
        ('REF_EMPLOYEES', 'BRANCH_ID', 'REF_BRANCHES', 'BRANCH_ID'),
        ('REF_EMPLOYEES', 'MANAGER_ID', 'REF_EMPLOYEES', 'EMPLOYEE_ID'),
        ('CUS_CUSTOMERS', 'BRANCH_ID', 'REF_BRANCHES', 'BRANCH_ID'),
        ('CUS_CUSTOMERS', 'ZONE_ID', 'REF_GEO_ZONES', 'ZONE_ID'),
        ('CUS_CUSTOMER_ADDRESSES', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('CUS_CUSTOMER_ADDRESSES', 'ZONE_ID', 'REF_GEO_ZONES', 'ZONE_ID'),
        ('CUS_CONSENT', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('LND_CREDIT_SCORES', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('FIN_ACCOUNTS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('FIN_ACCOUNTS', 'PRODUCT_ID', 'REF_PRODUCTS', 'PRODUCT_ID'),
        ('FIN_ACCOUNTS', 'BRANCH_ID', 'REF_BRANCHES', 'BRANCH_ID'),
        ('FIN_TRANSACTIONS', 'ACCOUNT_ID', 'FIN_ACCOUNTS', 'ACCOUNT_ID'),
        ('FIN_GL_ENTRIES', 'TRANSACTION_ID', 'FIN_TRANSACTIONS', 'TRANSACTION_ID'),
        ('FIN_FX_CONVERSIONS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('FIN_FX_CONVERSIONS', 'FROM_ACCOUNT_ID', 'FIN_ACCOUNTS', 'ACCOUNT_ID'),
        ('FIN_FX_CONVERSIONS', 'TO_ACCOUNT_ID', 'FIN_ACCOUNTS', 'ACCOUNT_ID'),
        ('FIN_FX_CONVERSIONS', 'PRODUCT_ID', 'REF_PRODUCTS', 'PRODUCT_ID'),
        ('FIN_BUDGETS', 'BRANCH_ID', 'REF_BRANCHES', 'BRANCH_ID'),
        ('LND_LOANS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('LND_LOANS', 'ACCOUNT_ID', 'FIN_ACCOUNTS', 'ACCOUNT_ID'),
        ('LND_LOANS', 'PRODUCT_ID', 'REF_PRODUCTS', 'PRODUCT_ID'),
        ('LND_LOAN_SCHEDULE', 'LOAN_ID', 'LND_LOANS', 'LOAN_ID'),
        ('LND_LOAN_PAYMENTS', 'LOAN_ID', 'LND_LOANS', 'LOAN_ID'),
        ('CRD_CARDS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('CRD_CARDS', 'ACCOUNT_ID', 'FIN_ACCOUNTS', 'ACCOUNT_ID'),
        ('CRD_CARDS', 'PRODUCT_ID', 'REF_PRODUCTS', 'PRODUCT_ID'),
        ('CRD_CARD_TRANSACTIONS', 'CARD_ID', 'CRD_CARDS', 'CARD_ID'),
        ('CRD_DISPUTES', 'CARD_TXN_ID', 'CRD_CARD_TRANSACTIONS', 'CARD_TXN_ID'),
        ('SLS_LEADS', 'EMPLOYEE_ID', 'REF_EMPLOYEES', 'EMPLOYEE_ID'),
        ('SLS_LEADS', 'CAMPAIGN_ID', 'MKT_CAMPAIGNS', 'CAMPAIGN_ID'),
        ('SLS_OPPORTUNITIES', 'LEAD_ID', 'SLS_LEADS', 'LEAD_ID'),
        ('SLS_OPPORTUNITIES', 'PRODUCT_ID', 'REF_PRODUCTS', 'PRODUCT_ID'),
        ('SLS_PRODUCT_CONTRACTS', 'OPPORTUNITY_ID', 'SLS_OPPORTUNITIES', 'OPPORTUNITY_ID'),
        ('SLS_PRODUCT_CONTRACTS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('SLS_PRODUCT_CONTRACTS', 'PRODUCT_ID', 'REF_PRODUCTS', 'PRODUCT_ID'),
        ('SLS_SALES_TARGETS', 'EMPLOYEE_ID', 'REF_EMPLOYEES', 'EMPLOYEE_ID'),
        ('MKT_CAMPAIGN_EVENTS', 'CAMPAIGN_ID', 'MKT_CAMPAIGNS', 'CAMPAIGN_ID'),
        ('MKT_CAMPAIGN_EVENTS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('RSK_KYC_REVIEWS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('RSK_KYC_REVIEWS', 'EMPLOYEE_ID', 'REF_EMPLOYEES', 'EMPLOYEE_ID'),
        ('RSK_AML_ALERTS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('RSK_AML_ALERTS', 'TRANSACTION_ID', 'FIN_TRANSACTIONS', 'TRANSACTION_ID'),
        ('RSK_COMPLAINTS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
        ('RSK_COMPLAINTS', 'BRANCH_ID', 'REF_BRANCHES', 'BRANCH_ID'),
        ('SUP_SUPPORT_TICKETS', 'CUSTOMER_ID', 'CUS_CUSTOMERS', 'CUSTOMER_ID'),
    ]
    orphans = 0
    for child, col, parent, pcol in fks:
        orphans += scalar(
            f"SELECT COUNT(*) FROM {R}.{child} c LEFT JOIN {R}.{parent} p ON p.{pcol} = c.{col} "
            f"WHERE c.{col} IS NOT NULL AND p.{pcol} IS NULL")
    orphans += scalar(
        f"SELECT COUNT(*) FROM {R}.FIN_GL_ENTRIES g LEFT JOIN GOVERNANCE.SEED.CHART_OF_ACCOUNTS c "
        f"ON c.ACCOUNT_CODE = g.ACCOUNT_CODE WHERE c.ACCOUNT_CODE IS NULL")

    balances = scalar(f"""
        SELECT COUNT(*) FROM {R}.FIN_ACCOUNTS a
        LEFT JOIN (SELECT ACCOUNT_ID, SUM(AMOUNT) AS TOTAL FROM {R}.FIN_TRANSACTIONS GROUP BY ACCOUNT_ID) t
               ON t.ACCOUNT_ID = a.ACCOUNT_ID
        WHERE a.CURRENT_BALANCE <> a.OPENING_BALANCE + COALESCE(t.TOTAL, 0)""")

    loans = scalar(f"""
        SELECT COUNT(*) FROM {R}.LND_LOANS l
        LEFT JOIN (SELECT LOAN_ID, SUM(PRINCIPAL_PAID) AS PAID FROM {R}.LND_LOAN_PAYMENTS GROUP BY LOAN_ID) p
               ON p.LOAN_ID = l.LOAN_ID
        WHERE l.OUTSTANDING <> l.PRINCIPAL - COALESCE(p.PAID, 0)""")

    gl = scalar(f"""
        SELECT COUNT(*) FROM (
            SELECT t.TRANSACTION_TS::DATE AS D, br.COUNTRY_CODE AS C,
                   CASE a.PRODUCT_ID WHEN 4 THEN '2130' WHEN 6 THEN '2140' WHEN 3 THEN '2120' WHEN 7 THEN '2120' ELSE '2110' END AS CODE,
                   SUM(t.AMOUNT) AS AMT
            FROM {R}.FIN_TRANSACTIONS t
            JOIN {R}.FIN_ACCOUNTS a ON a.ACCOUNT_ID = t.ACCOUNT_ID
            JOIN {R}.REF_BRANCHES br ON br.BRANCH_ID = a.BRANCH_ID
            GROUP BY 1, 2, 3) x
        FULL OUTER JOIN (
            SELECT ENTRY_DATE AS D, COUNTRY_CODE AS C, ACCOUNT_CODE AS CODE, SUM(AMOUNT) AS AMT
            FROM {R}.FIN_GL_ENTRIES GROUP BY 1, 2, 3) g
          ON x.D = g.D AND x.C = g.C AND x.CODE = g.CODE
        WHERE COALESCE(x.AMT, 0) <> COALESCE(g.AMT, 0)""")

    consent = scalar(f"""
        SELECT COUNT(DISTINCT e.EVENT_ID) FROM {R}.MKT_CAMPAIGN_EVENTS e
        LEFT JOIN {R}.CUS_CONSENT c
               ON c.CUSTOMER_ID = e.CUSTOMER_ID AND c.CHANNEL = e.CHANNEL
              AND e.EVENT_TS >= c.VALID_FROM AND (c.VALID_TO IS NULL OR e.EVENT_TS <= c.VALID_TO)
        WHERE c.CONSENT_ID IS NULL""")

    address = scalar(f"""
        SELECT COUNT(*) FROM {R}.CUS_CUSTOMER_ADDRESSES a
        JOIN {R}.CUS_CUSTOMERS c ON c.CUSTOMER_ID = a.CUSTOMER_ID
        JOIN {R}.REF_BRANCHES b ON b.BRANCH_ID = c.BRANCH_ID
        WHERE a.COUNTRY_CODE <> b.COUNTRY_CODE""")

    fx = scalar(f"""
        WITH x AS (
            SELECT fc.*, fa.CUSTOMER_ID AS FA_CUST, fa.CURRENCY AS FA_CCY, ta.CUSTOMER_ID AS TA_CUST, ta.CURRENCY AS TA_CCY,
                   COALESCE(r1.RATE_VS_USD, 1) AS R_FROM, COALESCE(r2.RATE_VS_USD, 1) AS R_TO
            FROM {R}.FIN_FX_CONVERSIONS fc
            JOIN {R}.FIN_ACCOUNTS fa ON fa.ACCOUNT_ID = fc.FROM_ACCOUNT_ID
            JOIN {R}.FIN_ACCOUNTS ta ON ta.ACCOUNT_ID = fc.TO_ACCOUNT_ID
            LEFT JOIN {R}.REF_FX_RATES r1 ON r1.CURRENCY = fc.FROM_CURRENCY AND r1.RATE_DATE = fc.CONVERSION_TS::DATE
            LEFT JOIN {R}.REF_FX_RATES r2 ON r2.CURRENCY = fc.TO_CURRENCY AND r2.RATE_DATE = fc.CONVERSION_TS::DATE),
        d AS (
            SELECT FX_CONVERSION_ID,
                   COUNT_IF(AMOUNT < 0) AS N_DEBIT, COUNT_IF(AMOUNT > 0) AS N_CREDIT,
                   SUM(IFF(AMOUNT < 0, ACCOUNT_ID, NULL)) AS D_ACC, SUM(IFF(AMOUNT > 0, ACCOUNT_ID, NULL)) AS C_ACC,
                   SUM(IFF(AMOUNT < 0, -AMOUNT, NULL)) AS D_AMT, SUM(IFF(AMOUNT > 0, AMOUNT, NULL)) AS C_AMT
            FROM {R}.FIN_TRANSACTIONS WHERE FX_CONVERSION_ID IS NOT NULL GROUP BY FX_CONVERSION_ID)
        SELECT COUNT(*) FROM x LEFT JOIN d ON d.FX_CONVERSION_ID = x.CONVERSION_ID
        WHERE x.FA_CUST <> x.CUSTOMER_ID OR x.TA_CUST <> x.CUSTOMER_ID
           OR x.FA_CCY <> x.FROM_CURRENCY OR x.TA_CCY <> x.TO_CURRENCY OR x.FROM_CURRENCY = x.TO_CURRENCY
           OR d.N_DEBIT IS NULL OR d.N_DEBIT <> 1 OR d.N_CREDIT <> 1
           OR d.D_ACC <> x.FROM_ACCOUNT_ID OR d.C_ACC <> x.TO_ACCOUNT_ID
           OR d.D_AMT <> x.FROM_AMOUNT OR d.C_AMT <> x.TO_AMOUNT
           OR ABS(x.TO_AMOUNT - x.FROM_AMOUNT * x.RATE_APPLIED) > 0.01
           OR x.RATE_APPLIED > (x.R_TO / x.R_FROM) * (1 + 0.000001)
           OR x.RATE_APPLIED < (x.R_TO / x.R_FROM) * (1 - x.SPREAD_BPS / 10000.0 - 0.000001)""")

    pending = 'PENDING (needs SILVER / GOLD)'
    checks = [
        (1, 'Orphan FKs across all declared relationships', orphans, None),
        (2, 'Accounts whose balance differs from transactions', balances, None),
        (3, 'Loans whose outstanding differs from payments', loans, None),
        (4, 'Days where GL and transactions differ', gl, None),
        (5, 'Campaign events without active consent', consent, None),
        (6, 'Customers whose address country differs from branch country', address, None),
        (7, 'Currency exchanges with mismatched account currency, missing debit or credit, or a rate outside the allowed spread', fx, None),
        (8, 'Tables in a tagged schema (SILVER, GOLD) with no column matching the RLS policy signature or an alias', None, pending),
        (9, 'Branch managers or country directors with no row in the RLS mapping tables', None, pending),
        (10, 'Columns named NATIONAL_ID, PASSPORT_NUMBER or PAN without the PROJ_RESTRICTED tag', None, pending),
        (11, 'GOLD tables with a CUSTOMER_ID column that do not show the aggregation policy in POLICY_REFERENCES', None, pending),
        (12, 'DIM_CUSTOMER or FEAT_CUSTOMER_FEATURES without the JOIN_CUSTOMER_AUDIENCE tag', None, pending),
    ]
    rows = []
    for no, name, v, st in checks:
        status = st if st else ('OK' if v == 0 else 'VIOLATIONS')
        rows.append((no, name, v, status))

    for no, name, v, status in rows:
        session.sql(
            "INSERT INTO GOVERNANCE.LOGS.VALIDATION_RESULTS (CHECK_NAME, VIOLATIONS, STATUS) "
            f"SELECT '{name}', {('NULL' if v is None else v)}, '{status}'").collect()

    return session.create_dataframe(rows, schema=['CHECK_NO', 'CHECK_NAME', 'VIOLATIONS', 'STATUS'])
$$;


/*-----------------------------------------------------------------------------
  3. Grants (GOVERNANCE.UTILS is managed access: the owner SYSADMIN grants)
-----------------------------------------------------------------------------*/

GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.GEN_ACME_DATA(NUMBER, DATE, DATE, FLOAT) TO ROLE FR_DATA_ENGINEER;
GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.VALIDATE_ACME()                          TO ROLE FR_DATA_ENGINEER;
GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.VALIDATE_ACME()                          TO ROLE FR_BANK_ADMIN;
GRANT USAGE ON PROCEDURE GOVERNANCE.UTILS.VALIDATE_ACME()                          TO ROLE FR_RISK_COMPLIANCE;


/*-----------------------------------------------------------------------------
  4. Run: generate, then validate
     Use a small scale first (0.02) to test, then run again with 1.0.
-----------------------------------------------------------------------------*/

USE ROLE FR_DATA_ENGINEER;
USE WAREHOUSE WH_ACME_GEN;

-- Quick test (about 2% of the volume)
-- CALL GOVERNANCE.UTILS.GEN_ACME_DATA(42, '2021-01-01'::DATE, '2026-11-25'::DATE, 0.02);
-- CALL GOVERNANCE.UTILS.VALIDATE_ACME();

-- Full run (reloads every table; uncomment once the quick test validates with 0 violations)
CALL GOVERNANCE.UTILS.GEN_ACME_DATA(42, '2021-01-01'::DATE, '2026-11-30'::DATE, 1.0);
CALL GOVERNANCE.UTILS.VALIDATE_ACME();


/*-----------------------------------------------------------------------------
  5. Verification: row counts and generator log
-----------------------------------------------------------------------------*/

SELECT TABLE_NAME, ROW_COUNT
FROM PROD_ACME.INFORMATION_SCHEMA.TABLES
WHERE TABLE_SCHEMA = 'RAW'
ORDER BY ROW_COUNT DESC;

SELECT STEP_NO, STEP_NAME, ROWS_AFFECTED, ELAPSED_SEC, STATUS, MESSAGE
FROM GOVERNANCE.LOGS.GENERATOR_RUNS
WHERE RUN_ID = (SELECT RUN_ID FROM GOVERNANCE.LOGS.GENERATOR_RUNS ORDER BY LOGGED_AT DESC LIMIT 1)
ORDER BY STEP_NO;
