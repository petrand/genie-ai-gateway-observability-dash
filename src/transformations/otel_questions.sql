-- otel_questions: materialized view (generated from otel_views.sql)
-- Unity Gateway OTEL trace views for the Genie / AI observability dashboard.
-- Source: Unity AI Gateway OTEL export table (spans).
--   ${spans_table} = Unity AI Gateway OTEL spans table (pipeline configuration, set from databricks.yml)
-- Response/tool *results* are deliberately not exposed (they can contain mailbox/document content).
-- otel_questions: one row per prompt / question asked, across every traced surface
CREATE OR REFRESH MATERIALIZED VIEW otel_questions
COMMENT 'Every question/prompt seen in Unity Gateway OTEL traces: gateway model calls, Claude Code, Genie One, Genie Agent (ask_genie_space)'
AS
WITH s AS (
  SELECT
    time, date, trace_id, span_id, parent_span_id, name, service_name, status.code AS span_status,
    attributes AS a,
    (end_time_unix_nano - start_time_unix_nano) / 1e6 AS span_ms,
    coalesce(attributes:['enduser.id']::string, attributes:['user.id']::string, attributes:user::string) AS user_email,
    attributes:workspace_id::string AS workspace_id
  FROM ${spans_table}
),
msgs AS (
  SELECT *,
    -- text of the LAST user message in gen_ai.input.messages (OTEL GenAI semconv: [{role, parts:[{type, content}]}])
    nullif(trim(array_join(transform(
      filter(try_element_at(
        filter(from_json(a:['gen_ai.input.messages']::string,
                         'array<struct<role:string,parts:array<struct<type:string,content:string>>>>'),
               m -> m.role = 'user'), -1).parts,
             p -> p.type = 'text'),
      p -> p.content), '\n')), '') AS last_user_text
  FROM s
  WHERE name LIKE 'ai-gateway-%' OR name IN ('invoke_agent GenieOne', 'invoke_agent genieCodeAgent')
)
-- 1. Unity Gateway model / provider calls (server span = one per gateway request)
SELECT
  time, date, workspace_id, user_email,
  'Unity Gateway' AS surface,
  CASE a:['databricks.uc_service_type']::string
    WHEN 'model_provider_service' THEN 'External model (provider service)'
    ELSE 'Databricks-hosted model' END AS channel,
  a:['databricks.endpoint_name']::string AS target,
  a:['databricks.api_type']::string AS api_type,
  left(last_user_text, 4000) AS question,
  length(last_user_text) AS question_chars,
  CAST(NULL AS STRING) AS conversation_id,
  a:['gen_ai.usage.input_tokens']::bigint AS input_tokens,
  a:['gen_ai.usage.output_tokens']::bigint AS output_tokens,
  coalesce(a:['databricks.latency_ms']::double, span_ms) AS latency_ms,
  CASE WHEN span_status = 'STATUS_CODE_ERROR' OR a:['http.response.status_code']::int >= 400 THEN 'ERROR' ELSE 'OK' END AS outcome,
  a:['http.response.status_code']::int AS http_status,
  trace_id, span_id,
  a:['databricks.request_id']::string AS request_id
FROM msgs
WHERE name LIKE 'ai-gateway-%' AND last_user_text IS NOT NULL

UNION ALL
-- 2. Genie One turns
SELECT
  time, date, workspace_id, user_email,
  'Genie One' AS surface,
  coalesce(a:['databricks.genie.surface']::string, a:['databricks.genie.channel']::string) AS channel,
  coalesce(a:['databricks.genie.model_selection']::string, 'Auto') AS target,
  'invoke_agent' AS api_type,
  left(last_user_text, 4000), length(last_user_text),
  a:['gen_ai.conversation.id']::string,
  CAST(NULL AS BIGINT), CAST(NULL AS BIGINT),
  span_ms,
  CASE WHEN span_status = 'STATUS_CODE_ERROR' OR upper(a:['databricks.genie.status']::string) RLIKE 'FAIL|ERROR' THEN 'ERROR' ELSE 'OK' END,
  CAST(NULL AS INT),
  trace_id, span_id,
  CAST(NULL AS STRING)
FROM msgs
WHERE name = 'invoke_agent GenieOne'

UNION ALL
-- 2b. Genie Code turns
SELECT
  time, date, workspace_id, user_email,
  'Genie Code' AS surface,
  'Genie Code agent' AS channel,
  coalesce(a:['gen_ai.agent.name']::string, a:['agent.name']::string) AS target,
  'invoke_agent' AS api_type,
  left(last_user_text, 4000), length(last_user_text),
  a:['gen_ai.conversation.id']::string,
  CAST(NULL AS BIGINT), CAST(NULL AS BIGINT),
  span_ms,
  CASE WHEN span_status = 'STATUS_CODE_ERROR' OR upper(a:['databricks.genie_code.run.outcome']::string) RLIKE 'FAIL|ERROR' THEN 'ERROR' ELSE 'OK' END,
  CAST(NULL AS INT),
  trace_id, span_id,
  CAST(NULL AS STRING)
FROM msgs
WHERE name = 'invoke_agent genieCodeAgent'

UNION ALL
-- 3. Questions routed to a Genie Agent (space) by Genie One
SELECT
  time, date, workspace_id, user_email,
  'Genie Agent' AS surface,
  'ask_genie_space (via Genie One)' AS channel,
  get_json_object(a:['gen_ai.tool.call.arguments']::string, '$.space_id') AS target,
  'execute_tool' AS api_type,
  left(get_json_object(a:['gen_ai.tool.call.arguments']::string, '$.question'), 4000),
  length(get_json_object(a:['gen_ai.tool.call.arguments']::string, '$.question')),
  a:['gen_ai.conversation.id']::string,
  CAST(NULL AS BIGINT), CAST(NULL AS BIGINT),
  span_ms,
  CASE WHEN span_status = 'STATUS_CODE_ERROR' THEN 'ERROR' ELSE 'OK' END,
  CAST(NULL AS INT),
  trace_id, span_id,
  CAST(NULL AS STRING)
FROM s
WHERE name = 'execute_tool ask_genie_space'

UNION ALL
-- 4. Claude Code prompts (coding agent via Unity Gateway)
SELECT
  time, date, workspace_id, user_email,
  'Claude Code' AS surface,
  'Coding agent' AS channel,
  a:['anthropic.provider']::string AS target,
  'interaction' AS api_type,
  left(a:user_prompt::string, 4000),
  coalesce(a:user_prompt_length::int, length(a:user_prompt::string)),
  coalesce(a:['session.id']::string, a:['gen_ai.conversation.id']::string),
  CAST(NULL AS BIGINT), CAST(NULL AS BIGINT),
  coalesce(a:['interaction.duration_ms']::double, span_ms),
  CASE WHEN span_status = 'STATUS_CODE_ERROR' THEN 'ERROR' ELSE 'OK' END,
  CAST(NULL AS INT),
  trace_id, span_id,
  CAST(NULL AS STRING)
FROM s
WHERE name = 'claude_code.interaction';
