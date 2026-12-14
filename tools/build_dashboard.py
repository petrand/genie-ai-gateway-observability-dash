"""Build the 'Genie & AI Gateway Observability' Lakeview dashboard JSON.

usage:
  python3 tools/build_dashboard.py src/dashboards/genie_ai_observability.lvdash.json
      -> bundle version: datasets use bare table names; the bundle sets dataset_catalog / dataset_schema
  python3 tools/build_dashboard.py out.lvdash.json --qualify <catalog>.<schema>
      -> UI-import version: every pipeline table fully qualified (Dashboards > Create > Import dashboard)

Datasets read the materialized views produced by the pipeline in src/transformations/.
"""
import json
import sys

S = ""  # set by --qualify; empty = bare names
if "--qualify" in sys.argv:
    S = sys.argv[sys.argv.index("--qualify") + 1].rstrip(".")


def T(name):
    """Pipeline table reference: bare name for the bundle, fully qualified for UI import."""
    return f"{S}.{name}" if S else name

# ---------------------------------------------------------------------------
# Datasets
# ---------------------------------------------------------------------------
DATASETS = {
    # ---------- Overview ----------
    "ds_daily_kpi": f"""
WITH d AS (SELECT explode(sequence(date_sub(current_date(), 29), current_date())) AS day),
q AS (
  SELECT event_date AS day,
         sum(CASE WHEN product = 'GENIE_AGENTS' THEN questions END) AS agent_q,
         sum(CASE WHEN product = 'GENIE_ONE' THEN questions END) AS g1_q
  FROM {T("genie_daily")} WHERE event_date >= date_sub(current_date(), 29) GROUP BY 1
),
s AS (
  SELECT query_date AS day, count(*) AS agent_sql
  FROM {T("genie_queries")}
  WHERE product = 'GENIE_AGENTS' AND NOT is_probe AND query_date >= date_sub(current_date(), 29)
  GROUP BY 1
),
c AS (
  SELECT usage_date AS day, sum(list_cost_usd) AS cost
  FROM {T("genie_usage_cost")}
  WHERE usage_date >= date_sub(current_date(), 29) AND surface IN ('GENIE_AGENTS', 'GENIE_ONE')
  GROUP BY 1
)
SELECT d.day,
       coalesce(q.agent_q, 0) AS agent_questions,
       coalesce(q.g1_q, 0) AS genie_one_questions,
       coalesce(s.agent_sql, 0) AS agent_sql_queries,
       coalesce(c.cost, 0) AS genie_cost_usd
FROM d LEFT JOIN q ON q.day = d.day LEFT JOIN s ON s.day = d.day LEFT JOIN c ON c.day = d.day
ORDER BY d.day""",

    "ds_agent_counts": f"""
SELECT
  count_if(status <> 'TRASHED') AS genie_agents,
  count_if(status = 'ACTIVE') AS active_agents_30d,
  count_if(coalesce(questions_30d, 0) > 0 OR coalesce(genie_list_cost_usd_30d, 0) > 0) AS used_agents_30d,
  count(DISTINCT workspace_id) AS workspaces_with_agents
FROM {T("genie_agents")}""",

    "ds_daily_product": f"""
SELECT event_date,
       CASE product WHEN 'GENIE_AGENTS' THEN 'Genie Agents' ELSE 'Genie One' END AS product,
       sum(questions) AS questions,
       sum(active_users) AS active_users
FROM {T("genie_daily")}
WHERE event_date >= date_sub(current_date(), 89)
GROUP BY ALL
ORDER BY event_date""",

    "ds_top_workspaces": f"""
SELECT coalesce(workspace_name, workspace_id) AS workspace,
       coalesce(agent_questions_30d, 0) AS agent_questions_30d,
       coalesce(genie_one_questions_30d, 0) AS genie_one_questions_30d,
       coalesce(agent_questions_30d, 0) + coalesce(genie_one_questions_30d, 0) AS total_questions_30d,
       coalesce(active_agents_30d, 0) AS active_agents_30d,
       coalesce(agent_users_30d, 0) + coalesce(genie_one_users_30d, 0) AS users_30d,
       round(coalesce(genie_total_cost_usd_30d, 0), 2) AS genie_cost_usd_30d
FROM {T("genie_workspace_summary")}
WHERE has_audit_detail
ORDER BY total_questions_30d DESC
LIMIT 15""",

    "ds_cost_surface": f"""
SELECT CASE surface WHEN 'GENIE_AGENTS' THEN 'Genie Agents' WHEN 'GENIE_ONE' THEN 'Genie One'
                    WHEN 'GENIE_CODE' THEN 'Genie Code' WHEN 'GENIE_CODE_CLI' THEN 'Genie Code CLI'
                    ELSE coalesce(surface, 'Other') END AS surface,
       usage_date,
       sum(list_cost_usd) AS cost_usd,
       sum(dbus) AS dbus
FROM {T("genie_usage_cost")}
WHERE usage_date >= date_sub(current_date(), 29)
GROUP BY ALL""",

    # ---------- Agent performance ----------
    "ds_agents": f"""
SELECT
  coalesce(l.space_name, n.space_name, concat('Agent ', right(a.space_id, 8))) AS agent,
  a.space_id,
  coalesce(a.workspace_name, a.workspace_id) AS workspace,
  a.status,
  coalesce(a.questions_30d, 0) AS questions_30d,
  coalesce(a.users_30d, 0) AS users_30d,
  coalesce(a.questions_total, 0) AS questions_total,
  coalesce(a.users_total, 0) AS users_total,
  coalesce(a.conversations_total, 0) AS conversations_total,
  coalesce(a.failed_questions, 0) AS failed_questions,
  round(coalesce(a.failed_questions, 0) / nullif(a.questions_total, 0), 4) AS failure_rate,
  coalesce(a.thumbs_up, 0) AS thumbs_up,
  coalesce(a.thumbs_down, 0) AS thumbs_down,
  a.positive_feedback_rate,
  coalesce(a.sql_statements, 0) AS sql_statements,
  coalesce(a.sql_failed, 0) AS sql_failed,
  round(a.sql_p50_ms / 1000, 2) AS sql_p50_s,
  round(a.sql_p95_ms / 1000, 2) AS sql_p95_s,
  round(coalesce(a.genie_list_cost_usd_30d, 0), 2) AS cost_usd_30d,
  a.created_by,
  a.created_at,
  a.last_question_at
FROM {T("genie_agents")} a
LEFT JOIN {T("genie_agent_names")} n ON n.workspace_id = a.workspace_id AND n.space_id = a.space_id
LEFT JOIN {T("genie_space_names")} l ON l.space_id = a.space_id
WHERE a.status <> 'OUT_OF_REGION'
ORDER BY questions_30d DESC, questions_total DESC""",

    "ds_agent_daily": f"""
SELECT d.event_date,
       coalesce(l.space_name, n.space_name, concat('Agent ', right(d.space_id, 8))) AS agent,
       coalesce(d.workspace_name, d.workspace_id) AS workspace,
       d.questions, d.failed_questions, d.active_users, d.thumbs_up, d.thumbs_down
FROM {T("genie_daily")} d
LEFT JOIN {T("genie_agent_names")} n ON n.workspace_id = d.workspace_id AND n.space_id = d.space_id
LEFT JOIN {T("genie_space_names")} l ON l.space_id = d.space_id
WHERE d.product = 'GENIE_AGENTS' AND d.space_id IS NOT NULL
  AND d.event_date >= date_sub(current_date(), 89)""",

    "ds_agent_sql": f"""
SELECT q.start_time,
       coalesce(l.space_name, q.space_name, concat('Agent ', right(q.space_id, 8))) AS agent,
       coalesce(q.workspace_name, q.workspace_id) AS workspace,
       q.user_email,
       q.statement_text,
       q.execution_status,
       round(q.total_duration_ms / 1000, 2) AS duration_s,
       q.produced_rows,
       q.error_message,
       q.statement_id
FROM {T("genie_queries")} q
LEFT JOIN {T("genie_space_names")} l ON l.space_id = q.space_id
WHERE q.product = 'GENIE_AGENTS' AND NOT q.is_probe
  AND q.query_date >= date_sub(current_date(), 89)
ORDER BY q.start_time DESC""",

    "ds_agent_questions": f"""
SELECT q.asked_at,
       coalesce(l.space_name, q.space_name, concat('Agent ', right(q.space_id, 8))) AS agent,
       coalesce(q.workspace_name, q.workspace_id) AS workspace,
       q.user_email,
       q.client,
       coalesce(q.conversation_type, 'NORMAL') AS conversation_type,
       CASE WHEN q.request_failed THEN 'FAILED' ELSE 'OK' END AS request_status,
       coalesce(q.sql_statements, 0) AS sql_statements,
       round(q.seconds_to_last_sql, 1) AS seconds_to_answer,
       q.final_sql,
       q.conversation_id,
       q.message_id
FROM {T("genie_questions")} q
LEFT JOIN {T("genie_space_names")} l ON l.space_id = q.space_id
WHERE q.product = 'GENIE_AGENTS' AND q.event_date >= date_sub(current_date(), 89)
ORDER BY q.asked_at DESC""",

    # ---------- Questions & traces (Unity Gateway OTEL) ----------
    "ds_otel_questions": f"""
SELECT q.time, q.date,
       CASE q.surface WHEN 'Unity Gateway' THEN coalesce(g.type, 'AI models') WHEN 'Claude Code' THEN 'Coding agents'
                      WHEN 'Genie Agent' THEN 'Genie Agents' ELSE q.surface END AS type,
       q.surface, q.channel, q.target, q.api_type, q.user_email, q.question, q.question_chars,
       q.conversation_id, q.input_tokens, q.output_tokens, round(q.latency_ms / 1000, 2) AS latency_s,
       round(g.est_cost_usd, 6) AS est_cost_usd,
       q.outcome, CASE WHEN q.outcome = 'ERROR' THEN 1 ELSE 0 END AS is_error, q.http_status, q.trace_id
FROM {T("otel_questions")} q
LEFT JOIN {T("gateway_request_cost")} g ON g.request_id = q.request_id
ORDER BY q.time DESC""",

    "ds_question_sql": f"""
SELECT asked_at, date,
       CASE WHEN sql_source LIKE 'Genie Agent%' OR surface = 'Genie Agent' THEN 'Genie Agents' ELSE 'Genie One' END AS type,
       surface, user_email, question,
       CASE WHEN sql_count = 0 THEN '-' ELSE concat(sql_seq, ' of ', sql_count) END AS sql_step,
       coalesce(sql_text, '(no SQL - answered without a query)') AS sql_text,
       sql_source, routed_agent, routed_question, sql_status, sql_duration_s, sql_rows,
       seconds_after_question, question_outcome, conversation_id, trace_id
FROM {T("otel_question_sql")}
ORDER BY asked_at DESC, sql_seq""",

    "ds_otel_tools": f"""
SELECT time, date,
       CASE WHEN tool_category = 'MCP tool' OR surface = 'Unity Gateway MCP' THEN 'MCP tools'
            WHEN tool_category = 'Genie Agent' THEN 'Genie Agents'
            WHEN surface = 'Claude Code' THEN 'Coding agents'
            ELSE surface END AS type,
       surface, tool_category, tool_name, mcp_server, user_email, sql_text, arguments,
       conversation_id, round(duration_ms / 1000, 2) AS duration_s, outcome,
       CASE WHEN tool_category = 'MCP tool' THEN 1 ELSE 0 END AS is_mcp,
       CASE WHEN tool_category = 'SQL query' THEN 1 ELSE 0 END AS is_sql,
       trace_id
FROM {T("otel_tool_calls")}
ORDER BY time DESC""",

    # Per-type daily totals from systems of record, for the workspaces that export gateway traces:
    # AI models / Coding agents / MCP tools <- system.ai_gateway.usage (+ estimated cost);
    # Genie One / Genie Agents <- system.access.audit questions; Genie Code <- OTEL turns; Genie cost <- billing.
    "ds_type_daily": f"""
WITH ws AS (SELECT DISTINCT workspace_id FROM {T("gateway_request_cost")}
            UNION SELECT DISTINCT workspace_id FROM {T("otel_questions")}),
gw AS (
  SELECT date, type, count(*) AS requests, count(DISTINCT requester) AS users,
         sum(coalesce(input_tokens, 0)) AS input_tokens, sum(coalesce(output_tokens, 0)) AS output_tokens,
         sum(coalesce(est_cost_usd, 0)) AS cost_usd, count_if(status_code >= 400) AS errors
  FROM {T("gateway_request_cost")} GROUP BY ALL
),
gq AS (
  SELECT event_date AS date, CASE product WHEN 'GENIE_ONE' THEN 'Genie One' ELSE 'Genie Agents' END AS type,
         count(*) AS requests, count(DISTINCT user_email) AS users, count_if(is_error) AS errors
  FROM {T("genie_events")}
  WHERE event_category = 'question' AND workspace_id IN (SELECT workspace_id FROM ws)
    AND event_date >= date_sub(current_date(), 89)
  GROUP BY ALL
  UNION ALL
  SELECT date, 'Genie Code', count(*), count(DISTINCT user_email), count_if(outcome = 'ERROR')
  FROM {T("otel_questions")} WHERE surface = 'Genie Code' GROUP BY ALL
),
gc AS (
  SELECT usage_date AS date,
         CASE WHEN surface = 'GENIE_ONE' THEN 'Genie One' WHEN surface LIKE 'GENIE_CODE%' THEN 'Genie Code'
              WHEN surface = 'GENIE_AGENTS' THEN 'Genie Agents' END AS type,
         sum(coalesce(list_cost_usd, 0)) AS cost_usd
  FROM {T("genie_usage_cost")}
  WHERE workspace_id IN (SELECT workspace_id FROM ws) AND usage_date >= date_sub(current_date(), 89)
  GROUP BY ALL
)
SELECT date, type, requests, users, input_tokens, output_tokens, input_tokens + output_tokens AS total_tokens,
       cost_usd, errors
FROM gw
UNION ALL
SELECT coalesce(gq.date, gc.date), coalesce(gq.type, gc.type), coalesce(gq.requests, 0), gq.users,
       CAST(NULL AS BIGINT), CAST(NULL AS BIGINT), CAST(NULL AS BIGINT), coalesce(gc.cost_usd, 0), coalesce(gq.errors, 0)
FROM gq FULL OUTER JOIN gc ON gq.date = gc.date AND gq.type = gc.type
WHERE coalesce(gq.type, gc.type) IS NOT NULL""",

    # ---------- Genie Agent ratings ----------
    "ds_agent_ratings": f"""
SELECT r.rated_at,
       coalesce(l.space_name, n.space_name, concat('Agent ', right(r.space_id, 8))) AS agent,
       coalesce(r.workspace_name, r.workspace_id) AS workspace,
       CASE r.rating WHEN 'UP' THEN 'Positive' ELSE 'Negative' END AS rating,
       CASE WHEN r.rating = 'UP' THEN 1 ELSE 0 END AS is_positive,
       CASE WHEN r.rating = 'DOWN' THEN 1 ELSE 0 END AS is_negative,
       r.rated_by, q.user_email AS asked_by, q.asked_at, q.final_sql, q.sql_statements,
       r.rating_events, r.conversation_id, r.message_id, r.space_id
FROM {T("genie_agent_ratings")} r
LEFT JOIN {T("genie_agent_names")} n ON n.workspace_id = r.workspace_id AND n.space_id = r.space_id
LEFT JOIN {T("genie_space_names")} l ON l.space_id = r.space_id
LEFT JOIN {T("genie_questions")} q ON q.workspace_id = r.workspace_id AND q.message_id = r.message_id
ORDER BY r.rated_at DESC""",
}


