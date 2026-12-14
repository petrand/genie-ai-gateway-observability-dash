# Genie & AI Gateway Observability

One AI/BI dashboard for **Genie Agents**, **Genie One**, **Genie Code**, **AI models**, **coding agents** and **MCP tools**
on Databricks, backed by a serverless **Lakeflow declarative pipeline** of materialized views and deployed as a
**Declarative Automation Bundle (DAB)**.

| Dashboard tab | What it answers | Source |
|---|---|---|
| **Account Overview** | How many Genie Agents exist account-wide, how many questions Genie Agents and Genie One received, how much SQL they ran, what it cost, which workspaces use them | `system.billing.usage` (all regions), `system.access.audit` + `system.query.history` (this region) |
| **Agent Performance (Genie Agents)** | Per-agent scorecard (questions, users, failures, SQL p50/p95, cost), 👍/👎 ratings, drill-down to every question and the SQL Genie ran | system tables. Genie Agent **question text is not logged in system tables**, only that a question was asked and the SQL queries that answered it |
| **Questions & Traces (AI Gateway Traces)** | Every question with its text, side by side with the SQL it triggered; tool / MCP calls; requests, tokens and cost by type (AI models, coding agents, MCP tools, Genie One, Genie Code, Genie Agents); filter by type, user, conversation or trace | Unity AI Gateway OpenTelemetry traces + `system.ai_gateway.usage` / `external_model_spend` |

```
system.access.audit ─┐
system.query.history ┤                      ┌─ genie_events ─ genie_daily / genie_agents / genie_questions / genie_agent_ratings ...
system.billing.*     ┼─► Lakeflow pipeline ─┤                                                               (15 materialized views)
system.ai_gateway.*  ┤   (serverless, SQL)  └─ otel_questions / otel_tool_calls / otel_question_sql / gateway_request_cost
AI Gateway OTEL table┘           ▲                                      │
                                 │ daily job (prod) / by hand (dev)     ▼
                                                     AI/BI dashboard (3 tabs, 14 datasets)
```

## Repository layout

```
databricks.yml                         bundle: variables + dev / prod targets (prod adds the daily job)
resources/genie_obs.pipeline.yml       serverless pipeline (src/transformations/**)
resources/genie_obs.dashboard.yml      AI/BI dashboard (datasets resolve to the pipeline catalog/schema)
src/transformations/*.sql              one materialized view per file (15)
src/dashboards/genie_ai_observability.lvdash.json   dashboard definition (generated)
tools/build_dashboard.py               generates the dashboard JSON (bundle or fully-qualified UI-import version)
scripts/load_space_names.sh            loads Genie Agent names from the Genie REST API (not in system tables)
```

## Prerequisites

1. **Unity Catalog workspace** with **serverless** compute for pipelines and a **SQL warehouse** (serverless or pro).
2. **System tables enabled** (account admin, once per metastore): `access`, `billing`, `query`, `ai_gateway`.
   ```bash
   databricks system-schemas list <metastore-id> -p <profile>
   databricks system-schemas enable <metastore-id> access -p <profile>     # repeat for billing, query, ai_gateway
   ```
3. **Unity AI Gateway tracing** writing OpenTelemetry spans to a Unity Catalog table
   (AI Gateway, then tracing / OTEL destination). Its 3-part name is the `spans_table` variable.
   Without traces, the *Questions & Traces* tab is empty but the other tabs still work.
4. The **deploying / run-as identity** needs:
   - `SELECT` on `system.access.audit`, `system.query.history`, `system.billing.usage`, `system.billing.list_prices`,
     `system.access.workspaces_latest`, `system.ai_gateway.usage`, `system.ai_gateway.external_model_spend`
   - `SELECT` on the spans table
   - `USE CATALOG` + `CREATE SCHEMA` on the target catalog (or `USE SCHEMA` + `CREATE TABLE` / `CREATE MATERIALIZED VIEW` on an existing schema)
   - `CAN USE` on the SQL warehouse
5. Databricks CLI **v0.250+** with a profile for the workspace (`databricks auth login --host https://<workspace-url> -p <profile>`).

## What to change for your workspace

Nothing workspace-specific is hard-coded: no workspace URL, workspace ID, catalog or user. Set these:

