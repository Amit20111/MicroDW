#!/usr/bin/env bash
# Controlled Runbook 03 drill: launch a runaway query as report_reader,
# diagnose it in pg_stat_activity, cancel gracefully with pg_cancel_backend(),
# and verify the query terminates cleanly.
set -uo pipefail
PSQL=(psql -X -U dwh_admin -d microdw)

echo "=== [1] Launch runaway query as report_reader (120s sleep) ==="
PGPASSWORD="$REPORT_READER_PASSWORD" psql -X -h localhost -U report_reader -d microdw \
  -c "SELECT /* runaway_drill */ pg_sleep(120);" > /tmp/runaway_client.out 2>&1 &
client_pid=$!
sleep 3

echo "=== [2] Diagnose via pg_stat_activity ==="
"${PSQL[@]}" -c "
SELECT pid, usename, state, wait_event_type, wait_event,
       round(extract(epoch FROM now() - query_start)::numeric, 2) AS duration_s,
       pg_blocking_pids(pid) AS blocked_by,
       left(query, 80) AS query_snippet
FROM pg_stat_activity
WHERE query LIKE '%runaway_drill%' AND pid <> pg_backend_pid();
"

target_pid="$("${PSQL[@]}" -At -c "SELECT pid FROM pg_stat_activity WHERE query LIKE '%runaway_drill%' AND pid <> pg_backend_pid() LIMIT 1")"
echo "Identified runaway backend PID: $target_pid"

echo "=== [3] Graceful cancel via pg_cancel_backend($target_pid) ==="
"${PSQL[@]}" -c "SELECT pg_cancel_backend(${target_pid}) AS cancel_sent;"
wait "$client_pid"; rc=$?
echo "Client exit code: $rc"
echo "--- Client output ---"
cat /tmp/runaway_client.out

echo "=== [4] Confirm query is gone from pg_stat_activity ==="
remaining="$("${PSQL[@]}" -At -c "SELECT count(*) FROM pg_stat_activity WHERE query LIKE '%runaway_drill%' AND pid <> pg_backend_pid()")"
echo "Remaining runaway queries: $remaining"
if [[ "$remaining" == "0" ]] && grep -q "canceling statement due to user request" /tmp/runaway_client.out; then
  echo "RESULT: PASS - runaway query diagnosed and cleanly cancelled via pg_cancel_backend()"
else
  echo "RESULT: FAIL"; exit 1
fi
