-- genie_space_names: materialized view
-- Genie Agent (space) titles. System tables don't carry space names, so scripts/load_space_names.sh
-- loads them from GET /api/2.0/genie/spaces into ${space_names_table}; this MV publishes them next to the
-- other datasets so the dashboard and downstream MVs can join on space_id.
CREATE OR REFRESH MATERIALIZED VIEW genie_space_names
COMMENT 'Genie Agent titles for this workspace (source: Genie REST API via scripts/load_space_names.sh)'
AS
SELECT space_id, max(space_name) AS space_name
FROM ${space_names_table}
WHERE space_id IS NOT NULL
GROUP BY space_id;
