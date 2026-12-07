#!/usr/bin/env bats
#
# Paths the older test files leave out, all with fake launchctl/osascript
# first on PATH (no dummy LaunchAgent is bootstrapped, no desktop
# notification is posted):
#   - ensure_running.sh: the "quiet schedule" notification
#   - lib/cycle_safety.sh: the same notification, shutdown_trap called
#     directly, unload_self's fallback
#   - install.sh: WINDOW_HOURS=0 (no expiry window)

setup() {
  load helpers/stubs
  TEST_DIR="$(mktemp -d)"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  BASE="$TEST_DIR/base"
  mkdir -p "$BASE/state" "$BASE/logs"
  PLIST_LABEL="$(test_label)"
  PLIST_PATH="$TEST_DIR/test.plist"
  make_stub_bin
  stub launchctl
  stub osascript
  stub install.sh
  NOW="$(date +%s)"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# ensure_running.sh with launchctl reporting the label as loaded (the fake
# exits 0 for `print`), and a fake install script.
run_ensure_running() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_BASE="$BASE" \
    RECRUITING_AUTOMATION_PLIST_LABEL="$PLIST_LABEL" \
    RECRUITING_AUTOMATION_INSTALL_SCRIPT="$STUB_BIN/install.sh" \
    "$@" \
    "$REPO_ROOT/ensure_running.sh"
}

# `zsh -c` with lib/cycle_safety.sh sourced, the way run_cycle.sh sets it up.
run_with_safety_lib() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    LOG="$BASE/logs/cycle.log" HALT_FILE="$BASE/state/HALT" \
    EXPIRY_FILE="$BASE/state/expiry_epoch" STATE_DIR="$BASE/state" \
    PLIST_LABEL="$PLIST_LABEL" PLIST_PATH="$PLIST_PATH" \
    STEP_STALL_KILL_SECS=5 TIMEOUT_BIN="$(command -v timeout || command -v gtimeout)" \
    zsh -c "source '$REPO_ROOT/lib/cycle_safety.sh'; $1"
}

run_install() {
  run env \
    PATH="$STUB_BIN:$PATH" \
    RECRUITING_AUTOMATION_BASE="$BASE" \
    RECRUITING_AUTOMATION_PLIST_LABEL="$PLIST_LABEL" \
    RECRUITING_AUTOMATION_PLIST_PATH="$PLIST_PATH" \
    "$REPO_ROOT/install.sh" "$@"
}

# --- ensure_running.sh: loaded and healthy, but quiet ---

@test "ensure_running notifies once when the last good cycle is older than the limit" {
  echo "$(( NOW - 10 * 3600 ))" > "$BASE/state/last_ok_cycle"
  run_ensure_running
  [ "$status" -eq 0 ]
  grep -q "login check: STALE — no successful cycle in 10h." "$BASE/logs/login-check.log"
  grep -q "already loaded and healthy, nothing to do" "$BASE/logs/login-check.log"
  [ "$(cat "$BASE/state/stale_notified_at")" = "$(cat "$BASE/state/last_ok_cycle")" ]
  [ "$(grep -c '^osascript ' "$STUB_CALLS")" -eq 1 ]
  grep -q '^osascript .*No successful cycle in 10h' "$STUB_CALLS"
  # Quiet is not broken: no restart.
  refute_grep '^install.sh' "$STUB_CALLS"
}

@test "ensure_running does not notify twice for the same quiet gap" {
  echo "$(( NOW - 10 * 3600 ))" > "$BASE/state/last_ok_cycle"
  cp "$BASE/state/last_ok_cycle" "$BASE/state/stale_notified_at"
  run_ensure_running
  [ "$status" -eq 0 ]
  refute_grep "STALE" "$BASE/logs/login-check.log"
  refute_grep '^osascript ' "$STUB_CALLS"
}

