<!-- Location: recruiting-automation/docs/MULTI_AGENT_ARCHITECTURE_PLAN.md — part of the recruiting-automation repo (sbecker11/recruiting-automation) -->
# Multi-agent architecture plan (v2 of the recruiting pipeline)

Written 2026-12-29. Status: **PLAN, not built.** Inputs:
[`../config/decision-policy.yaml`](../config/decision-policy.yaml) (who decides
what) and [`MULTI_AGENT_PLANNING_NOTES.md`](MULTI_AGENT_PLANNING_NOTES.md)
(how it works today, recent failures, constraints).

This repo is public: no candidate facts, contact data or company names here.

## 1. Objective and how it is measured

**Primary objective: interviews, then an offer.** Everything below is judged
by whether it shortens the time between a recruiter writing and a good reply
leaving, and whether a live lead ever sits unattended.

| Goal (Shawn, 2026-12-29) | Measure | Today (measured 2026-12-29) | Target |
|---|---|---|---|
| No opportunity lost to slow replies | Time from a personal recruiter message arriving to a reviewed lead with a checked draft | About 3 minutes to a notification on mini1's screen; up to 1 hour for the review; longer when stopped | Under 5 minutes, on the phone |
| | Time from arrival to Shawn's reply being sent | Median 62 hours over 120 days (152 waits); 28 hours over the last 30 days (48 waits, 6% within 1 hour, 40% within 24 hours, 13 still open). From `job-tracker/scripts/response_times.py` | Median under 2 working hours |
| | Share of the month the pipeline was taking in mail | 58.9% in December | Over 99% for intake |
| A working lead management system | Live leads with an owner, a next action and a due time | Not recorded as fields; derived on each page render | 100% |
| Issues handled intelligently | Faults that reach Shawn as a stopped pipeline, or that nobody notices | Manual stops; and 336 of 415 hourly runs in December were cut short by a Gmail rate limit for three weeks before it was fixed (planning notes §3.8) | Faults are retried, quarantined or reported with a proposed fix; intake never stops for them |
| Better usability | Steps, minutes per reply and per application; items approved without edits (UC-1, §8.1) | UC-1: 28 steps (Shawn, 2027-01-01), about 20 after that day's page changes; minutes not measured | UC-1 in about 5 steps; measured from day one (policy `metrics`) |
| No Google Mail dependency | Code paths that need the Gmail API, Gmail labels, Gmail compose or Gmail forwarding | About 80 source files across the three repos | Zero in the recruiting pipeline |

## 2. What the policy review found

The policy file is sound as the rulebook for the new design. Keep it. Five
points need attention before agents read it at run time:

1. **It has no clock.** It says who decides, not how fast. Add a `response`
   block: a target time to draft, a target time to reply, and what happens when
   a target is missed (reminder level rises). Without it, "aggressive
   reminders" has nothing to count from.
2. **The send window can cost replies.** `outgoing_send_window` is Mon–Fri
   08:00–18:00. An approval given at 18:05 on Friday waits until Monday. Keep
   the window for check-ins and declines; let replies to interview invites and
   to a recruiter's direct question go as soon as Shawn approves them.
3. **`notify` is nearly empty.** Since every message is `review`, the
   120-minute hold applies to one action (`correct_scorer_false_positive`).
   Fold it into `auto` with a note in the daily summary, and drop the tier, or
   keep the tier only for future non-message actions.
4. **Thirty-three entries are still `basis: proposed`.** Most are safe
   defaults. The ones that change behaviour and need a yes or no are in §9.
5. **It assumes Gmail.** `channels.email_spexture` described Gmail compose
   (corrected 2026-12-29: the page has sent from the Spexture address since
   2026-12-23, REQUIREMENTS ROUTE-9), and `reminders` and `google_calendar` assume a Google account. §6 replaces
   the mail parts. The calendar stays on Google unless Shawn says otherwise
   (§9, question 2).

Two additions the policy needs: an action for **handling a pipeline fault**
(retry, quarantine, report: `auto`; anything that changes data in bulk:
`review`), and a rule that **intake never pauses** even when paid steps do.

## 3. Why replies are slow today

Three causes, in order of size:

1. **Nothing reaches Shawn until he opens a page on mini1.** There is no push
   to his phone and no way to approve away from the desk.
