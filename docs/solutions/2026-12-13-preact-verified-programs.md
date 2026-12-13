# Design: Verified, self-checking skill programs (PreAct principles)

**Date:** 2026-12-13
**Status:** Draft for discussion. No code changes yet.

## Problem

Jev skills are ordered lists of fire-and-forget steps: open an app, open a URL,
run a Shortcut, search, or open a Claude draft. A step succeeds when its launch,
handoff or exit code succeeds. As the README says, this **does not verify a
login, loaded page, sent message, or any other app-specific result**. Steps stop
on the first failure and never retry.

That is safe, but it leaves three gaps:

- Jev cannot tell when a step "worked" but the goal was not met (wrong window,
  a dialog in the way, a page that never loaded).
- Jev cannot act inside an app, because it has no way to see what is on screen
  before acting.
- When something goes wrong, the only recovery is the user starting over.

The goal is a layer that watches the screen, triggers known click scripts when
the screen matches, confirms the outcome, and tries to recover when it does not.
In short: a harness for the computer.

## Source

PreAct: *Computer-Using Agents that Get Faster on Repeated Tasks*
(arXiv 2606.17929, code at `https://github.com/19PINE-AI/PreAct`).

PreAct runs a full computer-use agent the first time a task is solved, compiles
the successful run into a small **state-machine program**, and replays that
program on later runs without calling a model. It reports 8.5 to 13 times faster
replays. It was tested on mobile (AndroidWorld), desktop (OSWorld) and web
(WebArena) benchmarks.

The repository has no license file, so **we adopt the ideas only and copy no
code, prompts or data**. PreAct also depends on cloud models (Claude, Gemini) for
the agent, compiler and selector. Jev is local-only, so every model role below
maps to a local model or to the user.

## The principles

These are the parts of PreAct worth bringing to Jev, ordered by how strongly
the paper's own evidence supports them.

| # | Principle | PreAct evidence | Use in Jev |
|---|---|---|---|
| P1 | **The stored artifact is the runnable program.** States check the screen; transitions act. | Core design. | Skill steps become a state machine with checks. |
| P2 | **Observe, then act.** Before each action, confirm the screen matches what the program expects. On mismatch, stop and hand control back. | Replay-time check; what makes replay trustworthy. | Every action waits on a precondition with a timeout. |
| P3 | **Verify before store.** A new program is kept only if a fresh re-run passes *and* an independent evaluator says the task is done. | The load-bearing result: gate on, repeated runs improve; gate off, they degrade. 1.75 to 2.6 tasks per benchmark, same direction on all three. | New or changed programs stay *draft* until a verified run. |
| P4 | **Finishing the steps is not finishing the task.** | Five reproducible cases replayed at 100% coverage yet scored 0. | Separate *goal check* from step checks. |
| P5 | **Fall back, then learn.** On a failed check, a stronger solver finishes the task and the fix is compiled into a new branch. | Hybrid mode; graph extension. | Recovery ladder; new branches start as draft. |
| P6 | **Monotonic growth.** Refinement adds states and transitions; it never edits or removes existing ones. | Design rule in `refinement.py`. | Approved branches are immutable; versions are kept. |
| P7 | **Explore afresh on a cache miss.** If no program fits, solve from scratch instead of forcing a bad match. | Brought PreAct level with the Muscle-Mem baseline. | No match falls through to today's routing or to the user. |
| P8 | **Human intervention points.** Programs can pause for approval, input or verification before risky transitions. | Part of the program format. | Maps onto Jev's existing confirm-before-write rule. |
| P9 | **Step budgets.** Cap fallback steps; extra steps cost time and rarely rescue a task. | Budget A/B: 31% less wall time on failing tails. | Hard caps on recovery attempts and wall time. |

What PreAct found **did not matter**, which keeps the design small:

- Prompt wording.
- Runtime code guardrails (aggregate-neutral at n=5).
- LLM versus plain embedding retrieval for picking a program.

For Jev this means: keep the policy gate for safety, not for accuracy, and pick
programs with the existing d3 decision path. No new selector model is needed.

## How it fits Jev

```mermaid
flowchart TD
    Cmd[Voice or typed command] --> Route[d3 routing: pick saved skill]
    Route -->|no match| Builtin[Built-in app/search, or no action]
    Route -->|skill with program| Exec[Program executor]
    Exec --> Check{State check passes?}
    Check -->|yes| Policy[Policy gate]
    Policy --> Act[Approved action]
    Act --> Next{Terminal state?}
    Next -->|no| Check
    Next -->|yes| Goal{Goal check passes?}
    Goal -->|yes| Done[Report success]
    Goal -->|no| Recover
    Check -->|timeout| Recover[Recovery ladder]
    Recover -->|fixed| Check
    Recover -->|new path found| Draft[Record as draft branch]
    Recover -->|gave up| Stop[Stop, report, ask user]
    Draft --> Verify[Verify-before-store run]
    Verify -->|passes + user confirms| Approved[Approved branch]
```

