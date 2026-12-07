#!/usr/bin/env bats
#
# The parts of status.sh that test_status_stop.bats leaves out: --json, the
# usage error, the no-window display, failed/incomplete cycle outcomes, the
# decision-queue KPI section and the sibling import check.
#
# Sandbox BASE, -TEST-$$ label, a fake launchctl, and fake sibling repos
# whose venv `activate` puts a fake python first on PATH — so the real
# job-tracker/comms-migration code and their LLM keys are never touched.
# The real python3 only runs status.sh's own inline formatting code.

setup() {
  load helpers/stubs
  TEST_DIR="$(mktemp -d)"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  BASE="$TEST_DIR/base"
  mkdir -p "$BASE/state" "$BASE/logs"
  PLIST_LABEL="$(test_label)"
  COMMS_REPO="$TEST_DIR/comms-migration"
  JOBTRACKER_REPO="$TEST_DIR/job-tracker"
  make_stub_bin
  stub launchctl 'echo "state = running"'
  KPI_JSON="$TEST_DIR/kpi.json"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# A fake sibling repo whose venv python answers both calls status.sh makes:
# `python3 -c "import <module>"` and `python scripts/kpi_snapshot.py …`.
fake_sibling() {
  local repo="$1"
  mkdir -p "$repo/.venv/bin" "$repo/scripts"
  echo "export PATH=\"$repo/.venv/bin:\$PATH\"" > "$repo/.venv/bin/activate"
  local body='
case "$1" in
  -c)
    if [ -n "${STUB_IMPORT_FAIL:-}" ]; then
      echo "ModuleNotFoundError: no such module" >&2
      exit 1
    fi
    echo "[stub] key loaded for: $2"
    exit 0
    ;;
esac
if [ -n "${STUB_KPI_FAIL:-}" ]; then
  echo "kpi snapshot exploded" >&2
  exit 2
fi
echo "a log line printed before the JSON"
cat "'"$KPI_JSON"'"'
  stub python3 "$body" "$repo/.venv/bin"
  stub python "$body" "$repo/.venv/bin"
}

run_status() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_WORKSPACE_ROOT="$TEST_DIR" \
    RECRUITING_AUTOMATION_BASE="$BASE" \
    RECRUITING_AUTOMATION_PLIST_LABEL="$PLIST_LABEL" \
    RECRUITING_AUTOMATION_COMMS_REPO="$COMMS_REPO" \
    RECRUITING_AUTOMATION_JOBTRACKER_REPO="$JOBTRACKER_REPO" \
    ${EXTRA_ENV:+"$EXTRA_ENV"} \
    "$REPO_ROOT/status.sh" "$@"
}

full_kpi_json() {
  cat > "$KPI_JSON" <<'JSON'
{"kpis": {"counts": {"unmatchedCommunications": 3, "awaitingLlmReview": 2,
                     "packagesReady": 1, "waitingOnThem": 7, "needsDecision": 4},
          "schedule": {"level": "ok", "summary": "last cycle 5m ago"},
          "llmReviewGatePct": 70},
 "frameworkSync": {"ok": true},
 "labelDriftWouldRelabel": 0,
 "spend": {"totalEvalCostUsd": 1.2345, "pursueLeads": 2, "packagesGenerated": 1}}
JSON
}

# --- arguments ---

@test "status.sh rejects an unknown argument with a usage line and exit 2" {
  run_status --bogus
  [ "$status" -eq 2 ]
  output_has "usage: $REPO_ROOT/status.sh [--json]"
  refute_grep '^launchctl ' "$STUB_CALLS"
}

# --- --json ---

@test "status.sh --json reports not halted and a missing venv, as valid JSON" {
  run_status --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c 'import json, sys; json.load(sys.stdin)'
  output_has '"halted": false'
  output_has '"haltReason": ""'
  output_has "\"recruitingAutomationBase\": \"$BASE\""
  output_has "\"workspaceRoot\": \"$TEST_DIR\""
  output_has "\"kpiError\": \"no venv at $JOBTRACKER_REPO/.venv\""
  # --json answers from files only; it never asks launchctl.
  refute_grep '^launchctl ' "$STUB_CALLS"
}

