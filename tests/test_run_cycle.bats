#!/usr/bin/env bats
#
# run_cycle.sh end to end, against a sandbox: fake BASE, fake sibling repos,
# and fake python3/launchctl/osascript first on PATH. No real pipeline step,
# Gmail read or LLM call ever runs — the fake python3 only records the
# arguments it was given — and the only label launchctl is ever asked about
# is the -TEST-$$ one, by a fake launchctl.

setup() {
  load helpers/stubs
  TEST_DIR="$(mktemp -d)"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  BASE="$TEST_DIR/base"
  PLIST_LABEL="$(test_label)"
  PLIST_PATH="$TEST_DIR/fake.plist"
  COMMS_REPO="$TEST_DIR/comms-migration"
  JOBTRACKER_REPO="$TEST_DIR/job-tracker"
  make_fake_repo "$COMMS_REPO"
  make_fake_repo "$JOBTRACKER_REPO"
  make_stub_bin
  stub launchctl
  stub osascript
  # "-" is the KPI footer's `python3 - <<'PY'`. STUB_FAIL_ON / STUB_HANG_ON
  # pick one step (by a word in its arguments) to fail or hang.
  stub python3 '
case "$*" in
  -) echo "KPI unmatched=1 awaiting_llm=2 packages_ready=3 waiting=4 decide=5"; exit 0 ;;
esac
if [ -n "${STUB_FAIL_ON:-}" ]; then
  case "$*" in *"$STUB_FAIL_ON"*) exit "${STUB_FAIL_RC:-1}" ;; esac
fi
if [ -n "${STUB_HANG_ON:-}" ]; then
  case "$*" in *"$STUB_HANG_ON"*) exec sleep 5 ;; esac
fi
exit 0'
}

teardown() {
  rm -rf "$TEST_DIR"
}

run_cycle() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_WORKSPACE_ROOT="$TEST_DIR" \
    RECRUITING_AUTOMATION_BASE="$BASE" \
    RECRUITING_AUTOMATION_PLIST_LABEL="$PLIST_LABEL" \
    RECRUITING_AUTOMATION_PLIST_PATH="$PLIST_PATH" \
    RECRUITING_AUTOMATION_COMMS_REPO="$COMMS_REPO" \
    RECRUITING_AUTOMATION_JOBTRACKER_REPO="$JOBTRACKER_REPO" \
    "$@" \
    "$REPO_ROOT/run_cycle.sh"
}

cycle_log() {
  ls "$BASE"/logs/run-*.log | head -1
}

# The script names the fake python3 was asked to run, in call order.
steps_called() {
  grep '^python3 ' "$STUB_CALLS" | grep -o 'scripts/[a-z_]*\.py' | grep -v with_db_lock
}

@test "a clean cycle runs every step in order and records success" {
  run_cycle
  [ "$status" -eq 0 ]
  expected="scripts/run_classifier.py
scripts/triage_recruiter_inbox.py
scripts/scan_communications.py
scripts/triage_imap_inbox.py
scripts/triage_imap_inbox.py
scripts/promote_unmatched_llm.py
scripts/auto_skip_leads.py
scripts/process_awaiting_llm_review.py
scripts/extract_required_skills.py
scripts/analyze_skills.py
scripts/resync_labels.py
scripts/render_pending_actions.py
scripts/render_contacts.py"
  [ "$(steps_called)" = "$expected" ]
  grep -q "=== Cycle start ===" "$(cycle_log)"
  grep -q "=== Cycle complete ===" "$(cycle_log)"
  [ ! -f "$BASE/state/HALT" ]
  # last_ok_cycle is "now", within a minute.
  local last_ok now
  last_ok="$(cat "$BASE/state/last_ok_cycle")"
  now="$(date +%s)"
  [ "$(( now - last_ok ))" -ge 0 ]
  [ "$(( now - last_ok ))" -lt 60 ]
  # A clean cycle never unloads the schedule or notifies.
  refute_grep '^launchctl ' "$STUB_CALLS"
  refute_grep '^osascript ' "$STUB_CALLS"
}

@test "DB-writing steps go through with_db_lock; the classifier runs in comms-migration" {
  run_cycle
  [ "$status" -eq 0 ]
  grep -q '^python3 scripts/with_db_lock.py --lock var/comms_fast.lock --wait-seconds 180 -- python3 scripts/triage_recruiter_inbox.py' "$STUB_CALLS"
  grep -q '^python3 scripts/run_classifier.py --account recruiting_funnel --limit 300 --include-spam --spam-limit 100 --spam-categories recruiter_job' "$STUB_CALLS"
  grep -q '^python3 scripts/resync_labels.py$' "$STUB_CALLS"
}