| Where | Setting | Required | Default / example |
|---|---|---|---|
| CLI profile or `DATABRICKS_HOST` | **Workspace URL** (the workspace ID is part of it, e.g. `https://dbc-xxxxxxxx-xxxx.cloud.databricks.com`). Optionally pin it per target under `targets.<t>.workspace.host` in `databricks.yml` | **yes** | `-p <profile>` |
| `databricks.yml` → `variables.catalog` | Catalog for the materialized views | **yes** | `main` |
| `databricks.yml` → `variables.spans_table` | AI Gateway OTEL spans table | **yes** | `main.default.unity_gateway_otel_spans` |
| `variables.schema` | Prod schema (dev gets its own `dev_<user>_genie_obs_dev`) | no | `genie_obs` |
| `variables.warehouse_name` | SQL warehouse **name** for the dashboard (looked up to an ID) | no | `Serverless Starter Warehouse` |
| `variables.refresh_cron`, `refresh_timezone` | Prod refresh schedule (Quartz) | no | `0 0 2 * * ?`, `UTC` |
| `variables.space_names_table` | Where `load_space_names.sh` writes Genie Agent names | no | `<catalog>.genie_obs.genie_space_names_source` |
| `targets.prod.run_as` | Identity the pipeline + job run as. Use a **service principal** in production: `service_principal_name: <application-id>` | recommended | deploying user |
| `targets.prod.workspace.root_path` | Bundle files location. Use `/Workspace/Shared/...` for team / SP deployments | optional | user home |
| `targets.prod.resources.dashboards...parent_path` | Folder of the prod dashboard | optional | user home |
| `targets.prod.resources.jobs...email_notifications` | Failure notification recipients | optional | deploying user |

Set variables in any of these ways:
- edit the `default:` values in `databricks.yml`
- pass `--var catalog=main --var spans_table=main.default.unity_gateway_otel_spans` on every command
- create the git-ignored file `.databricks/bundle/<target>/variable-overrides.json`:
  ```json
  {"catalog": "main", "spans_table": "main.default.unity_gateway_otel_spans", "refresh_timezone": "Australia/Sydney"}
  ```

## Deploy with the CLI

```bash
git clone https://github.com/petrand/genie-ai-gateway-observability-dash && cd genie-ai-gateway-observability-dash
# set catalog + spans_table (see above), then:

# 1. Genie Agent names (re-run when agents are added or renamed)
scripts/load_space_names.sh <profile> <warehouse-id> <catalog>

# 2. dev: development mode, own schema, no trigger. Run it by hand.
databricks bundle validate -t dev -p <profile>
databricks bundle deploy   -t dev -p <profile>
databricks bundle run genie_obs -t dev -p <profile>            # refresh the materialized views
databricks bundle summary  -t dev -p <profile>                 # dashboard URL

# 3. prod: production mode, writes <catalog>.genie_obs, daily refresh job
databricks bundle deploy -t prod -p <profile>
databricks bundle run genie_obs_refresh -t prod -p <profile>   # first refresh now (then daily)
```

The first refresh takes 2 to 5 minutes (serverless start-up plus full scans of the system tables). Dashboard tiles then
load in seconds because they read the materialized views.

## Deploy from the workspace UI

### Option A: bundle from a Git folder (no local CLI)
1. **Workspace → Create → Git folder**, paste this repo URL (or your fork).
2. Open `databricks.yml` and set the `default:` of `catalog` and `spans_table` (and anything else from the table above). Commit to your branch.
3. Click the **Deployments** (rocket) icon in the left pane of the bundle editor, select the **dev** target and click **Deploy**.
   Then run the `genie_obs` pipeline from the same panel. When it looks right, select **prod** and **Deploy**.
4. Genie Agent names: open a notebook or the SQL editor and run the `load_space_names.sh` steps manually
   (call `GET /api/2.0/genie/spaces`, then `CREATE OR REPLACE TABLE <catalog>.genie_obs.genie_space_names_source (space_id, space_name)`),
   or skip it. Agents then show as `Agent <id suffix>`.

