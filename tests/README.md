<!-- Location: recruiting-automation/tests/README.md — part of the recruiting-automation repo (sbecker11/recruiting-automation) -->
# Tests

Uses [bats-core](https://github.com/bats-core/bats-core) (`brew install bats-core`).

```bash
bats tests/                      # everything
bats tests/test_cycle_safety.bats  # one file
```

## Line coverage

```bash
./scripts/coverage.sh            # run the suite, print a percentage per script
./scripts/coverage.sh --missing  # also list the line numbers never run
```

`scripts/coverage.sh` runs this suite and reports, for every `*.sh` outside
`tests/`, how many of its executable lines the suite ran. It exits non-zero
if a test fails or if any script is below 85%
(`RECRUITING_AUTOMATION_COVERAGE_MIN` overrides the minimum). CI
(`.github/workflows/tests.yml`) runs this script rather than plain
`bats tests/`, so the minimum is enforced there. Nothing extra is
installed — no `kcov`:

- The suite runs with a `DEBUG` trap loaded into every zsh (through a
  throwaway `ZDOTDIR`) and into this repo's bash scripts (through
  `BASH_ENV`). Before each command the trap appends `<file>:<line>` to a
  trace file. See `scripts/coverage-lib/trace.zsh` and `trace.bash`.
- `scripts/coverage-lib/line_coverage.awk` then decides which lines of each
  script are executable and counts how many appear in the trace.

What the number means, and what it leaves out:

- An executable line is one that starts a command. Blank lines, comments,
  lines holding only a keyword or bracket (`then`, `else`, `fi`, `done`,
  `}` …), a bare `pattern)` of a `case`, and the `name() {` line of a
  function are not counted.
- A command spread over several lines (backslash continuation, a multi-line
  quoted string such as the embedded Python in `status.sh`, a here-document)
  counts as one line. The Python inside those strings is not measured.
- It is line coverage only. `[[ -f x ]] || return 0` counts as run whether
  or not the `return` happened.
- Commands that run inside a signal handler are not traced (zsh does not
  fire `DEBUG` inside a trap), so a function used as a handler needs a test
  that also calls it directly.
- A test only adds coverage when it runs the script or sources the library
  in a child `zsh`/`bash`, with the environment passed through (`run env
  VAR=… script`, not `env -i`).

## What's covered

