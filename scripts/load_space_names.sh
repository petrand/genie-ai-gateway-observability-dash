#!/usr/bin/env bash
# Load Genie space (agent) titles for the current workspace into the names source table.
# System tables don't carry Genie space names; the pipeline's genie_space_names MV reads this table.
# Re-run whenever spaces are added or renamed (or schedule it).
#
# usage: scripts/load_space_names.sh <profile> <warehouse_id> <catalog> [schema=genie_obs] [table=genie_space_names_source]
set -euo pipefail
PROFILE=${1:?profile}; WH=${2:?warehouse_id}; CATALOG=${3:?catalog}
SCHEMA=${4:-genie_obs}; TABLE=${5:-genie_space_names_source}
FQN="${CATALOG}.${SCHEMA}.${TABLE}"

run_sql() {
  python3 -c 'import json,sys; print(json.dumps({"warehouse_id": sys.argv[1], "statement": sys.argv[2], "wait_timeout": "50s"}))' "$WH" "$1" > /tmp/load_space_names.json
  databricks api post /api/2.0/sql/statements -p "$PROFILE" --json @/tmp/load_space_names.json \
    | python3 -c 'import json,sys; r=json.load(sys.stdin); s=r["status"]; print(s["state"], s.get("error",{}).get("message","")); sys.exit(s["state"]!="SUCCEEDED")'
}

# all spaces visible to the caller (paginated)
VALUES=$(python3 - "$PROFILE" <<'PY'
import json, subprocess, sys
profile, rows, token = sys.argv[1], [], None
while True:
    path = "/api/2.0/genie/spaces?page_size=100" + (f"&page_token={token}" if token else "")
    r = json.loads(subprocess.check_output(["databricks", "api", "get", path, "-p", profile]))
    rows += r.get("spaces", [])
    token = r.get("next_page_token")
    if not token:
        break
q = lambda v: "'" + str(v).replace("\\", "\\\\").replace("'", "\\'") + "'"
print(", ".join(f"({q(s['space_id'])}, {q(s.get('title', ''))})" for s in rows) or "(NULL, NULL)")
print(f"{len(rows)} spaces", file=sys.stderr)
PY
)
run_sql "CREATE SCHEMA IF NOT EXISTS ${CATALOG}.${SCHEMA}"
run_sql "CREATE OR REPLACE TABLE ${FQN} COMMENT 'Genie space titles (GET /api/2.0/genie/spaces), loaded by scripts/load_space_names.sh' AS SELECT * FROM VALUES ${VALUES} AS t(space_id, space_name) WHERE space_id IS NOT NULL"
echo "Loaded ${FQN}"