2. **New mail is seen quickly but not acted on.** The 3-minute cycle does
   read the mailboxes and raises a notification on mini1's screen
   (corrected 2026-12-29 after reading `job-tracker/scripts/comms_fast_cycle.py`;
   an earlier draft said it brought in no new mail). But it runs without JD
   resolve, the paid review or package generation, so the fit read and a
   considered draft wait for the hourly cycle or the "Check inbox now"
   button. For most of December the hourly Gmail steps were also cut short by
   a rate limit: a classifier fault, fixed 2026-12-24 (planning notes §3.8),
   not a reason in itself to leave the Gmail API. When the schedule is asleep
   or halted nothing is read at all.
3. **Replying is still tied to the desk.** The page already sends email from
   the Spexture address in two clicks and logs it (ROUTE-9, built
   2026-12-23; an earlier draft of this plan said replies went through Gmail
   compose). What is missing is the same action away from mini1.

More agents do not fix any of these on their own. The design below fixes the
transport and the approval path first, then puts agents where judgment is
needed.

## 4. Architecture

```
 mailboxes (IMAP IDLE)        LinkedIn / calls / texts (logged by Shawn)
        │                                   │
        ▼                                   ▼
 ┌──────────────── Mail gateway (no LLM, always on) ────────────────┐
 │ one connector per mailbox · dedup on Message-ID · SMTP send      │
 └───────────────┬──────────────────────────────────▲───────────────┘
                 ▼                                  │ approved items
 ┌──────────────── leads.db (single store) ────────────────────────┐
 │ messages · leads · contacts · events · tasks · outbox · runs    │
 └───────┬───────────────────────────────────────────▲─────────────┘
         ▼                                           │
 ┌── Coordinator (rules first, model only when rules disagree) ────┐
 │ reads the policy · orders tasks · enforces tiers, budget, HALT  │
 └──┬────────┬──────────┬──────────┬───────────┬──────────┬────────┘
    ▼        ▼          ▼          ▼           ▼          ▼
 Intake  Evaluator   Writer    Checker    Scheduler    Steward
                                  │
                                  ▼
        Outbox ──► Today page · phone push · Claude apps (MCP) · daily summary
                         Shawn: approve / edit / reject
```

### 4.1 Mail gateway (deterministic, the first thing to build)

- One long-running process under launchd, separate from the hourly cycle.
- **Reads every mailbox over IMAP with IDLE**, so a new message is seen in
  seconds, not at the next hour. The Spexture mailbox is not hosted by Google
  and already has an IMAP reader (`email/imap_reader.py`). During the
  transition the recruiting Gmail address is read as one more IMAP mailbox: no
  Gmail API, no API quota, no labels.
- **One row per message, keyed by the RFC Message-ID.** A message that arrives
  through two mailboxes is stored once. This removes the "one message, two
  paths, two outcomes" fault at the root.
- **Sends approved mail** through the existing Spexture send path
  (`job-tracker/src/job_tracker/pipeline/spexture_send.py`, ROUTE-9), which
  already files the Sent copy and logs the message at send time. Still to
  remove: its blind copy to the recruiting Gmail mailbox and the Sent scan
  that reads it.
- Keeps running when paid steps are paused, asleep or over budget. It costs
  nothing to run and it is what makes overnight mail visible at 08:00.

### 4.2 Store: events, tasks and the Outbox in `leads.db`

New tables beside the existing ones, each with REQUIREMENTS rules:

- `messages`: every inbound and outbound message, once.
- `events`: an append-only log (message received, lead created, draft ready,
  approved, sent, fault raised). Agents react to events; nothing polls.
- `tasks`: one unit of work, keyed by message id or lead key plus task type,
  so a re-run after a crash does nothing twice. Holds the tier from the policy.
- `outbox`: every item waiting for Shawn, with the draft, the reason, the
  checker result and the response clock. Approvals and rejections are kept
  for the learning order and for graduation.
- `agent_runs`: model, tokens, cost and outcome per task, for the spending
  brief.

State lives here only. Gmail labels stop being a second copy of lead state,
so the label re-sync and label-drift steps go away.

### 4.3 Agents

The existing rule code stays and becomes the agents' tools (matching, free
score, status CLIs, package generation). Agents are used only where a rule
cannot decide.