def dataset(name, sql, display):
    lines = [l + "\n" for l in sql.strip("\n").split("\n")]
    return {"name": name, "displayName": display, "queryLines": lines}


DISPLAY = {
    "ds_daily_kpi": "Daily Genie KPIs (30d)",
    "ds_agent_counts": "Genie Agent counts",
    "ds_daily_product": "Daily questions by product (90d)",
    "ds_top_workspaces": "Top workspaces (30d)",
    "ds_cost_surface": "Genie cost by surface (30d)",
    "ds_agents": "Genie Agent scorecard",
    "ds_agent_daily": "Agent daily activity (90d)",
    "ds_agent_sql": "Agent SQL statements (90d)",
    "ds_agent_questions": "Agent questions (90d)",
    "ds_otel_questions": "OTEL questions (all surfaces)",
    "ds_otel_tools": "OTEL tool calls (SQL, MCP, tools)",
    "ds_question_sql": "Questions paired with SQL",
    "ds_type_daily": "Daily totals by type (gateway, Genie)",
    "ds_agent_ratings": "Genie Agent ratings",
}

# ---------------------------------------------------------------------------
# Widget helpers
# ---------------------------------------------------------------------------
_n = [0]


def wid(prefix):
    _n[0] += 1
    return f"{prefix}-{_n[0]}"


