# ACME Executive Ledger

A Next.js and React app for ACME Bank. Eight pages (branch network with a map, executive summary, growth and revenue, risk and compliance, service and churn, customer detail, data protection, access evidence), and on every page an **Ask Cortex Analyst** panel that answers questions about that page's numbers in plain language. A floating chat, independent of the page, lets the viewer pick one of 8 department Cortex Agents and ask it directly.

The same code deploys two ways so they can be compared: as a Snowpark Container Services service in the same compute pool as the Streamlit app `ACME_BRANCH_MANAGER` (`SYSTEM_COMPUTE_POOL_CPU`), and as a Snowflake App Runtime application service. Every query, and every Cortex Analyst call, runs with the viewer's own rights, so the branch row filter, the masking policies and the projection policy apply to what the page shows and to what Analyst answers.

## Design brief

* **Who and when:** a branch manager, country director or executive opening the ledger between meetings, with a number to defend or a question to answer before the next one.
* **The one question:** how is revenue this month against a year ago, and is anything in risk or service getting in the way?
* **Focal element:** the latest month's revenue, set at 8rem in a dark forest panel on ruled ledger paper, with the brass line of this year over the dashed sage line of last year beneath it.
* **Direction:** private-bank ledger. Parchment and forest ink by day, deep green and brass by night; Fraunces for display figures and headings, IBM Plex Sans for text; hairline rules instead of boxes; light by default. Not doing: a card grid, glow, gradients on white, a dashboard of identical tiles.
* **Signature detail:** the Ask panel is "Ask the ledger", a sheet that opens over any page, shows which semantic views it reads from, and gives every answer a collapsible receipt of the exact SQL that produced it.
* **Next step:** ask a follow-up in the panel, narrow the scope to one branch in the left rail, or click a customer ID to read their latest transactions.
* **Trust:** every block names its semantic view; the summary states the data cut-off date; the queries run as the viewer, so different people see different numbers by design, and the Access evidence page proves it side by side.

## The map

The landing page draws the branches on a map of Latin America. There are no map tiles and no outside calls: the country outlines come from the `world-atlas` package and are projected on the server with `d3-geo` (`lib/geo.ts`), so it works on the app's closed network.

* **Coordinates** come from a lookup of the 98 cities in `lib/geo.ts`, not from the data. A branch is drawn at its city, nudged by up to about 30 km in a fixed direction so branches of one city do not overlap. A test fails when `DIM_BRANCH` gets a city that is not in the lookup; a missing city falls back to the country's capital.
* **Measures** (deposits, customers, loans, revenue budget, churn rate) are chosen in the URL (`?metric=`). Bubble size follows the measure; for churn the colour warms as the rate rises. Country shading follows the country total.
* **Row access policy applies.** The map reads `DIM_BRANCH` as the viewer, so a branch manager sees only their own branches.
* Clicking a bubble or a name in the ranking sets `?branch=`, which scopes every page and the Ask panel to that branch.

## Sample-data preview

To look at the design without an account: `PREVIEW_FIXTURES=1 npm run build && PREVIEW_FIXTURES=1 PORT=8102 node .next/standalone/server.js` (after copying `.next/static` and `public` into `.next/standalone`). `NEXT_PUBLIC_DEFAULT_THEME=dark` at build time makes dark the default. The sample data (`lib/fixtures.ts`) is refused whenever `SNOWFLAKE_HOST` is set, so a deployment can never serve it.

## Where the numbers come from