| Agent | Does | Model (policy `spend.models`) |
|---|---|---|
| **Coordinator** | Turns events into tasks, orders them (interviews and offers first, then recruiters waiting on Shawn), applies tier, budget, send window and HALT. Mostly rules; asks a model only when two rules disagree. | none / Opus when stuck |
| **Intake** | One decision per message: personal recruiter message, job-alert digest, application confirmation, rejection, interview invite, or noise; and which lead it belongs to. Rules first, model for what rules park. | Haiku |
| **Evaluator** | The fit check from the profile, reading dealbreaker hits against the JD text and recording a corrected read where the free scorer is wrong. | Sonnet / Opus |
| **Writer** | Reply drafts, clarifying questions, check-ins, declines, packages, application answers. | Opus |
| **Checker** | Independent pass on every draft and package: house rules, banned terms, claims against the profile, right recipient and lead. Sees the output and the sources, not the writer's reasoning. Pass, fixable or block. | Sonnet |
| **Scheduler** | Interview invites: free/busy, proposed times, calendar event, prep brief, reminders. | Haiku / Sonnet |
| **Steward** | Health and faults (§7). Mostly checks in code; a model only to write the incident note and propose a fix. | none / Sonnet |

Fable is not in the run-time team. It is for planning and for a fault the
Steward could not resolve twice (policy rule).

A browser worker for pre-filling applications is a later addition (phase 5),
run in the agent's own browser profile, stopping before Submit.

### 4.4 The path of one recruiter message

1. Gateway sees it within seconds and stores it once.
2. Intake classifies it and matches it to a lead (or creates one).
3. If it is an interview invite or a personal message: the Coordinator puts a
   reply task at the top. Writer drafts; Checker passes or blocks.
4. The Outbox item appears, the response clock starts, and Shawn's phone is
   notified with the sender's lead in one line.
5. Shawn approves, edits or rejects, at the desk or from the phone.
6. On approve, the gateway sends it (now, or at the next window per policy)
   and records it. The lead's owner flips to "them" with a follow-up date.

Target for steps 1–4: under 5 minutes, with no hourly wait anywhere.

### 4.5 Fast lane for high-value invitations (Shawn, 2026-12-29)

Shawn wants to answer a high-value recruiter invitation at once, and well.
The fast lane is the same path as §4.4 with nothing batched and a phone
alert at the end:

- **What qualifies:** an interview invite, or a personal message from a human
  recruiter about a role that clears the dealbreaker sweep and the free
  score gate. Job alerts and digests never qualify.
- **What Shawn gets, within minutes of arrival:** one alert on his phone with
  the lead in a line (company, role, fit, anything to confirm), a checked
  reply draft, and Approve. The full review and the résumé package are
  produced in parallel; the first reply does not wait for the package unless
  the recruiter asked for a résumé.
- **What "at once" depends on:** the mailbox being watched live. Measured over
  the last 30 days, about 4 in 10 personal recruiter messages arrived at the
  Spexture mailbox (already readable over IMAP), about 4 in 10 at the
  recruiting Gmail hub (needs an app password before it can be watched), and
  about 2 in 10 on LinkedIn (seen through LinkedIn's notification mail; the
  reply there is always pasted by Shawn).
