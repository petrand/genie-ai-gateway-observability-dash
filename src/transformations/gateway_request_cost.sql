-- gateway_request_cost: materialized view (generated from otel_views.sql)
-- gateway_request_cost: every Unity AI Gateway request (system.ai_gateway.usage) for the workspaces that
-- export OTEL traces, typed (AI models / Coding agents / MCP tools) with an estimated list-price cost.
-- Cost per (workspace, day, endpoint) = hosted model DBUs (billing.usage MODEL_SERVING + AI_GATEWAY) x list
-- price + external provider spend (ai_gateway.external_model_spend), split across that day's requests by tokens.
CREATE OR REFRESH MATERIALIZED VIEW gateway_request_cost
COMMENT 'Unity AI Gateway requests typed by origin with estimated per-request cost (list price)'
AS
WITH ws AS (SELECT DISTINCT attributes:workspace_id::string AS workspace_id FROM ${spans_table}),
u AS (
  SELECT g.event_time, date(g.event_time) AS date, g.workspace_id, g.request_id, g.service_type,
         coalesce(g.endpoint_name, g.service_name) AS service, g.destination_model, g.requester,
         g.session_metadata.coding_agent AS coding_agent, g.mcp_metadata.tool_name AS mcp_tool,
         g.input_tokens, g.output_tokens, coalesce(g.total_tokens, 0) AS total_tokens,
         g.status_code, g.latency_ms
  FROM system.ai_gateway.usage g
  WHERE g.workspace_id IN (SELECT workspace_id FROM ws)
    AND g.event_time >= current_date() - INTERVAL 90 DAYS
),
hosted AS (
  SELECT b.workspace_id, b.usage_date AS date,
         coalesce(b.usage_metadata.ai_gateway.endpoint_name, b.usage_metadata.endpoint_name) AS service,
         sum(b.usage_quantity * coalesce(p.pricing.effective_list.default, p.pricing.default)) AS usd
  FROM system.billing.usage b
  JOIN system.billing.list_prices p
    ON p.sku_name = b.sku_name AND p.cloud = b.cloud AND p.currency_code = 'USD'
   AND b.usage_end_time >= p.price_start_time AND (p.price_end_time IS NULL OR b.usage_end_time < p.price_end_time)
  WHERE b.billing_origin_product IN ('MODEL_SERVING', 'AI_GATEWAY')
    AND b.workspace_id IN (SELECT workspace_id FROM ws)
    AND b.usage_date >= current_date() - INTERVAL 90 DAYS
  GROUP BY ALL
),
ext AS (
  SELECT workspace_id, usage_date AS date, usage_metadata.endpoint_name AS service, sum(usage_quantity) AS usd
  FROM system.ai_gateway.external_model_spend
  WHERE workspace_id IN (SELECT workspace_id FROM ws) AND usage_date >= current_date() - INTERVAL 90 DAYS
  GROUP BY ALL
),
cost AS (SELECT workspace_id, date, service, sum(usd) AS usd FROM (SELECT * FROM hosted UNION ALL SELECT * FROM ext) GROUP BY ALL),
tok AS (
  SELECT workspace_id, date, service, sum(total_tokens) AS t, count(*) AS n
  FROM u WHERE service_type <> 'MCP_SERVICE' GROUP BY ALL
)
SELECT
  u.*,
  CASE WHEN u.service_type = 'MCP_SERVICE' THEN 'MCP tools'
       WHEN u.coding_agent IS NOT NULL AND lower(u.coding_agent) <> 'genie' THEN 'Coding agents'
       ELSE 'AI models' END AS type,
  CASE WHEN u.service_type <> 'MCP_SERVICE'
       THEN c.usd * CASE WHEN tok.t > 0 THEN u.total_tokens / tok.t ELSE 1.0 / tok.n END END AS est_cost_usd
FROM u
LEFT JOIN tok ON tok.workspace_id = u.workspace_id AND tok.date = u.date AND tok.service = u.service
LEFT JOIN cost c ON c.workspace_id = u.workspace_id AND c.date = u.date AND c.service = u.service;
