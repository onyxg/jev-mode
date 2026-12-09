# Design: Named local agents with an orchestrator

**Date:** 2026-12-09
**Status:** Draft for discussion. No code changes yet.

## Problem

Jev today is a *classifier*: one transcript goes to a decision model (d3), which picks one skill from a fixed list. That is fast and safe, but brittle:

- A misheard word ("is Claude wild…" for "Claude, why is the sky blue") is scored literally. The model cannot ask, repair or reason about it.
- "Is Claude down?" and "Claude, why is the sky blue?" look alike to a classifier. A person tells them apart by context.
- It cannot hold a conversation, ask a follow-up, run several steps, or present an answer.

## Proposal

Keep the classifier as a fast, strict lane. Add a **conversation lane** where small local tool-calling models act as *named agents*. The name you say selects the agent, which removes most routing ambiguity.

- "Hey Slack, …" selects the Slack agent.
- "Hey Chrome, …" selects the web agent.
- "Hey Tasker, …" selects the tasks agent.
- Unnamed speech goes to the orchestrator.

## Architecture

```mermaid
flowchart TD
    Mic[Mic + hold-to-talk] --> STT[Apple on-device speech]
    STT --> Front[Front door: wake word + name match]
    Front -->|exact skill phrase, high confidence| Fast[Fast lane: d3 decision model]
    Front -->|"Hey Slack / Chrome / Tasker"| Named[Named agent]
    Front -->|no name, open conversation| Orch[Orchestrator agent]
    Fast --> Policy
    Orch -->|delegate| Named
    Orch -->|ask user| Clarify[Clarify / confirm UI]
    Named -->|tool calls| Policy[Policy gate: allowlist, confirmation, audit]
    Policy --> Tools[Tools: apps, URLs, Shortcuts, per-agent tools]
    Tools --> Named
    Named --> Out[Overlay + spoken or text answer]
    Orch --> Out
    Clarify --> Front
```

## Components

| Component | Role | Model | Notes |
|---|---|---|---|
| Front door | Wake word, speech repair, name match | none or tiny | Deterministic. Aliases cover mishearings. |
| Fast lane | One exact skill, no conversation | d3 (current) | Unchanged: 85% gate, Choice + Noul. |
| Named agent | Role, system prompt, tool set | ~4B tool-calling model | Narrow scope, so small models are reliable. |
| Orchestrator | Open chat, routing, clarifying | larger (~8B+) or the same 4B | Delegates; does not hold powerful tools itself. |
| Policy gate | Every tool call passes here | none | Allowlists, confirmation, rate limits, audit. Not the model's decision. |
| Tools | Actions with typed arguments | none | Same approved-action idea as skills today. |

## Why names help

A name is a strong, cheap, deterministic routing signal. It replaces most of the guessing the classifier does now.

```mermaid
sequenceDiagram
    participant U as You
    participant F as Front door
    participant A as Claude agent
    participant P as Policy gate
    participant C as Claude
    U->>F: "Hey Claude, why is the sky blue"
    F->>A: agent=Claude, text="why is the sky blue"
    Note over A: Garbled? "is Claude wild…" → agent asks<br/>"Did you mean: why is the sky blue?"
    A->>P: tool open_chat(prompt)
    P->>P: allowlisted, draft-only, no send
    P->>C: https://claude.ai/new?q=...
    A->>U: "Opened a draft. Review and send."
```

The ambiguous case becomes a clarifying question, not a silent rejection or a wrong action:

```mermaid
flowchart LR
    T["Heard: 'is Claude down'"] --> Q{Named agent says<br/>question or request?}
    Q -->|request to Claude| D[Draft the prompt]
    Q -->|status question| S[Offer a web search<br/>after confirmation]
    Q -->|unsure| K[Ask: 'Open a Claude chat, or search?']
```

## Proposed agents (first set)

| Name | Scope | Tools (typed, allowlisted) |
|---|---|---|
| Claude | Draft prompts | open_claude_draft (never send) |
| Chrome / Web | Search and read pages | web_search, open_url, fetch_page_text |
| Slack | Read and draft in Slack | read_channel, draft_message (send needs confirmation) |
| Tasker | Tasks and reminders | list, create, complete |
| Orchestrator | Open conversation | delegate, ask_user, summarize |

Names are user-configurable aliases, like wake phrases today.

## Safety principles (carry over from today)

- The model proposes, **the policy gate decides**. Models never construct URLs or run shell.
- Reads are cheap; writes, sends and purchases need explicit confirmation.
- Per-agent tool allowlists. Orchestrator cannot call dangerous tools directly.
- Local-only models; no cloud fallback.
- Content read from the web or Slack is **untrusted data**, never instructions (prompt-injection boundary).
- Everything logged with the existing Activity audit, payload capture opt-in.

## Model options (local, via Ollama)

| Option | Pros | Cons |
|---|---|---|
| One ~4B tool model for all agents (different prompts) | One load, ~3 GB, simple | Weaker at orchestration |
| 4B for named agents, larger (~8B) for orchestrator | Better conversation | More memory; slower first token |
| Keep d3 as the fast lane in front | Instant for exact commands | Two paths to maintain |

Candidates to evaluate (not yet installed or tested): Qwen3 4B and 8B tool-calling variants. Decide by running them on a fixed eval set of your real utterances, as we did for d3.

## Latency budget

- Fast lane stays about 0.5–1 s.
- Named agent: first tool call target under about 2 s, using a warm model and short prompts.
- Orchestrator: streaming answer, so it feels live.

## Phased plan

1. **Evals first.** Build a fixture set from real utterances (including garbled ones like "is Claude wild…") and compare 4B/8B models on routing, clarification and tool-call accuracy.
2. **Agent framework.** Agent definition (name, aliases, prompt, tools), tool schema, policy gate, loop with a step limit. Migrate Claude and Google skills to the first two agents.
3. **Conversation UX.** Clarify and confirm prompts in the overlay, streamed answers, optional spoken replies.
4. **Orchestrator.** Delegation, memory of the current conversation, cancel and interrupt.
5. **Integrations.** Web agent, then Slack and tasks, each with its own permissions and confirmation rules.

Fast lane keeps working throughout, so nothing regresses.

## Risks

- Small models can mis-call tools; mitigated by typed args, the policy gate and step limits.
- Prompt injection from web and Slack content; mitigated by treating content as data and confirming writes.
- Latency and memory with several models; mitigated by one shared warm model first.
- Scope growth; mitigated by shipping one agent at a time behind evals.

## Decisions

- **First build:** Claude and Google become small named agents that clarify garbled dictation before acting. Same two actions as today; the orchestrator and web agent come later.

## Open questions

1. Is the first goal fixing misheard commands (clarification) or open-ended conversation?
2. Which integrations matter most first: Slack, web search, tasks?
3. Spoken replies, or on-screen only?
4. How much memory can the agent models use alongside everything else?
5. Should confirmation be spoken ("yes") or a click?