def pos(x, y, w, h):
    return {"x": x, "y": y, "width": w, "height": h}


def text(lines, x, y, w, h):
    return {"widget": {"name": wid("text"), "multilineTextboxSpec": {"lines": lines}}, "position": pos(x, y, w, h)}


def counter(ds, title, agg_expr, field, x, y, w=3, h=3, period=None, fmt=None, disagg=False, where=None):
    fields = [{"name": field, "expression": agg_expr}]
    enc = {"value": {"fieldName": field, "displayName": title}}
    if fmt:
        enc["value"]["format"] = fmt
    if period:
        fields.append({"name": f"daily({period})", "expression": f'DATE_TRUNC("DAY", `{period}`)'})
        enc["period"] = {"fieldName": f"daily({period})"}
    return {
        "widget": {
            "name": wid("kpi"),
            "queries": [{"name": "main_query", "query": dict(
                {"datasetName": ds, "fields": fields, "disaggregated": disagg},
                **({"filters": [{"expression": where}]} if where else {}))}],
            "spec": {"version": 2, "widgetType": "counter", "encodings": enc,
                     "frame": {"showTitle": True, "title": title}},
        },
        "position": pos(x, y, w, h),
    }


def chart(kind, ds, title, x_field, y_field, x_expr, y_expr, x_scale, y_scale, x, y, w=6, h=6,
          color=None, horizontal=False, desc=None):
    fields = [{"name": x_field, "expression": x_expr}, {"name": y_field, "expression": y_expr}]
    if color:
        fields.append({"name": color, "expression": f"`{color}`"})
    xe = {"fieldName": x_field, "scale": {"type": x_scale}}
    ye = {"fieldName": y_field, "scale": {"type": y_scale}}
    if horizontal:
        xe, ye = ye, xe
    enc = {"x": xe, "y": ye}
    if color:
        enc["color"] = {"fieldName": color, "scale": {"type": "categorical"}}
    frame = {"showTitle": True, "title": title}
    if desc:
        frame.update({"showDescription": True, "description": desc})
    return {
        "widget": {
            "name": wid(kind),
            "queries": [{"name": "main_query", "query": {"datasetName": ds, "fields": fields, "disaggregated": False}}],
            "spec": {"version": 3, "widgetType": kind, "encodings": enc, "frame": frame},
        },
        "position": pos(x, y, w, h),
    }


