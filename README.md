# JobPilot

JobPilot is a local-first macOS workspace for planning a job search with an AI assistant. It is a native SwiftUI app with streaming chat, Stop / Retry, explicit approval before a sensitive tool call, Settings, SQLite persistence, and **free or bring-your-own-key (BYOK) live providers** alongside the offline mock agent.

**Version 0.3.0 (build 3)** adds **live tool calling** on top of the v0.2 providers: public job-board search (Remotive + Arbeitnow), resume tailoring, local application packages, approval-gated submission, a stdio/HTTP **MCP client**, and the `skills/job-search` playbook. Chat still defaults to the offline mock agent, which makes no network calls.

---

## Quick start

Run from the `JobPilot/` folder:

```bash
cp .env.example .env    # optional; a clean .env is already present in this workspace
./scripts/build.sh      # compiles Swift and assembles dist/JobPilot.app
./scripts/run.sh        # builds, stops any older instance, and opens the app
./scripts/test.sh       # compiles and runs the 115-test Core suite
```

To chat with a real model, either edit `.env` (`JOBPILOT_LLM_PROVIDER` plus a key) and run `./scripts/run.sh`, or open **Settings → Providers** (`⌘,`) and pick a provider, model and key there:

```bash
# Option A: edit .env
JOBPILOT_LLM_PROVIDER=openrouter
OPENROUTER_API_KEY=sk-or-...

# Option B: pass keys for one launch (the shell environment reaches the app started by ./scripts/run.sh)
OPENROUTER_API_KEY=sk-or-... ./scripts/run.sh
```

Make targets wrap the same scripts:

```bash
make build   # ./scripts/build.sh
make run     # ./scripts/run.sh   (pass --no-build to skip rebuilding: ./scripts/run.sh --no-build)
make test    # ./scripts/test.sh
make clean   # removes .build/ and dist/
```

**Requirements:** macOS 12 Monterey or later and the Xcode Command Line Tools (`xcode-select --install`). No full Xcode install, project file, package manager, or third-party dependency is needed.

The built app is `dist/JobPilot.app` (bundle ID `com.jobpilot.macos`, version `0.3.0`, build `3`). `build.sh` ad-hoc codesigns it for local use; it is not Developer ID signed or notarized.

---

## Toolchain: Command Line Tools only (no `.xcodeproj`)

This project was developed and verified on **macOS 12.7.6 (Intel x86_64) with Swift 5.7.2** from `/Library/Developer/CommandLineTools`. On that setup:

- There is no full Xcode, so `xcodebuild` and `xcodegen` are unavailable.
- XCTest is not shipped with the Command Line Tools.
- SwiftPM is broken (`no such module 'PackageDescription'`), so the project deliberately has **no `Package.swift`** and is not built with `swift build`.

Instead:

- `scripts/build.sh` compiles `Sources/Core` + `Sources/App` directly with
  `swiftc -parse-as-library -O -target <arch>-apple-macos12.0 -lsqlite3`, then assembles
  `dist/JobPilot.app` by hand (`Contents/MacOS/JobPilot`, `Contents/Info.plist`, `Contents/PkgInfo`,
  `Contents/Resources/JobPilot.env`) and ad-hoc signs it with `codesign --sign -`.
- `scripts/test.sh` compiles `Sources/Core` + `Tests` into `.build/JobPilotTests` and runs it.
  Tests use a small built-in XCTest-free harness (`Tests/TestHarness.swift`, `@main TestMain`).
- The UI sticks to **macOS 12-compatible APIs**: `ObservableObject` / `@Published`, `NavigationView`,
  a custom `NSTextView`-backed composer, the SwiftUI `Settings` scene, and an availability-gated
  Settings-window opener (`#available(macOS 13.0, *)` with a macOS 12 fallback).

If you later install full Xcode, you can create a normal app target from the same sources (and replace
the script/harness setup with XCTest and a proper project); the sources are plain Swift files.

---

## Providers and BYOK

Pick a provider in `.env` or in **Settings → Providers**. The provider, model and base URL are
non-secret preferences (stored in `UserDefaults`); keys are never stored there. A change applies to the
next message you send — no restart needed — because each run reads the current provider snapshot.

| Provider | `JOBPILOT_LLM_PROVIDER` (aliases) | Default model | Base URL | Key variable |
| --- | --- | --- | --- | --- |
| Offline mock agent | `mock` (default) | — | — | none |
| Google Gemini | `gemini` (`google`, `google-gemini`) | `gemini-helium` | `https://generativelanguage.googleapis.com/v1beta/openai` | `GEMINI_API_KEY` |
| OpenRouter | `openrouter` | `openrouter/free` | `https://openrouter.ai/api/v1` | `OPENROUTER_API_KEY` |
| OpenCode | `opencode` (`opencode-go`, `opencode-zen`) | `deepseek-v4.1-flash` | `https://opencode.ai/inference/go/openai/v1` (editable) | `OPENCODE_API_KEY` |
| Custom (BYOK) | `custom` (`byok`, `openai-compatible`, `openai_compatible`) | required in Settings | your endpoint (editable) | `JOBPILOT_LLM_API_KEY` (optional for local servers) |

**What each option is for**

- **Mock agent** — the default. Streams scripted replies locally, needs no key or network, and drives
  the `/tool` approval and `/fail` demos. Everything in the Phase 1 feature list below still works.
- **Google Gemini** — free-tier models through Gemini's OpenAI-compatible endpoint. Create a key in
  Google AI Studio (`https://aistudio.google.com/apikey`). Suggested models in Settings:
  `gemini-helium`, `gemini-3.8-flash`, `gemini-3.6-flash`, `gemini-3.5-flash-lite`,
  `gemini-3.1-flash-lite`; any Gemini model ID can be typed. Free-tier availability varies by model.