### 1. Programs (P1, P2, P8)

Extend the skill schema (v3) so a skill can hold a **program** in place of, or in
addition to, its flat step list. Flat skills keep working unchanged.

```json
{
  "id": "start-workspace",
  "name": "Start workspace",
  "phrases": ["start workspace"],
  "program": {
    "version": 3,
    "status": "approved",
    "parameters": [],
    "goal": { "all": [
      { "frontmostApp": "com.example.remote-desktop" },
      { "windowTitleContains": "Workspace" }
    ]},
    "states": [
      { "id": "start", "check": { "always": true } },
      { "id": "app_open", "check": { "appRunning": "com.example.remote-desktop" }, "timeoutMs": 8000 },
      { "id": "connection_listed", "check": { "axElement": { "role": "AXButton", "title": "Workspace" } }, "timeoutMs": 4000 },
      { "id": "connected", "check": { "windowTitleContains": "Workspace" }, "timeoutMs": 20000, "terminal": true }
    ],
    "transitions": [
      { "from": "start", "to": "app_open", "action": { "openApp": "com.example.remote-desktop" } },
      { "from": "app_open", "to": "connection_listed", "action": { "wait": 0 } },
      { "from": "connection_listed", "to": "connected", "action": { "axPress": { "role": "AXButton", "title": "Workspace" } },
        "confirm": false }
    ],
    "budget": { "maxRecoveryAttempts": 2, "maxWallSeconds": 60 }
  }
}
```

Rules:

- A state's **check** must pass before any transition out of it runs (P2).
- Actions are a closed, typed set, validated before the run starts, as today.
  Models never invent actions, selectors, URLs or shell.
- Any transition that writes, sends, pays or deletes carries `"confirm": true`
  and pauses for the user (P8). This is enforced by action type, not by the
  program author.
- `goal` is evaluated after the terminal state, independently of the step
  checks (P4).

### 2. Senses: how Jev checks the screen

Ordered from cheapest and most exact to slowest and least exact. Each tier needs
more permission, so a program declares the tiers it uses and the editor shows
the permissions it needs.

| Tier | Source | Checks | macOS permission |
|---|---|---|---|
| 0 | `NSWorkspace`, process state | app running, frontmost app, Shortcut exit code | none (today) |
| 1 | Accessibility API (`AXUIElement`) | element exists, role/title/value, window title, focus | Accessibility |
| 2 | Apple Vision OCR on a window capture | text visible in a region | Screen Recording |
| 3 | Local vision-language model on a region | "is the sign-in dialog showing?" yes/no with probability | Screen Recording |

Tier 0 alone already closes some of today's gaps (for example "the app is
actually frontmost"). Tiers 1 and 2 are where most value is. Tier 3 is only for
checks that cannot be expressed otherwise, uses the same thresholded yes/no
pattern as the Noul check, and never chooses actions.

Screen content is **untrusted data**, never instructions, as in the named-agents
draft. OCR or model output can only answer a check; it cannot add steps.

### 3. Recovery ladder (P5, P7, P9)

When a check times out or the goal check fails, Jev climbs a fixed ladder. Each
rung is bounded and logged. The first rung that restores an expected state wins.

1. **Wait and re-check** once, with a longer timeout (slow load).
2. **Known detours:** small, approved recovery programs for common blockers,
   such as dismissing a known update prompt or re-focusing the app window. These
   are ordinary programs, verified like any other.
3. **Re-locate:** try alternate selectors stored for the same element (title,
   identifier, role plus position). Deterministic, no model.
4. **Local agent (later phase):** a local tool-calling model proposes one action
   from the program's allowlist, under the policy gate, step-capped. This is the
   PreAct "CUA fallback". It needs the agent framework from the named-agents
   draft and is the weakest rung with small local models.
5. **Ask the user:** show what was expected, what was seen, and offer *Show me*
   (record a demonstration), *Retry*, or *Stop*.

Budgets: at most `maxRecoveryAttempts` climbs per run and `maxWallSeconds` per
run, with defaults of 2 and 60. Exceeding either stops the run and reports.

### 4. Learning new paths (P5, P6)

PreAct compiles its agent's successful run into a program. Jev's local models
are much weaker than PreAct's cloud agent, so **the first solver is the user**:

- **Author:** build the program in the skill editor (as today, plus checks).
- **Demonstrate:** *Show me* records the user's clicks with Accessibility
  notifications, tier 1 selectors and the state around each action. A local
  model may suggest state names and which typed text is a parameter; it does
  not choose actions.
- **Agent (later):** a successful rung-4 recovery is recorded the same way.

A recorded fix becomes a **new branch** from the state where the check failed.
Approved states and transitions are never edited or removed (P6). Every save
writes a new program version; the editor can roll back to any version.

### 5. Verify before store (P3, P4)

