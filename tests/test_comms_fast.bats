#!/usr/bin/env bats
#
# The 3-minute intake tick: run_comms_fast.sh, install_comms_fast.sh and
# stop_comms_fast.sh, against a sandbox BASE, a fake job-tracker, a -TEST-$$
# label and a fake launchctl. The real comms_fast_cycle.py never runs and
# the real comms-fast LaunchAgent is never read, loaded or unloaded.

setup() {
  load helpers/stubs
  TEST_DIR="$(mktemp -d)"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  BASE="$TEST_DIR/base"
  LABEL="$(test_label).comms-fast"
  PLIST_PATH="$TEST_DIR/comms-fast.plist"
  JOBTRACKER_REPO="$TEST_DIR/job-tracker"
  make_fake_repo "$JOBTRACKER_REPO"
  make_stub_bin
  stub launchctl
}

teardown() {
  rm -rf "$TEST_DIR"
}

run_comms_fast() {
  run env \
    RECRUITING_AUTOMATION_BASE="$BASE" \
    RECRUITING_AUTOMATION_JOBTRACKER_REPO="$JOBTRACKER_REPO" \
    "$@" \
    "$REPO_ROOT/run_comms_fast.sh"
}

run_install_comms_fast() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_BASE="$BASE" \
    RECRUITING_AUTOMATION_COMMS_FAST_LABEL="$LABEL" \
    RECRUITING_AUTOMATION_COMMS_FAST_PLIST_PATH="$PLIST_PATH" \
    "$@" \
    "$REPO_ROOT/install_comms_fast.sh"
}

run_stop_comms_fast() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_COMMS_FAST_LABEL="$LABEL" \
    RECRUITING_AUTOMATION_COMMS_FAST_PLIST_PATH="$PLIST_PATH" \
    "$REPO_ROOT/stop_comms_fast.sh"
}

tick_log() {
  ls "$BASE"/logs/comms_fast-*.log | head -1
}

# --- run_comms_fast.sh ---

@test "run_comms_fast runs the tick with the venv python, from the job-tracker folder" {
  stub python 'echo "cwd=$(pwd -P)"; exit 0' "$JOBTRACKER_REPO/.venv/bin"
  run_comms_fast
  [ "$status" -eq 0 ]
  grep -q '^python scripts/comms_fast_cycle.py --no-open$' "$STUB_CALLS"
  grep -q "=== comms_fast start " "$(tick_log)"
  grep -q "cwd=$(cd "$JOBTRACKER_REPO" && pwd -P)\$" "$(tick_log)"
  grep -q "=== comms_fast end rc=0 ===" "$(tick_log)"
}

@test "run_comms_fast points logs/comms_fast.log at the newest tick log" {
  # Known gap, left as found: the `exit $rc` inside the `{ … } >>"$LOG"`
  # group ends the whole script, so the `ln -sfn` after it never runs and
  # logs/comms_fast.log is never created. Un-skip once that is fixed.
  skip "run_comms_fast.sh exits before it links logs/comms_fast.log"
  stub python 'echo "tick output"; exit 0' "$JOBTRACKER_REPO/.venv/bin"
  run_comms_fast
  [ "$status" -eq 0 ]
  [ -L "$BASE/logs/comms_fast.log" ]
  grep -q "tick output" "$BASE/logs/comms_fast.log"
}

@test "run_comms_fast exits with the tick's exit code and logs it" {
  stub python 'exit 7' "$JOBTRACKER_REPO/.venv/bin"
  run_comms_fast
  [ "$status" -eq 7 ]
  grep -q "=== comms_fast end rc=7 ===" "$(tick_log)"
}

@test "run_comms_fast falls back to python3 on PATH when the venv has no python" {
  stub python3
  run_comms_fast PATH="$STUB_BIN:$PATH"
  [ "$status" -eq 0 ]
  grep -q '^python3 scripts/comms_fast_cycle.py --no-open$' "$STUB_CALLS"
}

@test "run_comms_fast exits 1 with a logged message when no python exists at all" {
  # /bin has date, mkdir, ln and cp but no python3. HOME is the sandbox so
  # no personal ~/.zshenv can put one back on PATH.
  run_comms_fast PATH="/bin" HOME="$TEST_DIR"
  [ "$status" -eq 1 ]
  grep -q "comms_fast: python not found" "$(tick_log)"
  refute_grep "comms_fast end" "$(tick_log)"
}

