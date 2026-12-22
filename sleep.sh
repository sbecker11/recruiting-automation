#!/bin/zsh
# Stop the pipeline before putting this Mac to sleep.
#
# A cycle that is cut off by sleep fails its step and halts the schedule
# (2026-12-21: the mail connection dropped during a 4-minute sleep). So: wait
# for any cycle in progress to finish, then stop the hourly schedule
# (stop.sh) and the 3-minute intake tick (stop_comms_fast.sh).
#
#   ./sleep.sh           # wait for running cycles, stop both schedules
#   ./sleep.sh --now     # same, then put the Mac to sleep
#   ./sleep.sh --force   # stop at once, even if a cycle is running
#
# If a cycle is still running after the wait limit (15 minutes), nothing is
# stopped and the script exits 1. Start everything again with ./wake.sh.
#
# RECRUITING_AUTOMATION_* env vars are test-only overrides (see tests/).
set -uo pipefail

SLEEP_NOW=0
FORCE=0
for arg in "$@"; do
  case "$arg" in
    --now) SLEEP_NOW=1 ;;
    --force) FORCE=1 ;;
    *) echo "usage: $0 [--now] [--force]" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="${RECRUITING_AUTOMATION_SCRIPT_DIR:-${0:A:h}}"
PLIST_LABEL="${RECRUITING_AUTOMATION_PLIST_LABEL:-com.sbecker11.recruiting-automation}"
FAST_LABEL="${RECRUITING_AUTOMATION_COMMS_FAST_LABEL:-$PLIST_LABEL.comms-fast}"
WAIT_SECS="${RECRUITING_AUTOMATION_SLEEP_WAIT_SECS:-900}"
POLL_SECS="${RECRUITING_AUTOMATION_SLEEP_POLL_SECS:-5}"
SLEEP_CMD="${RECRUITING_AUTOMATION_SLEEP_CMD:-pmset sleepnow}"

# True while launchd reports the agent's program as running (a cycle or tick
# in progress). A loaded agent waiting for its next interval is not running.
is_running() {
  launchctl print "gui/$(id -u)/$1" 2>/dev/null | grep -q 'state = running'
}

# wait_idle LABEL NAME — returns 1 if still running after WAIT_SECS.
wait_idle() {
  local label="$1" name="$2" waited=0
  while is_running "$label"; do
    if (( waited >= WAIT_SECS )); then
      echo "$name is still running after ${WAIT_SECS}s. Nothing more was stopped." >&2
      echo "Try again later, or stop it now with: $0 --force" >&2
      return 1
    fi
    (( waited == 0 )) && echo "Waiting for $name to finish…"
    sleep "$POLL_SECS"
    waited=$(( waited + POLL_SECS ))
  done
  return 0
}

if (( ! FORCE )); then
  wait_idle "$PLIST_LABEL" "the hourly cycle" || exit 1
fi
"$SCRIPT_DIR/stop.sh"

if (( ! FORCE )); then
  wait_idle "$FAST_LABEL" "the 3-minute intake tick" || exit 1
fi
"$SCRIPT_DIR/stop_comms_fast.sh"

echo "Pipeline stopped. Start it again with: $SCRIPT_DIR/wake.sh"

if (( SLEEP_NOW )); then
  echo "Putting the Mac to sleep."
  ${=SLEEP_CMD}
fi
