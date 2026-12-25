#!/bin/zsh
#
# Shared safety-net logic for run_cycle.sh, factored out into its own
# sourceable file (2026-07-13) specifically so tests/*.bats can exercise it
# directly against a throwaway sandbox — fake BASE dir, fake PLIST_LABEL,
# fake commands standing in for the real comms-migration/job-tracker steps —
# without ever touching the real production LaunchAgent or making a live
# Gmail/Anthropic call. run_cycle.sh sources this unchanged for production
# use; nothing in here should assume it's only ever used there.
#
# Expects these variables already set by the caller before sourcing:
#   LOG                - path to this cycle's log file (must exist/be creatable)
#   HALT_FILE          - sentinel path
#   EXPIRY_FILE        - 48h-window expiry-epoch path
#   PLIST_LABEL        - launchd label to unload on halt/expiry
#   PLIST_PATH         - path to that label's plist (unload fallback)
#   STEP_STALL_KILL_SECS - hard per-step kill (seconds); hang guard → HALT
#   TIMEOUT_BIN          - absolute path to the `timeout` binary

log() {
  echo "[$(date +"%Y-%m-%d %H:%M:%S %z")] $*" | tee -a "$LOG"
}

notify() {
  osascript -e "display notification \"$2\" with title \"$1\"" >/dev/null 2>&1 || true
}

# Shell equivalent of a Java shutdown hook / C atexit(): SIGTERM is what
# launchd/macOS sends first on a normal shutdown or logout (SIGKILL only
# follows if we don't exit promptly, and can't be trapped at all). Without
# this, a shutdown mid-cycle just truncates the log with no explanation,
# indistinguishable later from a real hang. This is purely for a legible
# log entry — no HALT file, no unload, no notification: a shutdown isn't a
# pipeline failure, so the schedule should come back naturally next login
# (see ensure_running.sh) or next hourly tick if the Mac never went away.
shutdown_trap() {
  log "Received SIGTERM (likely system shutdown/logout) — exiting cleanly, no HALT written."
  exit 0
}

unload_self() {
  launchctl bootout "gui/$(id -u)/$PLIST_LABEL" >>"$LOG" 2>&1 \
    || launchctl unload "$PLIST_PATH" >>"$LOG" 2>&1 \
    || true
}

# A stopped schedule has to be noticed (2026-12-18: a 14:35 halt went unseen
# for 2+ hours — the desktop banner had faded). On top of notify(): an alert
# window that stays until dismissed, and — when state/alert_email holds an
# address (set by `RECRUITING_AUTOMATION_ALERT_EMAIL=… ./install.sh`) — an
# email through Mail.app so it reaches the phone. Both run in the background
# so the cycle still exits promptly; failures never block the halt.
RESTART_HINT="Restart: cd ~/workspace-recruiting-automation/recruiting-automation && ./install.sh"

