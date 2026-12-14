-- otel_tool_calls: materialized view (generated from otel_views.sql)
-- otel_tool_calls: SQL executions, MCP calls and agent tool calls (arguments only, never results)
CREATE OR REFRESH MATERIALIZED VIEW otel_tool_calls
COMMENT 'Tool calls in Unity Gateway OTEL traces: Genie SQL, Genie/UG MCP tools, Claude Code tools (no results)'
AS
WITH s AS (
  SELECT
    time, date, trace_id, span_id, name, service_name, status.code AS span_status,
    attributes AS a,
    (end_time_unix_nano - start_time_unix_nano) / 1e6 AS span_ms,
    coalesce(attributes:['enduser.id']::string, attributes:['user.id']::string, attributes:user::string) AS user_email,
    attributes:workspace_id::string AS workspace_id
  FROM ${spans_table}
)
-- Genie One tool calls
SELECT
  time, date, workspace_id, user_email,
  'Genie One' AS surface,
  CASE
    WHEN a:['gen_ai.tool.name']::string = 'execute_sql_query' THEN 'SQL query'
    WHEN a:['gen_ai.tool.name']::string = 'ask_genie_space' THEN 'Genie Agent'
    WHEN a:['gen_ai.tool.name']::string LIKE 'mcp\\_\\_%' THEN 'MCP tool'
    ELSE 'Other tool' END AS tool_category,
  a:['gen_ai.tool.name']::string AS tool_name,
  CASE WHEN a:['gen_ai.tool.name']::string LIKE 'mcp\\_\\_%'
       THEN regexp_extract(a:['gen_ai.tool.name']::string, '^mcp__(.+?)__', 1) END AS mcp_server,
  CASE WHEN a:['gen_ai.tool.name']::string = 'execute_sql_query'
       THEN get_json_object(a:['gen_ai.tool.call.arguments']::string, '$.query') END AS sql_text,
  left(a:['gen_ai.tool.call.arguments']::string, 1000) AS arguments,
  a:['gen_ai.conversation.id']::string AS conversation_id,
  span_ms AS duration_ms,
  CASE WHEN span_status = 'STATUS_CODE_ERROR' THEN 'ERROR' ELSE 'OK' END AS outcome,
  trace_id, span_id
FROM s
WHERE a:['databricks.trace.service_type']::string = 'genie' AND name LIKE 'execute_tool %'

UNION ALL
-- Genie Code tool calls
SELECT
  time, date, workspace_id, user_email,
  'Genie Code' AS surface,
  CASE
    WHEN a:['gen_ai.tool.name']::string LIKE 'mcp\\_\\_%' THEN 'MCP tool'
    WHEN lower(a:['gen_ai.tool.name']::string) RLIKE 'sql|query' THEN 'SQL query'
    ELSE 'Agent tool' END,
  a:['gen_ai.tool.name']::string,
  CASE WHEN a:['gen_ai.tool.name']::string LIKE 'mcp\\_\\_%'
       THEN regexp_extract(a:['gen_ai.tool.name']::string, '^mcp__(.+?)__', 1) END,
  CAST(NULL AS STRING),
  left(a:['gen_ai.tool.call.arguments']::string, 1000),
  CAST(NULL AS STRING),
  span_ms,
  CASE WHEN span_status = 'STATUS_CODE_ERROR' OR upper(a:['databricks.genie_code.tool.outcome']::string) RLIKE 'FAIL|ERROR' THEN 'ERROR' ELSE 'OK' END,
  trace_id, span_id
FROM s
WHERE service_name = 'genie-code-agent' AND name LIKE 'execute_tool %'

UNION ALL
-- Unity Gateway MCP services
SELECT
  time, date, workspace_id, user_email,
  'Unity Gateway MCP' AS surface,
  'MCP tool' AS tool_category,
  a:['gen_ai.tool.name']::string,
  service_name AS mcp_server,
  CAST(NULL AS STRING),
  left(a:['gen_ai.tool.call.arguments']::string, 1000),
  CAST(NULL AS STRING),
  span_ms,
  CASE WHEN span_status = 'STATUS_CODE_ERROR' OR a:['http.response.status_code']::int >= 400 THEN 'ERROR' ELSE 'OK' END,
  trace_id, span_id
FROM s
WHERE a:['databricks.uc_service_type']::string = 'mcp_service'

UNION ALL
-- Claude Code tool calls
SELECT
  time, date, workspace_id, user_email,
  'Claude Code' AS surface,
  CASE WHEN a:tool_name::string LIKE 'mcp\\_\\_%' THEN 'MCP tool' ELSE 'Built-in tool' END,
  coalesce(a:['gen_ai.tool.name']::string, a:tool_name::string),
  coalesce(a:['anthropic.mcp.server.name']::string,
           CASE WHEN a:tool_name::string LIKE 'mcp\\_\\_%' THEN regexp_extract(a:tool_name::string, '^mcp__(.+?)__', 1) END),
  CAST(NULL AS STRING),
  CAST(NULL AS STRING),   -- commands/file paths intentionally omitted
  coalesce(a:['session.id']::string, a:['gen_ai.conversation.id']::string),
  coalesce(a:duration_ms::double, span_ms),
  CASE WHEN span_status = 'STATUS_CODE_ERROR' THEN 'ERROR' ELSE 'OK' END,
  trace_id, span_id
FROM s
WHERE name = 'claude_code.tool';