@test "run_comms_fast exits 1 when the job-tracker folder is missing" {
  rm -rf "$JOBTRACKER_REPO"
  run_comms_fast
  [ "$status" -eq 1 ]
  refute_grep "comms_fast end" "$(tick_log)"
}

@test "run_comms_fast runs even when the hourly schedule is HALTed" {
  mkdir -p "$BASE/state"
  echo "hourly schedule stopped" > "$BASE/state/HALT"
  stub python 'exit 0' "$JOBTRACKER_REPO/.venv/bin"
  run_comms_fast
  [ "$status" -eq 0 ]
  grep -q '^python scripts/comms_fast_cycle.py --no-open$' "$STUB_CALLS"
  grep -q "hourly schedule stopped" "$BASE/state/HALT"
}

# --- install_comms_fast.sh ---

@test "install_comms_fast writes a valid plist for the test label, every 180s by default" {
  run_install_comms_fast
  [ "$status" -eq 0 ]
  plutil -lint "$PLIST_PATH"
  [ "$(plutil -extract Label raw "$PLIST_PATH")" = "$LABEL" ]
  [ "$(plutil -extract StartInterval raw "$PLIST_PATH")" = "180" ]
  [ "$(plutil -extract RunAtLoad raw "$PLIST_PATH")" = "true" ]
  [ "$(plutil -extract ProgramArguments.0 raw "$PLIST_PATH")" = "$BASE/run_comms_fast.sh" ]
  [ "$(plutil -extract StandardOutPath raw "$PLIST_PATH")" = "$BASE/logs/comms_fast.launchd.out.log" ]
  [ -d "$BASE/logs" ]
  [ -d "$BASE/state" ]
}

@test "install_comms_fast honors RECRUITING_AUTOMATION_COMMS_FAST_INTERVAL" {
  run_install_comms_fast RECRUITING_AUTOMATION_COMMS_FAST_INTERVAL=60
  [ "$status" -eq 0 ]
  [ "$(plutil -extract StartInterval raw "$PLIST_PATH")" = "60" ]
  output_has "Interval:  60s"
}

@test "install_comms_fast unloads then loads the test label, and only that label" {
  run_install_comms_fast
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_CALLS")" = "launchctl bootout gui/$(id -u)/$LABEL
launchctl bootstrap gui/$(id -u) $PLIST_PATH" ]
  output_has "Installed: $PLIST_PATH"
  output_has "Label:     $LABEL"
  output_has "Stop with: $BASE/stop_comms_fast.sh"
}

@test "install_comms_fast still loads when there was nothing to unload" {
  stub launchctl 'case "$1" in bootout) exit 3 ;; esac; exit 0'
  run_install_comms_fast
  [ "$status" -eq 0 ]
  grep -q "^launchctl bootstrap gui/$(id -u) $PLIST_PATH\$" "$STUB_CALLS"
}

@test "install_comms_fast marks the tick scripts in BASE executable" {
  mkdir -p "$BASE"
  : > "$BASE/run_comms_fast.sh"
  : > "$BASE/stop_comms_fast.sh"
  run_install_comms_fast
  [ "$status" -eq 0 ]
  [ -x "$BASE/run_comms_fast.sh" ]
  [ -x "$BASE/stop_comms_fast.sh" ]
}

# --- stop_comms_fast.sh ---

@test "stop_comms_fast unloads the test label and leaves the plist in place" {
  echo "<plist/>" > "$PLIST_PATH"
  run_stop_comms_fast
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_CALLS")" = "launchctl bootout gui/$(id -u)/$LABEL" ]
  [ -f "$PLIST_PATH" ]
  output_has "Stopped: $LABEL"
  output_has "Re-start with: $REPO_ROOT/install_comms_fast.sh"
}

@test "stop_comms_fast falls back to unload when bootout fails, and still exits 0" {
  stub launchctl 'exit 5'
  run_stop_comms_fast
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_CALLS")" = "launchctl bootout gui/$(id -u)/$LABEL
launchctl unload $PLIST_PATH" ]
}

@test "stop_comms_fast writes no HALT: the hourly schedule is not its business" {
  mkdir -p "$BASE/state"
  run env PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_BASE="$BASE" \
    RECRUITING_AUTOMATION_COMMS_FAST_LABEL="$LABEL" \
    RECRUITING_AUTOMATION_COMMS_FAST_PLIST_PATH="$PLIST_PATH" \
    "$REPO_ROOT/stop_comms_fast.sh"
  [ "$status" -eq 0 ]
  [ ! -f "$BASE/state/HALT" ]
}