- **OpenRouter** — free models through `https://openrouter.ai/api/v1`. Create a key at
  `https://openrouter.ai/keys`. `openrouter/free` auto-routes across available free text models;
  suggested slugs include `recursive/flint-v1.1:free`, `z-ai/glm-5.3:free`,
  `nvidia/nemotron-3.5-super-vl:free`, `google/gemma-4-31b-it:free`; any slug works (free models
  usually end in `:free`).
- **OpenCode** — OpenCode Go or Console inference. Create a key in the OpenCode Console
  (`https://opencode.ai/console`). The base URL is editable: the default is the Go endpoint
  (`https://opencode.ai/inference/go/openai/v1`); the Console endpoint is
  `https://opencode.ai/inference/openai/v1`. Go requires a stable session header per conversation
  (`x-opencode-session: <conversation UUID>`), which JobPilot sends. Suggested model IDs:
  `deepseek-v4.1-flash`, `glm-5.3`, `glm-5.3-flash`, `kimi-k3`, `minimax-m4`, `gpt-5.6-luna`,
  `claude-haiku-5-5`, `qwen3.8-max`; the catalog changes, so any model ID can be typed.
- **Custom (BYOK)** — any OpenAI-compatible `/chat/completions` endpoint (Groq, Together, a local
  Ollama / LM Studio server, a gateway, …). Enter the base URL (with or without a trailing
  `/chat/completions`; JobPilot appends it when missing), the model ID, and optionally a key. Local
  endpoints do not require a key.

### Configuring a key (BYOK)

There are two ways to supply a key; **both are optional** and can be combined:

1. **`.env` or process environment** (for example `OPENROUTER_API_KEY=...`). `scripts/run.sh` tells
   the app where `.env` lives at runtime (`open --env JOBPILOT_ENV_FILE=...`) and `.env` keys never
   enter `dist/JobPilot.app`. Variables exported in your shell before `./scripts/run.sh` also reach
   the app. Edit `.env` and relaunch — no rebuild is needed.
2. **Settings → Providers** — paste a key into the masked field and press **Save key**. It is stored
   in your **login Keychain** (service `com.jobpilot.macos.provider-keys`, account
   `provider.<provider>`), never in `UserDefaults`, SQLite, `.env`, or the app bundle. The UI only
   ever shows whether a key is saved and where it comes from; the saved value is not displayed again.

**Key precedence:** a key saved in the Keychain overrides the `.env`/environment key for that
provider. **Remove** deletes the Keychain item and falls back to the `.env`/environment key if one is
set. Saving a blank value also removes the saved key. **Reset provider to .env defaults** restores
the provider, model and base URLs from `.env` while keeping saved keys.

Keys are redacted from error messages and `AppConfig` descriptions, and `scripts/build.sh` bundles
only a non-secret whitelist into `JobPilot.env`, refusing to copy anything that looks like a secret.

### How live requests work

- `POST {baseURL}/chat/completions` with JSON `{ "model", "messages", "stream": true }`. Messages are
  the system prompt, the conversation's prior user/assistant turns (blank turns skipped), then the
  new prompt.
- Headers: `Content-Type: application/json`, `Accept: text/event-stream, application/json`,
  `User-Agent: JobPilot/0.2 (macOS)`, and `Authorization: Bearer <key>` when a key is set.
  OpenRouter requests also send `X-Title: JobPilot`; OpenCode requests send
  `x-opencode-session: <conversation UUID>`.
- **Streaming:** Server-Sent Events are read incrementally from the raw response bytes (lines are
  split locally so blank event separators are never lost), and only `choices[].delta.content` is
  emitted as reply text. `reasoning`, `reasoning_content`, `reasoning_details`, tool-call deltas and
  usage are ignored. Multi-line `data:` payloads, `[DONE]`, and array-shaped text content are
  supported.
- **Non-stream fallback:** if a compatible server replies with a plain JSON completion (or SSE
  without an `event-stream` Content-Type), the single `choices[0].message.content` body is used.
- **Empty reply:** a run that finishes without any text shows a failure message such as
  “OpenRouter returned an empty reply. Try again, or pick a different model in Settings → Providers.”

### Error handling

Failures appear as an inline callout on the assistant reply and can be retried; your message is never
lost. Messages include the provider name and HTTP status, and any occurrence of the API key in the
detail is replaced with `[redacted]`:

| Condition | What you see |
| --- | --- |
| 401 | `… rejected the API key (401): <detail>. Check the key in Settings → Providers.` |
| 403 | `… denied access (403): <detail>. Check your key, plan or model access in Settings → Providers.` |
| 404 | `… returned 404: <detail>. Check the model name and base URL in Settings → Providers.` |
| 429 | `… rate-limited this request (429): <detail>. Free tiers have usage limits — wait a moment and Retry, or switch models.` |
| 400 / 422 | `… rejected the request (<status>): <detail>.` |
| 5xx | `… is having trouble (HTTP <status>): <detail>. Try again shortly.` |
| Offline / timeout | `Couldn't reach … Check your internet connection and Retry.` / `… took too long to respond. …` |
| Missing config | Shown before any request: e.g. `No OpenRouter API key is set. Add one in Settings → Providers, or set OPENROUTER_API_KEY in .env and launch with ./scripts/run.sh.` |

**Stop** cancels the in-flight URL loading task and keeps the partial reply; it can then be retried.

---

## Configuration (`.env`)

Copy `.env.example` to `.env` and edit as needed. `scripts/build.sh` copies **only** the whitelisted
non-secret `JOBPILOT_*` keys from `.env` into `dist/JobPilot.app/Contents/Resources/JobPilot.env`.
Provider keys (`*_API_KEY`) are never copied into the app; `scripts/run.sh` passes the `.env` path at
runtime instead.

