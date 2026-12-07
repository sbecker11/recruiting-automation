#!/usr/bin/env bats
#
# The coverage tooling itself: scripts/coverage.sh, the workspace report
# scripts/report-coverage-all.sh, and scripts/coverage-lib/ (the two
# tracers and the line counter).
#
# coverage.sh is run with a fake `bats` first on PATH, so it never starts a
# second real suite; the fake prints a canned TAP result and can write a
# canned trace. report-coverage-all.sh is pointed at three fake project
# folders, so it never runs the sibling repos' real test suites.

setup() {
  load helpers/stubs
  TEST_DIR="$(mktemp -d)"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  LIB="$REPO_ROOT/scripts/coverage-lib"
  make_stub_bin
  # FAKE_TAP: what the fake bats prints. FAKE_RC: its exit code.
  # FAKE_HITS: "<script>:<line>" entries (paths relative to the repo root)
  # it appends to the trace coverage.sh asked for.
  stub bats '
{
  echo "trace=$RA_COV_TRACE"
  echo "root=$RA_COV_ROOT"
  echo "zdotdir=$ZDOTDIR"
  echo "zshenv=$(cat "$ZDOTDIR/.zshenv")"
  echo "bash_env=$BASH_ENV"
} > "'"$TEST_DIR"'/bats.env"
for hit in ${FAKE_HITS:-}; do
  case "$hit" in
    ./*) echo "$hit" >> "$RA_COV_TRACE" ;;
    *) echo "$RA_COV_ROOT/$hit" >> "$RA_COV_TRACE" ;;
  esac
done
printf "%b" "${FAKE_TAP:-1..2\nok 1 first\nok 2 second\n}"
exit "${FAKE_RC:-0}"'
}

teardown() {
  rm -rf "$TEST_DIR"
}

run_coverage() {
  run env PATH="$STUB_BIN:$PATH" "$@" "$REPO_ROOT/scripts/coverage.sh"
  PLAIN="$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')"
}

plain_has() {
  case "$PLAIN" in
    *"$1"*) return 0 ;;
  esac
  echo "output lacks '$1':" >&2
  echo "$PLAIN" >&2
  return 1
}

# all_lines SCRIPT — every executable line of SCRIPT as "<script>:<line>"
# entries, the way the tracer would report a complete run of it.
all_lines() {
  : > "$TEST_DIR/empty.trace"
  (cd "$REPO_ROOT" && awk -f "$LIB/line_coverage.awk" "$TEST_DIR/empty.trace" "$1") \
    | awk -F'\t' '{ n = split($4, line, ","); for (i = 1; i <= n; i++) printf "%s:%s ", $1, line[i] }'
}

# The tests below use stop.sh as their sample: 8 executable lines, the last
# of them line 16. Adjust the 8/8, 7/8 and 16 here if stop.sh changes.
script_count() {
  (cd "$REPO_ROOT" && find . -name '*.sh' -not -path './tests/*' -not -path './.git/*' \
    -not -path './logs/*' -not -path './state/*' | wc -l | tr -d ' ')
}

# --- scripts/coverage.sh ---

@test "coverage.sh runs bats on tests/ with both tracers switched on" {
  run_coverage RECRUITING_AUTOMATION_COVERAGE_MIN=0
  [ "$status" -eq 0 ]
  grep -q '^bats tests/$' "$STUB_CALLS"
  grep -q "^root=$REPO_ROOT\$" "$TEST_DIR/bats.env"
  grep -q "^zshenv=source '$LIB/trace.zsh'\$" "$TEST_DIR/bats.env"
  grep -q "^bash_env=$LIB/trace.bash\$" "$TEST_DIR/bats.env"
  grep -q '^trace=/' "$TEST_DIR/bats.env"
}

@test "coverage.sh removes its trace folder when it is done" {
  run_coverage RECRUITING_AUTOMATION_COVERAGE_MIN=0
  [ "$status" -eq 0 ]
  local trace
  trace="$(sed -n 's/^trace=//p' "$TEST_DIR/bats.env")"
  [ -n "$trace" ]
  [ ! -e "$trace" ]
  [ ! -e "$(dirname "$trace")" ]
}

@test "coverage.sh prints a percentage for every script outside tests/" {
  run_coverage RECRUITING_AUTOMATION_COVERAGE_MIN=0 FAKE_HITS="$(all_lines stop.sh)"
  [ "$status" -eq 0 ]
  local script
  for script in ensure_running.sh install.sh install_comms_fast.sh lib/cycle_safety.sh \
      monday.sh run_comms_fast.sh run_cycle.sh scripts/coverage.sh scripts/deploy.sh \
      scripts/report-coverage-all.sh scripts/weekly_ops.sh status.sh stop.sh stop_comms_fast.sh; do
    echo "$PLAIN" | grep -Eq "^  +[0-9]+\.[0-9]%  +[0-9]+/[0-9]+ +$script( |\$)"
  done
  [ "$(echo "$PLAIN" | grep -Ec '^  +[0-9]+\.[0-9]%  +[0-9]+/[0-9]+ ')" -eq "$(script_count)" ]
  echo "$PLAIN" | grep -Eq '^  100\.0%  +8/8 +stop\.sh$'
  echo "$PLAIN" | grep -Eq '^  0\.0%  +0/[0-9]+ +run_cycle\.sh$'
  refute_grep 'tests/' <(echo "$PLAIN" | grep '%  ')
  plain_has "Tests:             2 passed / 0 failed / 2 planned"
  plain_has "Branch coverage:   N/A"
  plain_has "Below 0% minimum:  0 of $(script_count) scripts"
  echo "$PLAIN" | grep -Eq "^  Line coverage:     [0-9]+\.[0-9]%  \(8/[0-9]+ lines, $(script_count) scripts\)\$"
}

@test "coverage.sh fails when a script is below 85%, and names the lines not run" {
  run_coverage FAKE_HITS="$(all_lines stop.sh)"
  [ "$status" -eq 1 ]
  plain_has "run_cycle.sh  <-- below 85%"
  echo "$PLAIN" | grep -A1 'run_cycle.sh  <-- below 85%' | grep -Eq '^ +not run: [0-9]+(,[0-9]+)+$'
  local below="$(( $(script_count) - 1 ))"
  plain_has "Below 85% minimum:  $below of $(script_count) scripts"
  plain_has "error: $below script(s) below the 85% line-coverage minimum."
  # stop.sh is fully run: no flag, no list.
  echo "$PLAIN" | grep -Eq '^  100\.0%  +8/8 +stop\.sh$'
}

@test "coverage.sh counts a script as below the minimum at 7 of 8 lines with a 90% minimum" {
  run_coverage RECRUITING_AUTOMATION_COVERAGE_MIN=90 FAKE_HITS="$(all_lines stop.sh | sed 's/ stop.sh:16 $//')"
  [ "$status" -eq 1 ]
  echo "$PLAIN" | grep -Eq '^  87\.5%  +7/8 +stop\.sh  <-- below 90%$'
  echo "$PLAIN" | grep -Eq '^ +not run: 16$'
}

@test "coverage.sh --missing lists lines not run even for scripts above the minimum" {
  run env PATH="$STUB_BIN:$PATH" RECRUITING_AUTOMATION_COVERAGE_MIN=0 \
    FAKE_HITS="$(all_lines stop.sh | sed 's/ stop.sh:16 $//')" "$REPO_ROOT/scripts/coverage.sh" --missing
  [ "$status" -eq 0 ]
  PLAIN="$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')"
  echo "$PLAIN" | grep -Eq '^  87\.5%  +7/8 +stop\.sh$'
  echo "$PLAIN" | grep -Eq '^ +not run: 16$'
}

@test "coverage.sh without --missing lists nothing for scripts above the minimum" {
  run_coverage RECRUITING_AUTOMATION_COVERAGE_MIN=0 FAKE_HITS="$(all_lines stop.sh | sed 's/ stop.sh:16 $//')"
  [ "$status" -eq 0 ]
  case "$PLAIN" in *"not run:"*) false ;; esac
}

@test "coverage.sh counts trace entries written as ./relative paths" {
  run_coverage RECRUITING_AUTOMATION_COVERAGE_MIN=0 FAKE_HITS="./stop.sh:14 ./stop.sh:15"
  [ "$status" -eq 0 ]
  echo "$PLAIN" | grep -Eq '^  25\.0%  +2/8 +stop\.sh$'
}

@test "coverage.sh colors by band: green from 90%, yellow from 70%, red below" {
  run_coverage RECRUITING_AUTOMATION_COVERAGE_MIN=0 FAKE_HITS="$(all_lines stop.sh | sed 's/ stop.sh:16 $//') $(all_lines install.sh)"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -q $'\033\\[32m100.0%\033\\[0m .* install.sh$'
  printf '%s\n' "$output" | grep -q $'\033\\[33m87.5%\033\\[0m .* stop.sh$'
  printf '%s\n' "$output" | grep -q $'\033\\[31m0.0%\033\\[0m .* run_cycle.sh$'
}

@test "coverage.sh exits with bats' code when a test fails, whatever the coverage" {
  run_coverage RECRUITING_AUTOMATION_COVERAGE_MIN=0 FAKE_RC=1 \
    FAKE_TAP='1..3\nok 1 a\nnot ok 2 b\nok 3 c\n'
  [ "$status" -eq 1 ]
  plain_has "not ok 2 b"
  plain_has "Tests:             2 passed / 1 failed / 3 planned"
  case "$PLAIN" in *"below the 0% line-coverage minimum"*) false ;; esac
}

@test "coverage.sh rejects an unknown argument with a usage line and exit 2" {
  run env PATH="$STUB_BIN:$PATH" "$REPO_ROOT/scripts/coverage.sh" --bogus
  [ "$status" -eq 2 ]
  output_has "usage: $REPO_ROOT/scripts/coverage.sh [--missing]"
  [ ! -s "$STUB_CALLS" ]
}

@test "coverage.sh exits 1 with an install hint when bats is not on PATH" {
  run env PATH="/usr/bin:/bin" "$REPO_ROOT/scripts/coverage.sh"
  [ "$status" -eq 1 ]
  output_has "error: bats not found. Install with: brew install bats-core"
}

# --- scripts/report-coverage-all.sh ---

# fake_project NAME SUMMARY_TEXT [EXIT_CODE] — a project folder whose
# scripts/coverage.sh prints SUMMARY_TEXT.
fake_project() {
  local dir="$TEST_DIR/workspace/$1"
  mkdir -p "$dir/scripts"
  {
    printf '#!/bin/sh\n'
    printf 'echo "%s ran" >> "%s"\n' "$1" "$STUB_CALLS"
    printf 'cat <<"OUT"\n%s\nOUT\n' "$2"
    printf 'exit %s\n' "${3:-0}"
  } > "$dir/scripts/coverage.sh"
  chmod +x "$dir/scripts/coverage.sh"
}

three_passing_projects() {
  fake_project job-tracker "120 passed in 3.21s
--- job-tracker summary ---
  Line coverage:     $(printf '\033[32m95.5%%\033[0m')  (955/1000 statements)
  Branch coverage:   $(printf '\033[33m72.0%%\033[0m')  (72/100 branches)"
  fake_project comms-migration "30 passed, 2 skipped in 1.00s
--- comms-migration summary ---
  Line coverage:     61.5%  (615/1000 statements)
  Branch coverage:   N/A"
  fake_project recruiting-automation "--- recruiting-automation summary ---
  Tests:             136 passed / 0 failed / 136 planned
  Line coverage:     91.0%  (575/632 lines, 14 scripts)
  Branch coverage:   N/A"
}

run_report() {
  run env \
    RECRUITING_AUTOMATION_WORKSPACE_ROOT="$TEST_DIR/workspace" \
    RECRUITING_AUTOMATION_BASE="$TEST_DIR/workspace/recruiting-automation" \
    "$REPO_ROOT/scripts/report-coverage-all.sh"
  PLAIN="$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')"
}

@test "report-coverage-all runs each project once, in order, and prints their output" {
  three_passing_projects
  run_report
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_CALLS")" = "job-tracker ran
comms-migration ran
recruiting-automation ran" ]
  plain_has " Workspace: $TEST_DIR/workspace"
  plain_has "--- comms-migration summary ---"
  plain_has "RESULT: all project suites passed."
}

@test "report-coverage-all puts tests, line and branch coverage in one row per project" {
  three_passing_projects
  run_report
  [ "$status" -eq 0 ]
  echo "$PLAIN" | grep -Eq '^job-tracker +120 passed in 3\.21s +95\.5%  \(955/1000 statements\) +72\.0%  \(72/100 branches\) +ok$'
  echo "$PLAIN" | grep -Eq '^comms-migration +30 passed, 2 skipped in 1\.00s +61\.5%  \(615/1000 statements\) +N/A +ok$'
  echo "$PLAIN" | grep -Eq '^recruiting-automation +136 passed / 0 failed / 136 planned +91\.0%  \(575/632 lines, 14 scripts\) +N/A +ok$'
}

@test "report-coverage-all colors the rollup percentages by band and leaves N/A plain" {
  three_passing_projects
  run_report
  [ "$status" -eq 0 ]
  local rollup
  rollup="$(printf '%s\n' "$output" | sed -n '/Group rollup/,$p')"
  printf '%s\n' "$rollup" | grep -q $'^job-tracker .*\033\\[32m95.5%\033\\[0m  (955/1000 statements) .*\033\\[33m72.0%\033\\[0m'
  printf '%s\n' "$rollup" | grep -q $'^comms-migration .*\033\\[31m61.5%\033\\[0m'
  printf '%s\n' "$rollup" | grep -q $'^recruiting-automation .*\033\\[32m91.0%\033\\[0m .* N/A '
}

@test "report-coverage-all marks a failing project, still runs the rest, and exits 1" {
  three_passing_projects
  fake_project comms-migration "3 passed, 1 failed in 1.00s
  Line coverage:     50.0%  (1/2 statements)" 3
  run_report
  [ "$status" -eq 1 ]
  echo "$PLAIN" | grep -Eq '^comms-migration .* FAILED \(exit 3\)$'
  echo "$PLAIN" | grep -Eq '^recruiting-automation .* ok$'
  grep -q '^recruiting-automation ran$' "$STUB_CALLS"
  plain_has "RESULT: 1 project suite(s) failed."
  case "$PLAIN" in *"all project suites passed"*) false ;; esac
}

@test "report-coverage-all reports a project with no coverage script as MISSING and exits 1" {
  three_passing_projects
  rm "$TEST_DIR/workspace/job-tracker/scripts/coverage.sh"
  run_report
  [ "$status" -eq 1 ]
  plain_has "!!! job-tracker: missing executable $TEST_DIR/workspace/job-tracker/scripts/coverage.sh"
  echo "$PLAIN" | grep -Eq '^job-tracker +MISSING +n/a +n/a +script missing$'
  plain_has "RESULT: 1 project suite(s) failed."
}

@test "report-coverage-all shows n/a and 'see output' when a project prints no summary" {
  three_passing_projects
  fake_project job-tracker "nothing recognisable"
  run_report
  [ "$status" -eq 0 ]
  echo "$PLAIN" | grep -Eq '^job-tracker +see output +n/a +n/a +ok$'
}

@test "report-coverage-all leaves a coverage cell without a number as it is" {
  three_passing_projects
  fake_project job-tracker "5 passed in 0.10s
  Line coverage:     unknown
  Branch coverage:   "
  run_report
  [ "$status" -eq 0 ]
  echo "$PLAIN" | grep -Eq '^job-tracker +5 passed in 0\.10s +unknown +n/a +ok$'
}

@test "report-coverage-all does not pad a cell that is wider than its column" {
  three_passing_projects
  fake_project job-tracker "5 passed in 0.10s
  Line coverage:     95.0%  (a very long explanation that is wider than forty characters)
  Branch coverage:   N/A"
  run_report
  [ "$status" -eq 0 ]
  echo "$PLAIN" | grep -Eq '^job-tracker +5 passed in 0\.10s +95\.0%  \(a very long explanation that is wider than forty characters\)  N/A +ok$'
}

@test "report-coverage-all takes each project folder from its own override" {
  three_passing_projects
  mv "$TEST_DIR/workspace" "$TEST_DIR/elsewhere"
  run env \
    RECRUITING_AUTOMATION_JOBTRACKER_REPO="$TEST_DIR/elsewhere/job-tracker" \
    RECRUITING_AUTOMATION_COMMS_REPO="$TEST_DIR/elsewhere/comms-migration" \
    RECRUITING_AUTOMATION_BASE="$TEST_DIR/elsewhere/recruiting-automation" \
    "$REPO_ROOT/scripts/report-coverage-all.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_CALLS")" = "job-tracker ran
comms-migration ran
recruiting-automation ran" ]
  # With no workspace override the header names the folder above this repo.
  output_has " Workspace: $(cd "$REPO_ROOT/.." && pwd)"
}

@test "report-coverage-all says how recruiting-automation's coverage is measured" {
  three_passing_projects
  run_report
  [ "$status" -eq 0 ]
  plain_has "recruiting-automation is bats/shell — line coverage from its own DEBUG-trap tracer"
  plain_has "Colors: green ≥90% · yellow ≥70% · red <70%"
}

# --- scripts/coverage-lib/line_coverage.awk ---

# count_lines TRACE_ENTRIES… — runs the counter on $TEST_DIR/sample.sh.
count_lines() {
  printf '%s\n' "$@" > "$TEST_DIR/trace"
  run bash -c "cd '$TEST_DIR' && awk -f '$LIB/line_coverage.awk' trace sample.sh"
}

@test "line counter: comments, blanks, keywords, brackets and function headers are not lines" {
  cat > "$TEST_DIR/sample.sh" <<'SH'
#!/bin/zsh
# a comment

greet() {
  echo "hi"   # trailing comment, it's fine
}
if true; then
  greet
else
  echo "never"
fi
for x in 1 2; do
  echo "$x"
done
{
  echo grouped
} >> /dev/null 2>&1
SH
  count_lines sample.sh:5 sample.sh:7 sample.sh:8
  [ "$status" -eq 0 ]
  [ "$output" = "sample.sh	3	7	10,12,13,16" ]
}

@test "line counter: a multi-line command counts once and is run if any of its lines was traced" {
  cat > "$TEST_DIR/sample.sh" <<'SH'
run_step "a step" \
  zsh -c "echo one" \
  --flag
python3 -c '
import sys
print("it is quoted")
'
echo "two
lines"
echo last
SH
  count_lines sample.sh:2 sample.sh:9
  [ "$status" -eq 0 ]
  [ "$output" = "sample.sh	2	4	4,10" ]
}

@test "line counter: a here-document belongs to the command that opens it" {
  cat > "$TEST_DIR/sample.sh" <<'SH'
cat > out.txt <<PLIST
<key>Label</key>
fi
echo "not a command"
PLIST
value=$(
  cd /tmp && python3 - <<'PY' 2>/dev/null || true
print("it's python")
PY
)
cat <<-TABBED
	body
	TABBED
echo after
SH
  count_lines sample.sh:1 sample.sh:7 sample.sh:14
  [ "$status" -eq 0 ]
  [ "$output" = "sample.sh	3	5	6,11" ]
}

@test "line counter: case patterns are not lines, their commands are" {
  cat > "$TEST_DIR/sample.sh" <<'SH'
case "$1" in
  a)
    echo A
    ;;
  b|c) echo BC ;;
  *)
    echo other
    ;;
esac
SH
  count_lines sample.sh:1 sample.sh:7
  [ "$status" -eq 0 ]
  [ "$output" = "sample.sh	2	4	3,5" ]
}

@test "line counter: quotes inside \$( ) inside a string do not confuse it" {
  cat > "$TEST_DIR/sample.sh" <<'SH'
outcome="STOPPED: $(grep "STOPPING" "$f" | sed 's/.*: //')"
recent=("${(@f)$(ls -t "$BASE/logs"/run-*.log 2>/dev/null | head -5)}")
RESET=$'\033[0m'
echo "remaining: $(( (r % 3600) / 60 ))m" # isn't a problem
echo last
SH
  count_lines sample.sh:5
  [ "$status" -eq 0 ]
  [ "$output" = "sample.sh	1	5	1,2,3,4" ]
}

@test "line counter: an empty trace gives 0 for every script, in the order given" {
  echo "echo one" > "$TEST_DIR/sample.sh"
  printf 'echo a\necho b\n' > "$TEST_DIR/other.sh"
  : > "$TEST_DIR/trace"
  run bash -c "cd '$TEST_DIR' && awk -f '$LIB/line_coverage.awk' trace sample.sh other.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "sample.sh	0	1	1
other.sh	0	2	1,2" ]
}

@test "line counter: trace entries for other files or non-lines are ignored" {
  printf '# comment\necho one\n' > "$TEST_DIR/sample.sh"
  count_lines elsewhere.sh:2 sample.sh:1 sample.sh:99 "not a trace line"
  [ "$status" -eq 0 ]
  [ "$output" = "sample.sh	0	1	2" ]
}

@test "line counter: exits 3 when a script ends inside a quote" {
  printf 'echo "never closed\necho more\n' > "$TEST_DIR/sample.sh"
  count_lines sample.sh:1
  [ "$status" -eq 3 ]
  output_has "sample.sh ends inside a quote or here-document"
}

@test "line counter: reads every script in this repo without ending inside a quote" {
  : > "$TEST_DIR/trace"
  run bash -c "cd '$REPO_ROOT' && awk -f '$LIB/line_coverage.awk' '$TEST_DIR/trace' *.sh lib/*.sh scripts/*.sh"
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | wc -l | tr -d ' ')" -eq "$(script_count)" ]
}

# --- scripts/coverage-lib/trace.zsh and trace.bash ---

zsh_traced() {
  mkdir -p "$TEST_DIR/zdotdir"
  echo "source '$LIB/trace.zsh'" > "$TEST_DIR/zdotdir/.zshenv"
  run env HOME="$TEST_DIR" ZDOTDIR="$TEST_DIR/zdotdir" RA_COV_ORIG_ZDOTDIR="" "$@"
}

@test "zsh tracer: logs file:line for top-level, function, subshell and sourced lines" {
  cat > "$TEST_DIR/lib.sh" <<'SH'
helper() {
  echo "from lib"
}
SH
  cat > "$TEST_DIR/main.sh" <<SH
#!/bin/zsh
source "$TEST_DIR/lib.sh"
x="\$(echo sub)"
( echo paren )
helper
if false; then
  echo never
fi
SH
  chmod +x "$TEST_DIR/main.sh"
  zsh_traced RA_COV_TRACE="$TEST_DIR/out.trace" "$TEST_DIR/main.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "paren
from lib" ]
  grep -q "^$TEST_DIR/main.sh:2\$" "$TEST_DIR/out.trace"
  grep -q "^$TEST_DIR/main.sh:3\$" "$TEST_DIR/out.trace"
  grep -q "^$TEST_DIR/main.sh:4\$" "$TEST_DIR/out.trace"
  grep -q "^$TEST_DIR/lib.sh:2\$" "$TEST_DIR/out.trace"
  refute_grep "main.sh:7\$" "$TEST_DIR/out.trace"
}

@test "zsh tracer: keeps \$? intact for the traced script" {
  cat > "$TEST_DIR/main.sh" <<'SH'
#!/bin/zsh
{
  false
} 2>/dev/null
rc=$?
echo "rc=$rc"
if false; then :; else rc2=$?; fi
echo "rc2=$rc2"
SH
  chmod +x "$TEST_DIR/main.sh"
  zsh_traced RA_COV_TRACE="$TEST_DIR/out.trace" "$TEST_DIR/main.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "rc=1
rc2=1" ]
}

@test "zsh tracer: a script that re-exports RA_COV_TRACE keeps writing to the first trace" {
  cat > "$TEST_DIR/main.sh" <<SH
#!/bin/zsh
export RA_COV_TRACE="$TEST_DIR/second.trace"
echo after
SH
  chmod +x "$TEST_DIR/main.sh"
  zsh_traced RA_COV_TRACE="$TEST_DIR/first.trace" "$TEST_DIR/main.sh"
  [ "$status" -eq 0 ]
  grep -q "main.sh:3\$" "$TEST_DIR/first.trace"
  [ ! -e "$TEST_DIR/second.trace" ]
}

@test "zsh tracer: does nothing without RA_COV_TRACE, and reads the user's own .zshenv with it" {
  printf '#!/bin/zsh\necho "marker=${FROM_USER_ZSHENV:-unset}"\n' > "$TEST_DIR/main.sh"
  chmod +x "$TEST_DIR/main.sh"
  echo 'export FROM_USER_ZSHENV=yes' > "$TEST_DIR/.zshenv"
  zsh_traced RA_COV_TRACE="" "$TEST_DIR/main.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "marker=unset" ]
  zsh_traced RA_COV_TRACE="$TEST_DIR/out.trace" "$TEST_DIR/main.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "marker=yes" ]
  grep -q "main.sh:2\$" "$TEST_DIR/out.trace"
}

bash_traced() {
  run env BASH_ENV="$LIB/trace.bash" RA_COV_TRACE="$TEST_DIR/out.trace" RA_COV_ROOT="$TEST_DIR/root" "$@"
}

@test "bash tracer: logs file:line for a script under the root, including functions and \$( )" {
  mkdir -p "$TEST_DIR/root/scripts"
  cat > "$TEST_DIR/root/scripts/main.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
f() {
  echo "in f"
}
x="$(f)"
echo "$x"
if false; then
  echo never
fi
SH
  chmod +x "$TEST_DIR/root/scripts/main.sh"
  bash_traced "$TEST_DIR/root/scripts/main.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "in f" ]
  local line
  for line in 2 4 6 7 8; do
    grep -q "^$TEST_DIR/root/scripts/main.sh:$line\$" "$TEST_DIR/out.trace"
  done
  refute_grep "main.sh:9\$" "$TEST_DIR/out.trace"
}

@test "bash tracer: leaves scripts under tests/ and outside the root alone" {
  mkdir -p "$TEST_DIR/root/tests" "$TEST_DIR/outside"
  printf '#!/usr/bin/env bash\necho ran; trap -p DEBUG\n' > "$TEST_DIR/root/tests/t.sh"
  cp "$TEST_DIR/root/tests/t.sh" "$TEST_DIR/outside/o.sh"
  chmod +x "$TEST_DIR/root/tests/t.sh" "$TEST_DIR/outside/o.sh"
  bash_traced "$TEST_DIR/root/tests/t.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "ran" ]
  bash_traced "$TEST_DIR/outside/o.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "ran" ]
  [ ! -e "$TEST_DIR/out.trace" ]
}
