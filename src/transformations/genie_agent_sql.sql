-- genie_agent_sql: materialized view (generated from genie_account_views.sql)
-- 3. genie_agent_sql: SQL executed on warehouses by Genie Agents (regional)
CREATE OR REFRESH MATERIALIZED VIEW genie_agent_sql
COMMENT 'Warehouse SQL statements issued by Genie Agents (regional)'
AS
SELECT
  date(q.start_time) AS query_date,
  q.workspace_id,
  q.query_source.genie_space_id AS space_id,
  q.compute.warehouse_id AS warehouse_id,
  q.executed_by AS user_email,
  q.statement_id,
  q.execution_status,
  q.total_duration_ms,
  q.execution_duration_ms,
  q.waiting_at_capacity_duration_ms,
  q.read_bytes,
  q.produced_rows,
  q.start_time
FROM system.query.history q
WHERE q.query_source.genie_space_id IS NOT NULL
  AND q.start_time >= current_date() - INTERVAL 365 DAYS;
