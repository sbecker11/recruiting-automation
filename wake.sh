#!/bin/zsh
# Start the pipeline again after this Mac wakes (the counterpart of sleep.sh).
#
# Waking does not restart anything by itself: ensure_running.sh runs only at
# login. This restarts the hourly schedule (install.sh, which clears HALT and
# runs a cycle at once) and the 3-minute intake tick (install_comms_fast.sh),
# then prints whether the schedule is halted.
#
#   ./wake.sh
#
# RECRUITING_AUTOMATION_* env vars are test-only overrides (see tests/).
set -uo pipefail

if [[ -n "${1:-}" ]]; then
  echo "usage: $0" >&2
  exit 2
fi

WORKSPACE_ROOT="${RECRUITING_AUTOMATION_WORKSPACE_ROOT:-$HOME/workspace-recruiting-automation}"
BASE="${RECRUITING_AUTOMATION_BASE:-$WORKSPACE_ROOT/recruiting-automation}"
SCRIPT_DIR="${RECRUITING_AUTOMATION_SCRIPT_DIR:-${0:A:h}}"

rc=0
RECRUITING_AUTOMATION_INSTALL_REASON="wake.sh" "$SCRIPT_DIR/install.sh" || {
  echo "install.sh failed: the hourly schedule was not restarted." >&2
  rc=1
}
"$SCRIPT_DIR/install_comms_fast.sh" || {
  echo "install_comms_fast.sh failed: the 3-minute intake tick was not restarted." >&2
  rc=1
}

if [[ -f "$BASE/state/HALT" ]]; then
  echo "HALTED: $(cat "$BASE/state/HALT")"
  rc=1
elif (( rc == 0 )); then
  echo "Pipeline started. Details: $SCRIPT_DIR/status.sh"
fi
exit $rc