escalate_alert() {
  # Double quotes would end the AppleScript string literals below: swap them out.
  local title=${1//\"/\'} body=${2//\"/\'}
  osascript -e "display alert \"$title\" message \"$body\n\n$RESTART_HINT\" as critical" >/dev/null 2>&1 &!
  local to=""
  [[ -n "${STATE_DIR:-}" && -f "$STATE_DIR/alert_email" ]] && to="$(head -1 "$STATE_DIR/alert_email" 2>/dev/null)"
  if [[ "$to" == *@* && "$to" != *\"* ]]; then
    osascript \
      -e 'tell application "Mail"' \
      -e "set m to make new outgoing message with properties {subject:\"$title\", content:\"$body\n\n$RESTART_HINT\", visible:false}" \
      -e "tell m to make new to recipient at end of to recipients with properties {address:\"$to\"}" \
      -e 'send m' \
      -e 'end tell' >/dev/null 2>&1 &!
    log "Alert emailed to $to"
  fi
}

stop_schedule() {
  local reason="$1"
  log "STOPPING SCHEDULE: $reason"
  unload_self
  notify "Recruiting automation stopped" "$reason"
  escalate_alert "Recruiting automation stopped" "$reason"
  exit 1
}

# Hours since last successful cycle (state/last_ok_cycle) before we fire a
# one-shot desktop notification. Covers the Jul 31→Aug 1 class of failure:
# SIGTERM/sleep left the LaunchAgent "loaded" with no HALT file, so nothing
# looked broken while LinkedIn InMails piled up unprocessed.
STALE_CYCLE_HOURS="${RECRUITING_AUTOMATION_STALE_CYCLE_HOURS:-6}"

notify_if_stale_cycle() {
  # Caller must set STATE_DIR (run_cycle / ensure_running do). No-op when
  # last_ok_cycle is missing (first install) or still fresh.
  local last_ok_file="${STATE_DIR:-}/last_ok_cycle"
  local notified_file="${STATE_DIR:-}/stale_notified_at"
  [[ -n "${STATE_DIR:-}" && -f "$last_ok_file" ]] || return 0

  local now_epoch last_ok age_secs stale_secs hours
  now_epoch=$(date +%s)
  last_ok=$(cat "$last_ok_file" 2>/dev/null) || return 0
  [[ "$last_ok" == <-> ]] || return 0
  age_secs=$(( now_epoch - last_ok ))
  stale_secs=$(( STALE_CYCLE_HOURS * 3600 ))
  (( age_secs >= stale_secs )) || return 0

  # One notification per stale gap — cleared when a cycle completes OK.
  if [[ -f "$notified_file" ]]; then
    local already
    already=$(cat "$notified_file" 2>/dev/null || echo "")
    [[ "$already" == "$last_ok" ]] && return 0
  fi

  hours=$(( age_secs / 3600 ))
  echo "$last_ok" > "$notified_file"
  log "STALE: no successful cycle in ${hours}h (last_ok_cycle=$(date -r "$last_ok" 2>/dev/null || echo "$last_ok"))."
  notify "Recruiting automation: schedule quiet" \
    "No successful cycle in ${hours}h — LinkedIn/inbox triage may be behind. Check status.sh / pending-actions."
}

# Halt sentinel or expired window -> log + unload + exit 1. Only returns
# (without exiting) when neither condition applies, letting the caller
# proceed into its real cycle.
preflight_check() {
  if [[ -f "$HALT_FILE" ]]; then
    log "HALT sentinel present: $(cat "$HALT_FILE")"
    log "Skipping this tick and unloading the schedule (already halted)."
    unload_self
    exit 1
  fi

  if [[ -f "$EXPIRY_FILE" ]]; then
    local now_epoch expiry_epoch
    now_epoch=$(date +%s)
    expiry_epoch=$(cat "$EXPIRY_FILE")
    if (( now_epoch >= expiry_epoch )); then
      log "48-hour window has expired (expiry was $(date -r "$expiry_epoch" 2>/dev/null || echo "$expiry_epoch"))."
      stop_schedule "48-hour window complete — ready for Monday triage."
    fi
  fi

  notify_if_stale_cycle
}

# Gmail's per-user quota is a rolling 60-second window. A step that used it
# up (it logs "Gmail quota exhausted" and exits 0) left none for the step
# after it: from 2026-12-23 classify exhausted it every hour and triage,
# starting seconds later, processed 0 messages cycle after cycle. So after
# such a step, wait for the window to clear before the next one starts.
GMAIL_QUOTA_COOLDOWN_SECS="${RECRUITING_AUTOMATION_GMAIL_QUOTA_COOLDOWN_SECS:-65}"

gmail_quota_cooldown() {
  local log_bytes_before="$1"
  tail -c "+$(( log_bytes_before + 1 ))" "$LOG" 2>/dev/null | grep -q "Gmail quota exhausted" || return 0
  log "Gmail quota used up in this step — waiting ${GMAIL_QUOTA_COOLDOWN_SECS}s so the next step has quota"
  sleep "$GMAIL_QUOTA_COOLDOWN_SECS"
}

run_step() {
  local desc="$1"; shift
  local log_bytes_before
  local attempt=0
  local max_attempts=2
  local rc=0
  while (( attempt < max_attempts )); do
    attempt=$(( attempt + 1 ))
    if (( attempt > 1 )); then
      log "--- $desc (retry attempt $attempt) ---"
    else
      log "--- $desc ---"
    fi
    # zsh: `if cmd; then ...; fi` then `rc=$?` is 0 — the if-compound succeeded.
    # Capture the timeout/command status in else (see test_cycle_safety.bats
    # "marks a timeout distinctly"). Regression from the 2026-08-24 lock-retry loop.
    log_bytes_before=$(wc -c <"$LOG" 2>/dev/null || echo 0)
    if "$TIMEOUT_BIN" "$STEP_STALL_KILL_SECS" "$@" >>"$LOG" 2>&1; then
      log "OK: $desc"
      gmail_quota_cooldown "$log_bytes_before"
      return 0
    else
      rc=$?
    fi
    if (( rc == 75 && attempt < max_attempts )); then
      log "DB lock busy (exit 75) — retrying $desc once after 60s"
      sleep 60
      continue
    fi
    if (( rc == 124 )); then
      # 2026-07-18: don't over-commit to "OAuth" as the diagnosis — a real
      # timeout that day turned out to be an unusually heavy batch of
      # multi-JD digest emails (many serial LLM calls), not a stuck login;
      # Gmail auth checked out fine seconds later. Both are plausible, so
      # the message names both instead of pointing straight at re-auth —
      # check this cycle's log for `[llm ...]` call lines still in progress
      # near the ${STEP_STALL_KILL_SECS}s mark before assuming it's auth.
      # 2026-07-30: triage steps also take inbox_batch_wall_budget_secs so a
      # healthy heavy batch should exit 0 before this hard kill fires.
      log "TIMED OUT: $desc (>${STEP_STALL_KILL_SECS}s — could be a stuck interactive OAuth login, or just an unusually heavy LLM batch; check the log before assuming re-auth)"
      echo "$desc timed out after ${STEP_STALL_KILL_SECS}s at $(date +"%Y-%m-%d %H:%M:%S %z") — could be a stuck Google login OR just a heavy batch of LLM calls; check $LOG's last few [llm ...] lines before assuming re-auth is needed. Restart: cd recruiting-automation && ./install.sh" > "$HALT_FILE"
      notify "Recruiting automation: step timed out" "$desc — check $LOG. Restart: cd recruiting-automation && ./install.sh"
      stop_schedule "$desc timed out (check log; restart with ./install.sh)"
    fi
    log "FAILED: $desc (exit $rc)"
    echo "$desc failed (exit $rc) at $(date +"%Y-%m-%d %H:%M:%S %z") — see $LOG. Restart: cd recruiting-automation && ./install.sh" > "$HALT_FILE"
    notify "Recruiting automation: step failed" "$desc (exit $rc). Restart: cd recruiting-automation && ./install.sh"
    stop_schedule "$desc failed (exit $rc)"
  done
}