| Variable | Default | Bundled by build? | Purpose |
| --- | --- | --- | --- |
| `JOBPILOT_LLM_PROVIDER` | `mock` | Yes | Active chat provider: `mock`, `gemini`, `openrouter`, `opencode`, or `custom`. |
| `JOBPILOT_LLM_MODEL` | _(blank)_ | Yes | Optional model override for the configured provider; blank uses the provider default. |
| `JOBPILOT_LLM_BASE_URL` | _(blank)_ | Yes | Optional base URL override for `opencode` (Go vs Console) or `custom`. |
| `GEMINI_API_KEY` | _(blank)_ | **Never** | Google Gemini key (`.env` at runtime, process env, or Settings → Keychain). |
| `OPENROUTER_API_KEY` | _(blank)_ | **Never** | OpenRouter key (`.env` at runtime, process env, or Settings → Keychain). |
| `OPENCODE_API_KEY` | _(blank)_ | **Never** | OpenCode Go / Console key (`.env` at runtime, process env, or Settings → Keychain). |
| `JOBPILOT_LLM_API_KEY` | _(blank)_ | **Never** | Key for `custom` BYOK endpoints (optional for local servers). |
| `JOBPILOT_MODE` | `mock` | Yes | `live` is reserved for the planned Python/LangGraph backend. Any value other than `mock` shows a notice in Settings → Connection and still uses the selected chat provider. |
| `JOBPILOT_BACKEND_URL` | `http://127.0.0.1:8000` | Yes | Default "Backend base URL" in Settings → Connection. Not contacted by chat providers. |
| `JOBPILOT_WS_URL` | `ws://127.0.0.1:8000/ws` | Yes | Default "WebSocket URL" in Settings → Connection. Not contacted by chat providers. |
| `JOBPILOT_MOCK_CHUNK_DELAY_MS` | `28` | Yes | Delay between streamed mock chunks; clamped to 0–200 ms. `0` = instant mock replies. |
| `JOBPILOT_DATA_DIR` | `~/Library/Application Support/JobPilot` | Yes | Optional folder for the SQLite database (expands `~`). |
| `JOBPILOT_ENV_FILE` | _(unset)_ | No | Path to an env file to load; set automatically by `scripts/run.sh` to the project `.env`. |
| `JOBPILOT_STORAGE` | _(unset)_ | No | Process-env only. `memory` forces temporary in-memory storage for that launch. |
| `JOBPILOT_TOOLS_ENABLED` | `true` | Yes | Master switch for live tool calling, skills and MCP tools. The Settings → Tools toggle overrides it on this Mac. |
| `JOBPILOT_RESUME_PATH` | _(unset)_ | Yes | Plain-text / Markdown resume for `tailor_resume` and `prepare_application`. Blank falls back to `resume.txt` / `resume.md` in the JobPilot data folder. |
| `JOBPILOT_SUBMIT_ENDPOINT` | _(unset)_ | Yes | HTTP(S) endpoint `submit_application` POSTs the package JSON to. Unset = submit fails with guidance and packages stay local. |
| `JOBPILOT_SUBMIT_TOKEN` | _(unset)_ | **Never** | Optional bearer token sent to the submit endpoint. Runtime env only; redacted from tool output, errors and Settings. |
| `JOBPILOT_MCP_CONFIG` | `<project>/mcp.json` | No | Optional MCP server config (see `mcp.example.json`). Never bundled because it may hold headers or tokens. |
| `JOBPILOT_SKILLS_DIR` | `<project>/skills` | No (skills folder is bundled) | Optional skills folder. Resolution: env → project root → bundled `Resources/skills` → cwd. |
| `JOBPILOT_PROJECT_ROOT` | _(unset)_ | No | Set by `scripts/run.sh` so the app finds `skills/` and an optional `mcp.json`. |

**Lookup order at runtime** (`AppConfig.load`):

1. Process environment variable (the highest-priority override).
2. The first readable env file among:
   - the path in `JOBPILOT_ENV_FILE` (if set),
   - the bundled `JobPilot.app/Contents/Resources/JobPilot.env`,
   - `./.env` in the current working directory.
3. Built-in defaults (same values as `.env.example`).

Notes:

- `.env` syntax: `KEY=VALUE`, optional `export ` prefix, single or double quotes, whole-line `#`
  comments, and trailing ` # comment` on unquoted values.
- With `./scripts/run.sh`, edit `.env` and run it again: the app reads the project `.env` at runtime
  via `JOBPILOT_ENV_FILE`, so provider/key changes take effect without rebuilding. `build.sh`
  separately bundles the whitelisted non-secret keys for launches that bypass `run.sh`.
- Shell variables exported before `./scripts/run.sh` reach the launched app on this macOS (verified
  with `OPENROUTER_API_KEY`); they override `.env` values. You can also pass `--env VAR=VALUE` to
  `open` yourself or launch the binary directly.
- Settings changes made in the app take precedence over `.env` defaults for those fields: provider,
  model, OpenCode/custom base URLs and connection URLs are saved in `UserDefaults`, and keys pasted
  in Settings live in the Keychain. **Reset provider to .env defaults** and **Reset to .env defaults**
  restore the `.env` values (reset provider keeps saved keys; connection reset does not delete keys).
- If `.env` is absent, the build succeeds with built-in defaults and omits `JobPilot.env` from the
  bundle.

---

## Live tools, approvals, MCP and skills (v0.3.0)

Tools are offered to **live providers** (Gemini, OpenRouter, OpenCode, custom) when **Settings → Tools → Enable tools** is on. The mock agent is unchanged: it stays offline and keeps its `/tool` and `/fail` demos.

### Built-in tools

