<!-- Location: recruiting-automation/docs/MULTI_AGENT_PLANNING_NOTES.md — part of the recruiting-automation repo (sbecker11/recruiting-automation) -->
# Notes for planning the multi-agent pipeline

Written 2026-12-28 for the agent that plans the multi-agent version of this
pipeline. Read it together with [`../config/decision-policy.yaml`](../config/decision-policy.yaml),
which says who decides each action. This file collects what that agent should
know first: how the pipeline works today, what went wrong recently, the limits
any design has to respect, and suggestions. Everything marked **Suggestion** is
a proposal, not a decision.

This repo is public. Keep candidate facts, contact data and the names of
companies in the job search out of this file and out of any plan committed
here. They live in `~/CLAUDE.md` and in `job-tracker/var/` (gitignored).

## 1. Read these first

| File | Why |
|---|---|
| `~/CLAUDE.md` | Only source of candidate facts, dealbreakers (§3), house rules (§4), the fit check (§11) and recruiter-reply rules (§12). Agents load it; plans never copy it. |
| `~/.claude/CLAUDE.md` | Model-use rule: Opus by default, Fable only for hard tasks; what counts as heavy work. |
| `config/decision-policy.yaml` | Tiers per action (auto / notify / review / never), checker, Outbox, graduation, open questions. |
| `../job-tracker/docs/REQUIREMENTS.md` | The numbered rules the pipeline follows (ING, MAT, EVAL, LIFE, CARD, DRAFT, ROUTE, LOG...). Code that disagrees with a rule is a bug. Rules marked DECIDE need Shawn. |
| `../job-tracker/AGENTS.md` | Tools, helpers, the `leads.db` locking rule, coverage floors. |
| `../job-tracker/PRIMER.md` | How JDs are resolved and what to do when they can't be. |
| `AGENTS.md` (this repo) | Schedule, HALT, standing authority to restart. |
| `../comms-migration/AGENTS.md` | Routing ownership; real contact data is never committed. |
| `../.claude/rules/` | Dark UI by default; never drive Shawn's browser to test. |

## 2. How it works today

- **Machine:** everything runs on mini1 only. HomeOffice has no pipeline role.
- **Mail in:** two mailboxes. The recruiting Gmail is read through the Gmail
  API (`triage_recruiter_inbox.py`); the Spexture mailbox is read over IMAP
  (`triage_imap_inbox.py`). comms-migration forwards four inboxes into the
  recruiting Gmail, so **the same message often arrives by both paths.**
- **Schedule:** `run_cycle.sh` hourly (live JD resolve, LLM steps, packages)
  and `comms_fast_cycle.py` every 3 minutes (offline triage, communications
  scan, page re-render, Chrome tab reload when alerts exist). launchd agents.
- **Store:** SQLite `job-tracker/var/leads.db` (WAL). Every writer takes the
  advisory lock through `scripts/with_db_lock.py --lock var/comms_fast.lock`;
  scripts must not take it themselves (the fast cycle already holds it for its
  children). Bulk changes are preceded by a backup into `var/backups/`.
- **Page:** Pending Actions (React, `:3174`) over a local API
  (`scripts/find_mail_api.py`, `:3175`, launchd). Stages: Clarify → Send
  résumé → Wait → Decide/apply. Manage lead, Find lead, Find JD email,
  Conversations view.
- **LLM steps:** `llm_apply.evaluate_lead` (the §11 review) and package
  generation via the Anthropic API; `llm_extract` fallback for mail the free
  rules can't parse; `unmatched_llm_promote` for parked messages. A free
  rule-based score gates the paid review (`framework.yaml`
  `thresholds.llm_review_min_pct`).
- **Sending:** nothing is sent without Shawn's click. Email replies are sent
  by the page from the Spexture address after a confirm step (ROUTE-9, since
  2026-12-23; corrected here 2026-12-29). LinkedIn can only be drafted and
  then recorded (LOG-3). Shawn submits applications himself.
- **Fast cycle detail (corrected 2026-12-29):** the 3-minute cycle reads all
  three mailboxes and notifies on mini1's screen; it skips JD resolve, the
  paid review and packages.
- **Tests:** 85% line-coverage floor per file, Python and page code alike.

## 3. What went wrong recently, and what it says about the design