@test "ensure_running notifies again when the quiet gap is a newer one" {
  echo "$(( NOW - 10 * 3600 ))" > "$BASE/state/last_ok_cycle"
  echo "$(( NOW - 90 * 3600 ))" > "$BASE/state/stale_notified_at"
  run_ensure_running
  [ "$status" -eq 0 ]
  grep -q "STALE" "$BASE/logs/login-check.log"
  [ "$(cat "$BASE/state/stale_notified_at")" = "$(cat "$BASE/state/last_ok_cycle")" ]
}

@test "ensure_running stays silent when the last good cycle is recent" {
  echo "$(( NOW - 3600 ))" > "$BASE/state/last_ok_cycle"
  run_ensure_running
  [ "$status" -eq 0 ]
  refute_grep "STALE" "$BASE/logs/login-check.log"
  [ ! -f "$BASE/state/stale_notified_at" ]
  refute_grep '^osascript ' "$STUB_CALLS"
}

@test "ensure_running honors RECRUITING_AUTOMATION_STALE_CYCLE_HOURS" {
  echo "$(( NOW - 2 * 3600 ))" > "$BASE/state/last_ok_cycle"
  run_ensure_running RECRUITING_AUTOMATION_STALE_CYCLE_HOURS=1
  [ "$status" -eq 0 ]
  grep -q "STALE — no successful cycle in 2h" "$BASE/logs/login-check.log"
}

@test "ensure_running ignores a last_ok_cycle that is not a number" {
  echo "garbage" > "$BASE/state/last_ok_cycle"
  run_ensure_running
  [ "$status" -eq 0 ]
  refute_grep "STALE" "$BASE/logs/login-check.log"
  grep -q "already loaded and healthy" "$BASE/logs/login-check.log"
}

@test "ensure_running asks launchctl about the test label only, and restarts when it is not loaded" {
  stub launchctl 'exit 113'
  run_ensure_running
  [ "$status" -eq 0 ]
  [ "$(grep '^launchctl ' "$STUB_CALLS")" = "launchctl print gui/$(id -u)/$PLIST_LABEL" ]
  grep -q '^install.sh' "$STUB_CALLS"
  grep -q "not loaded — restarting" "$BASE/logs/login-check.log"
  grep -q "restart complete" "$BASE/logs/login-check.log"
}

@test "ensure_running restarts for an expired window, naming when it expired" {
  echo "$(( NOW - 3600 ))" > "$BASE/state/expiry_epoch"
  run_ensure_running
  [ "$status" -eq 0 ]
  grep -q "48-hour window expired (.*) — restarting" "$BASE/logs/login-check.log"
  grep -q '^install.sh' "$STUB_CALLS"
}

# --- lib/cycle_safety.sh ---

@test "preflight_check does not notify twice for the same quiet gap" {
  echo "$(( NOW - 10 * 3600 ))" > "$BASE/state/last_ok_cycle"
  cp "$BASE/state/last_ok_cycle" "$BASE/state/stale_notified_at"
  run_with_safety_lib "preflight_check; echo REACHED"
  [ "$status" -eq 0 ]
  output_has "REACHED"
  refute_grep "STALE" "$BASE/logs/cycle.log"
  refute_grep '^osascript ' "$STUB_CALLS"
}

@test "preflight_check notifies for a quiet gap it has not reported yet" {
  echo "$(( NOW - 10 * 3600 ))" > "$BASE/state/last_ok_cycle"
  echo "1" > "$BASE/state/stale_notified_at"
  run_with_safety_lib "preflight_check; echo REACHED"
  [ "$status" -eq 0 ]
  grep -q "STALE: no successful cycle in 10h" "$BASE/logs/cycle.log"
  [ "$(cat "$BASE/state/stale_notified_at")" = "$(cat "$BASE/state/last_ok_cycle")" ]
  grep -q '^osascript .*Recruiting automation: schedule quiet' "$STUB_CALLS"
}

