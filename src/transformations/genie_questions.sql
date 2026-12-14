-- genie_questions: materialized view (generated from genie_account_views.sql)
-- 9. genie_questions: each question asked (time, who, where) with the SQL Genie ran to answer it.
--    Question TEXT is not in any system table; join the REST harvest (genie_message_details) on
--    message_id for that. SQL is attributed to a question when it runs by the same user in the same
--    agent between this question and that user's next question (capped at 15 min).
CREATE OR REFRESH MATERIALIZED VIEW genie_questions
COMMENT 'Genie questions with asked-at time, user, agent and the SQL executed to answer them (regional)'
AS
WITH q AS (
  SELECT
    event_time AS asked_at,
    event_date,
    workspace_id, workspace_name, product, client, action_name,
    user_email, space_id, conversation_id, message_id, conversation_type, model_selection,
    is_error AS request_failed, error_message,
    lead(event_time) OVER (PARTITION BY workspace_id, product, user_email, coalesce(space_id, '') ORDER BY event_time) AS next_asked_at
  FROM genie_events
  WHERE event_category = 'question'
),
qw AS (
  SELECT *, least(coalesce(next_asked_at, asked_at + INTERVAL 15 MINUTES), asked_at + INTERVAL 15 MINUTES) AS window_end
  FROM q
),
s AS (
  SELECT
    qw.workspace_id, qw.product, qw.user_email, qw.asked_at, coalesce(qw.space_id, '') AS sk,
    count(*) AS sql_statements,
    count_if(g.execution_status = 'FAILED') AS sql_failed,
    max_by(g.statement_text, g.start_time) AS final_sql,
    max_by(g.statement_id, g.start_time) AS final_statement_id,
    max_by(g.produced_rows, g.start_time) AS final_rows,
    max(g.end_time) AS last_sql_end_at,
    sum(g.total_duration_ms) AS sql_total_ms
  FROM qw
  JOIN genie_queries g
    ON g.workspace_id = qw.workspace_id
   AND g.product = qw.product
   AND g.user_email = qw.user_email
   AND coalesce(g.space_id, '') = coalesce(qw.space_id, '')
   AND g.start_time >= qw.asked_at
   AND g.start_time < qw.window_end
   AND NOT g.is_probe
  GROUP BY ALL
)
SELECT
  qw.asked_at,
  qw.event_date,
  hour(qw.asked_at) AS asked_hour_utc,
  date_format(qw.asked_at, 'E') AS asked_weekday,
  qw.workspace_id, qw.workspace_name, qw.product, qw.client, qw.action_name,
  qw.user_email,
  qw.space_id, n.space_name,
  qw.conversation_id, qw.message_id, qw.conversation_type, qw.model_selection,
  qw.request_failed, qw.error_message,
  s.sql_statements, s.sql_failed,
  s.final_sql, s.final_statement_id, s.final_rows,
  (unix_millis(s.last_sql_end_at) - unix_millis(qw.asked_at)) / 1000.0 AS seconds_to_last_sql
FROM qw
LEFT JOIN s
  ON s.workspace_id = qw.workspace_id AND s.product = qw.product AND s.user_email = qw.user_email
 AND s.asked_at = qw.asked_at AND s.sk = coalesce(qw.space_id, '')
LEFT JOIN genie_agent_names n
  ON n.workspace_id = qw.workspace_id AND n.space_id = qw.space_id;
