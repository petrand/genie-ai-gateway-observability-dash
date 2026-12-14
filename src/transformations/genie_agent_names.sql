-- genie_agent_names: materialized view (generated from genie_account_views.sql)
-- 7. genie_agent_names: latest display name per Genie Agent (from create/update audit events)
CREATE OR REFRESH MATERIALIZED VIEW genie_agent_names
COMMENT 'Latest known title per Genie Agent, from audit display_name (only for agents created/renamed in the retention window)'
AS
SELECT
  workspace_id,
  coalesce(request_params.space_id, get_json_object(response.result, '$.space_id')) AS space_id,
  max_by(request_params.display_name, event_time) AS space_name,
  max(event_time) AS name_seen_at
FROM system.access.audit
WHERE service_name = 'aibiGenie'
  AND request_params.display_name IS NOT NULL
  AND event_date >= current_date() - INTERVAL 365 DAYS
GROUP BY ALL;