@test "status.sh --json reports the HALT reason" {
  echo "triage failed (exit 2)" > "$BASE/state/HALT"
  run_status --json
  [ "$status" -eq 0 ]
  output_has '"halted": true'
  output_has '"haltReason": "triage failed (exit 2)"'
}

@test "status.sh --json merges the KPI snapshot, skipping log lines before the JSON" {
  fake_sibling "$JOBTRACKER_REPO"
  full_kpi_json
  run_status --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["halted"] is False
assert d["kpis"]["counts"]["needsDecision"] == 4
assert d["labelDriftWouldRelabel"] == 0
assert "kpiError" not in d
'
  grep -q "^python3 scripts/kpi_snapshot.py --state-dir $BASE/state --check-framework --check-label-drift --check-spend\$" "$STUB_CALLS"
}

@test "status.sh --json reports kpiError when the snapshot fails" {
  fake_sibling "$JOBTRACKER_REPO"
  EXTRA_ENV="STUB_KPI_FAIL=1" run_status --json
  [ "$status" -eq 0 ]
  output_has '"kpiError": "kpi snapshot exploded"'
}

@test "status.sh --json reports kpiError when the snapshot prints no JSON" {
  fake_sibling "$JOBTRACKER_REPO"
  echo "nothing useful" > "$KPI_JSON"
  run_status --json
  [ "$status" -eq 0 ]
  output_has '"kpiError": "a log line printed before the JSON\nnothing useful"'
}

# --- launchd and window sections ---

@test "status.sh asks launchctl about the test label only" {
  run_status
  [ "$status" -eq 0 ]
  [ "$(grep '^launchctl ' "$STUB_CALLS")" = "launchctl print gui/$(id -u)/$PLIST_LABEL" ]
  output_has "state = running"
}

@test "status.sh says (not loaded) when launchctl does not know the label" {
  stub launchctl 'exit 113'
  run_status
  [ "$status" -eq 0 ]
  output_has "(not loaded)"
}

@test "status.sh reports no window when window_hours is 0, even with an old expiry file" {
  echo "0" > "$BASE/state/window_hours"
  echo "$(( $(date +%s) - 60 ))" > "$BASE/state/expiry_epoch"
  run_status
  [ "$status" -eq 0 ]
  output_has "configured window: none — runs indefinitely, no forced check-in"
  case "$output" in *"remaining: EXPIRED"*) false ;; esac
}

@test "status.sh says to run install.sh when no expiry was ever recorded" {
  run_status
  [ "$status" -eq 0 ]
  output_has "(no expiry state recorded yet — run install.sh)"
}

# --- recent cycle outcomes ---

@test "status.sh says (no cycle logs yet) when no cycle has run, and lists no outcome" {
  # Another log in the folder is not a cycle log.
  echo "an install line" > "$BASE/logs/install.log"
  run_status
  [ "$status" -eq 0 ]
  output_has "(no cycle logs yet)"
  case "$output" in *"INCOMPLETE"* | *"no matches found"*) false ;; esac
}

@test "status.sh classifies a failed cycle log with the failing step" {
  cat > "$BASE/logs/run-20260101-020000.log" <<'LOG'
[2026-01-01 02:00:00 -0600] === Cycle start ===
[2026-01-01 02:00:05 -0600] FAILED: job-tracker: resync_labels (exit 1)
LOG
  run_status
  [ "$status" -eq 0 ]
  output_has "run-20260101-020000.log: FAILED: job-tracker: resync_labels (exit 1)"
}

@test "status.sh classifies a cycle log with no end marker as INCOMPLETE" {
  echo "[2026-01-01 03:00:00 -0600] === Cycle start ===" > "$BASE/logs/run-20260101-030000.log"
  run_status
  [ "$status" -eq 0 ]
  output_has "run-20260101-030000.log: INCOMPLETE (no completion marker"
}

@test "status.sh lists at most the five newest cycle logs" {
  local n
  for n in 1 2 3 4 5 6 7; do
    echo "=== Cycle complete ===" > "$BASE/logs/run-2026010$n-000000.log"
    touch -t "2026010${n}0000" "$BASE/logs/run-2026010$n-000000.log"
  done
  run_status
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | grep -c '^run-2026010[0-9]-000000.log: OK$')" -eq 5 ]
  output_has "run-20260107-000000.log: OK"
  case "$output" in *"run-20260102-000000.log: OK"*) false ;; esac
}

