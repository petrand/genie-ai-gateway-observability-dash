-- genie_agent_ratings: materialized view (generated from genie_account_views.sql)
-- 10. genie_agent_ratings: latest 👍/👎 per rated Genie Agent message (regional)
CREATE OR REFRESH MATERIALIZED VIEW genie_agent_ratings
COMMENT 'Latest thumbs up/down per rated Genie Agent message, from audit feedback events (regional)'
AS
SELECT
  workspace_id,
  any_value(workspace_name) AS workspace_name,
  space_id,
  conversation_id,
  message_id,
  max_by(feedback, event_time) AS rating,          -- UP | DOWN (latest wins when a user re-rates)
  max(event_time) AS rated_at,
  max_by(user_email, event_time) AS rated_by,
  count(*) AS rating_events
FROM genie_events
WHERE product = 'GENIE_AGENTS' AND event_category = 'feedback' AND feedback IS NOT NULL AND message_id IS NOT NULL
GROUP BY workspace_id, space_id, conversation_id, message_id;
