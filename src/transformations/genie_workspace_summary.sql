-- genie_workspace_summary: materialized view (generated from genie_account_views.sql)
-- 6. genie_workspace_summary: one row per workspace, last 30 days
CREATE OR REFRESH MATERIALIZED VIEW genie_workspace_summary
COMMENT 'Per-workspace Genie One + Genie Agents roll-up, last 30 days (cost global, activity regional)'
AS
WITH act AS (
  SELECT
    workspace_id,
    sum(CASE WHEN product = 'GENIE_ONE' THEN questions END) AS genie_one_questions_30d,
    sum(CASE WHEN product = 'GENIE_AGENTS' THEN questions END) AS agent_questions_30d,
    count(DISTINCT CASE WHEN product = 'GENIE_AGENTS' AND questions > 0 THEN space_id END) AS active_agents_30d,
    sum(thumbs_up) AS thumbs_up_30d,
    sum(thumbs_down) AS thumbs_down_30d,
    sum(mcp_tool_calls) AS mcp_tool_calls_30d
  FROM genie_daily
  WHERE event_date >= current_date() - 30
  GROUP BY workspace_id
),
usr AS (
  SELECT
    workspace_id,
    count(DISTINCT CASE WHEN product = 'GENIE_ONE' THEN user_email END) AS genie_one_users_30d,
    count(DISTINCT CASE WHEN product = 'GENIE_AGENTS' THEN user_email END) AS agent_users_30d
  FROM genie_events
  WHERE event_category = 'question' AND event_date >= current_date() - 30
  GROUP BY workspace_id
),
cost AS (
  SELECT
    workspace_id,
    sum(CASE WHEN surface = 'GENIE_ONE' THEN list_cost_usd END) AS genie_one_cost_usd_30d,
    sum(CASE WHEN surface = 'GENIE_AGENTS' THEN list_cost_usd END) AS agents_cost_usd_30d,
    sum(CASE WHEN surface LIKE 'GENIE_CODE%' THEN list_cost_usd END) AS genie_code_cost_usd_30d,
    sum(list_cost_usd) AS genie_total_cost_usd_30d,
    sum(CASE WHEN is_free_tier THEN dbus END) AS free_tier_dbus_30d
  FROM genie_usage_cost
  WHERE usage_date >= current_date() - 30
  GROUP BY workspace_id
)
SELECT
  coalesce(act.workspace_id, cost.workspace_id) AS workspace_id,
  w.workspace_name,
  w.workspace_url,
  act.workspace_id IS NOT NULL AS has_audit_detail,
  usr.genie_one_users_30d, act.genie_one_questions_30d,
  usr.agent_users_30d, act.agent_questions_30d, act.active_agents_30d,
  act.thumbs_up_30d, act.thumbs_down_30d, act.mcp_tool_calls_30d,
  cost.genie_one_cost_usd_30d, cost.agents_cost_usd_30d, cost.genie_code_cost_usd_30d,
  cost.genie_total_cost_usd_30d, cost.free_tier_dbus_30d
FROM act
LEFT JOIN usr ON usr.workspace_id = act.workspace_id
FULL OUTER JOIN cost ON cost.workspace_id = act.workspace_id
LEFT JOIN system.access.workspaces_latest w ON w.workspace_id = coalesce(act.workspace_id, cost.workspace_id);
