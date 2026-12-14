-- genie_usage_cost: materialized view (generated from genie_account_views.sql)
-- 2. genie_usage_cost: Genie DBUs + list-price $ for every workspace in the account (GLOBAL)
CREATE OR REFRESH MATERIALIZED VIEW genie_usage_cost
COMMENT 'Genie One / Genie Agents / Genie Code billing at list price (global: all regions)'
AS
SELECT
  u.usage_date,
  u.workspace_id,
  w.workspace_name,
  u.cloud,
  u.sku_name,
  u.sku_name LIKE 'GENIE_FREE%' AS is_free_tier,
  u.usage_metadata.genie.surface AS surface,          -- GENIE_ONE | GENIE_AGENTS | GENIE_CODE | GENIE_CODE_CLI
  u.usage_metadata.genie.channel AS channel,          -- UI | API | CLI
  u.usage_metadata.genie.agent_id AS space_id,        -- = Genie Agent / space id
  u.usage_metadata.genie.model_selection AS model_selection,
  u.product_features.genie.offering_type AS offering_type,
  u.identity_metadata.run_as AS run_as,
  u.usage_quantity AS dbus,
  CASE WHEN u.sku_name LIKE 'GENIE_FREE%' THEN 0
       ELSE u.usage_quantity * coalesce(p.pricing.effective_list.default, p.pricing.default)
  END AS list_cost_usd
FROM system.billing.usage u
LEFT JOIN system.billing.list_prices p
  ON p.sku_name = u.sku_name
 AND p.cloud = u.cloud
 AND p.currency_code = 'USD'
 AND u.usage_end_time >= p.price_start_time
 AND (p.price_end_time IS NULL OR u.usage_end_time < p.price_end_time)
LEFT JOIN system.access.workspaces_latest w ON w.workspace_id = u.workspace_id
WHERE u.billing_origin_product = 'GENIE'
  AND u.usage_date >= current_date() - INTERVAL 365 DAYS;