### Option B: manual, without bundles
1. **Names table:** in the SQL editor, `CREATE SCHEMA IF NOT EXISTS <catalog>.genie_obs` and create `genie_space_names_source(space_id STRING, space_name STRING)` (fill it from the Genie API, or leave it empty).
2. **Pipeline:** **Jobs & Pipelines → Create → ETL pipeline**.
   - Default catalog `<catalog>`, schema `genie_obs`, **Serverless**, mode **Triggered**.
   - Add the 15 files from `src/transformations/` as source files (import the folder into the workspace first).
   - **Settings → Configuration**: add `spans_table` = `<catalog>.<schema>.<otel spans table>` and
     `space_names_table` = `<catalog>.genie_obs.genie_space_names_source`.
   - Click **Run pipeline**.
3. **Schedule (prod):** **Jobs & Pipelines → Create → Job**, task type **Pipeline**, select the pipeline,
   then add a **Schedule** trigger (daily). Skip this for a dev / by-hand setup.
4. **Dashboard:** generate a fully-qualified copy and import it:
   ```bash
   python3 tools/build_dashboard.py genie_ai_observability.lvdash.json --qualify <catalog>.genie_obs
   ```
   **Dashboards → Create → Import dashboard from file**, choose the JSON, select your SQL warehouse, then **Publish**.

## Data model (materialized views)

| View | Grain | Coverage |
|---|---|---|
| `genie_events` | one row per Genie One / Genie Agents audit event (category, client, ids, feedback, status) | region |
| `genie_daily` | day × workspace × product × agent activity | region |
| `genie_agents` | one row per agent: lifecycle, adoption, quality, SQL latency, cost | cost: account, activity: region |
| `genie_questions` | each question (time, user, agent) with the SQL attributed to it | region |
| `genie_queries` / `genie_agent_sql` | SQL statements Genie ran (`system.query.history`) | region |
| `genie_agent_ratings` | latest 👍/👎 per rated Genie Agent answer | region |
| `genie_usage_cost` | Genie billing lines (Genie One / Agents / Code) at list price | account (all regions) |
| `genie_workspace_summary` | per-workspace 30-day roll-up | mixed |
| `genie_agent_names` / `genie_space_names` | agent titles (audit create/rename events; Genie REST API) | region / workspace |
| `otel_questions` | every prompt/question in the traces with its text (gateway model calls, coding agents, Genie One, Genie Code, routed Genie Agent questions) | traced workspaces |
| `otel_tool_calls` | SQL executions, MCP tools, agent tools (arguments only, never results) | traced workspaces |
| `otel_question_sql` | each Genie question paired with every SQL statement that answered it | traced workspaces |
| `gateway_request_cost` | each AI Gateway request typed (AI models / coding agents / MCP) with estimated list-price cost | traced workspaces |

## Coverage and caveats

- **Regions:** `system.billing.*` is account-wide (every region). `system.access.audit` and `system.query.history` only
  hold the **metastore region** where the pipeline runs. For other regions, deploy the bundle once per region.
- **Question text:** Genie Agent questions and answers are **not** in system tables. Text comes only from AI Gateway
  traces (Genie One, Genie Code, questions Genie One routes to an agent, coding agents, model calls) for workspaces
  that export traces to the spans table. Tool **results** and model **answers** are intentionally excluded because
  they can contain mailbox or document content. Treat the question text column as sensitive and share the dashboard accordingly.
- **SQL-to-question linking:** Genie One SQL is linked exactly (same trace). SQL run by a Genie Agent is matched from
  query history by agent + user + time window (until the next question, at most 10 to 15 minutes), so it is an approximation.
- **Cost:** list price. Hosted models use `MODEL_SERVING` + `AI_GATEWAY` DBUs, external providers use
  `system.ai_gateway.external_model_spend`, and each is split across that endpoint's daily requests by token share.
  Genie free-tier usage counts as $0. Genie does not report tokens.
- **Freshness:** prod refreshes daily. System tables themselves lag 15 minutes to a few hours.
- **Agent names:** only agents created or renamed within audit retention, or loaded by `load_space_names.sh`
  for this workspace, have names. Others show `Agent <last 8 chars of id>`.

## Changing the dashboard

Edit `tools/build_dashboard.py`, then regenerate and deploy:
```bash
python3 tools/build_dashboard.py src/dashboards/genie_ai_observability.lvdash.json
databricks bundle deploy -t dev -p <profile>
```
Edits made in the dashboard UI are overwritten by the next `bundle deploy`. Export them back to the repo first
(`databricks bundle generate dashboard --existing-id <id>`) or make the change in the builder.
