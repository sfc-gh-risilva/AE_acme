# ACME Bank - business context

This document describes the business behind the ACME banking demo: what the bank does, the people who use its data, the synthetic sources that feed it, and the consumers that read it. For the technical design (schemas, pipelines, policies, generation logic) see [technical_info.md](technical_info.md). Spanish version: [acme_context_es.md](acme_context_es.md).

## 1. The business

ACME Bank is a fictional mid-sized retail and SME bank operating across Latin America (LATAM) in 10 countries, with 150 branches grouped into four regions. It offers current and savings accounts, debit and credit cards, personal and business loans, and a catalogue of savings and insurance products.

| Item | Value |
|---|---|
| Legal entity | ACME Bank Holding (fictional), with one local subsidiary per country |
| Markets | Colombia (CO), Brazil (BR), Argentina (AR), Chile (CL), Mexico (MX), Costa Rica (CR), Uruguay (UY), Panama (PA), Peru (PE), Honduras (HN) |
| Languages | Spanish (all markets except Brazil), Portuguese (Brazil) |
| Branches | 150 (BR 28, MX 28, CO 22, AR 18, CL 16, PE 14, CR 8, UY 6, PA 6, HN 4) |
| Customers | ~100,000 (retail 85%, SME 15%) |
| Accounts | ~180,000 |
| Reporting currency | USD. Local currencies are kept on each account and converted with daily FX rates |
| Data history | 2021-01-01 to 2026-11-25 |

### 1.0 Markets and regions

| Region | Countries | Local currency |
|---|---|---|
| Brazil | Brazil | BRL |
| Mexico and Central America | Mexico, Costa Rica, Panama, Honduras | MXN, CRC, USD (Panama), HNL |
| Andean | Colombia, Peru | COP, PEN |
| Southern Cone | Argentina, Chile, Uruguay | ARS, CLP, UYU |

Panama is dollarized, so its accounts are in USD with no FX conversion. Argentina's peso has a high-inflation profile in the generated FX series, which makes it useful for FX and inflation demos.

| Country | National ID (PII identifier) | Local account key (financial PII) | Data protection regime (consent) |
|---|---|---|---|
| Colombia | Cédula de ciudadanía (CC) | Account number | Habeas Data (Ley 1581) |
| Brazil | CPF | Agência and conta | LGPD |
| Argentina | DNI | CBU | Ley 25.326 |
| Chile | RUT | Account number | Ley 19.628 |
| Mexico | CURP / RFC | CLABE | LFPDPPP |
| Costa Rica | Cédula de identidad | IBAN CR | Ley 8968 |
| Uruguay | Cédula de identidad | Account number | Ley 18.331 |
| Panama | Cédula | Account number | Ley 81 |
| Peru | DNI | CCI | Ley 29733 |
| Honduras | DNI (Tarjeta de identidad) | Account number | Local regulation |

Identifiers are generated in the right format for each country but are not valid real documents.

### 1.1 Business areas

| Area | What it does | Key question it answers |
|---|---|---|
| Customers | Onboarding, KYC, profile, segmentation | Who are our customers and how risky are they? |
| Finance | Accounts, transactions, general ledger, budgets | Where does money move and do the books reconcile? |
| Lending | Personal, auto and SME loans, repayment schedules | How is the loan book performing? Who is in arrears? |
| Cards | Debit and credit cards, card transactions, disputes | How are cards used, and where do disputes come from? |
| Sales | Leads, opportunities, product contracts, sales targets | Is the pipeline on track to meet target? |
| Marketing | Campaigns, impressions, clicks, consent (privacy law per country) | Which campaigns return value per dollar spent? |
| Risk and compliance | KYC reviews, AML alerts, complaints | Where are the compliance and conduct risks? |
| Customer service | Support tickets and resolution | How fast and how well do we resolve customer issues? |

### 1.2 Products (catalogue)

| Family | Examples |
|---|---|
| Accounts | Current account (basic, plus), savings account, business account |
| Cards | Debit card, classic credit card, gold credit card, business card |
| Loans | Personal loan, auto loan, SME working-capital loan, SME equipment loan |
| Savings and investment | Fixed deposit (3, 6, 12 months), savings plan |
| Insurance | Home insurance, card protection, life insurance |
| Currency exchange | Spot currency exchange between any pair of the 10 operating currencies (COP, BRL, ARS, CLP, MXN, CRC, UYU, PEN, HNL, USD), covering all 10 countries. Done between a customer's own accounts, in branch, online or in the app. Cross rates are derived through USD from the daily rate plus a spread |

