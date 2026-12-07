# Line tracer for bash scripts, used only by scripts/coverage.sh.
#
# coverage.sh exports BASH_ENV pointing here, so every non-interactive bash
# reads this file first. It installs a DEBUG trap that appends
# "<file>:<line>" to $RA_COV_TRACE before each command runs. Nothing happens
# unless RA_COV_TRACE and RA_COV_ROOT are set. Works on the bash 3.2 that
# macOS ships.
#
# Only scripts of this repo outside tests/ are traced: bats itself is bash
# and must keep its own DEBUG trap. bash 3.2 does not know the script's
# name yet while it reads BASH_ENV ($0 is still "bash"), so the decision is
# made the first time the trap fires. For anything else the trap removes
# itself — from the trap string, because bash puts back a DEBUG trap that a
# function changed once that function returns.
#
# The destination is copied into a private variable on purpose: see
# trace.zsh.

if [[ -n "${RA_COV_TRACE:-}" && -n "${RA_COV_ROOT:-}" ]]; then
  __ra_cov_out="$RA_COV_TRACE"
  __ra_cov_root="$RA_COV_ROOT"
  __ra_cov_state=""
  __ra_cov_debug() {
    if [[ -z "$__ra_cov_state" ]]; then
      __ra_cov_state=off
      case "$0" in
        "$__ra_cov_root"/tests/*) ;;
        "$__ra_cov_root"/*)
          __ra_cov_state=on
          set -o functrace
          ;;
      esac
    fi
    [[ "$__ra_cov_state" == on ]] || return 1
    { echo "$1:$2" >> "$__ra_cov_out"; } 2>/dev/null || true
  }
  trap '__ra_cov_debug "${BASH_SOURCE[0]}" "$LINENO" || trap - DEBUG' DEBUG
fi