1. **One message, two paths, two outcomes (2026-12-28).** A job-alert digest
   reached both mailboxes. The Gmail path split it correctly into one lead per
   job; the IMAP path didn't recognise it as a digest, parked it as a
   recruiter message, and a paid LLM step turned it into several leads, each
   holding the whole 30-job digest as its JD and scored "pursue" on it. 40
   leads were affected; fixed in job-tracker `5efd9e6`.
   **Suggestion:** one intake decision per message, whichever mailbox it came
   through, made by one intake agent.
2. **Plausible-looking garbage passes silently.** Nothing noticed that dozens
   of leads had 48 KB "JDs" or identical scores. **Suggestion:** a data-health
   check that runs every cycle: JD far longer than normal, the same JD on
   several leads, a pursue verdict next to a paid "review 0%", leads with no
   contact showing "reply" actions, messages attached to a lead whose company
   they don't mention.
3. **The free scorer has known false positives.** A language listed as one of
   six was flagged as a load-bearing dealbreaker; JavaScript was reported as a
   gap although the profile has it. **Suggestion:** the evaluator agent reads
   the dealbreaker hits against the JD text before acting on them, and
   records its corrected read (policy: `correct_scorer_false_positive`).
4. **Generated packages can overclaim.** Three phrases in one generated
   résumé went beyond what the profile supports and were fixed by hand.
   **Suggestion:** the checker compares every claim with `~/CLAUDE.md`
   §6–§9 and blocks unsupported ones.
5. **Status semantics are subtle.** Reopening a lead counts as activity, so a
   reopened lead with no recent mail landed in the archived bucket and needed
   its wait date set by hand. Agents that change status should go through the
   existing CLIs (`set_lead_status`, `decline_lead`, `store.mark_duplicate`),
   which write the timestamped notes the page and history rely on.
6. **Background agents were stopped by the permission layer.** A background
   agent's commit and push were refused by Claude Code's auto-mode check and
   needed Shawn's approval. **Suggestion:** plan the permission model
   explicitly: which commands headless agents may run (`.claude/settings.json`
   allowlists), and that the policy's tiers must agree with them.
7. **Links can carry Shawn's login.** Job-board alert links (ZipRecruiter,
   beBee account links) include his auth tokens; agents must not fetch them or
   send them to outside services.

