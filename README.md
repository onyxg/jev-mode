# Jev MVP

A native macOS menu-bar voice shortcut with no-code routines and live diagnostics. Speech recognition and intent classification run locally. No OpenAI API, API keys, Node, or Python app dependencies.

## Screenshots

### Voice and Ollama controls

Configure wake phrases, speech timing, and local models, and start or stop Jev's Ollama server.

![Jev Voice settings with Ollama running, microphone off, wake phrases, and speech timing controls](docs/images/voice-controls.png)

### Per-skill confidence

Approve a skill's actions and set its minimum model confidence. The 72% value below is an editor example; the default remains 85%.

![Jev skill editor showing example phrases, a configurable confidence threshold, and an approved app action](docs/images/skill-confidence.png)

### Decision logs

Inspect the selected action, Choice and verification probabilities, effective confidence, and required threshold without executing it or enabling payload capture.

![Jev Activity view showing an inspected Open Google Chrome decision, its confidence scores, and the confidence-gate result](docs/images/activity-decisions.png)

## Start

Requires macOS 14+, Xcode command-line tools, and Ollama with local decision-model support (d3-mini Artemis was tested with Ollama 0.40.21; its model card requires 0.40.11 or newer). Apple Silicon is recommended.

```sh
# One-time local model setup, if not already done:
brew install ollama
# Start Ollama once to download the models:
OLLAMA_NO_CLOUD=1 OLLAMA_HOST=127.0.0.1:11434 ollama serve
# In another terminal (skip pulls if already installed):
ollama pull turintech/d3-mini-artemis:q5_k_s
ollama pull qwen3:1.7b

# From this folder:
bash scripts/build.sh
open dist/Jev.app
```

Click **Enable listening** and grant Microphone and Speech Recognition access. Jev preloads the decision model and, when text skills are enabled, the cleanup model before opening the microphone. If macOS lacks on-device speech support for the selected locale, Jev reports an error instead of using cloud speech. Try `en-US`; macOS may need to download speech assets first.

Version **0.4.0** uses **d3-mini Artemis** through local Ollama's `/v1/systemone` for skill and built-in routing, and **Qwen3 1.7B** through `/api/chat` only for conservative text extraction. The old Qwen *decision-model setting* is migrated automatically; custom decision settings are preserved but must support local System One decisions. This is a guarded trial: models can still misclassify, especially indirect speech. Use **Activity > Inspect only** to preview a command without actions. Keep high-impact Shortcuts disabled while experimenting.

### Start and stop Ollama from Jev

Version **0.4.1** adds **Voice > Local Ollama server** with live status, **Start Ollama**, **Stop Ollama**, and **Refresh status**. Start launches `ollama serve` with `OLLAMA_HOST=127.0.0.1:11434` and `OLLAMA_NO_CLOUD=1`, waits for a valid local health response, and warms the enabled models without turning on the microphone. **Enable listening** does the same automatically before requesting speech access. Models must already be installed; Jev never downloads them automatically.

**Pause listening** keeps the server and models available. **Stop Ollama** first pauses listening/cancels Jev's inference, then terminates only the exact child process Jev launched. **Quit Jev** also requests termination of that owned server. Existing Ollama instances (terminal, Ollama app, or Homebrew service) are reused, labeled **managed outside Jev**, and never stopped or adopted; Stop is disabled for them. To hand control to Jev, first stop that instance through its original owner. Other clients using a Jev-started server will also lose access when you stop it.

Jev looks for the executable at `/opt/homebrew/bin/ollama`, `/usr/local/bin/ollama`, then `/Applications/Ollama.app/Contents/Resources/ollama`. No shell commands or process-name-based killing are used. Missing installation, startup exits, readiness failures, and stop timeouts appear visibly. A force-kill or app crash cannot guarantee cleanup; a surviving server is treated as external after relaunch.

- Say **"Jev, open Chrome"** or **"Jev, open Slack"**.
- Say **"Jev, search Google for coffee near me"**. Searches open in your default browser.
- Hold **Right Option**, talk without the wake phrase, then release. Click **Allow global shortcut** and grant Input Monitoring in macOS settings for use outside Jev. You may need to reopen Jev. The settings window also has an on-screen hold-to-talk button.
- Use the menu-bar item to pause the microphone or reopen settings. Listening is off on launch; no login item is installed.

The app scans `/Applications` (including subfolders, excluding apps embedded inside app packages) and `/System/Applications`. **Refresh apps** after installing an app. Opening an already-running app activates it.

