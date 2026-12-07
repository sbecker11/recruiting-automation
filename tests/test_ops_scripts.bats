#!/usr/bin/env bats
#
# monday.sh, scripts/weekly_ops.sh and scripts/deploy.sh — the three
# scripts that only call into the sibling repos. Each runs here against a
# sandbox workspace with fake python/git/pip first on PATH, so no real
# report, pull or install ever happens; the tests check which commands were
# asked for, in which order, and how exit codes are passed on.

setup() {
  load helpers/stubs
  TEST_DIR="$(mktemp -d)"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORKSPACE="$TEST_DIR/workspace"
  BASE="$WORKSPACE/recruiting-automation"
  JOBTRACKER_REPO="$WORKSPACE/job-tracker"
  mkdir -p "$BASE/state" "$WORKSPACE/comms-migration"
  make_fake_repo "$JOBTRACKER_REPO"
  make_stub_bin
  # STUB_FAIL_ON picks one script (by a word in its arguments) to fail.
  stub python '
echo "ran: $*"
if [ -n "${STUB_FAIL_ON:-}" ]; then
  case "$*" in *"$STUB_FAIL_ON"*) exit "${STUB_FAIL_RC:-1}" ;; esac
fi
exit 0'
}

teardown() {
  rm -rf "$TEST_DIR"
}

run_monday() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_WORKSPACE_ROOT="$WORKSPACE" \
    ${EXTRA_ENV:+"$EXTRA_ENV"} \
    "$REPO_ROOT/monday.sh" "$@"
}

run_weekly_ops() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_WORKSPACE_ROOT="$WORKSPACE" \
    ${EXTRA_ENV:+"$EXTRA_ENV"} \
    "$REPO_ROOT/scripts/weekly_ops.sh"
}

run_deploy() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_WORKSPACE_ROOT="$WORKSPACE" \
    "$REPO_ROOT/scripts/deploy.sh"
}

# --- monday.sh ---

@test "monday refreshes pending-actions, then runs the report with the sandbox state dir" {
  run_monday
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_CALLS")" = "python scripts/render_pending_actions.py --no-rescore
python scripts/monday_report.py --state-dir $BASE/state" ]
  output_has "=== Monday v1 ==="
  output_has "workspace: $WORKSPACE"
  output_has "SCHEDULE: not halted"
  output_has "--- decision report ---"
  output_has "Full schedule health: $BASE/status.sh"
}

@test "monday passes its arguments on to the report" {
  run_monday --json
  [ "$status" -eq 0 ]
  grep -q "^python scripts/monday_report.py --state-dir $BASE/state --json\$" "$STUB_CALLS"
}

@test "monday shows the HALT reason and the fix, and still runs the report" {
  echo "triage failed (exit 2)" > "$BASE/state/HALT"
  run_monday
  [ "$status" -eq 0 ]
  output_has "SCHEDULE: HALTED — triage failed (exit 2)"
  output_has "fix: cd \"$BASE\" && ./install.sh"
  grep -q '^python scripts/monday_report.py' "$STUB_CALLS"
  # Reading the reason must not clear it.
  grep -q "triage failed (exit 2)" "$BASE/state/HALT"
}

@test "monday exits with the report's exit code" {
  run env PATH="$STUB_BIN:$PATH" RECRUITING_AUTOMATION_WORKSPACE_ROOT="$WORKSPACE" \
    STUB_FAIL_ON=monday_report STUB_FAIL_RC=4 "$REPO_ROOT/monday.sh"
  [ "$status" -eq 4 ]
  output_has "Full schedule health: $BASE/status.sh"
}

@test "monday does not fail when only the pending-actions refresh fails" {
  run env PATH="$STUB_BIN:$PATH" RECRUITING_AUTOMATION_WORKSPACE_ROOT="$WORKSPACE" \
    STUB_FAIL_ON=render_pending_actions "$REPO_ROOT/monday.sh"
  [ "$status" -eq 0 ]
  grep -q '^python scripts/monday_report.py' "$STUB_CALLS"
}

@test "monday exits 1 without running anything when job-tracker has no venv" {
  rm -rf "$JOBTRACKER_REPO/.venv"
  run_monday
  [ "$status" -eq 1 ]
  output_has "ERROR: no venv at $JOBTRACKER_REPO/.venv"
  [ ! -s "$STUB_CALLS" ]
}

@test "monday uses JOBTRACKER_VENV when job-tracker has no venv of its own" {
  rm -rf "$JOBTRACKER_REPO/.venv"
  mkdir -p "$TEST_DIR/other-venv/bin"
  echo "export ACTIVATED_FROM=other-venv" > "$TEST_DIR/other-venv/bin/activate"
  stub python 'echo "python $ACTIVATED_FROM" >> "'"$TEST_DIR"'/venv.log"; exit 0'
  EXTRA_ENV="JOBTRACKER_VENV=$TEST_DIR/other-venv" run_monday
  [ "$status" -eq 0 ]
  grep -q "^python other-venv\$" "$TEST_DIR/venv.log"
}

