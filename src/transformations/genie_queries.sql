-- genie_queries: materialized view (generated from genie_account_views.sql)
-- 8. genie_queries: every SQL statement Genie generated + ran, with time and text (regional)
--    Genie Agents = query_source.genie_space_id; Genie One = client_application 'DatabricksGenie'
CREATE OR REFRESH MATERIALIZED VIEW genie_queries
COMMENT 'SQL generated and executed by Genie Agents and Genie One, with text, timing and outcome (regional)'
AS
SELECT
  q.start_time,
  date(q.start_time) AS query_date,
  q.workspace_id,
  w.workspace_name,
  CASE WHEN q.query_source.genie_space_id IS NOT NULL THEN 'GENIE_AGENTS' ELSE 'GENIE_ONE' END AS product,
  q.query_source.genie_space_id AS space_id,
  n.space_name,
  q.executed_by AS user_email,
  q.statement_id,
  q.statement_type,
  q.statement_type IN ('DESCRIBE', 'EXPLAIN', 'SHOW') AS is_probe,   -- Genie validation probes, not answers
  q.statement_text,
  q.execution_status,
  q.error_message,
  q.total_duration_ms,
  q.execution_duration_ms,
  q.waiting_at_capacity_duration_ms,
  q.produced_rows,
  q.read_bytes,
  q.compute.warehouse_id AS warehouse_id,
  q.end_time
FROM system.query.history q
LEFT JOIN system.access.workspaces_latest w ON w.workspace_id = q.workspace_id
LEFT JOIN genie_agent_names n
  ON n.workspace_id = q.workspace_id AND n.space_id = q.query_source.genie_space_id
WHERE (q.query_source.genie_space_id IS NOT NULL OR q.client_application = 'DatabricksGenie')
  AND q.start_time >= current_date() - INTERVAL 365 DAYS;