def table(ds, title, cols, x, y, w=12, h=7, desc=None):
    """cols: list of (field, display, fmt|None)."""
    fields = [{"name": c[0], "expression": f"`{c[0]}`"} for c in cols]
    columns = []
    for c in cols:
        col = {"fieldName": c[0], "displayName": c[1]}
        if len(c) > 2 and c[2]:
            col["format"] = c[2]
        columns.append(col)
    frame = {"showTitle": True, "title": title}
    if desc:
        frame.update({"showDescription": True, "description": desc})
    return {
        "widget": {
            "name": wid("table"),
            "queries": [{"name": "main_query", "query": {"datasetName": ds, "fields": fields, "disaggregated": True}}],
            "spec": {"version": 2, "widgetType": "table", "encodings": {"columns": columns}, "frame": frame},
        },
        "position": pos(x, y, w, h),
    }


def mfilter(title, field, datasets, x, y, w=4, h=1):
    name = wid("filter")
    queries, enc = [], []
    for ds in datasets:
        qn = f"{name}_{ds}"
        queries.append({"name": qn, "query": {"datasetName": ds,
                                              "fields": [{"name": field, "expression": f"`{field}`"}],
                                              "disaggregated": False}})
        enc.append({"fieldName": field, "displayName": title, "queryName": qn})
    return {
        "widget": {"name": name, "queries": queries,
                   "spec": {"version": 2, "widgetType": "filter-multi-select", "encodings": {"fields": enc},
                            "frame": {"showTitle": True, "title": title}}},
        "position": pos(x, y, w, h),
    }


