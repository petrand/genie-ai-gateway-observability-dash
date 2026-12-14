-- genie_agents: materialized view (generated from genie_account_views.sql)
-- 5. genie_agents: inventory of every Genie Agent seen in the account
--    (activity from audit = regional; cost from billing = global)
CREATE OR REFRESH MATERIALIZED VIEW genie_agents
COMMENT 'Genie Agent (space) inventory with lifecycle, adoption, quality, SQL and cost'
AS
WITH ev AS (
  SELECT
    workspace_id,
    space_id,
    min_by(user_email, CASE WHEN event_category = 'agent_created' THEN event_time END) AS created_by,
    min(CASE WHEN event_category = 'agent_created' THEN event_time END) AS created_at,
    max(CASE WHEN event_category = 'agent_deleted' THEN event_time END) AS trashed_at,
    max(CASE WHEN event_category = 'authoring' THEN event_time END) AS last_authored_at,
    min(event_time) AS first_seen_at,
    max(event_time) AS last_seen_at,
    max(CASE WHEN event_category = 'question' THEN event_time END) AS last_question_at,
    count_if(event_category = 'question') AS questions_total,
    count_if(event_category = 'question' AND event_date >= current_date() - 30) AS questions_30d,
    count(DISTINCT CASE WHEN event_category = 'question' THEN user_email END) AS users_total,
    count(DISTINCT CASE WHEN event_category = 'question' AND event_date >= current_date() - 30 THEN user_email END) AS users_30d,
    count(DISTINCT CASE WHEN event_category = 'question' THEN conversation_id END) AS conversations_total,
    count_if(event_category = 'question' AND is_error) AS failed_questions,
    count_if(feedback = 'UP') AS thumbs_up,
    count_if(feedback = 'DOWN') AS thumbs_down,
    count_if(event_category = 'authoring') AS authoring_events,
    count_if(event_category = 'evaluation') AS evaluation_events,
    count_if(event_category = 'question' AND client = 'PUBLIC_API') AS api_questions
  FROM genie_events
  WHERE product = 'GENIE_AGENTS' AND space_id IS NOT NULL AND space_id != ''
  GROUP BY workspace_id, space_id
),
sq AS (
  SELECT
    workspace_id, space_id,
    count(*) AS sql_statements,
    count_if(execution_status = 'FAILED') AS sql_failed,
    percentile_approx(total_duration_ms, 0.5) AS sql_p50_ms,
    percentile_approx(total_duration_ms, 0.95) AS sql_p95_ms,
    sum(read_bytes) AS sql_read_bytes,
    count(DISTINCT warehouse_id) AS warehouses
  FROM genie_agent_sql
  GROUP BY workspace_id, space_id
),
cost AS (
  SELECT
    workspace_id, space_id,
    sum(dbus) AS genie_dbus_total,
    sum(list_cost_usd) AS genie_list_cost_usd_total,
    sum(CASE WHEN usage_date >= current_date() - 30 THEN list_cost_usd END) AS genie_list_cost_usd_30d,
    max(usage_date) AS last_billed_date
  FROM genie_usage_cost
  WHERE surface = 'GENIE_AGENTS' AND space_id IS NOT NULL
  GROUP BY workspace_id, space_id
)
SELECT
  coalesce(ev.workspace_id, sq.workspace_id, cost.workspace_id) AS workspace_id,
  w.workspace_name,
  coalesce(ev.space_id, sq.space_id, cost.space_id) AS space_id,
  ev.created_by,
  ev.created_at,
  ev.trashed_at,
  ev.trashed_at IS NOT NULL AND ev.trashed_at >= coalesce(ev.last_seen_at, ev.trashed_at) AS is_trashed,
  ev.first_seen_at,
  ev.last_seen_at,
  ev.last_question_at,
  ev.last_authored_at,
  CASE
    WHEN ev.trashed_at IS NOT NULL AND ev.trashed_at >= ev.last_seen_at THEN 'TRASHED'
    WHEN ev.questions_30d > 0 THEN 'ACTIVE'
    WHEN ev.questions_total > 0 THEN 'DORMANT'
    WHEN ev.space_id IS NULL THEN 'OUT_OF_REGION'
    ELSE 'NEVER_USED'
  END AS status,
  ev.questions_total, ev.questions_30d, ev.users_total, ev.users_30d, ev.conversations_total,
  ev.failed_questions, ev.thumbs_up, ev.thumbs_down,
  round(ev.thumbs_up / nullif(ev.thumbs_up + ev.thumbs_down, 0), 3) AS positive_feedback_rate,
  ev.authoring_events, ev.evaluation_events, ev.api_questions,
  sq.sql_statements, sq.sql_failed, sq.sql_p50_ms, sq.sql_p95_ms, sq.sql_read_bytes, sq.warehouses,
  cost.genie_dbus_total, cost.genie_list_cost_usd_total, cost.genie_list_cost_usd_30d, cost.last_billed_date
FROM ev
FULL OUTER JOIN sq ON sq.workspace_id = ev.workspace_id AND sq.space_id = ev.space_id
FULL OUTER JOIN cost ON cost.workspace_id = coalesce(ev.workspace_id, sq.workspace_id)
                    AND cost.space_id = coalesce(ev.space_id, sq.space_id)
LEFT JOIN system.access.workspaces_latest w
  ON w.workspace_id = coalesce(ev.workspace_id, sq.workspace_id, cost.workspace_id);