@test "monday honors RECRUITING_AUTOMATION_BASE and RECRUITING_AUTOMATION_JOBTRACKER_REPO" {
  local other_base="$TEST_DIR/other-base" other_jt="$TEST_DIR/other-jt"
  mkdir -p "$other_base/state"
  make_fake_repo "$other_jt"
  echo "halted elsewhere" > "$other_base/state/HALT"
  run env PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_WORKSPACE_ROOT="$WORKSPACE" \
    RECRUITING_AUTOMATION_BASE="$other_base" \
    RECRUITING_AUTOMATION_JOBTRACKER_REPO="$other_jt" \
    "$REPO_ROOT/monday.sh"
  [ "$status" -eq 0 ]
  output_has "SCHEDULE: HALTED — halted elsewhere"
  grep -q "^python scripts/monday_report.py --state-dir $other_base/state\$" "$STUB_CALLS"
}

# --- scripts/weekly_ops.sh ---

@test "weekly_ops runs the four reports in order, rejection backlog as a dry run" {
  run_weekly_ops
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_CALLS")" = "python scripts/audit_label_drift.py
python scripts/scan_rejection_backlog.py
python scripts/spend_report.py
python scripts/quiet_jobs_report.py" ]
  output_has "--- label drift ---"
  output_has "--- rejection backlog (dry-run) ---"
  output_has "--- spend rollup ---"
  output_has "--- quiet jobs ---"
  output_has "Weekly ops complete."
}

@test "weekly_ops applies the rejection backlog only when SCAN_REJECTION_APPLY is set" {
  EXTRA_ENV="SCAN_REJECTION_APPLY=1" run_weekly_ops
  [ "$status" -eq 0 ]
  grep -q '^python scripts/scan_rejection_backlog.py --apply --yes$' "$STUB_CALLS"
  output_has "--- rejection backlog (apply) ---"
}

@test "weekly_ops keeps going when one report fails" {
  EXTRA_ENV="STUB_FAIL_ON=audit_label_drift" run_weekly_ops
  [ "$status" -eq 0 ]
  grep -q '^python scripts/quiet_jobs_report.py$' "$STUB_CALLS"
  output_has "Weekly ops complete."
}

@test "weekly_ops exits 1 without running anything when job-tracker has no venv" {
  rm -rf "$JOBTRACKER_REPO/.venv"
  run_weekly_ops
  [ "$status" -eq 1 ]
  output_has "ERROR: no venv at $JOBTRACKER_REPO/.venv"
  output_has "fix: cd \"$WORKSPACE/recruiting-automation\" && ./scripts/deploy.sh"
  [ ! -s "$STUB_CALLS" ]
}

@test "weekly_ops runs from the job-tracker folder" {
  stub python 'pwd -P >> "'"$TEST_DIR"'/cwd.log"; exit 0'
  run_weekly_ops
  [ "$status" -eq 0 ]
  [ "$(sort -u "$TEST_DIR/cwd.log")" = "$(cd "$JOBTRACKER_REPO" && pwd -P)" ]
}

# --- scripts/deploy.sh ---

deploy_stubs() {
  stub git
  stub pip
  stub python3
  stub python3.12
  # deploy.sh ends with ./status.sh from the sandbox's recruiting-automation.
  stub status.sh 'echo "fake status ran in $(pwd -P)"; exit 0' "$BASE"
}

@test "deploy pulls the three repos, installs job-tracker, then runs the health check" {
  deploy_stubs
  run_deploy
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_CALLS")" = "git -C $WORKSPACE/comms-migration pull --ff-only origin main
git -C $WORKSPACE/job-tracker pull --ff-only origin main
git -C $WORKSPACE/recruiting-automation pull --ff-only origin main
pip install -q -U pip
pip install -q -e .[dev]
status.sh " ]
  output_has "fake status ran in $(cd "$BASE" && pwd -P)"
  output_has "Run: cd $BASE && ./monday.sh"
  output_has "Deploy complete."
}

@test "deploy creates the job-tracker venv with python3.12 when there is none" {
  deploy_stubs
  rm -rf "$JOBTRACKER_REPO/.venv"
  stub python3.12 'mkdir -p .venv/bin && : > .venv/bin/activate'
  run_deploy
  [ "$status" -eq 0 ]
  grep -q '^python3.12 -m venv .venv$' "$STUB_CALLS"
  refute_grep '^python3 ' "$STUB_CALLS"
  [ -f "$JOBTRACKER_REPO/.venv/bin/activate" ]
  grep -q '^pip install -q -e .\[dev\]$' "$STUB_CALLS"
}

@test "deploy falls back to python3 for the venv when python3.12 fails" {
  deploy_stubs
  rm -rf "$JOBTRACKER_REPO/.venv"
  stub python3.12 'exit 127'
  stub python3 'mkdir -p .venv/bin && : > .venv/bin/activate'
  run_deploy
  [ "$status" -eq 0 ]
  grep -q '^python3 -m venv .venv$' "$STUB_CALLS"
  [ -f "$JOBTRACKER_REPO/.venv/bin/activate" ]
}

@test "deploy leaves an existing venv alone" {
  deploy_stubs
  run_deploy
  [ "$status" -eq 0 ]
  refute_grep ' -m venv ' "$STUB_CALLS"
}
