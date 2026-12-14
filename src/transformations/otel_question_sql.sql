-- otel_question_sql: materialized view (generated from otel_views.sql)
-- otel_question_sql: each Genie question side by side with every SQL statement run to answer it.
--   * Genie One's own SQL: execute_sql_query child spans in the same trace (exact link)
--   * SQL run by a Genie Agent the question was routed to (ask_genie_space): system.query.history
--     on that space, same user, from the routed question until the next one (max 10 min)
-- Questions with no SQL still appear once (sql_* columns NULL).
CREATE OR REFRESH MATERIALIZED VIEW otel_question_sql
COMMENT 'Genie One / Genie Agent questions from OTEL traces paired with the SQL executed to answer them'
AS
WITH q AS (                                  -- one row per question (trace)
  SELECT trace_id,
         min_by(time, CASE surface WHEN 'Genie One' THEN 0 ELSE 1 END) AS asked_at,
         min_by(surface, CASE surface WHEN 'Genie One' THEN 0 ELSE 1 END) AS surface,
         min_by(user_email, CASE surface WHEN 'Genie One' THEN 0 ELSE 1 END) AS user_email,
         min_by(question, CASE surface WHEN 'Genie One' THEN 0 ELSE 1 END) AS question,
         max(CASE WHEN surface = 'Genie Agent' THEN question END) AS routed_question,
         max(CASE WHEN surface = 'Genie Agent' THEN target END) AS routed_space_id,
         max(conversation_id) AS conversation_id,
         max(CASE WHEN outcome = 'ERROR' THEN 'ERROR' ELSE 'OK' END) AS question_outcome
  FROM otel_questions
  WHERE surface IN ('Genie One', 'Genie Agent')
  GROUP BY trace_id
),
routed AS (                                  -- each ask_genie_space call with its SQL window
  SELECT trace_id, time, user_email, target AS space_id,
         least(coalesce(lead(time) OVER (PARTITION BY user_email, target ORDER BY time), time + INTERVAL 10 MINUTES),
               time + INTERVAL 10 MINUTES) AS window_end
  FROM otel_questions
  WHERE surface = 'Genie Agent'
),
sql_rows AS (
  SELECT trace_id, time AS sql_time, 'Genie One (execute_sql_query)' AS sql_source,
         CAST(NULL AS STRING) AS sql_space_id, sql_text, outcome AS sql_status,
         duration_s AS sql_duration_s, CAST(NULL AS BIGINT) AS sql_rows
  FROM (SELECT *, round(duration_ms / 1000, 2) AS duration_s FROM otel_tool_calls)
  WHERE tool_category = 'SQL query'
  UNION ALL
  SELECT r.trace_id, h.start_time, 'Genie Agent (query history)', r.space_id,
         h.statement_text, h.execution_status, round(h.total_duration_ms / 1000, 2), h.produced_rows
  FROM routed r
  JOIN system.query.history h
    ON h.query_source.genie_space_id = r.space_id
   AND h.executed_by = r.user_email
   AND h.start_time >= r.time AND h.start_time < r.window_end
   AND h.statement_type NOT IN ('DESCRIBE', 'EXPLAIN', 'SHOW')
)
SELECT
  q.asked_at,
  date(q.asked_at) AS date,
  q.surface,
  q.user_email,
  q.question,
  q.routed_question,
  coalesce(l.space_name, n.space_name, q.routed_space_id) AS routed_agent,
  row_number() OVER (PARTITION BY q.trace_id ORDER BY s.sql_time) AS sql_seq,
  count(s.sql_time) OVER (PARTITION BY q.trace_id) AS sql_count,
  s.sql_source,
  s.sql_text,
  s.sql_status,
  s.sql_duration_s,
  s.sql_rows,
  round((unix_millis(s.sql_time) - unix_millis(q.asked_at)) / 1000, 1) AS seconds_after_question,
  q.question_outcome,
  q.conversation_id,
  q.trace_id
FROM q
LEFT JOIN sql_rows s ON s.trace_id = q.trace_id
LEFT JOIN genie_agent_names n ON n.space_id = q.routed_space_id
LEFT JOIN genie_space_names l ON l.space_id = q.routed_space_id;