8. **The hourly Gmail steps were rate-limited for most of December
   (found 2026-12-29, from `logs/run-202612*.log`).** 336 of 415 hourly runs
   printed "Gmail quota exhausted". In 306 of them the first step to fail was
   the comms-migration classifier: every hour it fetched and re-labelled
   every inbox message again (about 120), which used up the Gmail API's
   per-user rate allowance in about 30 seconds. Every later Gmail step in the
   same run then gave up as well; the recruiter-inbox triage, which creates
   leads and runs the full review, was blocked about 280 times. Fixed in
   comms-migration `b18cc31` (2026-12-24, "Classify each inbox message once
   per rules version"): from 2026-12-25 to 2026-12-29, 0 of 53 runs hit the
   limit. Three things follow. The quota is not a reason to leave the Gmail
   API. Reply times measured over December include this fault, so re-measure
   (`job-tracker/scripts/response_times.py`) before judging a change. And the
   log line hides the cause: the same words are printed for a rate limit and
   for a dropped connection, and the error text is not logged.
   **Suggestion:** a check that counts runs cut short per day and reports it,
   so a fault like this is seen in a day, not a month.

## 4. Known open items (not yet fixed)

- Some job-alert messages are still attached to the wrong lead (left over from
  the 2026-12-28 incident; detaching them was not done).
- Leads from job alerts with no contact show a misleading "New message — just
  in" label and an orphan follow-up draft.
- `list_leads.py --show-communications` crashes on a lead whose
  `llm_dealbreaker_notes` is not JSON.
- ~~A Gmail rate limit ends that step for the hour with no short wait and
  retry~~ — built 2026-12-30 (job-tracker REQUIREMENTS SYS-4a): both
  `execute_gmail` wrappers wait 5, 20, then 40 seconds and retry, with at
  most 180 seconds of waiting per process, then defer as before. Tests only;
  no live rate limit has been seen since the 2026-12-24 fix.
- ~~The "Gmail quota exhausted" log line does not say whether it was a rate
  limit or a dropped connection, and does not log the error~~ — fixed
  2026-12-30 with the item above: the line names the fault and ends with the
  error text.
- Live check still owed: new digest mail should arrive as one lead per job.
- ~~REQUIREMENTS CONV-5 undecided~~ — wrong when written: the page has sent email from the Spexture address since 2026-12-23 (ROUTE-9). Shawn confirmed it 2026-12-29.
- The LinkedIn export importer (LOG-6) has not been run on a real export.

## 5. Constraints any design has to respect

- Runs on mini1; cloud agents cannot reach `leads.db`, the IMAP mailbox or the
  launchd helpers, so cloud scheduling is out unless the data moves.
- No LinkedIn automation. No driving Shawn's Chrome or the built-in browser.
- Never put pay figures or work-authorization statements in anything sent or
  generated (`~/CLAUDE.md` §4 rules 11–12).
- `~/CLAUDE.md` is edited only with Shawn; agents propose profile changes.
- Dark UI for any new page (`.claude/rules/ui-dark-default.md`).
- Keep the HALT switch meaningful: one file must stop every agent.
- Spend: observed costs on 2026-12-28 were about $0.12 for one §11 review and
  $0.29 for one résumé + cover letter (about $0.40 a package). The Fable
  weekly limit runs out fastest, so Fable must stay the exception.

## 6. Suggestions for the plan

1. **Shadow mode before autonomy.** Run the agents for a week or two in a mode
   where they decide and draft but do nothing; compare their decisions with
   what Shawn actually did. Grant tiers only where they agree.
2. **Use the history as a test set.** `leads.db` already records months of
   real decisions: closes and their reasons, declines, duplicates, follow-ups
   sent, packages made. Replaying past mail through the new design and scoring
   agreement gives a measurable bar for each policy tier.
3. **Keep the deterministic pipeline.** Most intake and scoring is rule code
   with tests and requirements; agents should call those CLIs, not replace
   them. Put agents where judgment is needed: reading ambiguous mail,
   correcting the scorer, drafting, checking, deciding the next step.
4. **Make the Outbox a table in `leads.db`**, with REQUIREMENTS rules like the
   rest, so the page, an MCP server and the agents share one queue and every
   approval is recorded for graduation.
5. **An MCP server over job-tracker** (find lead, history, status, Outbox
   approve/edit/reject, "what needs me today") lets Shawn work from the Claude
   desktop and phone apps in conversation; the Pending Actions page becomes one
   view among several.
6. **Small team:** coordinator, intake, evaluator, writer, checker (four or
   five). The checker gets the output and the sources, not the writer's
   reasoning.
7. **Idempotent tasks.** Each agent task keyed by message id or lead key, safe
   to re-run after a crash or HALT, writing through the existing lock.
8. **One daily summary** as Shawn's main touch point, with the Outbox count,
   interviews first, what was done automatically, spend, and failures.
9. **Shawn answered the policy's open questions on 2026-12-28**
   (`decisions_2026_12_28` in the policy). They shape the design:
   - Every outgoing message is reviewed; nothing sends after a hold, and
     messages never graduate. The Outbox is the centre of the system.
   - The agent pre-fills application forms (experience, skills, "why this
     job") in its own browser profile and stops before Submit. This is the
     usability metric; it needs a browser-automation worker that never uses
     Shawn's own Chrome or links carrying his login tokens.
   - Google Calendar read/write for interviews is very critical: propose
     times, create and update events, attach a prep brief.
   - The to-do order must be flexible and learn from what Shawn does (the
     maintainability metric), with interviews and offers always first.
   - Aggressive reminders keep Shawn moving: low-priority ones by email to
     his personal address (`.env` REMINDER_EMAIL) from 10:00 to 19:00, and a
     phone call 15 minutes before every scheduled meeting. The call needs a
     telephony service; none is set up.
   - One consolidated Google calendar on that personal account. Shawn's
     "Overlay Calendar" app (a Claude artifact app under
     `~/Applications/Claude Apps/`) is meant to bring Mac Calendar and Google
     Calendar appointments into it. The parts read on 2026-12-28 show it reading
     and editing events through Mac Calendar's accounts. They did not show it
     copying events into one Google calendar. Shawn is not sure how well it
     works, so test it first (copying, staying in step, no duplicates) and
     fix or replace it before the reminders and free/busy depend on it.
     The telephony service for the call is still to be decided.
   - Budgets and schedule stay as they are.