| Tool | Risk | Approval | What it does |
| --- | --- | --- | --- |
| `search_jobs` | low | auto (read-only) | Searches public job feeds — **Remotive** (`remotive.com/api/remote-jobs`) and **Arbeitnow** (`arbeitnow.com/api/job-board-api`) — with client-side keyword/location/remote filtering, a short in-memory feed cache and per-board failure fallback. Returns title, company, location, tags, salary when present, and the original listing URL. IDs are namespaced (`remotive:<id>`, `arbeitnow:<slug>`). |
| `get_job` | low | auto (read-only) | Resolves a job id from the cached/fetched feeds and returns the full plain-text description. (Neither board offers a reliable single-job lookup.) |
| `tailor_resume` | low | auto (read-only) | Deterministic keyword analysis of a job against the resume: matched/missing keywords, the most relevant existing resume bullets, truthful tailoring tips (never invent experience) and a draft built only from the existing resume. Reads `resume_path` arg → `resume_text` arg → `JOBPILOT_RESUME_PATH` → `<data>/resume.txt|resume.md`. |
| `prepare_application` | medium | **Approve once** | Writes a local package under `<data>/applications/<application_id>/`: `application.json`, `resume.md`, `cover_letter.md` (model-written or a safe generated fallback) and `job.json`. Nothing leaves the Mac. |
| `submit_application` | high | **Approve once** | POSTs the prepared package as JSON to `JOBPILOT_SUBMIT_ENDPOINT` (optional `Authorization: Bearer $JOBPILOT_SUBMIT_TOKEN`), records the HTTP status in `application.json`, and fails clearly when no endpoint is configured. Each call needs its own approval; denied calls are never executed. |
| `load_skill` | low | auto (read-only) | Let the model read a skill playbook by name. |

Approval semantics: read-only tools emit a running card and execute automatically. Every write/submit tool emits an **approve once** card and the run pauses until you click **Approve once** or **Deny** (or cancel the run). The model receives a `role: "tool"` result on success, an error payload on failure, and `{"status":"denied"}` on denial. A fresh approval is required for every call.

The live loop (`LiveChatService`) streams each model round, assembles streamed `delta.tool_calls` fragments (or non-stream `message.tool_calls`), sends `tools` + `tool_choice: "auto"` only when tools are enabled, feeds results back as `role: "tool"` messages, and stops after a bounded number of rounds (default 8) to prevent loops. Existing text-only request shape is unchanged when tools are off.

### MCP client

Optional. Copy `mcp.example.json` to `mcp.json` at the project root (or set `JOBPILOT_MCP_CONFIG`) and configure servers in the familiar `mcpServers` shape:

```json
{
  "mcpServers": {
    "filesystem": { "command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"] },
    "remote": { "url": "https://example.com/mcp", "headers": { "Authorization": "Bearer ${MY_MCP_TOKEN}" } }
  }
}
```

- **stdio**: launches the command with `/usr/bin/env` via `Process`, performs `initialize` → `notifications/initialized` → `tools/list` (with pagination), then `tools/call`; newline-delimited JSON-RPC 2.0 with timeouts and a drained stderr tail quoted on failure.
- **Streamable HTTP**: POSTs JSON-RPC with `Accept: application/json, text/event-stream`, accepts JSON or SSE responses, and echoes `Mcp-Session-Id` when the server returns one.
- `${VAR}` references in any string expand from the process environment; missing variables are reported by name.
- Tools are exposed as `mcp__<server>__<tool>`, sanitized to `[A-Za-z0-9_-]` and capped at 64 characters.
- **Policy:** an MCP tool runs automatically only when the server marks it `readOnlyHint: true` *and* its name doesn't look write-like. Everything else — unannotated, `destructiveHint`, write-like names (or a read-only claim on a write-like name) — requires **Approve once**. Destructive/write-like names such as delete, execute, submit, send are rated high risk; other gated tools medium.
- A broken server never blocks chat or other servers; Settings → Tools shows each server's state and tools with a **Reconnect MCP** button.

### Skills

`skills/job-search/SKILL.md` is a plain Markdown playbook with simple frontmatter (`name`, `description`, `triggers`, `tools`). The skill index is always in the live system prompt; the full workflow is injected when the prompt (or recent turns) hits a trigger, or when you type `/skill job-search` (forces that skill; unknown names or tools-off return a clear run error). The skill teaches the model to search → inspect → tailor → prepare (Approve once) → submit only when explicitly asked (Approve once), and to never invent resume experience or claim a submission that a tool did not confirm. `build.sh` bundles `skills/` into `JobPilot.app/Contents/Resources/skills`.

---

## What's in the app (v0.3.0)

### Sidebar

- Brand header, **New conversation** button (reuses an untouched "New Chat" if one exists), title
  search, conversation list sorted by recent activity, and relative "Updated …" timestamps.
- Per-row `…` menu and right-click context menu: **Rename…** (sheet; blank titles are rejected, and a
  manually renamed conversation is never auto-retitled) and **Delete…**.
- Delete asks for confirmation unless **Confirm before deleting conversations** is turned off in
  Settings → General. Deleting a conversation cancels and discards any active run for it.
- Footer shows the active provider: `Mock mode` for the mock agent, otherwise
  `Provider · model` (for example `OpenRouter · openrouter/free`) or `Provider · setup needed` when
  the configuration is incomplete. The gear button opens Settings.
- The selected conversation survives relaunch; if it no longer exists, the most recent conversation
  is selected instead.

### Chat workspace

- Provider-aware header pill (`Mock agent`, `OpenRouter · openrouter/free`, `Gemini · setup needed`, …),
  first-run and in-conversation empty states, and clickable prompt suggestions. In mock mode the
  suggestions include the `/tool` and `/fail` demos; with a live provider three job-search prompts
  are offered.
- Streaming assistant replies with typing indicator, auto-scroll, and auto-title from the first
  prompt (shortened, max 48 characters) unless the conversation was manually renamed.
- Runs keep streaming when you switch conversations; each cached conversation keeps its own run and
  keeps writing to its own conversation.