Products are reference data in the `REF_PRODUCTS` table (about 45 rows).

Currency exchange works like this: the customer chooses a source account and a target account in different currencies, the bank applies the daily rate for the pair plus a spread in basis points (lower for premium segments), and the conversion posts as a debit on the source account and a credit on the target account. Panama is dollarized, so Panamanian customers exchange between USD and the other currencies.

## 2. People and personas

Each persona maps to a functional role in Snowflake (see section 4). Personas determine what each person may see: masked or unmasked PII, all branches or one branch, row-level or aggregated data.

| Persona | Typical question | What they see | Functional role |
|---|---|---|---|
| Bank administrator (platform owner) | Who has access to what? | Governance metadata only; no customer PII | `FR_BANK_ADMIN` |
| Data engineer | Are the pipelines loading correctly? | Full RAW and BRONZE (PII masked by default in SILVER/GOLD unless granted) | `FR_DATA_ENGINEER` |
| Risk and compliance officer | Which customers have open AML alerts? | Unmasked identifiers and KYC data | `FR_RISK_COMPLIANCE` |
| CFO and finance controller | Do GL totals match transactions? Is the P&L on track? | Aggregated finance data; masked customer PII | `FR_CFO_FINANCE` |
| Branch manager | How is my branch performing? Who are my top customers? | Only customers and accounts of their own branch (tag-based RLS) | `FR_BRANCH_MANAGER` |
| Country director | How is my country performing across all its branches? | Only the data of their own country (tag-based RLS) | `FR_COUNTRY_DIRECTOR` |
| Sales manager | Is the pipeline on target? Which leads convert best? | Leads, opportunities and contracts; masked PII | `FR_SALES_MANAGER` |
| Marketing analyst | Which campaign has the best ROI? | Campaign events and consent status; no identifiers | `FR_MARKETING_ANALYST` |
| Customer service agent (junior) | What is the status of this ticket? | Aggregated views only (aggregation policy) | `FR_CUSTOMER_SERVICE_JUNIOR` |
| Data scientist | Which customers are likely to churn or default? | Feature tables with pseudonymized keys | `FR_DATA_SCIENTIST` |
| Executive (read-only) | Show me the KPIs for the board | GOLD KPIs and dashboards only | `FR_APP_CONSUMER` |

### 2.1 Persona stories

- **Ana, branch manager, Bogotá (Colombia).** Opens the Streamlit app each morning and sees her two Bogotá branches, their customers and their balances. She does not see customers from other branches, even though the same tables hold them. Her colleague Carlos opens the same app and sees only Medellín. Deployed as the users `ANA_BOGOTA` and `CARLOS_MEDELLIN`.
- **Marcelo, risk officer, São Paulo (Brazil).** Reviews AML alerts across all countries. He needs the national ID and full name to investigate, so his role is granted the full-visibility database roles for PII.
- **Lucia, junior analyst in customer service.** Can ask how many tickets were opened last week by channel. She cannot pull individual tickets or customer names; the aggregation policy blocks row-level queries on customer data.
- **Priya, data scientist.** Trains a churn model on the feature table. Customer keys are pseudonymized and PII columns are masked.
- **The board.** Reads the AI/BI dashboards and the HTML quarterly report. Both draw only on GOLD.

### 2.2 Service users

| Service user | Purpose | Authentication | Role |
|---|---|---|---|
| `SVC_ETL_STREAMS` | Runs the RAW → BRONZE tasks | Key-pair | `FR_DATA_ENGINEER` |
| `SVC_SYNTHETIC_GEN` | Runs the synthetic data generator | Key-pair | `FR_DATA_ENGINEER` (generation only) |
| `SVC_SAR_APP` | Runtime identity of the SAR app | Snowflake-managed | `FR_APP_CONSUMER` |
| `SVC_AGENT` | Cortex Agent execution identity | Snowflake-managed | `FR_APP_CONSUMER` |

Service users never hold a PII-unmasked role except the data engineering service user that runs the pipelines, and only for the duration of the load.

## 3. Synthetic sources

No real customer data is used. All data is generated and reproducible (fixed seed). It is shaped to look like the systems a real bank would have:

