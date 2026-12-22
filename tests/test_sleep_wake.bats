#!/usr/bin/env bats
#
# sleep.sh and wake.sh against a sandbox: a fake launchctl, a -TEST-$$ label,
# and a fake script folder holding stand-ins for stop.sh, stop_comms_fast.sh,
# install.sh and install_comms_fast.sh. The real schedule is never read,
# stopped or started, and the Mac is never put to sleep (the sleep command
# is a fake too).

setup() {
  load helpers/stubs
  TEST_DIR="$(mktemp -d)"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  BASE="$TEST_DIR/base"
  mkdir -p "$BASE/state"
  LABEL="$(test_label)"
  FAKE_SCRIPTS="$TEST_DIR/scripts"
  make_stub_bin
  # `launchctl print` reports "running" while $TEST_DIR/running holds a
  # positive count, and counts it down by one per call.
  stub launchctl '
    n=$(cat "'"$TEST_DIR"'/running" 2>/dev/null || echo 0)
    if [ "$1" = print ] && [ "$n" -gt 0 ]; then
      echo $((n - 1)) > "'"$TEST_DIR"'/running"
      echo "	state = running"
    else
      echo "	state = not running"
    fi'
  stub fake-sleep
  stub stop.sh 'exit 0' "$FAKE_SCRIPTS"
  stub stop_comms_fast.sh 'exit 0' "$FAKE_SCRIPTS"
  stub install.sh 'exit 0' "$FAKE_SCRIPTS"
  stub install_comms_fast.sh 'exit 0' "$FAKE_SCRIPTS"
}

teardown() {
  rm -rf "$TEST_DIR"
}

run_sleep() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_SCRIPT_DIR="$FAKE_SCRIPTS" \
    RECRUITING_AUTOMATION_PLIST_LABEL="$LABEL" \
    RECRUITING_AUTOMATION_SLEEP_POLL_SECS=0 \
    RECRUITING_AUTOMATION_SLEEP_CMD="fake-sleep now" \
    "$REPO_ROOT/sleep.sh" "$@"
}

run_wake() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_SCRIPT_DIR="$FAKE_SCRIPTS" \
    RECRUITING_AUTOMATION_BASE="$BASE" \
    "$REPO_ROOT/wake.sh" "$@"
}

# --- sleep.sh ---

@test "sleep.sh stops both schedules when nothing is running, and does not sleep the Mac" {
  run_sleep
  [ "$status" -eq 0 ]
  grep -q '^stop.sh' "$STUB_CALLS"
  grep -q '^stop_comms_fast.sh' "$STUB_CALLS"
  refute_grep '^fake-sleep' "$STUB_CALLS"
  output_has "Pipeline stopped"
  output_lacks "Waiting for"
}

@test "sleep.sh checks the test labels, never the real ones" {
  run_sleep
  grep -q "^launchctl print gui/$(id -u)/$LABEL\$" "$STUB_CALLS"
  grep -q "^launchctl print gui/$(id -u)/$LABEL.comms-fast\$" "$STUB_CALLS"
}

@test "sleep.sh waits for a running cycle to finish before stopping" {
  echo 2 > "$TEST_DIR/running"
  run_sleep
  [ "$status" -eq 0 ]
  output_has "Waiting for the hourly cycle to finish"
  # stop.sh comes only after the third print (two "running", one idle).
  [ "$(grep -n '^stop.sh' "$STUB_CALLS" | cut -d: -f1)" -eq 4 ]
}

@test "sleep.sh gives up, stopping nothing, when a cycle outlasts the wait limit" {
  echo 1000 > "$TEST_DIR/running"
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_SCRIPT_DIR="$FAKE_SCRIPTS" \
    RECRUITING_AUTOMATION_PLIST_LABEL="$LABEL" \
    RECRUITING_AUTOMATION_SLEEP_POLL_SECS=1 \
    RECRUITING_AUTOMATION_SLEEP_WAIT_SECS=1 \
    RECRUITING_AUTOMATION_SLEEP_CMD="fake-sleep now" \
    "$REPO_ROOT/sleep.sh" --now
  [ "$status" -eq 1 ]
  output_has "still running after 1s"
  refute_grep '^stop' "$STUB_CALLS"
  refute_grep '^fake-sleep' "$STUB_CALLS"
}

@test "sleep.sh --force stops at once without checking for a running cycle" {
  echo 1000 > "$TEST_DIR/running"
  run_sleep --force
  [ "$status" -eq 0 ]
  grep -q '^stop.sh' "$STUB_CALLS"
  grep -q '^stop_comms_fast.sh' "$STUB_CALLS"
  refute_grep '^launchctl print' "$STUB_CALLS"
}

@test "sleep.sh --now puts the Mac to sleep after stopping" {
  run_sleep --now
  [ "$status" -eq 0 ]
  [ "$(tail -1 "$STUB_CALLS")" = "fake-sleep now" ]
}

@test "sleep.sh rejects an unknown option" {
  run_sleep --bogus
  [ "$status" -eq 2 ]
  output_has "usage:"
  refute_grep '^stop' "$STUB_CALLS"
}

# --- wake.sh ---

@test "wake.sh restarts both schedules" {
  run_wake
  [ "$status" -eq 0 ]
  grep -q '^install.sh' "$STUB_CALLS"
  grep -q '^install_comms_fast.sh' "$STUB_CALLS"
  output_has "Pipeline started"
}

@test "wake.sh reports a failed install and still restarts the intake tick" {
  stub install.sh 'exit 1' "$FAKE_SCRIPTS"
  run_wake
  [ "$status" -eq 1 ]
  output_has "install.sh failed"
  grep -q '^install_comms_fast.sh' "$STUB_CALLS"
  output_lacks "Pipeline started"
}

@test "wake.sh reports a failed intake-tick install" {
  stub install_comms_fast.sh 'exit 1' "$FAKE_SCRIPTS"
  run_wake
  [ "$status" -eq 1 ]
  output_has "install_comms_fast.sh failed"
}

@test "wake.sh reports a HALT that is still there after the restart" {
  echo "still broken" > "$BASE/state/HALT"
  run_wake
  [ "$status" -eq 1 ]
  output_has "HALTED: still broken"
}

@test "wake.sh rejects arguments" {
  run_wake --now
  [ "$status" -eq 2 ]
  refute_grep '^install' "$STUB_CALLS"
}
