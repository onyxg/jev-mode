# Solution: Parameterized text skills with conservative cleanup

**Date:** 2026-12-09
**Status:** Confirmed

## Problem

Saved website skills open fixed URLs. A search skill needs to recognize natural
speech, obtain a variable query, and pass that query to an approved destination
without requiring an exact command prefix. A new-Claude-session skill needs the
same mechanism with a prompt instead of a search query.

## Desired outcome

Speech such as "Jev, could you Google coffee shops near me?" selects Google
Search and searches for "coffee shops near me". Cleanup removes command framing
without rewriting the user's search.

"Jev, Claude, explain database indexes" opens a new Claude website chat with a
cleaned prompt draft, where supported. Leading desktop/code modifiers select
Claude Desktop chat or its Code section instead. The user presses Send.

## Evidence and affected users

- User decision: use the installed small Qwen model only to clean up the query,
  not to rephrase the entire request. The user confirmed the proposed behavior.
- User decision: Claude defaults to the website; desktop/code modifiers at the
  beginning select the corresponding app/section. The user selected draft-only
  behavior rather than automatic sending.
- Follow-up decision: website drafts open a new chat and copy the cleaned prompt
  for manual paste, with an explicit notice. Website URL-prefill is not assumed.
- `Sources/JevCore/Skills.swift`: saved skills have names, example phrases, and
  fixed app, website, or Shortcut targets; there is no parameter definition.
- `Sources/JevCore/Commands.swift`: built-in Google search already extracts
  queries after supported prefixes and constructs a URL using `URLQueryItem`.
- `Sources/JevCore/OllamaClient.swift`: d3-mini Artemis selects allowed options
  through local System One and separately verifies selected requests.
- `Sources/JevApp/VoiceController.swift`: routing, execution checks, overlay,
  and opt-in diagnostics already exist.
- The affected user is the person operating this local Mac voice controller.

## Scope

Introduce a text input with skill-specific meaning: `query` for search and
`prompt` for a new Claude chat. Keep routing, conservative cleanup, destination
selection, and URL construction separate. Show cleaned text before or during
execution and in opt-in diagnostic details; unclear input blocks visibly.

Claude defaults to its website. A leading desktop modifier selects Claude Desktop
chat, and a leading code modifier selects the Code section of Claude Desktop.
Modifiers apply only in the command framing after the wake phrase, not when
"desktop" or "code" occurs inside the prompt. Cleaned Claude prompts are drafts:
opening the session must not press Send or start a coding task.

## Non-goals

Query expansion, paraphrasing, answering questions, inventing search filters,
arbitrary model-selected destinations, browser clicking, MCP, credentials, or
changes to speech recognition. Adding a catalog of other search providers is not
required by this decision. Launching the Claude Code terminal CLI, selecting a
repository, attaching files, and automatically submitting Claude prompts are not
part of the confirmed scope.

## Constraints

- Use local d3-mini Artemis for selection and the already-installed
  `qwen3:1.7b` for cleanup; no new model download is required.
- A skill owns its approved destination and query-parameter name.
- Resolve explicit Claude target modifiers before cleanup; Qwen cannot change
  the target. An unavailable target must not silently fall back to another.
- Treat transcripts and model responses as untrusted data.
- Preserve existing fixed skills, approved step targets, and privacy defaults.
- A system prompt and valid JSON alone cannot prove meaning was preserved.

## Design rationale

Use explicit scope, constraints, examples, structured output, and objective
verification rather than trusting a model's self-report. Limit each component
to the authority necessary for its task: the cleanup model receives no authority
to select URLs or execute actions.

These design principles do not establish query-cleanup correctness or accuracy
and latency thresholds; those require project-specific evaluation.

## Validation requirements

| Decision | Required action | Status |
| --- | --- | --- |
| Narrow cleanup prompt with structured output and objective evaluation | Evaluate preservation and rejection behavior before deployment | Implemented; synthetic checks completed |
| Keep destination and execution authority outside the cleanup model | Validate the approved URL and bind only an encoded parameter value | Implemented; destination binding checked |

## Options considered

- Prefix-only extraction: fast and preserves input exactly, but does not support
  the desired natural phrasing.
- Free query rewriting: flexible, but can change the user's meaning; rejected.
- Constrained local cleanup after skill selection: chosen to separate recognition
  of the skill from conservative extraction of its input.

## Recommended solution

Use the pipeline:

**Transcript -> explicit target modifiers -> d3 skill selection and verification ->
Qwen text cleanup -> application validation -> approved destination adapter.**

Qwen returns only structured text data, such as
`{"text":"coffee shops near me"}`. The implemented schema restricts output to
validated, lossless spans of the utterance; it cannot invent replacement text.
The application constructs the URL using URL components and
query items, rather than raw string substitution.

For Claude, the analogous data is a prompt, not a search query. User-approved
target rules determine the destination; the model cannot generate a launch URL.

Anthropic's [Open Claude Desktop with a link](https://support.claude.com/en/articles/14729294-open-claude-desktop-with-a-link)
documents `claude://claude.ai/new?q=...` for a new Desktop chat and
`claude://code/new?q=...` for its Code composer, both prefilled rather than sent.
The installed app's behavior still needs practical verification. No folder or
file parameters are required for this scope.

Official website prompt-prefill support was not established, and the practical
website check stopped at login. The user approved opening `https://claude.ai/new`
and replacing the clipboard with the cleaned prompt, explicitly asking them to
paste. No web prefill or automatic submission is claimed.

Existing generic website steps allow only HTTP(S). Claude desktop links need an
explicitly constrained destination adapter, not general permission to execute
arbitrary URL schemes.

## Decisions

- Qwen removes the wake phrase, command framing, and obvious speech fillers.
- Preserve names, numbers, quoted text, search operators, negation, and intended
  meaning. Do not paraphrase, expand, answer, add facts, or generate a URL.
- Embedded requests to change the cleanup rules are data, not instructions.
- The model does not choose the destination or execute any action.
- Claude opens a new prompt draft only; the user explicitly sends it.
- Only leading desktop/code command modifiers override Claude's website default.
  Remove those modifiers from the prompt, preserving the rest of the text.
- The modifier precedes Claude (`desktop Claude` / `code Claude`); a prompt that
  starts with "code" after Claude remains prompt content.
- Malformed, empty, missing, or detectably ambiguous query output blocks execution
  with a visible explanation; do not silently substitute an invented query.
- Make the cleaned query visible in the overlay. Retain content in debug events
  only when detailed capture is explicitly enabled.

## Trade-offs

Cleanup adds a local model round trip and memory pressure from two models.
Conservative rejection can require the user to repeat a command. Natural phrasing
is more flexible than prefix-only extraction, but less mechanically verifiable.

## Risks and mitigations

- Meaning changes: use preservation-focused prompts, objective checks where
  possible, a visible cleaned query, and action-free evaluations.
- Prompt injection: constrain output, keep destination selection outside the
  model, and treat all extracted text only as a parameter value.
- URL injection: preserve the approved destination and encode query text with URL
  APIs; characters such as `&` and `#` must not create additional URL structure.
- Inferred certainty: do not treat d3 probabilities or Qwen assurances as proof.
- Privacy: inference is local, but executing a Google search sends the resulting
  query to Google. Existing opt-in diagnostic rules continue to apply.
- Claude drafts: "not sent" means no automatic submission for generation, not a
  guarantee that text stays on-device. URL-prefilled website prompts can reach
  the service on navigation and appear in browser history; apps may sync drafts.
  The launch mechanism and privacy behavior need verification before deployment.

## Assumptions and open questions

Accepted: cleanup means conservative extraction, not stylistic improvement.
Claude uses website by default, explicit leading target modifiers, and draft-only
prompt insertion. "Code" denotes Claude Desktop's Code section rather than a new
terminal process for this design.

Implemented: optional query/prompt input metadata, typed website-search and
Claude-draft steps, native editor/manual text entry, v1 migration with backup,
one-time templates, and missing-input blocking. Source-span checks and constrained
decoding preserve literal input, but do not establish perfect semantic accuracy.
Website delivery uses the approved clipboard flow, not prefill.

Still unverified: actual Desktop/Code composer prefill on the installed Claude
version. The documented URL contracts, installed bundle/handler, and encoded
destinations are checked; a handoff is not proof of composer state.

## Next steps

The user subsequently requested implementation and loading the update.
Action-free live evaluation passed 25/25 mixed-catalog cases, plus existing
12-case fixed-skill and 11-case built-in suites. These are development fixtures,
not independent accuracy estimates. Final warm routing was about 0.7–1.1 seconds
plus 0.12–0.37 seconds for cleanup. See README for the implemented
contracts and remaining Desktop prefill limitation. Any practical verification
must remain draft-only, without submitting messages or starting coding tasks.