| Source system (simulated) | Feeds tables | Format in RAW |
|---|---|---|
| CRM (customer master) | CUS_CUSTOMERS, CUS_CUSTOMER_ADDRESSES, CUS_CONSENT | Table, original CRM column names |
| Core banking | FIN_ACCOUNTS, FIN_TRANSACTIONS, CRD_CARDS | Table, batched by business date |
| Treasury and FX desk | FIN_FX_CONVERSIONS | Table, batched by business date |
| Loan origination system | LND_LOANS, LND_LOAN_SCHEDULE, LND_LOAN_PAYMENTS | Table, batched |
| Card processor | CRD_CARD_TRANSACTIONS, CRD_DISPUTES | Table, batched |
| General ledger | FIN_GL_ENTRIES, FIN_BUDGETS | Table, daily |
| Sales CRM | SLS_LEADS, SLS_OPPORTUNITIES, SLS_PRODUCT_CONTRACTS, SLS_SALES_TARGETS | Table |
| Marketing automation | MKT_CAMPAIGNS, MKT_CAMPAIGN_EVENTS | Table, event stream |
| Compliance platform | RSK_KYC_REVIEWS, RSK_AML_ALERTS, RSK_COMPLAINTS | Table |
| Helpdesk | SUP_SUPPORT_TICKETS | Table |
| Reference data | REF_BRANCHES, REF_EMPLOYEES, REF_PRODUCTS, REF_GEO_ZONES, REF_FX_RATES | Table |

### 3.1 Consistency rules

The generator guarantees these invariants, and the validation scripts check them:

1. Every foreign key resolves (zero orphans).
2. Account balance equals opening balance plus the sum of its transactions.
3. Loan outstanding equals principal minus paid principal from LND_LOAN_PAYMENTS.
4. GL totals for each day equal the transaction totals for that day, per account type.
5. Campaign events exist only for customers with active consent at the time of the event.
6. A customer's address is valid for their country, and the branch belongs to the same country.
7. Employee sales targets are consistent with the sales totals of their branch's region.
8. Every currency exchange has a debit and a credit posted to the customer's own accounts, in the matching currencies, and the applied rate is within the allowed spread of the daily cross rate.

### 3.2 Volumes

| Layer | Largest tables | Approx. rows |
|---|---|---|
| RAW | FIN_TRANSACTIONS, CRD_CARD_TRANSACTIONS, LND_LOAN_PAYMENTS, MKT_CAMPAIGN_EVENTS, FIN_GL_ENTRIES | 1,000,000 each |
| RAW | Master and mid-size tables | 1,000 to 200,000 |
| GOLD | Marts (summaries) | thousands to tens of thousands |

## 4. Roles and access

### 4.1 Functional roles (what people are assigned)

| Functional role | Persona | Database access |
|---|---|---|
| `FR_BANK_ADMIN` | Bank administrator | Owner of governance objects; no data reads |
| `FR_DATA_ENGINEER` | Data engineer, service users | RAW, BRONZE, SILVER, GOLD read/write; PII full on load |
| `FR_RISK_COMPLIANCE` | Risk officer | GOLD and SILVER; PII full (`RL_DB_DDM_FULL_AR`) |
| `FR_CFO_FINANCE` | CFO | GOLD; PII partial (`RL_DB_PART_AR`) |
| `FR_BRANCH_MANAGER` | Branch managers | GOLD and SILVER; PII partial; rows limited to their branch |
| `FR_COUNTRY_DIRECTOR` | Country directors | GOLD and SILVER; PII partial; rows limited to their country |
| `FR_SALES_MANAGER` | Sales | GOLD; PII partial |
| `FR_MARKETING_ANALYST` | Marketing | GOLD; no identifiers |
| `FR_CUSTOMER_SERVICE_JUNIOR` | Service agents | GOLD aggregates only (aggregation policy) |
| `FR_DATA_SCIENTIST` | Data science | SILVER and GOLD feature tables, pseudonymized keys |
| `FR_APP_CONSUMER` | Executives, app and agent identities | GOLD read only |

### 4.2 Database roles (what functional roles receive)