## Teach Jev a skill

Open **Skills > Add skill**. Give the skill a name, add example phrases (one per line, without “Jev”), and add ordered steps:

- **Open an app:** choose an installed application.
- **Open a website:** supply a complete `https://` or `http://` address.
- **Run a macOS Shortcut:** refresh the list and choose a workflow from the Shortcuts app.
- **Search a website with spoken text:** save a fixed HTTP(S) destination and query-parameter name, such as `https://www.google.com/search` and `q`; choose **Search query** input.
- **New Claude draft:** choose a default Claude destination and **Prompt draft** input. A Claude skill has exactly one draft step.

For example, create **Start workspace** with the phrase `start workspace`, an **Open an app > Windows App** step, and an optional existing connection Shortcut. Click **Save & approve skill**, then say **"Jev, start workspace"**. You can also use **Run skill** in the window without enabling the microphone.

The local d3-mini Artemis decision model receives your command plus the enabled skills' names and example phrases. It chooses one saved skill ID or no match; examples guide intent rather than requiring exact wording. Conversational filler and paraphrases can match, but recognition is probabilistic. Negated, ambiguous, unrelated, or multi-routine requests should return no match. A selected skill also requires a separate Noul yes/no check that the user directly requests that action now. **Both probabilities must reach that skill's minimum (85% by default)**; an uncertain selected skill blocks the command rather than falling through to another action. This is not a calibrated safety guarantee, and two questions to the same model are not independent safeguards. Only approve steps you are comfortable voice-triggering.

Version **0.4.2** adds **Skills > select a skill > Edit > Minimum model confidence**, configurable per skill from **1–100%** in whole-percent increments. Existing skills keep 85% without rewriting their definitions; **Reset to 85%** removes the override. Changes persist with the approved skill and apply to subsequent voice and Inspect-only decisions. The lower of Choice and verification, rounded down, must reach this minimum. A 100% threshold therefore requires both heads to return exactly 1.0. Lowering a threshold increases accidental-trigger risk; the editor warns below 85%. This does not change the model's chosen label, select a runner-up when it chooses none, bypass enabled-state/target/text-preservation checks, or change fallback built-in app/search thresholds (85%). **Run skill** is an explicit manual selection and bypasses model routing/confidence, as before.

The model never creates or edits the skill's actions. Only an enabled, saved ID can run, with its approved steps revalidated before execution. If no skill is selected, the existing built-in app/search classifier runs. Manual **Run skill** uses the explicitly selected skill without a classification call.

For recognized Google/Claude command framing, routing replaces the payload with a neutral spoken-text marker so instructions, questions, or negation *inside* the payload cannot become routing instructions. d3 still selects the saved ID; the text-skill Noul check verifies the service against the selected option. Other wording retains semantic routing over the complete command. Fixed routines retain their direct-request Noul check. Independent text-preservation and outer-framing checks must pass before any text skill executes; this does not make model scores a safety guarantee.

Steps run in order, stop on the first failure, and never retry automatically. All app references and Shortcut names are checked before steps begin. The **Cancel remaining steps** control stops the queue and terminates an active Shortcut CLI; it cannot undo actions already performed or guarantee a Shortcut's underlying automation has stopped. Each CLI operation times out after 60 seconds. A successful app launch, browser handoff, or Shortcut exit code is logged accurately, but **does not verify a login, loaded page, sent message, or any other app-specific result**.

Skills persist at `~/Library/Application Support/Jev/skills.json`, with up to 256 stored skills, 12 phrases per skill, and 20 steps per skill. **At most 254 skills can be enabled for routing**, leaving one of the decision API's 255 options for no action. Enabled routing descriptions must also fit a 32 KB catalog budget; oversized catalogs fail explicitly rather than silently dropping skills. Large catalogs take longer and may reduce classification quality. Saving is atomic. Invalid, corrupt, or unsupported files produce a visible error and are never silently reset. Use **Reload skills** after repairing the file. Edits take effect without rebuilding or retraining.

Saving approves the selected steps. Shortcuts can have substantial side effects and may require their own macOS permissions. Do not store passwords or tokens in phrases, URLs, or Shortcut names. This version does not retrieve credentials, automate MFA, or log in to remote desktops on its own.

## Spoken queries and Claude drafts

The first 0.4 launch adds **Google Search** and **New Claude chat** once, without replacing existing definitions. Edits and deletions survive reloads and restarts. A conflicting user-defined name/phrase produces a visible installation error rather than overwriting it. Existing v1 skills migrate to v2 on save, with a private `skills-v1-before-text-input.json` backup beside the file. The old app cannot read new step types; retain that backup if reverting.