- **Business hours first (Shawn, 2026-12-29):** the phone alert is for
  invitations that arrive in normal business hours (Mon–Fri 08:00–18:00
  Mountain, the policy's window). One that arrives outside them is drafted
  and checked straight away and sits at the top of the queue for 08:00, with
  no alert in the night.

## 5. Lead management

- **Two kinds of record.** A *posting* comes from a job alert or a board and
  has no person behind it. An *opportunity* has a recruiter or hiring contact
  who wrote to Shawn. Today both are "leads", and about nine in ten of them
  are closed postings. Opportunities get the response clock and the top of
  every queue; postings are scored and offered in bulk.
- **Explicit fields on every live record:** owner of the next move (Shawn, the
  recruiter, the agent), the next action, and when it is due. Today these are
  worked out again on every page render.
- **One state machine,** changed only through the existing status CLIs so the
  timestamped notes stay intact. Each transition is an event.
- **One timeline per lead:** mail, LinkedIn messages Shawn logged, calls,
  calendar events, drafts, approvals, agent actions with their reasons.
- **Contacts and companies as first-class records,** so a recruiter who
  writes about a second role is recognised, and duplicates are merged on
  company plus posting.

## 6. Removing the Google Mail dependency

What Gmail does today, and what replaces it:

| Gmail's role today | Replacement | Phase |
|---|---|---|
| Hub inbox that four mailboxes forward into | Gateway reads each mailbox directly; dedup on Message-ID | 1 |
| Gmail API reads | IMAP with IDLE (login tested 2026-12-29). The gain is seeing mail in seconds and dropping the dependency; the December quota fault is already fixed | 1 |
| Labels as a copy of lead state; label re-sync and drift audit | State in `leads.db` only | 2 |
| Prefilled compose window for sending | Done 2026-12-23 for email replies (ROUTE-9); compose remains only as a last-resort link | done |
| Sent-folder scan and the blind copy to the Gmail hub | Already logged at send time by ROUTE-9; drop the blind copy and the scan | 2 |
| OAuth tokens that need an interactive re-login | Per-mailbox app passwords in `.env` | 1 |
| Mail classification run inside Gmail by comms-migration | Intake agent on the gateway's stored messages | 3 |
| The recruiting Gmail address itself, known to recruiters and job boards | Forward it to the Spexture mailbox with a Gmail setting (set once, no API); change the address on profiles; stop reading it directly after a quiet period | 6 |

Scope note: comms-migration also sorts personal, non-recruiting mail in
Gmail. This plan removes Gmail from the **recruiting pipeline**. Moving the
personal sorter is a separate decision (§9, question 2).

## 7. Handling issues intelligently

- **Fault classes, each with a set response.** Transient (network, rate
  limit): retry with back-off. One bad message: quarantine it, carry on.
  Bad data: flag the lead, stop paid work on it. Code fault: Steward writes an
  incident with the log tail and a proposed fix on a branch. Needs Shawn
  himself (a login): one Outbox item saying exactly what to do.
- **Data-health checks every run:** a JD far longer than normal, the same JD
  on several leads, a pursue verdict beside a 0% review, a contactless lead
  showing a reply action, a message attached to a lead whose company it does
  not mention. Each is a query, with a test.
- **Budget and HALT are obeyed in one place** (the Coordinator). One HALT file
  still stops every paid and every writing step. Intake keeps reading.
- **Replay tests.** Past mail and Shawn's recorded decisions are replayed
  through the new intake and writer; agreement is scored per action. No tier
  is switched on until its score is known.
- **Shadow mode before each cutover.** New parts run beside the current
  pipeline, decide and draft, and change nothing, until their decisions match.

## 8. Usability

- **One "Today" queue** in place of four stages: items that need Shawn, in the
  Coordinator's order, each with the draft ready and three actions (approve,
  edit, reject). Keyboard-first. Dark by default.
- **Phone.** A push for every top-priority item, and approval from the phone.
  The route (a private connection to mini1, or the Claude app through an MCP
  server over job-tracker) is question 3 in §9.
- **A visible response clock** on each opportunity: how long the recruiter
  has waited.
- **Reminders** as the policy sets them: email during the day, a call before
  a meeting once a telephony service is chosen.
- **A daily summary** at 07:30: what needs Shawn, what was done for him,
  spend, faults.
- **Pre-filled applications** reviewed side by side with the form.

### 8.1 Use case UC-1: answer a recruiter on a lead

Written by Shawn, 2027-01-01, as the usability spec for this plan. It is the
path he actually takes to answer one recruiter message on LinkedIn.

**As he does it (28 steps):** open the browser and the Pending Actions page;
scroll to the search box; search for the recruiter; click **Manage lead** on
the match; note the lead's row number; read their newest message; click
**Reply**; edit the generated reply; **Copy message**; **Send reply**, which
opens the LinkedIn thread in a new tab; paste; move to the end; press Return;
the tab closes; click **Message sent**; hard-refresh the page; scroll back to
the lead; check that its status is now waiting on the recruiter and that its
row number is higher (less urgent) than before.

**After the 2027-01-01 page changes (about 20 steps):** the search box stays
pinned and `/` jumps to it; **Send message** checks and copies the message
itself; after **Message sent** the page scrolls to the lead's new row and
says "moved down from #A to #B", so the refresh, the scroll back and the
comparison are gone. Steps on LinkedIn's own page cannot be removed from
here.