| Database role | Meaning |
|---|---|
| `RL_DB_DDM_FULL_AR` | Sees unmasked PII in the database |
| `RL_DB_PART_AR` | Sees partially masked PII in the database |
| `RL_DB_RO_AR` / `RL_DB_RW_AR` | Read-only / read-write on the database (from the standard provisioning) |
| `RL_PII_*_FULL_AR` / `RL_PII_*_PART_AR` | Per-category PII access (identifier, quasi-identifier, sensitive) |
| `RL_PII_GEO_FULL_AR` | Bypasses the branch and country row filters; the row access policies test this role, not the masking roles |
| `RL_SC_RAW_STREAM_RO_AR` / `RL_SC_BRONZE_STREAM_RO_AR` | Read the streams of a schema (pipeline) |
| `RL_SC_BRONZE_TASK_AR` | Create and own tasks in BRONZE |

### 4.3 Warehouse access roles (account roles)

| Role | Meaning |
|---|---|
| `RL_WH_ACME_<GEN\|ETL\|BI>_USAGE_AR` | Run queries on the warehouse |
| `RL_WH_ACME_<GEN\|ETL\|BI>_FULL_AR` | Full management: usage, operate, monitor, modify |

Data engineering gets full management of the generator and ETL warehouses; bank admin gets full management of all three; everyone else can use the BI warehouse.

## 5. PII inventory

| Category | Columns (examples) | Default policy | Full role | Partial role |
|---|---|---|---|---|
| Identifier | National ID per country (CC, CPF, DNI, RUT, CURP, cédula), passport number | Masked | `RL_PII_IDENTIFIER_FULL_AR` | `RL_PII_IDENTIFIER_PART_AR` (last 4) |
| Quasi-identifier | First and last name, email, phone | Masked | `RL_PII_QUASI_ID_FULL_AR` | `RL_PII_QUASI_ID_PART_AR` (initial, masked email) |
| Sensitive | Street address, postal code, date of birth, salary | Masked | `RL_PII_SENSITIVE_FULL_AR` | `RL_PII_SENSITIVE_PART_AR` (year only) |
| Financial | Account number, CLABE, CBU, CCI, card PAN | Masked or projection-restricted | `RL_PII_IDENTIFIER_FULL_AR` | `RL_PII_IDENTIFIER_PART_AR` |
| Geographic | Country, city, branch | Visible; used by RLS | `RL_PII_GEO_FULL_AR` | none |

Card PAN, national IDs and passport numbers are additionally protected by a tag-based projection policy, so only risk and compliance and data engineering can select them. Customer-level tables in GOLD carry a tag-based aggregation policy (junior service agents see groups of at least 10 customers) and a tag-based join policy (marketing and app roles must join the customer tables, so the customer base cannot be listed in bulk).

## 6. Consumers

| Consumer | Audience | Reads from | Notes |
|---|---|---|---|
| AI/BI dashboards | Executives, finance, sales, marketing, risk | GOLD | Five dashboards: Executive KPIs, Finance and P&L, Sales pipeline, Marketing ROI, Risk and compliance |
| HTML report | Board, quarterly | GOLD (pre-rendered) | Self-contained file with embedded data and charts |
| Streamlit in Snowflake app | Branch managers | GOLD, RLS applied | Branch selector, customer list, account and transaction drill-down. Runs with restricted caller's rights on a container runtime, so the row access policy filters by the viewer rather than by the app owner |
| SAR app (Snowflake App Runtime) | Internal developers, partners | GOLD via REST API | API for loan eligibility simulation and product recommendations |
| Cortex Agent | Business users | Semantic view over GOLD, Cortex Search on FAQs and complaints | Natural-language Q&A with verified queries |
| ML model (Snowpark ML) | Data science, marketing | Feature table | Churn score and loan default score, registered in the model registry |
| Scoring UDF and procedure | Operational systems | Model and feature table | Batch scoring of active customers |

## 7. Glossary

| Term | Meaning in this demo |
|---|---|
| RAW | Data as received from source systems, original column names |
| BRONZE | Standardized names, types and load metadata; no business logic |
| SILVER | Cleansed and joined entities; the source of truth for business rules |
| GOLD | Consumer-ready facts, dimensions and marts |
| FR_ | Functional role; assigned to users and service accounts |
| RL_ | Database role; granted to functional roles |
| DDM | Dynamic data masking |
| RLS | Row access policy (row-level security), attached to a tag so every table in a tagged schema is protected without per-table setup |
| Projection policy | Blocks direct selection of a column (returns an error, not masked values); set on a tag so any column carrying the tag is protected |
| Aggregation policy | Requires queries to aggregate rows into groups of a minimum number of distinct customers (no row-level output); set on a tag |
| Join policy | Requires a query on a protected table to join it to another table, on allowed join keys only; set on a tag |