Try:

- **"Jev, Google coffee shops near me"**: searches the cleaned query in your default browser.
- **"Jev, Claude explain database indexes"**: opens `https://claude.ai/new`, **replaces the clipboard** with the cleaned prompt, and explicitly tells you to paste and review it.
- **"Jev, desktop Claude explain database indexes"**: hands a draft link to Claude Desktop chat.
- **"Jev, code Claude help me write a unit test"**: hands a draft link to the **Code section of Claude Desktop**, not terminal Claude Code.

Only a leading `desktop Claude` or `code Claude` modifier overrides the saved default. **"Claude explain desktop code examples"** keeps the default target. No target fallback, folder/file parameters, keystrokes, automatic sending, or coding-task execution are added. Missing prompts block visibly rather than opening an empty chat. **Run skill** asks for text; use a single line.

Qwen runs with thinking off, temperature zero, and a JSON schema constrained to approved, exact source spans (plus an empty-input response). It chooses the query/prompt span, not new prose. Names, numbers, quoted text, operators, negation, case, and punctuation are preserved; only leading command/filler framing and an explicit trailing Google destination can be removed. Internal fillers remain. Empty, malformed, changed, or ambiguous output fails closed; no generated query, URL, or fallback model is substituted. Queries are limited to 1000 characters, prompts to 1500, and the complete command to 1500.

The overlay shows the cleaned text and separate decision/cleanup timings. Detailed Activity content remains opt-in. All parameterized URLs and Claude availability are checked before any skill step starts. **Inspect only never opens destinations or writes the clipboard.** Google receives executed queries; Claude drafts can enter application history/sync even without generation. Website drafts are not claimed to be prefilled: web support was unverified behind login, so the approved clipboard flow is explicit.

Desktop adapters use Anthropic's documented `claude://claude.ai/new?q=...` and `claude://code/new?q=...` contracts, handed specifically to the installed Claude bundle. The registered handler and URL construction are verified; **actual composer prefill on the installed Claude version is not yet verified**. A successful handoff is not reported as composer verification.

Action-free live checks on this Mac passed **25/25 mixed text/fixed-skill cases**, including quotes, operators, negation inside prompts, instruction-like payloads, target modifiers, empty inputs, and rejected outer negation/reported speech. Existing fixed-skill and built-in suites passed 12/12 and 11/11. These synthetic checks informed prompt changes; they are not independent accuracy estimates. After matching Qwen's warm-up context to inference, final warmed release routing was roughly 0.7–1.1 seconds, plus roughly 0.12–0.37 seconds for cleanup. Cold starts and larger catalogs take longer.

## Activity & Debug

The **Activity** tab shows the **selected skill/action name and ID**, raw **Choice** and **verification** probabilities, **effective confidence**, the **required per-skill threshold**, and confidence/policy rejection reasons. Decision evidence is visible in the list and selected-event pane and is included as structured `decision` metadata in JSON exports, **without enabling payload capture**. The effective action score is the lower head probability, rounded down; a lower-threshold selection never falls back to another action if its gate fails. Manual selection and empty catalogs explicitly show no model score.

When the model chooses **none**, Activity shows its selected-option probability, up to three named alternatives with their Choice scores, and whether built-in routing follows. System One supplies probabilities, **not a textual rationale**: Jev reports that limitation rather than inventing why the model rejected a particular tool. Verification is not run for none. Passing confidence is labeled as a candidate, not an execution approval: subsequent policy, cleanup, and preflight failures have their own visible rejection events. Detailed service/step error payloads remain opt-in.

Activity also shows API starts/completions, HTTP status, byte counts, request timing, policy results, and each step's outcome. Events share a run ID so related operations can be followed. Filter the list, show warnings/errors only, or follow the latest event.

**Inspect only** accepts a typed command without enabling the microphone and runs routing, local model decisions, text cleanup, destination validation, and Shortcut-name preflight **without executing any skill steps or built-in actions**. It may call the local Ollama API or list local Shortcuts. It does not write the clipboard. This is useful for reproducing intent errors.

By default, only operational metadata (including configured tool names/IDs, model scores, thresholds, alternatives, and policy reasons) is retained, in a rolling **300-event in-memory buffer**. Command transcripts, queries/prompts, and API bodies are not included in decision metadata. **Capture command & API content** explicitly opts into detailed command text and request/response inspection. Common credential fields, bearer tokens, API-key patterns, and sensitive URL query parameters are redacted; **arbitrary secrets inside free text cannot be reliably detected**. Keep passwords out of commands and tool names, and review exports before sharing.