@test "preflight_check ignores a recent or unreadable last_ok_cycle" {
  echo "$(( NOW - 60 ))" > "$BASE/state/last_ok_cycle"
  run_with_safety_lib "preflight_check; echo REACHED"
  [ "$status" -eq 0 ]
  output_has "REACHED"
  echo "garbage" > "$BASE/state/last_ok_cycle"
  run_with_safety_lib "preflight_check; echo REACHED"
  [ "$status" -eq 0 ]
  output_has "REACHED"
  refute_grep "STALE" "$BASE/logs/cycle.log"
}

@test "shutdown_trap logs the SIGTERM line, exits 0, and neither HALTs nor unloads" {
  run_with_safety_lib "shutdown_trap; echo UNREACHABLE"
  [ "$status" -eq 0 ]
  grep -q "Received SIGTERM (likely system shutdown/logout) — exiting cleanly, no HALT written." "$BASE/logs/cycle.log"
  case "$output" in *UNREACHABLE*) false ;; esac
  [ ! -f "$BASE/state/HALT" ]
  refute_grep '^launchctl ' "$STUB_CALLS"
  refute_grep '^osascript ' "$STUB_CALLS"
}

@test "unload_self falls back to unloading the plist path when bootout fails" {
  stub launchctl 'exit 5'
  run_with_safety_lib "unload_self; echo AFTER=\$?"
  [ "$status" -eq 0 ]
  output_has "AFTER=0"
  [ "$(cat "$STUB_CALLS")" = "launchctl bootout gui/$(id -u)/$PLIST_LABEL
launchctl unload $PLIST_PATH" ]
}

@test "stop_schedule logs the reason, unloads the test label, notifies, and exits 1" {
  run_with_safety_lib "stop_schedule 'a test reason'; echo UNREACHABLE"
  [ "$status" -eq 1 ]
  grep -q "STOPPING SCHEDULE: a test reason" "$BASE/logs/cycle.log"
  grep -q "^launchctl bootout gui/$(id -u)/$PLIST_LABEL\$" "$STUB_CALLS"
  grep -q '^osascript .*a test reason' "$STUB_CALLS"
  # stop_schedule alone writes no HALT; only a failed step does.
  [ ! -f "$BASE/state/HALT" ]
}

# --- install.sh: WINDOW_HOURS=0 ---

@test "install.sh 0 records no expiry and removes one left by an earlier window" {
  echo "$(( NOW + 3600 ))" > "$BASE/state/expiry_epoch"
  run_install 0
  [ "$status" -eq 0 ]
  [ ! -f "$BASE/state/expiry_epoch" ]
  [ "$(cat "$BASE/state/window_hours")" = "0" ]
  output_has "Window: none (source: CLI arg) — runs indefinitely, no forced check-in."
  grep -q 'window=0h source="CLI arg" expiry="none (runs indefinitely — no forced check-in)"' "$BASE/logs/install.log"
}

@test "install.sh takes WINDOW_HOURS=0 from .env" {
  echo "WINDOW_HOURS=0" > "$BASE/.env"
  run_install
  [ "$status" -eq 0 ]
  [ ! -f "$BASE/state/expiry_epoch" ]
  output_has "Window: none (source: .env ($BASE/.env))"
}

@test "install.sh clears HALT and the stale marker, then unloads and loads the test label only" {
  echo "old failure" > "$BASE/state/HALT"
  echo "1" > "$BASE/state/stale_notified_at"
  run_install 0
  [ "$status" -eq 0 ]
  [ ! -f "$BASE/state/HALT" ]
  [ ! -f "$BASE/state/stale_notified_at" ]
  [ "$(cat "$STUB_CALLS")" = "launchctl bootout gui/$(id -u)/$PLIST_LABEL
launchctl bootstrap gui/$(id -u) $PLIST_PATH" ]
  [ "$(plutil -extract Label raw "$PLIST_PATH")" = "$PLIST_LABEL" ]
}