@test "the KPI footer is logged when job-tracker has a venv" {
  run_cycle
  [ "$status" -eq 0 ]
  grep -q "KPI unmatched=1 awaiting_llm=2 packages_ready=3 waiting=4 decide=5" "$(cycle_log)"
}

@test "a job-tracker without a venv HALTs at its first step, after the classifier" {
  rm -rf "$JOBTRACKER_REPO/.venv"
  run_cycle
  [ "$status" -eq 1 ]
  grep -q "OK: comms-migration: classify" "$(cycle_log)"
  grep -q "FAILED: job-tracker: triage_recruiter_inbox" "$(cycle_log)"
  grep -q "triage_recruiter_inbox .* failed" "$BASE/state/HALT"
  refute_grep "KPI " "$(cycle_log)"
}

@test "a clean cycle clears a stale-notification marker and a catch-up request" {
  mkdir -p "$BASE/state"
  touch "$BASE/state/linkedin_catchup_requested"
  echo "123" > "$BASE/state/stale_notified_at"
  run_cycle
  [ "$status" -eq 0 ]
  [ ! -f "$BASE/state/linkedin_catchup_requested" ]
  [ ! -f "$BASE/state/stale_notified_at" ]
  grep -q "LinkedIn catch-up requested — scan_communications --newer-than 14" "$(cycle_log)"
  grep -q 'scripts/scan_communications.py --llm-fallback --include-sent --newer-than 14' "$STUB_CALLS"
}

@test "the first failing step HALTs: later steps are skipped and the test label is unloaded" {
  run_cycle STUB_FAIL_ON=triage_recruiter_inbox STUB_FAIL_RC=3
  [ "$status" -eq 1 ]
  grep -q "triage_recruiter_inbox .* failed (exit 3)" "$BASE/state/HALT"
  [ "$(steps_called)" = "scripts/run_classifier.py
scripts/triage_recruiter_inbox.py" ]
  refute_grep "=== Cycle complete ===" "$(cycle_log)"
  [ ! -f "$BASE/state/last_ok_cycle" ]
  grep -q "^launchctl bootout gui/$(id -u)/$PLIST_LABEL\$" "$STUB_CALLS"
  grep -q '^osascript ' "$STUB_CALLS"
}

@test "a hung step is killed at the stall limit and HALTs as a timeout" {
  run_cycle STUB_HANG_ON=run_classifier RECRUITING_AUTOMATION_STEP_STALL_KILL_SECS=1
  [ "$status" -eq 1 ]
  grep -q "timed out after 1s" "$BASE/state/HALT"
  grep -q "TIMED OUT: comms-migration: classify" "$(cycle_log)"
  [ "$(steps_called)" = "scripts/run_classifier.py" ]
}

@test "the older RECRUITING_AUTOMATION_STEP_TIMEOUT_SECS name still sets the stall limit" {
  run_cycle STUB_HANG_ON=run_classifier RECRUITING_AUTOMATION_STEP_TIMEOUT_SECS=1
  [ "$status" -eq 1 ]
  grep -q "timed out after 1s" "$BASE/state/HALT"
}

@test "with HALT present no step runs and the schedule is unloaded again" {
  mkdir -p "$BASE/state"
  echo "an earlier failure" > "$BASE/state/HALT"
  run_cycle
  [ "$status" -eq 1 ]
  output_has "HALT sentinel present: an earlier failure"
  refute_grep '^python3 ' "$STUB_CALLS"
  grep -q "^launchctl bootout gui/$(id -u)/$PLIST_LABEL\$" "$STUB_CALLS"
  # The reason is left for a person (or install.sh) to clear.
  grep -q "an earlier failure" "$BASE/state/HALT"
}

@test "an expired window stops the schedule before any step runs" {
  mkdir -p "$BASE/state"
  echo "$(( $(date +%s) - 60 ))" > "$BASE/state/expiry_epoch"
  run_cycle
  [ "$status" -eq 1 ]
  output_has "48-hour window has expired"
  refute_grep '^python3 ' "$STUB_CALLS"
  [ ! -f "$BASE/state/HALT" ]
}

@test "the workspace root is exported to the steps" {
  stub python3 'echo "ws=$RECRUITING_AUTOMATION_WORKSPACE_ROOT env_source=$JOB_TRACKER_LOG_ENV_SOURCE" >> "'"$TEST_DIR"'/env.log"; exit 0'
  run_cycle
  [ "$status" -eq 0 ]
  grep -q "^ws=$TEST_DIR env_source=1\$" "$TEST_DIR/env.log"
}