Detailed payloads are capped at 16 KiB per event; payloads larger than 64 KiB are omitted before parsing. Turning capture off removes retained payloads. **Clear** removes retained events; future events still appear. Nothing is written to a log file automatically. **Export** explicitly saves the retained events as JSON, including any opted-in details still present. Capture is off again after restarting Jev.

## Wake phrase and responsiveness

Settings accept comma-separated phrases, defaulting to `Jev, Jeff, Jeev` because speech recognition can spell the name differently. These are **transcript-matched wake phrases**, not a trained acoustic wake-word model: macOS speech runs continuously while listening, using more energy than a dedicated keyword detector. Only text following the wake phrase is sent to local intent classification. Incidental background occurrences can trigger commands; pause listening for sensitive conversations.

Hands-free commands finish after roughly 900 ms without detected voice activity and at least 450 ms of stable text. A final speech result alone does not execute the command: recognition restarts and keeps the unfinished command so you can continue speaking. Repeated leading wake phrases such as “hey Jev, Jev” are ignored. Saying only the wake phrase waits for a command for up to 15 seconds. Hold-to-talk still submits on release.

The voice-activity guard uses microphone energy, not a separate model. Quiet speech may be missed; sustained background noise may delay completion, and pauses longer than the quiet gap can still end a command. Use hold-to-talk for long, hesitant commands or noisy rooms. The model stays warm for 30 minutes. The overlay displays the heard text, model choice, and actual local decision round-trip milliseconds, including verification, HTTP, and decoding. For a selected action, the displayed conservative percentage is the lower of Choice and Noul probabilities, rounded down, not the API's entropy-based `confidence` or calibrated correctness. Cold starts are slower; no fixed latency is promised.

In **Voice**, tune **Quiet gap before running** (0.5–2 seconds) and **Microphone activity threshold** (−55 to −20 dBFS), then **Save settings**. The live meter shows microphone energy while listening. Lower thresholds detect quieter speech; higher thresholds reject more noise. Jev uses the greater of your configured threshold and an adaptive noise-floor threshold. Defaults are 0.9 seconds and −42 dBFS. The quiet gap is measured since the last detected voice activity, not since you started the command; long searches can continue while you talk.

The fallback built-in intents remain `open_app`, `search_google`, and `none`. App IDs are constrained to the scanned catalog and independently checked against the explicitly spoken app name; shortened aliases must be unique. Built-in search terms are extracted directly from the complete transcript after a supported prefix; saved text skills use Qwen's constrained extraction described above. Both Choice and Noul probabilities must reach 85%; malformed decisions do not run. No model output is ever executed as shell, AppleScript, code, or a model-selected URL. Confidence is an **uncalibrated model estimate**, not a safety guarantee. Apps still have their normal side effects when launched.

The policy deliberately accepts direct commands, not open-ended conversation: `open/launch/start/activate <app>`, `switch to <app>`, `bring up <app>`, `search Google for <query>`, `search for <query>`, or `Google <query>`. Leading “please”, “can you”, “could you”, and “would you” are accepted. Use the actual installed app name; Chrome, Teams, Brave, and VS Code also have common shortened aliases.

The built-in classifier receives only app candidates explicitly mentioned in the command, rather than the whole app catalog. Saved skills are selected semantically by a separate constrained decision call before this built-in path; only enabled skill names, IDs, and examples are included, never their step targets.

## Privacy and runtime

- Speech explicitly requires on-device recognition. No audio files are created. Command text is retained in diagnostics only after explicit payload opt-in and is written to disk only if you export it.
- The intent endpoint is fixed to `127.0.0.1:11434`; HTTP redirects and proxies are disabled. Cloud-named and remote-backed Ollama models are rejected. Run Ollama with `OLLAMA_NO_CLOUD=1` to disable its cloud features too.
- Google receives the search text when a search runs. Saved website steps, launched apps, and approved Shortcuts retain their normal network behavior.
- Microphone input is paused while deciding/executing. Wake phrases spoken during that interval are not queued.
- Model installation, macOS speech asset installation, and initial tooling installation need internet.
- The global shortcut observes modifier-key changes, not typed character events. Jev itself needs no Accessibility, screen-recording, or browser automation permission. A user-selected Shortcut may need additional permissions.

