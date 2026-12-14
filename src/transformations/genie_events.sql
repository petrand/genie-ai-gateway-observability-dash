-- genie_events: materialized view (generated from genie_account_views.sql)
-- 1. genie_events: every Genie One (genieChat) + Genie Agents (aibiGenie) audit event,
--    normalised with ids, event category, feedback and client.
CREATE OR REFRESH MATERIALIZED VIEW genie_events
COMMENT 'Unified Genie One + Genie Agents audit events (regional: this metastore region)'
AS
WITH base AS (
  SELECT
    a.event_time,
    a.event_date,
    a.workspace_id,
    a.service_name,
    a.action_name,
    a.user_identity.email AS user_email,
    a.request_params AS rp,
    a.response.status_code AS status_code,
    a.response.error_message AS error_message,
    a.response.result AS result,
    a.user_agent
  FROM system.access.audit a
  WHERE a.service_name IN ('aibiGenie', 'genieChat')
    AND a.event_date >= current_date() - INTERVAL 365 DAYS
)
SELECT
  b.event_time,
  b.event_date,
  b.workspace_id,
  w.workspace_name,
  w.workspace_url,
  CASE WHEN b.service_name = 'genieChat' THEN 'GENIE_ONE' ELSE 'GENIE_AGENTS' END AS product,
  b.action_name,
  CASE
    WHEN b.action_name IN ('createConversationMessage', 'genieStartConversationMessage',
                           'genieCreateConversationMessage', 'createAgenticResponse',
                           'genieCreateAgenticResponse', 'regenerateConversationMessage',
                           'createGenieChatResponse', 'steerGenieChatConversation') THEN 'question'
    WHEN b.action_name IN ('createConversation') THEN 'conversation_start'
    WHEN lower(b.action_name) LIKE '%feedback%' THEN 'feedback'
    WHEN lower(b.action_name) LIKE '%comment%' THEN 'comment'
    WHEN b.action_name IN ('createSpace', 'genieCreateSpace', 'createGenieAgent', 'cloneSpace') THEN 'agent_created'
    WHEN b.action_name IN ('trashSpace', 'genieTrashSpace', 'deleteGenieAgent') THEN 'agent_deleted'
    WHEN lower(b.action_name) RLIKE '^(genie)?(update|create|delete|add|remove)(space|instruction|curatedquestion|samplequestions|datasources|geniecolumnconfigs|genieagent)'
      THEN 'authoring'
    WHEN lower(b.action_name) RLIKE 'eval' THEN 'evaluation'
    WHEN b.action_name = 'mcpToolInvocation' THEN 'tool_call'
    WHEN b.action_name IN ('runCodeInSandbox', 'agentWorkspaceFileWrite') THEN 'code_execution'
    WHEN lower(b.action_name) RLIKE '(delete|cancel|update|setgeniechat)(geniechat)?conversation|share|pinned|messageattachment|cancelmessage|cancelagentic'
      THEN 'conversation_mgmt'
    WHEN lower(b.action_name) LIKE '%scheduledtask%' THEN 'scheduled_task'
    WHEN lower(b.action_name) RLIKE 'queryresult|executequery|download' THEN 'result_access'
    WHEN lower(b.action_name) RLIKE '^(genie)?(get|list|search|read|render)' THEN 'read'
    ELSE 'other'
  END AS event_category,
  -- Public REST API actions are prefixed 'genie...'; un-prefixed ones come from the web UI
  CASE
    WHEN b.service_name = 'aibiGenie' AND b.action_name LIKE 'genie%' THEN 'PUBLIC_API'
    WHEN b.user_agent LIKE 'Mozilla%' THEN 'UI'
    WHEN b.user_agent LIKE 'cli/%' THEN 'CLI'
    WHEN lower(b.user_agent) LIKE '%sdk%' THEN 'SDK'
    ELSE 'OTHER'
  END AS client,
  b.user_email,
  coalesce(b.rp.space_id,
           get_json_object(b.result, '$.space_id'),
           regexp_extract(b.rp.name, 'agents/([^/]+)', 1),
           regexp_extract(get_json_object(b.result, '$.name'), 'agents/([^/]+)', 1)) AS space_id,
  coalesce(b.rp.conversation_id, get_json_object(b.result, '$.conversation_id')) AS conversation_id,
  coalesce(b.rp.message_id, get_json_object(b.result, '$.message_id')) AS message_id,
  coalesce(b.rp.conversation_type, get_json_object(b.result, '$.conversation_type')) AS conversation_type,
  b.rp.source AS source,
  b.rp.model_selection AS model_selection,
  b.rp.mcp_server_name AS mcp_server_name,
  b.rp.tool_name AS tool_name,
  CASE
    WHEN upper(coalesce(b.rp.rating, b.rp.feedback_rating, b.rp.feedback_payload)) RLIKE 'POSITIVE|THUMBS_UP' THEN 'UP'
    WHEN upper(coalesce(b.rp.rating, b.rp.feedback_rating, b.rp.feedback_payload)) RLIKE 'NEGATIVE|THUMBS_DOWN' THEN 'DOWN'
  END AS feedback,
  b.status_code,
  b.status_code >= 400 AS is_error,
  b.error_message,
  b.user_agent,
  b.rp AS request_params
FROM base b
LEFT JOIN system.access.workspaces_latest w ON w.workspace_id = b.workspace_id;
