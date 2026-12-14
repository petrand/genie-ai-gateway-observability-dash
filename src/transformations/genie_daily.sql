-- genie_daily: materialized view (generated from genie_account_views.sql)
-- 4. genie_daily: daily activity per workspace x product x agent (regional)
CREATE OR REFRESH MATERIALIZED VIEW genie_daily
COMMENT 'Daily Genie One + Genie Agents activity per workspace/agent (regional)'
AS
SELECT
  event_date,
  workspace_id,
  any_value(workspace_name) AS workspace_name,
  product,
  space_id,                                                 -- NULL for Genie One
  count_if(event_category = 'question') AS questions,
  count_if(event_category = 'question' AND is_error) AS failed_questions,
  count(DISTINCT CASE WHEN event_category = 'question' THEN conversation_id END) AS conversations,
  count(DISTINCT CASE WHEN event_category = 'question' THEN user_email END) AS active_users,
  count(DISTINCT user_email) AS any_activity_users,
  count_if(feedback = 'UP') AS thumbs_up,
  count_if(feedback = 'DOWN') AS thumbs_down,
  count_if(event_category = 'tool_call') AS mcp_tool_calls,
  count_if(event_category = 'authoring') AS authoring_events,
  count_if(event_category = 'evaluation') AS evaluation_events,
  count_if(event_category = 'question' AND client = 'PUBLIC_API') AS api_questions
FROM genie_events
GROUP BY event_date, workspace_id, product, space_id;