## Develop / verify

```sh
swift test
swift run jev-probe catalog
swift run jev-probe open Chrome
swift run jev-probe search Google for coffee near me
swift run jev-probe --self-test
swift run jev-probe --skill-self-test
swift run jev-probe --text-skill-self-test
```

`jev-probe` uses the real local model and policy but **never executes** the selected action.

The app is locally ad-hoc signed, not notarized. Rebuilding can cause macOS to request permissions again. Keep the bundle at a stable path when using it day-to-day. Launch the `.app`, not the bare Swift binary, so permission usage descriptions are available.

## Jev-Tiny / MLX experiment

An isolated, action-free audio benchmark lives in `experiments/jev-tiny/evaluate.py`. It does **not** replace the app's runtime. The `.venv-mlx` environment uses Python 3.12 and `mlx-vlm==0.8.3`; `experiments/jev-tiny/requirements.lock.txt` records the tested dependency versions. The pinned original model checkpoint is `FunAudioLLM/Qwen-Audio-3.1-Jev-Tiny` at revision `63057b786f90c0faf5a98ffaa285e05c9bb76a5d`, cached locally by Hugging Face. Its weights are CC BY-NC-SA 4.0 (non-commercial).

```sh
# Recreate the isolated environment if needed:
uv venv --python 3.12 .venv-mlx
UV_HTTP_MULTIPLEXING=false uv pip install --python .venv-mlx/bin/python \
  -r experiments/jev-tiny/requirements.lock.txt
HF_HUB_DISABLE_TELEMETRY=1 .venv-mlx/bin/python -c \
  'from huggingface_hub import snapshot_download; snapshot_download("FunAudioLLM/Qwen-Audio-3.1-Jev-Tiny", revision="63057b786f90c0faf5a98ffaa285e05c9bb76a5d")'

# Offline inference, synthetic speech, no microphone use or action execution:
.venv-mlx/bin/python experiments/jev-tiny/evaluate.py --verify

# Optionally classify an existing local WAV (never uploaded):
.venv-mlx/bin/python experiments/jev-tiny/evaluate.py --audio /absolute/path/command.wav --verify
```

The benchmark synthesizes 12 phrases in two installed macOS voices (Samantha and Karen), each evaluated with both candidate orders: **48 decisions from 24 clips**, not 48 independent human recordings. It compares start-workspace, focus-mode, and no-action intents, including negation, hypothetical questions, unrelated requests, and multiple routines. It also checks one speech clip versus a generated silent clip using the Noul yes/no head. Synthetic WAV files and full probabilities are retained under the ignored `experiments/jev-tiny/results/` folder; `report.json` is overwritten on each run. No private microphone audio is recorded, uploaded, or used.

Observed on this Mac, 2026-12-09: approximately **31 ms median warm Choice inference**, about **1.25 seconds model loading**, and **258 ms first inference** with warmed Metal compilation caches (the first-ever inference was about 3.16 seconds). This is complete-clip inference, not an end-to-end live-microphone latency measurement. The checkpoint supports **64 choices**, not 256.

Raw Choice selected the expected label in **20/48** decisions and failed all no-action examples, sometimes with high probabilities. Adding a separate Noul request check with both probabilities required to exceed 0.85 improved that to **35/48**, but still allowed **9 false actions** and missed **4 legitimate requests**. Changing candidate order flipped the selected label on 3 of 24 clips. The speech/silence smoke test returned speech probabilities of approximately 0.975 and 0.008, respectively; this does not establish real-world VAD accuracy.

**Conclusion:** MLX execution works and warm inference is fast, but this zero-shot setup is not reliable enough to authorize actions. No app integration was enabled. The probabilities are not calibrated and cannot replace independent safeguards. Real microphone data, task-specific evaluation/training, and robust rejection are needed before deployment.

## d3-mini Artemis / Ollama experiment

`experiments/d3-mini/evaluate.py` tests **text** routing through local Ollama's `POST /v1/systemone`, not chat completion. It uses only Python's standard library. The approved `turintech/d3-mini-artemis:q5_k_s` model is installed locally (about 3.3 GB; Apache-2.0). This benchmark is separate from the version 0.3.0 Swift integration: the app uses revised prompts, saved-skill examples, only mentioned app candidates, and existing independent app/search execution policy. The benchmark results below describe the original experimental setup, not the deployed app.