USD = {"type": "number-currency", "currencyCode": "USD", "abbreviation": "compact",
       "decimalPlaces": {"type": "max", "places": 2}}
INT = {"type": "number-plain", "abbreviation": "compact", "decimalPlaces": {"type": "max", "places": 1}}
PCT = {"type": "number-percent", "decimalPlaces": {"type": "max", "places": 1}}


def shift(layout, from_y, dy, skip_filters=False):
    """Move widgets at y >= from_y down by dy (filters already placed explicitly are skipped if asked)."""
    for item in layout:
        is_filter = item["widget"].get("spec", {}).get("widgetType", "").startswith("filter")
        if item["position"]["y"] >= from_y and not (skip_filters and is_filter):
            item["position"]["y"] += dy
    return layout


def page(name, display, layout):
    return {"name": name, "displayName": display, "pageType": "PAGE_TYPE_CANVAS",
            "layoutVersion": "GRID_V1", "layout": layout}


# ---------------------------------------------------------------------------
# Page 1: Account overview
# ---------------------------------------------------------------------------
p1 = [
    text(["# Genie & AI Gateway Observability\n", "\n",
          "Account-level Genie Agents + Genie One activity from system tables, plus every question and tool call "
          "captured in Unity Gateway OTEL traces."], 0, 0, 12, 2),
    counter("ds_daily_kpi", "Genie Agent questions (30d)", "SUM(`agent_questions`)", "sum(agent_questions)",
            0, 2, fmt=INT),
    counter("ds_agent_counts", "Genie Agents (account)", "SUM(`genie_agents`)", "sum(genie_agents)", 3, 2, fmt=INT),
    counter("ds_daily_kpi", "Genie One questions (30d)", "SUM(`genie_one_questions`)", "sum(genie_one_questions)",
            6, 2, fmt=INT),
    counter("ds_daily_kpi", "Genie Agent SQL queries (30d)", "SUM(`agent_sql_queries`)", "sum(agent_sql_queries)",
            9, 2, fmt=INT),
    counter("ds_agent_counts", "Active agents (30d)", "SUM(`active_agents_30d`)", "sum(active_agents_30d)", 0, 5, fmt=INT),
    counter("ds_agent_counts", "Agents used or billed (30d)", "SUM(`used_agents_30d`)", "sum(used_agents_30d)", 3, 5, fmt=INT),
    counter("ds_agent_counts", "Workspaces with agents", "SUM(`workspaces_with_agents`)", "sum(workspaces_with_agents)",
            6, 5, fmt=INT),
    counter("ds_daily_kpi", "Genie Agents + Genie One cost (30d, list)", "SUM(`genie_cost_usd`)", "sum(genie_cost_usd)",
            9, 5, fmt=USD),
    text(["## Trends\n"], 0, 8, 12, 1),
    chart("bar", "ds_daily_product", "Daily questions by product (90d)", "daily(event_date)", "sum(questions)",
          'DATE_TRUNC("DAY", `event_date`)', "SUM(`questions`)", "temporal", "quantitative", 0, 9, color="product"),
    chart("bar", "ds_cost_surface", "Genie cost by surface (30d, list price)", "daily(usage_date)", "sum(cost_usd)",
          'DATE_TRUNC("DAY", `usage_date`)', "SUM(`cost_usd`)", "temporal", "quantitative", 6, 9, color="surface"),
    chart("bar", "ds_top_workspaces", "Top workspaces by questions (30d)", "workspace", "sum(total_questions_30d)",
          "`workspace`", "SUM(`total_questions_30d`)", "categorical", "quantitative", 0, 15, w=12, h=6, horizontal=True),
    table("ds_top_workspaces", "Workspace summary (30d)", [
        ("workspace", "Workspace"), ("agent_questions_30d", "Agent questions"),
        ("genie_one_questions_30d", "Genie One questions"), ("active_agents_30d", "Active agents"),
        ("users_30d", "Users"), ("genie_cost_usd_30d", "Genie cost (USD)", USD)], 0, 21, h=6),
    text(["---\n", "\n",
          "**Coverage:** agent counts and cost come from `system.billing.usage` (every workspace, every region). "
          "Questions, users and SQL come from `system.access.audit` / `system.query.history`, which only cover "
          "workspaces in this metastore's region. Question text is not in system tables; see the *Questions & Traces (AI Gateway Traces)* tab."],
         0, 27, 12, 2),
]