- **Stop** (button or `⌘.`) keeps the partial reply and marks it stopped; for live providers it
  cancels the active request. **Retry** re-runs a failed or stopped reply in the same message slot.
  Failed replies show an inline error callout; your messages are never lost.
- Composer: multi-line text view (`Return` inserts a newline, `⌘↩` sends). Send is disabled for blank
  input or while a run is active; Stop replaces Send during streaming and while awaiting approval.
- If the app quits mid-run, the next launch marks interrupted messages as interrupted and closes
  unfinished tool calls so Retry is available.

### Tool approval (mock agent demo)

- In mock mode, send a prompt starting with `/tool` (for example `/tool preview a sensitive tool`).
  The mock agent streams a short intro, then shows an inline **approval card** for a simulated
  high-risk `filesystem.write` with pretty-printed JSON arguments.
- **Approve once** resolves the call (approved → running → succeeded), shows the result summary
  "Simulated only — no file was written.", and the assistant finishes with a confirmation. No files
  are written.
- **Deny** marks the call denied and the assistant acknowledges that nothing ran.
- While waiting for a decision, approval buttons are active only for the pending request. Failures to
  submit a decision are surfaced inline on the card. Pressing Stop during approval cancels the pending
  tool call ("Cancelled before a decision.").
- Live providers currently stream text only; they do not request tool approvals.

### Demo prompts (mock mode)

| Prompt | What happens |
| --- | --- |
| Any normal message, e.g. `Help me plan my next career move` | Streams a short mock planning reply that mentions `/tool` and `/fail`. |
| `/tool` or `/tool …` | Streams an intro, then requests approval for a simulated high-risk `filesystem.write`. |
| `/fail` or `/fail …` | Streams a partial reply, then fails with a simulated error; **Retry** runs it again. |

### Settings

Open via `⌘,`, the sidebar gear, or the app menu **JobPilot → Settings…**.

- **General** — confirm-before-deleting toggle, keyboard shortcut reference, local storage & privacy note.
- **Providers** — readiness pill (`Ready to chat` / what is missing), provider picker with one card per
  provider (Mock agent, Google Gemini, OpenRouter, OpenCode, Custom (BYOK)) and a short description
  of each; model field with a **Suggested models** menu; editable base URL for OpenCode (Go/Console)
  and Custom; BYOK key panel showing whether the key comes from the macOS Keychain, from `.env` / the
  environment (with the variable name), or is missing; masked key field with **Save key** / **Remove**;
  a provider-specific key help link; and **Reset provider to .env defaults** (keeps saved keys).
- **Connection** — mock-mode status card (plus a warning if `JOBPILOT_MODE` is not `mock`), editable
  Backend base URL and WebSocket URL with live validation (`http`/`https` and `ws`/`wss` with a host),
  active defaults from `.env`, and **Reset to .env defaults**. These addresses are stored preferences
  for the planned backend and are never contacted by chat providers.
- **Tools** — master toggle, built-in tools with risk/approval badges, loaded skills, MCP server statuses and tools with a Refresh / Reconnect button, resume status, application packages folder, and submit endpoint status (never the token).
- **About** — version `0.3.0 (3)`, stack summary, configured `.env` default provider, mode
  and mock chunk delay.

### Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘N` | New conversation |
| `⌘↩` | Send from the composer |
| `⌘.` | Stop the active response |
| `⌘,` | Open Settings |
| `Return` | New line in the composer |
| `Return` / `Esc` (Rename sheet) | Confirm / cancel rename |

---

## Data and storage

- **SQLite database:** `~/Library/Application Support/JobPilot/JobPilot.sqlite`, unless
  `JOBPILOT_DATA_DIR` points elsewhere. It is accessed through the system `libsqlite3` C API inside
  the `SQLiteConversationStore` actor.
- **Schema v1** (`PRAGMA user_version = 1`): tables `conversations`, `messages`, and `tool_calls`,
  plus index `idx_messages_conversation_sequence`. Deleting a conversation cascades to its messages
  and tool calls.
- **What is saved:** conversation title, manual-title flag and timestamps; messages with role, text,
  status and error message; tool calls with tool name, arguments, risk, summary, status, decision and
  result summary. The user prompt and assistant placeholder are persisted when a run starts; the final
  assistant text and tool state are saved when the run completes, stops, or fails. Streaming deltas
  are accumulated in memory rather than checkpointed per chunk, so a hard crash mid-stream leaves an
  interrupted placeholder that is closed on the next launch.
- **Fallback:** if the database cannot be opened, the app starts with temporary in-memory storage and
  shows a dismissible startup banner explaining that conversations will not be saved. Launching with
  `--ui-testing` (which also swaps in an in-memory secret store) or `JOBPILOT_STORAGE=memory` forces
  in-memory storage.
- **Settings** live in `UserDefaults` for `com.jobpilot.macos`, not in SQLite: backend/WebSocket URLs,
  confirm-before-delete, selected conversation, provider, model, OpenCode base URL and custom base URL.
  **API keys are never stored in `UserDefaults`.** BYOK keys saved from Settings live in the login
  Keychain (service `com.jobpilot.macos.provider-keys`, account `provider.gemini` /
  `provider.openrouter` / `provider.opencode` / `provider.custom`), accessed via `/usr/bin/security`
  with `/usr/bin/security` trusted on the item so saved keys survive local ad-hoc rebuilds.
- **Reset everything:** quit the app, delete `~/Library/Application Support/JobPilot/JobPilot.sqlite`
  (or your `JOBPILOT_DATA_DIR` folder), optionally run `defaults delete com.jobpilot.macos` to clear
  saved settings, and optionally remove saved keys from the Keychain:

  ```bash
  for account in provider.gemini provider.openrouter provider.opencode provider.custom; do
    security delete-generic-password -s com.jobpilot.macos.provider-keys -a "$account" 2>/dev/null || true
  done
  ```

  Keys supplied only through `.env` or the environment are not in the Keychain.

