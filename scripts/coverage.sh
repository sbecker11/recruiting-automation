#!/usr/bin/env bash
# Run the recruiting-automation bats suite and report line coverage for
# every shell script in this repo (*.sh outside tests/).
#
# Usage: ./scripts/coverage.sh [--missing]
#   --missing   also list the line numbers the suite never ran, per script
#
# Exits non-zero when a test fails or when any script is below the minimum
# (85% of its executable lines; RECRUITING_AUTOMATION_COVERAGE_MIN overrides).
#
# How it measures, with nothing to install (no kcov): the suite runs with a
# DEBUG trap loaded into every zsh (through a throwaway ZDOTDIR) and every
# bash script of this repo (through BASH_ENV). The trap appends
# "<file>:<line>" to a trace file before each command; see
# scripts/coverage-lib/trace.zsh and trace.bash. Afterwards
# scripts/coverage-lib/line_coverage.awk counts, per script, how many of its
# executable lines appear in that trace — its header says what counts as an
# executable line. Branch coverage is not measured.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
LIB="$ROOT/scripts/coverage-lib"
MIN_PCT="${RECRUITING_AUTOMATION_COVERAGE_MIN:-85}"

show_missing=0
if [[ "${1:-}" == "--missing" ]]; then
  show_missing=1
elif [[ -n "${1:-}" ]]; then
  echo "usage: $0 [--missing]" >&2
  exit 2
fi

if ! command -v bats >/dev/null 2>&1; then
  echo "error: bats not found. Install with: brew install bats-core" >&2
  exit 1
fi

# ANSI — green ≥90 · yellow ≥70 · red <70 (same bands as the sibling repos)
RESET=$'\033[0m'
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
RED=$'\033[31m'

# "NN.N%" for hit/total, colored by band. Arithmetic in tenths of a percent.
tenths_of() {
  if (( $2 == 0 )); then
    echo 1000
  else
    echo $(( ($1 * 2000 + $2) / ($2 * 2) ))
  fi
}

color_pct() {
  local tenths="$1" code
  if (( tenths >= 900 )); then
    code="$GREEN"
  elif (( tenths >= 700 )); then
    code="$YELLOW"
  else
    code="$RED"
  fi
  printf '%s%d.%d%%%s' "$code" $(( tenths / 10 )) $(( tenths % 10 )) "$RESET"
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
TRACE="$WORK/trace"
: > "$TRACE"
mkdir -p "$WORK/zdotdir"
echo "source '$LIB/trace.zsh'" > "$WORK/zdotdir/.zshenv"

echo "=== recruiting-automation tests (bats) ==="
echo "Coverage tooling: built-in line tracer (zsh/bash DEBUG trap; no kcov) — minimum ${MIN_PCT}% per script"
echo

# bats prints a TAP plan "1..N" and one ok/not ok line per test.
set +e
output="$(
  RA_COV_TRACE="$TRACE" RA_COV_ROOT="$ROOT" \
  RA_COV_ORIG_ZDOTDIR="${ZDOTDIR:-$HOME}" ZDOTDIR="$WORK/zdotdir" \
  BASH_ENV="$LIB/trace.bash" \
  bats tests/ 2>&1
)"
bats_rc=$?
set -e
printf '%s\n' "$output"

planned="$(printf '%s\n' "$output" | awk '/^1\.\./ { sub(/^1\.\./,""); print; exit }')"
failed="$(printf '%s\n' "$output" | grep -c '^not ok ' || true)"
passed="$(printf '%s\n' "$output" | grep -c '^ok ' || true)"
planned="${planned:-0}"

# Every *.sh outside tests/, as paths relative to the repo root.
scripts=()
while IFS= read -r f; do
  scripts+=("$f")
done < <(find . -name '*.sh' -not -path './tests/*' -not -path './.git/*' -not -path './logs/*' -not -path './state/*' | sed 's|^\./||' | sort)

# Trace paths are absolute (or ./relative when a test ran a script that way);
# spell them like the list above. Scripts that resolve their own location
# report the physical path, so strip that spelling of the root as well.
PHYS_ROOT="$(pwd -P)"
awk -v root="$ROOT/" -v phys="$PHYS_ROOT/" '
  {
    if (index($0, root) == 1) $0 = substr($0, length(root) + 1)
    else if (index($0, phys) == 1) $0 = substr($0, length(phys) + 1)
    sub(/^\.\//, "")
    print
  }
' "$TRACE" | sort -u > "$WORK/trace.rel"

set +e
awk -f "$LIB/line_coverage.awk" "$WORK/trace.rel" "${scripts[@]}" > "$WORK/rows"
awk_rc=$?
set -e

echo
echo "--- line coverage per script (lines the suite ran / executable lines) ---"
below=0
sum_hit=0
sum_total=0
lowest_tenths=1000
lowest_name=""
while IFS=$'\t' read -r name hit total missing; do
  tenths="$(tenths_of "$hit" "$total")"
  sum_hit=$(( sum_hit + hit ))
  sum_total=$(( sum_total + total ))
  if (( tenths < lowest_tenths )); then
    lowest_tenths="$tenths"
    lowest_name="$name"
  fi
  mark=""
  if (( tenths < MIN_PCT * 10 )); then
    below=$(( below + 1 ))
    mark="  <-- below ${MIN_PCT}%"
  fi
  printf '  %s  %4d/%-4d  %s%s\n' "$(color_pct "$tenths")" "$hit" "$total" "$name" "$mark"
  if [[ -n "$missing" ]] && { (( show_missing )) || [[ -n "$mark" ]]; }; then
    printf '          not run: %s\n' "$missing"
  fi
done < "$WORK/rows"

total_tenths="$(tenths_of "$sum_hit" "$sum_total")"

echo
echo "--- recruiting-automation summary ---"
echo "  Tests:             ${passed} passed / ${failed} failed / ${planned} planned"
echo "  Line coverage:     $(color_pct "$total_tenths")  (${sum_hit}/${sum_total} lines, ${#scripts[@]} scripts)"
echo "  Branch coverage:   N/A"
echo "  Lowest script:     $(color_pct "$lowest_tenths")  ${lowest_name}"
echo "  Below ${MIN_PCT}% minimum:  ${below} of ${#scripts[@]} scripts"
echo "  Colors: green ≥90% · yellow ≥70% · red <70% (N/A when unmeasured)"

if (( bats_rc != 0 )); then
  exit "$bats_rc"
fi
if (( awk_rc != 0 )); then
  echo "error: could not read one of the scripts reliably (see above)." >&2
  exit "$awk_rc"
fi
if (( below > 0 )); then
  echo "error: ${below} script(s) below the ${MIN_PCT}% line-coverage minimum." >&2
  exit 1
fi
exit 0