@test "status.sh shows the path and tail of the newest log" {
  echo "older" > "$BASE/logs/run-20260101-000000.log"
  touch -t 202601010000 "$BASE/logs/run-20260101-000000.log"
  echo "the newest line" > "$BASE/logs/run-20260102-000000.log"
  run_status
  [ "$status" -eq 0 ]
  output_has "$BASE/logs/run-20260102-000000.log"
  output_has "the newest line"
}

# --- decision-queue KPIs ---

@test "status.sh skips the KPI section when job-tracker has no venv" {
  run_status
  [ "$status" -eq 0 ]
  output_has "(skipped — no job-tracker .venv at $JOBTRACKER_REPO/.venv)"
}

@test "status.sh prints the decision queues, gate, sync, drift and spend from the snapshot" {
  fake_sibling "$JOBTRACKER_REPO"
  full_kpi_json
  run_status
  [ "$status" -eq 0 ]
  output_has "  schedule: [ok] last cycle 5m ago"
  output_has "    unmatched/clarify     3"
  output_has "    awaiting LLM review   2  (gate >= 70%)"
  output_has "    packages ready        1"
  output_has "    waiting on them       7"
  output_has "    needs your decision   4"
  output_has "  framework sync: OK"
  output_has "  label drift: OK (0 would relabel)"
  output_has '  spend: $1.2345 eval · 2 pursue · 1 packages'
  output_has "  full briefing: ./monday.sh"
  grep -q "^python scripts/kpi_snapshot.py --state-dir $BASE/state --check-framework --check-label-drift --check-spend\$" "$STUB_CALLS"
}

@test "status.sh reports framework drift and label drift with what to run" {
  fake_sibling "$JOBTRACKER_REPO"
  cat > "$KPI_JSON" <<'JSON'
{"kpis": {"counts": {"awaitingLlmReview": 9}},
 "frameworkSync": {"ok": false, "errors": ["gate differs"]},
 "labelDriftWouldRelabel": 6}
JSON
  run_status
  [ "$status" -eq 0 ]
  output_has "    awaiting LLM review   9"
  case "$output" in *"(gate >="*) false ;; esac
  output_has "  framework sync: DRIFT — run: cd job-tracker && python scripts/verify_framework_sync.py"
  output_has "    - gate differs"
  output_has "  label drift: 6 would relabel — run: cd job-tracker && python scripts/audit_label_drift.py"
}

@test "status.sh says the snapshot is unavailable when it prints no JSON, or broken JSON" {
  fake_sibling "$JOBTRACKER_REPO"
  echo "nothing useful" > "$KPI_JSON"
  run_status
  [ "$status" -eq 0 ]
  output_has "(KPI snapshot unavailable)"
  echo "{broken" > "$KPI_JSON"
  run_status
  [ "$status" -eq 0 ]
  output_has "(KPI snapshot unavailable)"
}

# --- LLM key (siblings) ---

@test "status.sh imports each sibling's package inside that sibling's venv" {
  fake_sibling "$JOBTRACKER_REPO"
  fake_sibling "$COMMS_REPO"
  full_kpi_json
  run_status
  [ "$status" -eq 0 ]
  output_has "[stub] key loaded for: import job_tracker"
  output_has "[stub] key loaded for: import classifier"
  grep -q '^python3 -c import job_tracker$' "$STUB_CALLS"
  grep -q '^python3 -c import classifier$' "$STUB_CALLS"
}

@test "status.sh names the sibling whose import fails, and still exits 0" {
  fake_sibling "$COMMS_REPO"
  EXTRA_ENV="STUB_IMPORT_FAIL=1" run_status
  [ "$status" -eq 0 ]
  output_has "ModuleNotFoundError: no such module"
  output_has "[comms-migration] failed to import classifier — see above"
  output_has "[job-tracker] no .venv found at $JOBTRACKER_REPO — skipped"
}