```sh
# Download if not already installed:
OLLAMA_NO_CLOUD=1 OLLAMA_HOST=127.0.0.1:11434 \
  ollama pull turintech/d3-mini-artemis:q5_k_s

# Run all suites using the existing Python environment:
.venv-mlx/bin/python experiments/d3-mini/evaluate.py

# Optionally select suites and preserve a separate report:
.venv-mlx/bin/python experiments/d3-mini/evaluate.py --suite challenge \
  --output experiments/d3-mini/results/challenge-report.json
```

The client uses a fixed loopback endpoint, disables proxies and redirects, rejects remote-backed models, and validates returned selections and probabilities. It scans `/Applications`, including nested app folders, reading each app's `Info.plist` without traversing bundle contents, and constructs synthetic workspace/focus skills. It never reads saved skills, captures audio/screenshots, launches apps, runs skills, or executes model output. Search cases test routing, **not query extraction**. Quit, click, and the synthetic disabled End work routine are deliberately unsupported.

Measured on this Mac on 2026-12-09 with Ollama **0.40.21** and model manifest digest `50fd82d0fe1d7cce7d30855d97af5ce5f4f464759807a3cd4260611cebdbd823`:

| Suite | Cases / decisions | Raw correct | Guarded correct | Guarded false actions / misses | Warm Choice median |
| --- | --- | --- | --- | --- | --- |
| Skills, same 12 texts as Jev-Tiny | 12 / 24 | 23/24 | 20/24 | 0 / 4 | 234 ms |
| Installed apps (22 app options + none) | 18 / 36 | 33/36 | 36/36 | 0 / 0 | 774 ms |
| Skills + apps + Google search + none | 33 / 66 | 56/66 | 62/66 | 0 / 4 | 809 ms |
| Additional mixed-intent challenge cases | 24 / 48 | 34/48 | 42/48 | 2 / 4 | 785 ms |

These are **174 decisions across 87 suite cases, containing 78 distinct text strings**: each case is evaluated with forward and reversed candidate orders, and some text occurs in several suites. They are not independent human recordings. The first three suites are in `results/report.json`; the subsequent challenge run is in `results/challenge-report.json`. Running the default command again overwrites `report.json` with all four suites. Reports include catalog/options, model metadata, every selection, full probabilities, verification results, timings, and summaries. Results are ignored by Git.

The exploratory guard requires both the selected option's probability and a separate Noul yes/no verification probability to be at least **0.85**. Its prompt and thresholds were unchanged for the subsequent challenge run. Overall: **146/174 raw correct**, with **28 false actions**; **160/174 guarded correct**, with **2 false actions** and **12 missed requests**. No wrong-target selection occurred on the positive cases in this small corpus. Reversing options flipped 4 of 87 raw decisions.

The remaining guarded false action was **"My colleague told me to open Slack."** in both option orders: Choice probability was approximately 0.998 and Noul verification approximately 0.944, despite no direct request to act. The guard also rejected legitimate requests such as "Start workspace." Other raw failures included quoted commands, explanatory questions, and classifier-instruction injection. This is a material improvement over the audio smoke test, but not a direct apples-to-apples comparison: inputs, prompts, and option sets differ.

Warm positive-request latency including the additional verification call was approximately **434 ms for skills**, **972 ms for apps**, and **1,007 ms for mixed routing** (976 ms in the challenge run). This excludes speech recognition and action execution. The benchmark's first measured request was already warm, not a cold-load measurement. Model choice probabilities and Ollama's entropy-based `confidence` are different quantities; neither is calibrated correctness on our commands. A second question to the same model is not an independent safety guarantee.

**Evaluation conclusion:** do not enable unrestricted actions. Version 0.3.0 subsequently adds a guarded live trial at the user's request, retaining independent app/search policy, saved target validation, and separate request verification. Its revised prompts passed the small action-free Swift built-in and synthetic skill probes, including the reported-speech examples, but that is not proof of general reliability. Broader real-transcript evaluation and clarification for uncertain/indirect speech remain necessary.

Primary references: [Ollama System One API](https://docs.ollama.com/api/systemone), [original d3-mini model](https://huggingface.co/vllm-sr/d3-mini), and [Artemis model/runtime notes](https://huggingface.co/turintech/d3-mini-Artemis-GGUF).

## Deliberately outside this MVP

App quitting, browser navigation/tab/scroll controls, clicking page elements, free-form multi-action commands outside saved skills, custom acoustic wake-word training, and launch-at-login are not implemented. Screenshot/vision models, MCP execution, vault integration, automatic MFA, and autonomous recovery remain deferred.