---

## Architecture and file map

```text
JobPilot/
├── .env.example                  # documented config template (copy to .env)
├── .gitignore                    # ignores .env, .build/, dist/, *.sqlite
├── Makefile                      # build | run | test | clean
├── scripts/
│   ├── build.sh                  # swiftc → dist/JobPilot.app (+ non-secret .env whitelist, ad-hoc codesign)
│   ├── run.sh                    # rebuild unless --no-build, stop old instance, open with --env JOBPILOT_ENV_FILE=<root>/.env
│   └── test.sh                   # compile Core + Tests, run .build/JobPilotTests
├── dist/JobPilot.app             # build output (recreated by build.sh)
└── frontend/macos-app/
    ├── Resources/Info.plist      # bundle metadata (v0.3.0 build 3, NSPrincipalClass=NSApplication, min macOS 12.0)
    ├── Sources/
    │   ├── Core/                 # UI-independent, fully testable layer
    │   │   ├── Models.swift                 # Conversation, ChatMessage, ToolCall, ToolApprovalRequest, AgentEvent
    │   │   ├── LLMProvider.swift            # providers, presets, ProviderConfiguration(+Box), validator, URL normalization
    │   │   ├── AppConfig.swift              # env-file discovery/parsing, provider fields, data dir, key redaction
    │   │   ├── SecretStore.swift            # SecretStore protocol, KeychainSecretStore (/usr/bin/security), InMemorySecretStore
    │   │   ├── ChatService.swift            # ChatService protocol + ChatServiceError
    │   │   ├── ChatStreamParser.swift       # SSE parser, non-stream completion parser, APIErrorParser
    │   │   ├── MockChatService.swift        # actor: scripted local streaming agent, /tool approvals, /fail
    │   │   ├── LiveChatService.swift        # OpenAI-compatible streaming client + RoutedChatService (mock vs live per run)
    │   │   ├── ConversationStore.swift      # ConversationStore protocol
    │   │   ├── SQLiteConversationStore.swift # actor: SQLite persistence, schema v1, interrupt sweep
    │   │   ├── InMemoryConversationStore.swift # actor: tests + launch fallback
    │   │   ├── SettingsStore.swift          # ObservableObject: prefs in UserDefaults, keys in SecretStore, runtime snapshot
    │   │   ├── ChatSession.swift            # @MainActor per-conversation run state machine
    │   │   └── AppModel.swift               # @MainActor app state: list, selection, session cache, delete/rename
    │   └── App/                  # SwiftUI layer
    │       ├── JobPilotApp.swift            # @main, WindowGroup, Settings scene, ⌘N command
    │       ├── AppEnvironment.swift         # wires SettingsStore + RoutedChatService, SQLite vs memory store, startup notices
    │       ├── RootView.swift               # NavigationView split: sidebar + chat
    │       ├── Theme.swift                  # colors, BrandMark, StatusPill, card/button styles, openSettings()
    │       └── Views/
    │           ├── SidebarView.swift        # header, new chat, search, list, alerts, active-provider footer
    │           ├── ConversationRowView.swift
    │           ├── RenameConversationSheet.swift
    │           ├── ChatView.swift           # header with provider pill, loading/empty/error states, messages, composer
    │           ├── ChatEmptyStateView.swift
    │           ├── MessageRowView.swift     # bubbles, typing indicator, error/stopped callouts with Retry
    │           ├── ToolApprovalCard.swift   # risk badge, pretty JSON, Deny / Approve once, resolved states
    │           ├── ComposerView.swift       # composer layout, Send/Stop buttons
    │           ├── ComposerTextView.swift   # NSTextView subclass handling ⌘↩ and focus
    │           └── SettingsView.swift       # General / Providers / Connection / About tabs
    └── Tests/                    # XCTest-free async harness + 17 suites (115 tests)
        ├── TestHarness.swift, TestMain.swift
        ├── AppConfigTests.swift, LLMProviderTests.swift
        ├── ChatStreamParserTests.swift, MockChatServiceTests.swift
        ├── LiveChatServiceTests.swift       # StubURLProtocol transport + LiveChatService + RoutedChatService
        ├── SQLiteConversationStoreTests.swift, SettingsStoreTests.swift
        ├── ProviderSettingsTests.swift      # provider switching, BYOK precedence, Keychain CLI wrapper
        ├── ChatSessionTests.swift, AppModelTests.swift
```

**Data flow**

`SwiftUI views` observe `AppModel`, `ChatSession` and `SettingsStore` (all `ObservableObject`).
`AppModel` owns the conversation list, selection, and a cache of `ChatSession`s so each
conversation's run continues in the background. `ChatSession` consumes
`ChatService.streamReply(for:)`, which yields `AgentEvent`s (`.runStarted`, `.textDelta`,
`.approvalRequested`, `.approvalResolved`, `.toolStarted`, `.toolFinished`, `.runCompleted`,
`.runFailed`), updates observable state, sends approval decisions via
`respondToApproval(id:decision:)`, and persists final state through `ConversationStore`.

`RoutedChatService` implements `ChatService`: for every message it reads a snapshot of
`SettingsStore.configurationBox` (a lock-protected `ProviderConfiguration`) and routes to
`MockChatService` for `mock` or to `LiveChatService` for a live provider. Provider changes in
Settings therefore take effect on the next send, without a restart. `MockChatService`,
`SQLiteConversationStore` and `LiveChatService` runs are Swift actors/tasks; `ChatSession` and
`AppModel` are `@MainActor`. Cancelling a run cancels the consuming task, which cancels either the
mock stream or the live URL loading task. Deleting a conversation marks its session discarded,
cancels its run, removes its rows (cascade), and ignores any late writes from the run's finalizer.