**Target with the Outbox (phase 2, about 5 steps):** a phone or desktop
alert names the lead → open the Outbox item, with the draft already written
and checked → edit if needed → **Approve** → done. Email sends from the
Spexture address; a LinkedIn reply still needs the paste (LinkedIn offers no
send route), after which the item records itself as sent. The lead's owner,
next action and due time update without a refresh.

**Measure.** Per reply the page records three times: item opened, message
sent (or approved), and logged. From those: minutes per reply, and the share
approved without edits. Steps are counted from this use case on each change.

**Acceptance test.** A replayed recruiter message goes from arrival to an
Outbox item with a checked draft in under 5 minutes; approving it sends once
(a second approve is refused), logs it on the lead, and moves the lead to
waiting on the recruiter, further down the queue, with no manual refresh.

## 9. Decisions needed from Shawn

Each has a recommended answer; the plan assumes it unless he says otherwise.

1. **Send on Approve.** When Shawn approves an email in the Outbox, the
   pipeline sends it over SMTP from the Spexture address. This closes
   REQUIREMENTS CONV-5. **Decided: yes (Shawn, 2026-12-29).** Already built
   for email replies from the page (ROUTE-9, 2026-12-23).
2. **How far "no Google Mail" goes.** *Recommended:* the recruiting pipeline
   now; the personal-mail sorter later; Google Calendar stays, since the
   policy calls it critical and it is not mail.
3. **Approving from the phone.** *Recommended:* an MCP server over
   job-tracker, used from the Claude phone app, with the page reachable over a
   private connection as a second step.
4. **Intake overnight.** The sleep script currently stops everything.
   *Recommended:* sleep pauses paid steps and reminders only; the gateway
   keeps reading so the morning queue is complete.
5. **Send window.** *Recommended:* approved replies to invites and direct
   questions send at once on any day; check-ins and declines keep the window.
6. **Retiring the recruiting Gmail address** (forward, then replace on
   profiles). *Recommended: yes, last.*

## 10. Build order

Ordered by effect on reply time. The current pipeline keeps running until
each part is replaced; nothing is switched off before its replacement has
run beside it.

| Phase | Builds | Done when |
|---|---|---|
| **0. Baseline** | Decisions in §9. The response-time measures as a script. The UC-1 timings (§8.1) recorded by the page. The replay harness over past mail and decisions. Pick the agent runtime after reading current Anthropic documentation (API tool loops or the Agent SDK). | Numbers in §1, including minutes per reply, reproduce from one command |
| **1. Gateway** | IMAP IDLE connectors, `messages` table, dedup, shadow beside the current triage. | Seven days with every message seen by the old path also in `messages`, each once, within a minute |
| **2. Outbox and send** | `outbox`, `events`, `tasks`; Outbox approval through the existing ROUTE-9 send; phone alert; response clock. Existing draft code fills the Outbox. | A reply goes from arrival to sent without Gmail compose; median time to a draft under 5 minutes |
| **3. Agents in shadow, then live** | Coordinator, Intake, Writer, Checker; then Evaluator. Each scored on replay, then run in shadow, then switched on at its policy tier. | Agreement scores recorded; checker blocks every seeded house-rule violation in tests |
| **4. Leads v2 and the Today page** | Posting/opportunity split, owner / next action / due fields, timeline, MCP server. | Every live lead has an owner and a due time; Shawn works from one queue |
| **5. Calendar, reminders, prefill** | Scheduler agent, calendar events and prep briefs, reminder levels, browser worker for applications. | An interview invite produces proposed times and, once agreed, an event with a brief |
| **6. Retire Gmail** | Remove Gmail API readers, label code and the Gmail cycle steps; forward and replace the address. | No recruiting code path imports a Google mail client |

Phases 1 and 2 need no new model spend and remove most of the delay. They
come first for that reason.

## 11. Risks

- **Deliverability.** Mail sent by SMTP from the Spexture domain must pass
  SPF, DKIM and DMARC. Check the domain's records in phase 2 before the first
  real send.
- **A second writer on `leads.db`.** Daemons and the cycle share one file.
  Keep the single advisory lock and short transactions; test under load.
- **mini1 asleep or off.** Intake stops whatever the design. Keep the machine
  awake on power, and make catch-up after wake complete and duplicate-free.
- **Spend.** Drafting for every personal message adds model calls. Measure in
  shadow mode against the $5 daily budget before going live.
- **Building instead of applying.** The rebuild must not slow live leads.
  Each phase ships something Shawn uses that week.