# ---------------------------------------------------------------------------
# Page 2: Agent performance + drill-down
# ---------------------------------------------------------------------------
AGENT_DS = ["ds_agents", "ds_agent_daily", "ds_agent_sql", "ds_agent_questions", "ds_agent_ratings"]
p2 = [
    text(["# Agent Performance (Genie Agents)\n", "\n",
          "Usage, quality, latency and cost for every Genie Agent (formerly Genie Space), from system tables "
          "(`system.access.audit`, `system.query.history`, `system.billing.usage`) across the workspaces in this region. "
          "**Genie Agent questions are not logged as text in system tables:** you see *that* a question was asked "
          "(when, by whom, which agent, feedback) and the **SQL queries** Genie ran to answer it, but not the question "
          "or the written answer. For question text, use the *Questions & Traces (AI Gateway Traces)* tab.\n", "\n",
          "Pick a workspace and/or agent to drill down; every widget on this page follows the filters."], 0, 0, 12, 3),
    mfilter("Workspace", "workspace", AGENT_DS, 0, 2, w=6),
    mfilter("Genie Agent", "agent", AGENT_DS, 6, 2, w=6),
    counter("ds_agents", "Agents", "COUNT(`space_id`)", "count(space_id)", 0, 3, fmt=INT),
    counter("ds_agents", "Questions (30d)", "SUM(`questions_30d`)", "sum(questions_30d)", 3, 3, fmt=INT),
    counter("ds_agents", "Failed questions (all time)", "SUM(`failed_questions`)", "sum(failed_questions)", 6, 3, fmt=INT),
    counter("ds_agents", "Agent cost (30d, list)", "SUM(`cost_usd_30d`)", "sum(cost_usd_30d)", 9, 3, fmt=USD),
    table("ds_agents", "Agent scorecard", [
        ("agent", "Agent"), ("workspace", "Workspace"), ("status", "Status"),
        ("questions_30d", "Questions 30d"), ("users_30d", "Users 30d"), ("questions_total", "Questions total"),
        ("conversations_total", "Conversations"), ("failure_rate", "Failure rate", PCT),
        ("thumbs_up", "👍"), ("thumbs_down", "👎"), ("positive_feedback_rate", "Positive %", PCT),
        ("sql_statements", "SQL statements"), ("sql_failed", "SQL failed"),
        ("sql_p50_s", "SQL p50 (s)"), ("sql_p95_s", "SQL p95 (s)"), ("cost_usd_30d", "Cost 30d", USD),
        ("last_question_at", "Last question"), ("created_by", "Created by"), ("space_id", "Space ID")],
        0, 6, h=8),
    chart("bar", "ds_agent_daily", "Daily questions (90d)", "daily(event_date)", "sum(questions)",
          'DATE_TRUNC("DAY", `event_date`)', "SUM(`questions`)", "temporal", "quantitative", 0, 14),
    chart("bar", "ds_agents", "Top agents by questions (30d)", "agent", "sum(questions_30d)",
          "`agent`", "SUM(`questions_30d`)", "categorical", "quantitative", 6, 14, horizontal=True),
    chart("line", "ds_agent_daily", "Daily active users (90d)", "daily(event_date)", "sum(active_users)",
          'DATE_TRUNC("DAY", `event_date`)', "SUM(`active_users`)", "temporal", "quantitative", 0, 20),
    chart("bar", "ds_agents", "SQL p95 latency by agent (s)", "agent", "max(sql_p95_s)",
          "`agent`", "MAX(`sql_p95_s`)", "categorical", "quantitative", 6, 20, horizontal=True),
    text(["## Ratings\n", "\n", "Latest 👍/👎 per rated answer (a re-rating replaces the earlier one), with the SQL behind the rated answer. "
          "Free-text feedback comments are not logged in system tables."], 0, 26, 12, 2),
    counter("ds_agent_ratings", "👍 Positive ratings", "SUM(`is_positive`)", "sum(is_positive)", 0, 28, fmt=INT),
    counter("ds_agent_ratings", "👎 Negative ratings", "SUM(`is_negative`)", "sum(is_negative)", 3, 28, fmt=INT),
    counter("ds_agent_ratings", "Positive rate", "AVG(`is_positive`)", "avg(is_positive)", 6, 28, fmt=PCT),
    counter("ds_agent_ratings", "Rated answers", "COUNT(`message_id`)", "count(message_id)", 9, 28, fmt=INT),
    chart("bar", "ds_agent_ratings", "Ratings by agent", "agent", "count(message_id)",
          "`agent`", "COUNT(`message_id`)", "categorical", "quantitative", 0, 31, horizontal=True, color="rating"),
    chart("bar", "ds_agent_ratings", "Ratings over time", "daily(rated_at)", "count(message_id)",
          'DATE_TRUNC("DAY", `rated_at`)', "COUNT(`message_id`)", "temporal", "quantitative", 6, 31, color="rating"),
    table("ds_agent_ratings", "Rated answers", [
        ("rated_at", "Rated at"), ("agent", "Agent"), ("rating", "Rating"), ("rated_by", "Rated by"),
        ("asked_by", "Asked by"), ("asked_at", "Asked at"), ("sql_statements", "SQL stmts"), ("final_sql", "SQL behind the answer"),
        ("rating_events", "Rating changes"), ("workspace", "Workspace"), ("conversation_id", "Conversation"),
        ("message_id", "Message")], 0, 37, h=7),
    text(["## Drill-down\n"], 0, 44, 12, 1),
    table("ds_agent_questions", "Questions asked (90d) with the SQL Genie ran", [
        ("asked_at", "Asked at"), ("agent", "Agent"), ("user_email", "User"), ("client", "Client"),
        ("conversation_type", "Mode"), ("request_status", "Status"), ("sql_statements", "SQL stmts"),
        ("seconds_to_answer", "Secs to last SQL"), ("final_sql", "Final SQL"),
        ("conversation_id", "Conversation"), ("workspace", "Workspace")], 0, 45, h=8,
        desc="Question text is not in system tables; SQL is attributed by same user + agent within 15 min."),
    table("ds_agent_sql", "Generated SQL statements (90d)", [
        ("start_time", "Start"), ("agent", "Agent"), ("user_email", "User"), ("execution_status", "Status"),
        ("duration_s", "Duration (s)"), ("produced_rows", "Rows"), ("statement_text", "SQL"),
        ("error_message", "Error"), ("workspace", "Workspace"), ("statement_id", "Statement ID")], 0, 53, h=8),
]