`SettingsStore` reads saved keys via `SecretStore` at launch (the login Keychain through
`KeychainSecretStore`; tests and `--ui-testing` use `InMemorySecretStore`). Resolved keys follow the
precedence Keychain → `.env`/environment; UI and `LiveChatService` share
`LLMConfigurationValidator` so “Ready to chat” and request validation cannot disagree.

---

## Tests

```bash
./scripts/test.sh
```

Current result: **115 passed, 0 failed** (the runner exits non-zero if any expectation fails).

| Suite | Tests | Coverage |
| --- | --- | --- |
| `AppConfig` | 12 | `.env` parsing (comments, `export`, quotes, trailing comments), process-env precedence, defaults, delay clamping, data-dir resolution, env-file lookup order, LLM provider/model/base URL/key parsing, aliases, key redaction in descriptions, overrides. |
| `LLMProvider` | 7 | Provider presets and defaults, base URL normalization / `/chat/completions` handling, validator failures, request construction (headers/body), message mapping, error-message mapping with redaction, API error body extraction. |
| `ChatStreamParser` | 5 | SSE `delta.content` extraction with reasoning/usage ignored, multi-line data and `finish`, array/null/empty content, in-stream provider errors and malformed lines, non-stream completion parsing. |
| `MockChatService` | 9 | Chunking, normal streaming, whitespace-collapsed preview, `/fail`, `/tool` approve and deny, unknown approval error, cancellation during normal runs and pending approvals. |
| `LiveChatService` | 7 | Stubbed `URLProtocol` transport: incremental SSE streaming and provider headers, arrival timing (not buffered), non-stream JSON and SSE-without-header fallback, empty/unreadable reply failures, HTTP/transport error mapping with redaction, config validation before request, cancellation. |
| `RoutedChatService` | 2 | Per-request mock/live switching with approval forwarding, and thread-safe configuration snapshots. |
| `ProviderSettings` | 7 | Clean-install provider/model/key adoption, per-provider defaults and readiness, persistence + runtime snapshot sync, Keychain-over-env key precedence and UserDefaults hygiene, reset defaults keeping saved keys, secret-store failures, `KeychainSecretStore` CLI wrapper with a fake `security` script. |
| `SQLiteConversationStore` | 5 | Real temp SQLite files: schema v1 and ordering, message/tool-call persistence and replacement, interrupt sweep, cascade delete, shared-file visibility. |
| `SettingsStore` | 3 | Defaults from `AppConfig`, persistence across instances + reset, URL validation (`http(s)` / `ws(s)` with host). |
| `ChatSession` | 9 | Send/stream/persist/activity, stop + retry, `/fail` + retry, `/tool` approve and deny, stop during approval, interrupted reply recovery, deletion discard, input guards. |
| `AppModel` | 8 | Bootstrap + New Chat reuse, auto-title (incl. 48-character cap), background run while switching, rename/search/delete, delete mid-run without stray writes, selection restore/fallback, startup banners. |
| `LiveToolLoop` | 7 | Stubbed multi-round tool calling: streamed tool-call fragments + automatic read-only tool, approval approve/deny paths with `role: "tool"` payloads, unknown tool + runtime failure cards, max-round guard, tools-disabled text-only body, cancel while awaiting approval, routed live approval with mock fallback. |
| `JobBoard` | 5 | HTML-to-text cleanup, merged Remotive + Arbeitnow search with client-side keyword/location/remote filtering and limits, one-board failure fallback + all-failed error, caching and `get_job` by namespaced/bare id, invalid/missing id errors, keyword tokenization. |
| `ResumeTools` | 8 | Resume resolution precedence, truthful keyword analysis/word boundaries, `tailor_resume` payload, `prepare_application` package files + generated letter + traversal guards, `submit_application` POST/headers/redaction/status recording/500/transport/unconfigured/invalid ids, built-in tool schema/risk/approval policy, runtime execution + argument parsing, snapshot secrecy. |
| `Skills` | 5 | Frontmatter parsing, repository `job-search` skill contents/triggers, prompt index + triggered/forced/history activation + capping, `load_skill` tool success/errors, multi-folder loading. |
| `MCPConfigAndPolicy` | 4 | Config parsing (stdio/HTTP/env expansion/disabled), invalid configs + missing vars (names only), exposed-name sanitizing + 64-char cap, read-only/approval/risk classification incl. deceptive read-only hints. |
| `MCPClient` | 4 | Fake Python stdio MCP server (handshake, pagination, calls, `isError`, failed-server isolation, statuses, refresh), HTTP Streamable JSON + SSE + session id + auth headers, JSON-RPC errors, `ToolRuntime` integration. |
| `ToolsConfig` | 5 | New `.env`/config fields, booleans, description secrecy, `SettingsStore` tools toggle persistence + box sync, MCP config discovery/errors/example file. |

Tests build with the same CLT-only `swiftc` setup and run under `@MainActor` via an async `@main`
entry point. `LiveChatService` tests use an in-process `StubURLProtocol` and never touch the network;
`ProviderSettings` tests use `InMemorySecretStore` or a fake `security` executable. UI layout is not
covered by automated UI tests; interactive checks were done manually against the built app (see
Verification notes).

---

## Verification notes

- **Build/tests:** `./scripts/build.sh` compiles with no warnings; `./scripts/test.sh` reports
  115 passed, 0 failed. The built bundle's `JobPilot.env` contains only non-secret `JOBPILOT_*` values
  and no key material; `skills/` is bundled and `mcp.json` / submit tokens are never bundled.
- **Live OpenRouter (free model):** verified end to end from this Mac with a real key using
  `openrouter/free`: incremental SSE text streaming (multiple timed deltas, then completion), an
  invalid key mapped to a clear 401 message, and cancellation returning immediately with no further
  deltas.