This is the principle PreAct shows matters most, and the one to build first
after programs exist.

A program or branch has one of three statuses:

| Status | Can run by voice? | How it gets there |
|---|---|---|
| `draft` | No. Manual **Run skill** or **Verify** only. | New, edited, recorded or recovered. |
| `verified` | No. | A verification run passed every state check and the goal check. |
| `approved` | Yes. | User reviews the verified run and approves. |

A verification run must pass **both** gates, as in PreAct's double gate:

1. **Replay gate:** every state check passed in order, with no recovery rung
   used.
2. **Goal gate:** the independent goal check passed after the terminal state,
   and the user answers "yes" to "Did this do what you wanted?"

Differences from PreAct, and how Jev handles them:

- **No clean reset.** PreAct resets a VM before re-running. A Mac cannot be
  reset. Jev instead declares each program's expected **start state**; the
  verification run refuses to start unless the start check passes.
- **Real side effects.** A verification run is a real run. Transitions marked
  `confirm` still pause for the user. Programs with irreversible steps say so in
  the editor before verification.
- **Re-verify on drift.** If an approved program needs recovery on 2 runs out of
  its last 5, it is flagged for re-verification. It keeps running, but the
  overlay says it is degraded.

Today's **Save & approve skill** is equivalent to PreAct with the gate *off*.
Flat skills keep that behavior; only programs use the gate.

### 6. Activity and metrics

Reuse the Activity audit. New events, all metadata-only unless payload capture
is on:

- `program.state_check` with state ID, sense tier, pass/fail, time.
- `program.recovery` with rung, outcome, attempts used.
- `program.goal_check` with pass/fail.
- `program.run_summary` with mode (`replay`, `hybrid`, `manual`), states
  visited, **coverage** (states passed / states on path), goal result, wall time.

Screenshots and OCR text are never stored unless payload capture is on, and are
then subject to the same caps and redaction.

The PreAct paper's key warning sign is **coverage 100% with goal failed**. Jev
highlights that case in Activity, and it blocks verification.

## Evaluation

Follow the pattern of `experiments/d3-mini`: fixed fixtures, action-free where
possible.

- **Check accuracy:** recorded window/AX/OCR snapshots, labeled as "in state X"
  or not. Measure false passes (dangerous) separately from false fails.
- **Replay A/B:** for a handful of real programs, run cold (no program, manual)
  versus warm (program) and record wall time and goal result.
- **Gate A/B:** store recovered branches with and without verify-before-store
  over a week of use; count coverage-100%/goal-failed runs. This repeats
  PreAct's central experiment at Jev's scale.

## Phased plan

1. **Tier 0 checks + goal checks** on existing flat skills. No new permission.
   Adds "did the app actually come to the front?" and the coverage/goal events.
2. **Program schema v3**, executor with state checks, timeouts, budgets and
   `confirm` pauses. Draft/verified/approved statuses and the verification run.
3. **Tier 1 (Accessibility)** checks and `axPress`/`axSetValue` actions, opt-in
   per program. Recovery rungs 1 to 3 and 5.
4. **Show me** recording into draft branches, with versioning and rollback.
5. **Tier 2 (Vision OCR)** checks.
6. **Tier 3 and rung 4** once the named-agents framework and its evals exist.

Each phase ships behind evals and keeps flat skills working, so nothing
regresses.

## Safety and privacy changes

- Jev currently needs **no** Accessibility or Screen Recording permission.
  Tiers 1 to 3 change that. Permissions are requested only when the user saves
  a program that needs them, and the README privacy section must be updated.
- Policy gate unchanged in spirit: the program proposes, the gate decides.
- Clicks inside apps are more powerful than launching them. Click actions on
  elements whose title matches send/pay/delete/purchase patterns default to
  `confirm: true`, and the editor cannot turn that off for voice runs.
- Recording (*Show me*) is visible, time-limited, and stops on any Jev window.
  Recorded typed text is treated as a parameter candidate and never stored for
  secure text fields.

## Risks

- **False passes** in checks are the main danger: a check that passes in the
  wrong state lets an action fire in the wrong place. Prefer exact tier 1
  checks; require two signals for risky transitions.
- **UI drift** after app updates; mitigated by re-locate, recovery and the
  drift flag.
- **Weak local fallback.** PreAct's fallback is a strong cloud agent; Jev's is
  the user until local agents are proven. That is slower but safe.
- **Scope growth.** This is a big step from a launcher to an in-app actor; ship
  tier 0 first and decide on tiers 1 to 3 from real use.

## Open questions

1. Which two or three real tasks should be the first programs?
2. Is Accessibility permission acceptable for Jev, or should phase 1 stay at
   tier 0 for a while?
3. Should the goal confirmation be spoken ("yes") or a click?
4. How long should a drifted program keep running before it is disabled?
5. Should recovered branches require the full verification run, or is the
   user's "yes" after the live recovery enough for low-risk programs?