| File | Covers |
|---|---|
| `test_cycle_safety.bats` | `lib/cycle_safety.sh`: `run_step` (success/failure/timeout), `preflight_check` (HALT sentinel, expired/unexpired 48h window), the `SIGTERM` shutdown trap |
| `test_ensure_running.bats` | `ensure_running.sh`'s restart-vs-no-op decision (label not loaded, HALT present, expired window even while loaded, or genuinely loaded+unexpired+healthy), and that its restart reason is passed through to `install.sh` via `RECRUITING_AUTOMATION_INSTALL_REASON` |
| `test_install.bats` | `install.sh`: clears HALT, writes a correct `expiry_epoch` (default, from `.env`, and CLI-arg-overrides-`.env`), writes `state/window_hours` and `logs/install.log` with the right source/reason, writes a valid plist, actually bootstraps, is idempotent |
| `test_schedule_rules.bats` | job-tracker `docs/REQUIREMENTS.md` SYS-1/3/4/5: hourly step order, every DB-writing job-tracker step goes through the DB lock, the 1800 s step timeout, the exit-75 lock retry, and that HALT never stops the 3-minute intake tick (the check of job-tracker's `comms_fast_cycle.py` is skipped when job-tracker is not checked out beside this repo, as on CI) |
| `test_status_stop.bats` | `status.sh`/`stop.sh`: basic reporting/sentinel-writing sanity, configured-window display, install-history and recent-cycle-outcome reporting, and that the sibling `CURSOR_API_KEY` check safely no-ops for a nonexistent repo |
| `test_run_cycle.bats` | `run_cycle.sh` end to end with fake sibling repos: every step in order with the right arguments, the DB-lock wrapper, the KPI footer, `last_ok_cycle`, the LinkedIn catch-up marker, HALT on the first failing step, the stall kill, and no steps at all under HALT or an expired window |
| `test_comms_fast.bats` | `run_comms_fast.sh` (venv python, `python3` fallback, no python, exit code passed on, `logs/comms_fast.log` linked to the newest tick log, runs under HALT), `install_comms_fast.sh` (plist contents, interval override, unload-then-load of the test label), `stop_comms_fast.sh` (unload with fallback, plist kept, no HALT written) |
| `test_ops_scripts.bats` | `monday.sh`, `scripts/weekly_ops.sh`, `scripts/deploy.sh`: which sibling commands are asked for and in which order, exit codes passed on, the no-venv errors, `JOBTRACKER_VENV`, `SCAN_REJECTION_APPLY`, venv creation with the `python3` fallback |
| `test_status_details.bats` | The rest of `status.sh`: `--json` (HALT reason, KPI snapshot merged or `kpiError`), the usage error, the no-window display, failed/incomplete cycle outcomes and the no-cycle-logs line, the decision-queue KPI section, the sibling import check |
| `test_schedule_edge_cases.bats` | The "quiet schedule" notification in `ensure_running.sh` and `lib/cycle_safety.sh` (once per gap), `shutdown_trap` called directly, `unload_self`'s fallback, `stop_schedule`, and `install.sh` with `WINDOW_HOURS=0` |
| `test_coverage_tools.bats` | `scripts/coverage.sh` (with a fake `bats`), `scripts/report-coverage-all.sh` (with three fake project folders), the line counter `scripts/coverage-lib/line_coverage.awk` on small sample scripts, and both tracers |

Lines the suite cannot run, as of 2026-12-07 (`./scripts/coverage.sh --missing`):

- `run_cycle.sh` 118–119: the "GNU timeout not found" exit, which needs a
  machine without coreutils at any of the fixed paths.
- `scripts/coverage.sh` 48, 159–160: a script with no executable lines, and
  the line counter failing.

**Deliberately not covered here:** the real `comms-migration`/`job-tracker`
steps `run_cycle.sh` invokes — those have their own test suites in their own
repos. This suite is only about the orchestration/safety-net layer around
them (halt-on-failure, timeouts, the login watchdog, clean shutdown
logging), which is exactly the code that had no test coverage at all before
2026-07-13 and where a couple of real, non-obvious bugs (the `SIGTERM`
trap's deferred-delivery behavior while blocked on a child process,
`ensure_running.sh`'s loaded/healthy decision logic) were originally only
caught by hand.

## How every test avoids touching production

Every script here defaults every path/label it uses (`BASE`, `PLIST_LABEL`,
`PLIST_PATH`, and `ensure_running.sh`'s `INSTALL_SCRIPT`) to the real
production value via a `RECRUITING_AUTOMATION_*` environment variable
override — see the top of each `.sh` file. Every test in this folder sets
those to a throwaway `mktemp -d` sandbox and a `PLIST_LABEL` suffixed with
`-TEST-$$` (guaranteed not to collide with, or ever resolve to,
`com.sbecker11.recruiting-automation`), so:

- Nothing ever writes to the real `state/HALT` or `state/expiry_epoch`.
- Nothing ever bootstraps, bootouts, or reads the real LaunchAgent.
- `run_step`'s test commands are always harmless builtins (`true`/`false`/
  `sleep`), never the real `comms-migration`/`job-tracker` Python
  invocations — no live Gmail reads, no Anthropic API spend, ever, from
  running this suite.

`test_install.bats` and `test_ensure_running.bats` *do* make real
`launchctl bootstrap`/`bootout` calls — but always scoped to their own
`-TEST-$$` label, and every test that creates one cleans it up in its own
body and again in `teardown()` as a backstop.

`test_cycle_safety.bats` and `test_schedule_rules.bats` exercise the paths
that send a desktop notification (a failed or timed-out step, an expired
window, a quiet schedule), so they put a fake `osascript` first on `PATH`
with the `stub` helper below: no test shows a real notification. Their
`launchctl bootout` of the never-loaded `-TEST-$$` label is real and does
nothing.

The test files added on 2026-12-06 go one step further and never reach the
real `launchctl` or a sibling repo at all either. They `load
helpers/stubs` and put fake commands first on `PATH`:

- `stub NAME [BODY]` writes a fake command that appends `NAME args` to
  `$STUB_CALLS` and then runs `BODY` (default `exit 0`). Tests assert on
  that call log — for example that `launchctl bootout` was only ever asked
  about the `-TEST-$$` label.
- `make_fake_repo DIR` creates a sibling repo folder with a `.venv` whose
  `activate` does nothing, so the fake `python`/`python3` is what a step
  runs. The real job-tracker and comms-migration are never called, so
  there is no Gmail read and no LLM spend.
- `scripts/deploy.sh` and `monday.sh` run against a sandbox
  `RECRUITING_AUTOMATION_WORKSPACE_ROOT` with fake `git`, `pip` and
  `python`.
- `scripts/coverage.sh` is tested with a fake `bats`, and
  `scripts/report-coverage-all.sh` with fake project folders, so neither
  starts a second real suite.

## Writing assertions

macOS ships bash 3.2, and under it a failing `[[ … ]]` or `(( … ))` that is
not the last line of a test does not fail the test; neither does a bare
`! command`. Use `[ … ]`, `grep -q`, and the helpers in
`helpers/stubs.bash` (`output_has TEXT`, `output_lacks TEXT`,
`refute_grep PATTERN FILE`) so a wrong result fails wherever it sits in the
test. Every test file here follows this; the five oldest were converted on
2026-12-07, and no assertion began to fail when they were.