- **Running app (manual, accessibility-driven):** launched `dist/JobPilot.app`; opened Settings →
  Providers and confirmed the provider cards, readiness status, model field and key source display;
  saved a test key through the UI (appeared in the login Keychain, UI showed “API key saved in the
  macOS Keychain”) and removed it (Keychain item gone, UI fell back to the environment key); sent a
  real prompt to OpenRouter in a new conversation and received the streamed answer `42`; sent a long
  counting prompt, pressed **Stop generating** mid-stream, and confirmed the run ended promptly while
  the partial text stayed put; deleted the test conversations through the UI.
- **Google Gemini:** implemented against Gemini's OpenAI-compatible endpoint and covered by parser,
  request-construction, routing and settings tests with a stubbed transport. No Gemini key was
  available on this machine, so a live Gemini call was not made.
- **OpenCode:** request construction (including `x-opencode-session` and the `User-Agent`) and
  presets are covered by tests. The only OpenCode credential available here was rejected by the
  service with HTTP 401 (“Invalid credential”), so a successful live OpenCode response was not
  verified; a valid OpenCode Go/Console key can be pasted in Settings → Providers.
- **Custom BYOK:** covered by unit tests (configuration, URL normalization, optional key, request
  headers); no live third-party custom endpoint was tested.

---

## Limitations

- **Live tools depend on the model supporting OpenAI-style tool calling.** Gemini, OpenRouter and
  OpenCode are implemented against their OpenAI-compatible endpoints; custom endpoints must support
  `tools`/`tool_choice` and `role: "tool"` messages. If a model rejects tools, turn them off in
  Settings → Tools. `reasoning*` stream fields are still ignored.
- **Job boards are public, unauthenticated feeds.** Neither board guarantees a complete or live
  index, and both can rate-limit or change shape; filtering happens client-side, `get_job` resolves
  from the fetched feeds, and only the first 200 Remotive / 100 Arbeitnow entries are considered.
  Respect the boards' terms: link to original postings, never repost listings in bulk.
- **Submit is a generic HTTP POST.** `submit_application` does not drive real ATS forms; it POSTs
  JSON to the endpoint you configure. Without `JOBPILOT_SUBMIT_ENDPOINT` it fails with guidance and
  the package stays local for manual submission.
- **MCP support is a focused client.** `tools/list`/`tools/call` over stdio and Streamable HTTP are
  implemented (no resources/prompts, no OAuth flows, no server-initiated requests, SSE GET stream not
  opened). Approval policy is heuristic based on annotations and tool names, so unannotated
  read-only tools still ask for approval.
- **Resume input is plain text/Markdown.** PDF/DOCX resumes must be converted to text first.
- **Suggested model slugs are snapshots.** Default and suggested model names (Gemini, OpenRouter free
  routes, OpenCode catalog) change over time and free tiers have rate limits. Every model field is
  editable, and 429/404 errors explain what to check.
- **Local ad-hoc signed app.** Built for this Mac with `codesign --sign -`; not Developer ID signed
  or notarized, so copying `dist/JobPilot.app` to another Mac may be blocked by Gatekeeper (rebuild
  locally or right-click → Open).
- **No `.xcodeproj`, SwiftPM, or XCTest.** A deliberate workaround for the CLT-only toolchain on this
  machine; build/test scripts and a custom harness replace them.
- **Verified on Intel macOS 12.7.6.** `build.sh` targets `$(uname -m)-apple-macos12.0`, so Apple
  Silicon should build natively, but that configuration has not been tested here.
- **Single window, single selection.** Runs can continue in the background per conversation, but
  there are no multiple chat windows, message editing/regeneration, branching, search across message
  bodies, or attachments. Title search matches conversation titles only.
- **Keychain storage uses `/usr/bin/security`.** Saved keys are protected by the login Keychain and
  the helper's trust setting rather than app-specific Keychain access groups (the app is ad-hoc
  signed). Passing the key as a process argument is the tradeoff that keeps saved keys usable across
  local rebuilds.
- **`.env` keys are plain text on disk** by design; prefer Settings → Providers (Keychain) or process
  environment variables if you do not want keys in `.env`. Never commit `.env` (it is gitignored).
- **Planned backend addresses are inert.** `JOBPILOT_MODE=live`, `JOBPILOT_BACKEND_URL` and
  `JOBPILOT_WS_URL` are stored preferences for Phase 2; chat traffic goes only to the selected
  provider's base URL.

---

## Phase 2 handoff

- **Python + LangGraph backend (optional):** when `JOBPILOT_MODE=live` is implemented, build a
  `ChatService` that talks to the HTTP + WebSocket backend using the URLs from Settings →
  Connection, and choose it in `AppEnvironment.make()` instead of `RoutedChatService`. `ChatSession`,
  the store and all views can stay unchanged. Provider keys (`GEMINI_API_KEY`, `OPENROUTER_API_KEY`,
  `OPENCODE_API_KEY`, `JOBPILOT_LLM_API_KEY`) are already non-bundled and can be supplied to that
  backend from its own environment.
- **Tools/MCP/skills are implemented in Swift for v0.3.** If a Python or Rust orchestrator later
  replaces the in-app loop, reuse the same event shapes (`AgentEvent.toolInvoked` /
  `.approvalRequested` / `.approvalResolved` / `.toolStarted` / `.toolFinished` / `.toolFailed`) and
  keep the rule that every write/submit action waits for `respondToApproval(id:decision:)`.
- **Schema evolution:** bump `PRAGMA user_version` and add migrations in `SQLiteConversationStore`
  when the schema changes.
- **Packaging:** with full Xcode available, add an `.xcodeproj` (or SwiftPM) target, XCTest coverage,
  Developer ID signing/notarization, and Keychain Sharing / access groups if the app will be
  distributed beyond this Mac.