| Page | Reads | Ask Cortex Analyst uses |
| --- | --- | --- |
| Branch network (opens the app) | `DIM_BRANCH` (one row per branch the viewer may see) | `SV_FIN_BRANCH_BUDGET`, `SV_EXEC_BANK_360`, `SV_CUS_CHURN` |
| Executive summary | `SV_FIN_DAILY_KPIS`, `SV_FIN_BRANCH_BUDGET`, `SV_LND_ASSET_QUALITY`, `SV_RSK_AML_ALERTS`, `SV_SUP_SLA` | `SV_EXEC_BANK_360`, `SV_FIN_BRANCH_BUDGET`, `SV_FIN_DAILY_KPIS` |
| Growth and revenue | `SV_FIN_TRANSACTIONS`, `SV_SLS_PIPELINE`, `SV_CRD_SPEND` | `SV_FIN_TRANSACTIONS`, `SV_SLS_PIPELINE`, `SV_SLS_LEAD_FUNNEL`, `SV_CRD_SPEND` |
| Risk and compliance | `SV_LND_ASSET_QUALITY`, `SV_RSK_CREDIT_RISK`, `SV_LND_REPAYMENT`, `SV_RSK_AML_ALERTS`, `SV_RSK_COMPLIANCE_MART` | the same five views |
| Service and churn | `SV_SUP_SLA`, `SV_SUP_BACKLOG`, `SV_CUS_CHURN` | those plus `SV_SUP_CUSTOMER_EXPERIENCE` |
| Customer detail | `DIM_CUSTOMER`, `FCT_TRANSACTIONS`, `FCT_SUPPORT_TICKETS` (semantic views are aggregate-only) | `SV_CUS_CUSTOMER_360`, `SV_LND_CUSTOMER_EXPOSURE` |
| Data protection | `DIM_CUSTOMER`, `POLICY_REFERENCES` (owner's rights), `SILVER.INT_CUSTOMERS` (projection test) | `SV_CUS_CUSTOMER_360`, `SV_RSK_HIGH_RISK_CUSTOMERS` |
| Access evidence | `DIM_BRANCH` and `SV_FIN_BRANCH_BUDGET`, owner's rights and your rights | `SV_FIN_BRANCH_BUDGET` |

The page to view mapping lives in `lib/sections.ts`. The browser only sends the page slug; the views are chosen on the server.

## How the Ask panel works

1. The panel posts the conversation (user text, and earlier Analyst text and SQL) to `/api/analyst` with the page slug and the selected branch.
2. `lib/analyst.ts` validates it, appends "Only consider BRANCH_ID = n" when a branch is selected, and calls `POST /api/v2/cortex/analyst/message` through `asCaller().fetch`, with the page's semantic views.
3. Each SQL block in the answer runs on the same caller view, only if it is a single `SELECT` or `WITH` statement, capped at 500 rows. A failure is shown on the answer; it is never retried as the owner.
4. The panel shows the text, suggested follow-ups, the result as a table with a chart when the shape is plain, and the SQL.

The branch hint is a convenience. The row access policy is what limits the data.

## Floating agent chat

A round button, fixed bottom-right on every page (`components/agent-chat.tsx`, mounted once in `app/[section]/layout.tsx`), opens a small panel independent of the page's own Ask panel:

1. The viewer picks one of the 8 department Cortex Agents (`AGT_FINANCE`, `AGT_LENDING`, `AGT_CARDS`, `AGT_SALES`, `AGT_MARKETING`, `AGT_RISK_COMPLIANCE`, `AGT_CUSTOMER_SUPPORT`, `AGT_CUSTOMER_INSIGHTS` - `sql/08_agents_setup.sql`); switching agents starts a fresh conversation.
2. The widget posts the conversation to `/api/agent` with the chosen agent id. `lib/agent.ts` validates it and calls `POST /api/v2/databases/PROD_ACME/schemas/GOLD/agents/<NAME>:run` with `stream: false`, through `asCaller().fetch`, so the viewer's own rights and the agent's own role grant apply.
3. Unlike Cortex Analyst, the agent executes its own SQL and returns the rows inline (`result_set` in SQL-API shape) - the app never re-runs SQL itself for this widget. Only `text` and `table` content blocks are rendered in v1; `tool_use`, `chart` and `map` blocks are dropped.

## Performance

* **The frame never waits for data.** The sidebar, header and Ask button are in the first response; each page's queries run behind a skeleton and fill in when they finish (`app/[section]/layout.tsx`, `loading.tsx`, `components/bodies.tsx`). The sidebar stays mounted when you change section.
* **One caller session per request.** Every block of a page shares a single caller view (`lib/request.ts`), instead of opening a session per query group.
* **Five-minute cache per viewer.** A page's result is kept in the server's memory under the key `user | role | page | scope`, so one person's rows can never be served to another, and a result with a failed panel is never kept (`lib/cache.ts`). The Refresh button reloads it now. The Access evidence page is never cached, because it is the live proof of identity. Data can therefore be up to five minutes old, and a change to a branch mapping takes up to five minutes to show.
* **Prefetch.** Section links prefetch the page's loading state, so a click shows the skeleton at once. They do not run the queries in advance, which would load the warehouse for pages nobody opens.
* The cache is per instance: after a restart, or with several instances, a first visit runs the queries again.

## Files

* `app/[section]/page.tsx`: one dynamic page for the seven sections; scope, months, churn driver and customer live in the query string.
* `lib/loaders.ts`: the queries of each page. `lib/sv.ts`: semantic view query helper.
* `lib/analyst.ts`, `app/api/analyst/route.ts`: the Ask panel backend. `app/api/analyst/check/route.ts`: the connectivity check.
* `lib/agent.ts`, `lib/agents.ts`, `app/api/agent/route.ts`: the floating multi-agent chat backend.
* `app/api/projection/route.ts`: the projection policy demonstration.
* `components/ask-analyst.tsx`: the panel. `components/agent-chat.tsx`: the floating chat. `components/pages/*`: the pages.
* `Dockerfile`, `setup.sql`: image, container service, grants and verification.
* `app.yml`, `setup_sar.sql`: the App Runtime manifest, grants and verification.

## Two deployments, one code base

| | Container service | Snowflake App Runtime |
| --- | --- | --- |
| Object | `PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST` (service) | `PROD_ACME.GOLD.ACME_EXECUTIVE_ANALYST_SAR` (application service) |
| Compute | `SYSTEM_COMPUTE_POOL_CPU`, shared with the Streamlit app; you choose it | Chosen by the platform (serverless or a managed pool); a pool of your own cannot be selected |
| Files | `Dockerfile`, `setup.sql` | `app.yml`, `setup_sar.sql` |
| Build | You run `docker build` and `push` to an image repository | The platform builds from `app.yml`; no image, no service specification |
| Deploy | SQL in `setup.sql` | `snow app deploy` |
| Caller's rights | `executeAsCaller` in the service spec, plus a service role on the endpoint | Automatic; the platform adds the user's token |
| Who can open it | `GRANT SERVICE ROLE ...!APP_USAGE` | `GRANT USAGE ON APPLICATION SERVICE` |
| Idle behaviour | The pool's own auto-suspend (600 s on the shared pool) | Serverless scales to zero by itself (idle window 1 to 24 hours) |
| Logs | `SYSTEM$GET_SERVICE_LOGS` | `snow app events` |

Both run the same `/api/analyst/check` gate. To compare them, open each as the same user, ask the same question in the same page, and compare the first-open delay, the answer time and the logs. A cold first open is expected on both.

## Run and deploy

Container service: everything is in `setup.sql`, in order: grants, image repository, `docker build` and `push`, `CREATE SERVICE ... IN COMPUTE POOL SYSTEM_COMPUTE_POOL_CPU`, service role grants, verification.

App Runtime: run section 1 of `setup_sar.sql`, then `snow app validate` and `snow app deploy -c SALES_RISILVA --verbose` from this folder, then section 3 of the SQL.

After either is running, open `https://<ingress_url>/api/analyst/check` signed in as `ANA_BOGOTA`. It must return `"ok": true`. That is the check that the container can reach Cortex Analyst with the viewer's token; the rest of the app does not depend on it.

Local development (`npm run dev`) needs a SnowCLI default profile for the demo account; caller's rights does not apply locally, so all queries run as that profile. Tests: `npm test`. Production build: `npm run build`.

## Limits worth knowing

* The app owner needs `GRANT CALLER DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE SYSADMIN` (section 1 of both setup files). Without it Cortex Analyst answers HTTP 403 even for viewers who hold CORTEX_USER through PUBLIC, because the restricted caller session can only use database roles the owner is allowed to run with. Confirmed on 2026-12-07.
* The floating agent chat additionally needs `GRANT INHERITED CALLER USAGE ON ALL AGENTS IN SCHEMA PROD_ACME.GOLD TO ROLE SYSADMIN` (setup.sql section 1) and the viewer's role must hold `USAGE` on the chosen agent (`sql/08_agents_setup.sql` section 2). Not yet verified live: the 8 agents were deployed and granted by Ricardo, but no question has been sent through this widget yet.
* The viewer's default role must be able to `SELECT` the semantic views. A user whose default role is `ACCOUNTADMIN` gets a 403 for that reason; test with `ANA_BOGOTA` (default role `FR_BRANCH_MANAGER`).
* Cortex Analyst answers from the semantic views only; it cannot list customers or read the row-level tables.
* The caller session uses the viewer's default role and no secondary roles. A user whose default role is not a business role sees what that role sees.
* Not run end to end from this machine: the container needs the account's network and the viewer's token. The first deploy decides whether an external access integration is required.