# ---------------------------------------------------------------------------
# Page 3: Questions & traces (Unity Gateway OTEL)
# ---------------------------------------------------------------------------
OTEL_DS = ["ds_otel_questions", "ds_otel_tools", "ds_question_sql"]
TYPES = ["AI models", "Coding agents", "MCP tools", "Genie One", "Genie Code", "Genie Agents"]


def type_tiles(metric_title, expr, field, y, fmt):
    return [counter("ds_type_daily", f"{t} · {metric_title}", expr, field, 2 * i, y, w=2, fmt=fmt,
                    where=f"`type` = '{t}'") for i, t in enumerate(TYPES)]


p3 = [
    text(["# Questions & Traces (AI Gateway Traces)\n", "\n",
          "Every question and tool call captured by **Unity AI Gateway OpenTelemetry tracing**, with the full question text: "
          "**Genie One** turns, **Genie Code** runs, **Genie Agents** (questions routed via `ask_genie_space`, plus the SQL they ran), "
          "**AI model** calls through the gateway (Databricks-hosted and external providers), **coding agents** (Claude Code, Codex) "
          "and **MCP tool** calls. Covers workspaces that export gateway traces to the OTEL table. "
          "Tool results and model answers are not shown.\n", "\n",
          "Filter by type, surface, user, conversation or **trace ID** to follow a single request end to end."], 0, 0, 12, 3),
    mfilter("Type", "type", OTEL_DS + ["ds_type_daily"], 0, 3, w=3),
    mfilter("Surface", "surface", OTEL_DS, 3, 3, w=2),
    mfilter("User", "user_email", OTEL_DS, 5, 3, w=2),
    mfilter("Conversation", "conversation_id", OTEL_DS, 7, 3, w=2),
    mfilter("Trace ID", "trace_id", OTEL_DS, 9, 3, w=3),
    text(["## By type (90d)\n", "\n",
          "Totals per type from systems of record for the traced workspaces: AI models, coding agents and MCP tools from "
          "`system.ai_gateway.usage` (cost = model DBUs at list price + external provider spend, split by tokens); "
          "Genie One / Genie Agents questions from `system.access.audit`; Genie cost from `system.billing.usage` "
          "(free-tier usage = $0). Genie does not report tokens. Tiles show the total across all types; pick one or more "
          "types in the **Type** filter to see their totals. User / conversation / trace filters apply to the trace tables below."],
         0, 4, 12, 2),
    counter("ds_type_daily", "Requests", "SUM(`requests`)", "sum(requests)", 0, 6, fmt=INT),
    counter("ds_type_daily", "Tokens", "SUM(`total_tokens`)", "sum(total_tokens)", 3, 6, fmt=INT),
    counter("ds_type_daily", "Cost (USD, list)", "SUM(`cost_usd`)", "sum(cost_usd)", 6, 6, fmt=USD),
    counter("ds_type_daily", "Errors", "SUM(`errors`)", "sum(errors)", 9, 6, fmt=INT),
    chart("bar", "ds_type_daily", "Cost per day by type (USD)", "daily(date)", "sum(cost_usd)",
          'DATE_TRUNC("DAY", `date`)', "SUM(`cost_usd`)", "temporal", "quantitative", 0, 15, color="type"),
    chart("bar", "ds_type_daily", "Requests per day by type", "daily(date)", "sum(requests)",
          'DATE_TRUNC("DAY", `date`)', "SUM(`requests`)", "temporal", "quantitative", 6, 15, color="type"),
    text(["## Traces\n"], 0, 21, 12, 1),
    counter("ds_otel_questions", "Questions / prompts", "COUNT(`trace_id`)", "count(trace_id)", 0, 22, w=2, fmt=INT),
    counter("ds_otel_questions", "Users", "COUNT(DISTINCT `user_email`)", "countdistinct(user_email)", 2, 22, w=2, fmt=INT),
    counter("ds_otel_questions", "Failed requests", "SUM(`is_error`)", "sum(is_error)", 4, 22, w=2, fmt=INT),
    counter("ds_otel_tools", "Tool calls", "COUNT(`trace_id`)", "count(trace_id)", 6, 22, w=2, fmt=INT),
    counter("ds_otel_tools", "MCP calls", "SUM(`is_mcp`)", "sum(is_mcp)", 8, 22, w=2, fmt=INT),
    counter("ds_otel_tools", "Genie SQL executions", "SUM(`is_sql`)", "sum(is_sql)", 10, 22, w=2, fmt=INT),
    chart("bar", "ds_otel_questions", "Questions per day by type", "daily(time)", "count(trace_id)",
          'DATE_TRUNC("DAY", `time`)', "COUNT(`trace_id`)", "temporal", "quantitative", 0, 25, color="type"),
    chart("bar", "ds_otel_questions", "Requests by model / target", "target", "count(trace_id)",
          "`target`", "COUNT(`trace_id`)", "categorical", "quantitative", 6, 25, horizontal=True, color="outcome"),
    table("ds_otel_questions", "All questions asked", [
        ("time", "Time"), ("type", "Type"), ("surface", "Surface"), ("channel", "Channel"), ("target", "Model / agent"),
        ("user_email", "User"), ("question", "Question / prompt"), ("latency_s", "Latency (s)"),
        ("input_tokens", "In tokens"), ("output_tokens", "Out tokens"), ("est_cost_usd", "Est. cost (USD)"),
        ("outcome", "Outcome"), ("http_status", "HTTP"), ("conversation_id", "Conversation"), ("trace_id", "Trace ID")],
        0, 31, h=9,
        desc="Last user message per gateway request; coding-agent prompt per interaction; Genie One / Genie Code input per turn. "
             "Est. cost = the request's token share of that endpoint's daily cost."),
    table("ds_question_sql", "Questions → SQL (side by side)", [
        ("asked_at", "Asked at"), ("user_email", "User"), ("question", "Question"),
        ("sql_step", "SQL #"), ("sql_text", "SQL query"), ("sql_source", "Run by"),
        ("routed_agent", "Genie Agent"), ("routed_question", "Question sent to agent"),
        ("sql_status", "SQL status"), ("sql_duration_s", "SQL secs"), ("sql_rows", "Rows"),
        ("seconds_after_question", "Secs after question"), ("conversation_id", "Conversation"), ("trace_id", "Trace ID")],
        0, 40, h=10,
        desc="One row per SQL statement, next to the question it answered. Genie One SQL is linked by trace; "
             "Genie Agent SQL is matched from query history (same agent + user, until the next question, max 10 min)."),
    chart("bar", "ds_otel_tools", "Tool calls by tool", "tool_name", "count(trace_id)",
          "`tool_name`", "COUNT(`trace_id`)", "categorical", "quantitative", 0, 50, horizontal=True, color="type"),
    chart("bar", "ds_otel_tools", "Tool calls by surface and category", "surface", "count(trace_id)",
          "`surface`", "COUNT(`trace_id`)", "categorical", "quantitative", 6, 50, color="tool_category"),
    table("ds_otel_tools", "Tool calls: SQL queries, MCP calls, agent tools", [
        ("time", "Time"), ("type", "Type"), ("surface", "Surface"), ("tool_category", "Category"), ("tool_name", "Tool"),
        ("mcp_server", "MCP server"), ("user_email", "User"), ("sql_text", "SQL"), ("arguments", "Arguments"),
        ("duration_s", "Duration (s)"), ("outcome", "Outcome"), ("conversation_id", "Conversation"),
        ("trace_id", "Trace ID")], 0, 56, h=8),
    table("ds_agent_sql", "Genie Agent SQL from query history (account region, 90d)", [
        ("start_time", "Start"), ("agent", "Agent"), ("workspace", "Workspace"), ("user_email", "User"),
        ("execution_status", "Status"), ("duration_s", "Duration (s)"), ("statement_text", "SQL")], 0, 64, h=7),
]

dash = {
    "datasets": [dataset(k, v, DISPLAY[k]) for k, v in DATASETS.items()],
    "pages": [page("overview", "Account Overview", p1),
              page("agent-performance", "Agent Performance (Genie Agents)", shift(p2, 2, 1)),
              page("questions-traces", "Questions & Traces (AI Gateway Traces)", shift(p3, 15, -6))],
}

if __name__ == "__main__":
    if "--sql" in sys.argv:
        for k, v in DATASETS.items():
            print(json.dumps({"name": k, "sql": v}))
    else:
        json.dump(dash, open(sys.argv[1], "w"), indent=1)
        print("pages", len(dash["pages"]), "datasets", len(dash["datasets"]))
