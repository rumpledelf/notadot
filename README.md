# Notadot

A small native macOS home for a long-running personal assistant, backed by Google Gemini, OpenAI, or Anthropic APIs. Built for this Intel Mac and macOS Big Sur 11; no Electron, browser server, JavaScript runtime, or third-party Swift packages.

## Run

```sh
bash scripts/build.sh
open build/Notadot.app
```

Open **Settings → Provider**, select **Google Gemini**, **OpenAI**, or **Anthropic**, paste your API key, and click **Load models**. Choose a model (or type its exact API model ID), set the model’s **Compact at** token threshold, and Save. Keys are stored in macOS Keychain, never in settings or conversation files. Leave the key field blank to keep an existing key; a pasted replacement is saved when you click Save. API use is billed by the selected provider. No CLI, extracted login credentials, or third-party Swift package is needed for these providers.

Existing installations keep **Codex CLI (existing sessions)** selected until you change it. This legacy backend still uses the installed `codex app-server` and its existing sign-in. Each provider has its own model choice and chat, so switching back restores that provider's history. Notes and project configuration are shared. Stop active work before changing providers.

The build script uses the installed Command Line Tools compiler and SDK, targets Intel/macOS 11, and ad-hoc signs a local `.app`. Keep the app at a stable path for macOS Screen Recording permissions. A development signing identity may change between builds and macOS may require granting screen access again.

## Using it

- **Chat:** one long-running session with the selected provider. Return sends and Shift-Return adds a line; while it's working, sending steers the current turn (API backends queue it for the next model request) and `⌘.` stops it. Compact summarizes older context with the selected model. API backends also summarize before a new turn when the last reported input usage reaches that provider/model’s **Compact at** setting (40,000 by default, or 96,000 for Codex; choose a threshold below the model’s context limit to leave room for replies). The recent exchange remains intact, and the full visible transcript stays saved. Screen and clipboard sharing are in the composer's **+** menu.
- API backends use the model’s default reasoning configuration. The legacy Codex backend requests medium effort and receives the same per-model compaction setting. Gemini replies stream as text arrives. OpenAI and Anthropic replies currently appear when each model request completes. API requests show elapsed waiting/receiving time, and tool activity updates between requests. Streaming improves time to visible text; it cannot eliminate provider-side waiting before the first token.
- **Images** — Drag image files or screenshots into the conversation or composer, paste with ⌘V, or use **+** to choose images or capture the screen. Remove individual previews with × before sending. Click a sent preview to open the image. With Gemini and OpenAI, the model stops seeing an image after about two further exchanges, to save tokens; share it again if it’s needed. Anthropic keeps images until compaction. Sent copies are stored in the app’s local `Attachments` folder as PNGs with a maximum long edge of 4,096 pixels.
- Progress messages are marked **Working** while a turn runs, then collapse when its final answer arrives. Stable partial answers remain visible. The original items and their phases remain saved; reconnecting fills in phase metadata for older conversations. This applies to housekeeper and job chats.
- Simple acknowledgements and temporary status updates require one final reply with no progress or tools. Loaded notes are reference material, not a request to rewrite memory on every message. Durable notes still work for remembered preferences, project decisions, and actual work.
- **Notes:** `notes.md` works like AGENTS.md. Notadot includes it with your first message after every connect or compaction, and built-in instructions tell the assistant to save durable preferences, recurring setup, decisions and outstanding tasks as they arise. **Notes** in the sidebar shows it formatted (read-only); the pencil opens it in your notes editor.
- Local file links in chat and Notes open as documents. Markdown files use your selected notes editor (or the macOS default when none is selected); other files use their default application. Absolute paths, `file:` URLs, percent-encoded spaces, and angle-bracket Markdown destinations with spaces are supported. Missing files and launch failures are reported in the chat.
- **Settings** (`⌘,`, or the cog bottom left): name, notes editor, provider, API key, model (loaded from the provider or entered by ID), per-model compaction threshold, the legacy Codex executable, and New Session, which archives the conversation and starts fresh. Notes carry over.
- **Usage display:** Settings → Usage display toggles the 5-hour and weekly limit card for Codex app-server. API providers show the latest turn’s token use there instead (requests, input, cached share and output; hover for earlier turns) and do not poll Codex allowance data. Your Codex display preference is remembered when switching providers.
- **Permissions:** the first time the assistant wants the screen or clipboard, Notadot asks: Allow Once, Don't Allow, or Always Allow. API shell commands always ask, showing the full command and working folder. Approved commands run with your macOS account permissions, without a filesystem sandbox. File and Git operations use this same shell tool. Output over 16,000 characters is shortened to its start and end before it goes to the model. Commands time out after 120 seconds; Stop terminates their process group. Model loops stop after 15 requests per user turn. Legacy Codex command and file approvals still ask.

Closing the main window keeps the app, active turn, and project runtimes alive. Click the Dock icon to reopen it. Quitting stops app-owned work and runtimes; reopen to resume the saved conversation. Project runtimes stay stopped until you start them.

## Projects

**Add a project** picks a folder (starting in your home folder), then suggests how it runs from its README, `package.json`, or framework files, and a free port. Each project has:

- **Runs:** a shell command run from the project folder. It may `cd` into a subfolder, for example `cd fern-landing && php artisan serve --port={port}`. It must contain `{port}`; `PORT` is also set. Leave it empty for a link-only project, such as one running on another computer: no start or stop, just open.
- **Port:** fixed. Notadot refuses an occupied port and never picks another. Projects with a Runs command need unique ports; link-only projects can share one.
- **Open:** the address the ↗ button opens, which may include a path or another host. Empty means `http://localhost:<port>/`. The ↗ button always tries, whatever the status says.

Status dots: **green**, Notadot started it and it's running; **red**, Notadot's project, stopped; **blue**, something answers that Notadot didn't start; **grey**, nothing answering. Link-only projects are checked by loading their address.

Notadot supervises what it starts: it reports running only when the process group listens on the configured port, stops it if it opens a different port, and gives up if the port doesn't open within 30 seconds. It never stops a process it didn't start. Other dev servers appear in the sidebar with their matching project name (or working folder name), process, and port. Each has an arrow to open its page: the saved project address when its port matches, otherwise localhost on the detected port. **Ask [your assistant's name]** hands the list to the chat; the assistant asks before stopping anything. In-app labels, menus, and dialogs use the name configured in Settings.

## Direct execution and past jobs

The assistant performs development work directly in the main conversation using shell/file tools, with the existing approval prompts. API shell commands run only after native approval. There is no job model selector or job-start tool, and old job calls from persisted Codex tool definitions are rejected rather than starting another thread.

Existing job transcripts remain under **Past jobs**, read-only and archivable. They are not resumed or rerun. The provider’s saved `jobs` file remains intact for history.

**Legacy Codex sessions:** tool definitions are persisted at thread creation. Settings → New Session refreshes the tool list; old job definitions are rejected even without starting a new session. Notes carry over.

## Reminders and calendar · testing checkpoint

The housekeeper has EventKit actions for reminders and calendars. macOS requests Reminders or Calendar permission on first use, independently. Calendar reads use `calendar_lists` and `calendar_events`; writes use `calendar_add`, `calendar_update`, and `calendar_delete`. Every write requires a native **Allow Once / Don’t Allow** confirmation showing the calendar, title, dates, timezone, location, and notes. Edits show before/after values; deletion shows the exact event. Reminder lists can be read by ID or unique name, incomplete reminders can be filtered by due range, and reads return at most 100 items (30 by default).

New reminders require a due date and get a real EventKit alarm at that instant. Notadot selects a writable iCloud reminder list, preferring your default when it is in iCloud, and refuses to silently create a local-only reminder. You can choose an iCloud list explicitly. Sync and iPhone delivery still depend on iCloud being enabled on both devices and on your notification settings. Date-only inputs mean local midnight; give an explicit time and timezone for timed alerts. Calendar queries require a start/end range of at most a year; keep it narrow. To edit or delete, use the ID and original `occurrence` timestamp from the event listing. Repeating events are changed for that occurrence only, never the entire series. Calendar changes are rechecked after confirmation; if the event moved or changed during review, the operation is refused and must be reviewed again. There is no Always Allow setting for calendar writes. Notes, location, all-day status, and target calendar can be changed; event fields omitted from an edit are preserved. All-day events need midnight boundaries, with an exclusive end date.

API backends receive the current native tool definitions on every request. For older Codex sessions, use **Settings → New Session** to register expanded tools. Try “List my reminder lists,” then a dated test reminder with an exact time, then list and complete it. Check that it arrives in Reminders on your iPhone. Ask for tomorrow's calendar events to test Calendar permission separately. Permission denial is reported in the conversation; access can be re-enabled in System Preferences → Security & Privacy → Privacy.

This is the Part A testing checkpoint from `BRIEF-reminders-checkins.md`. Email and proactive check-ins are deferred until that test passes. This build does not schedule unattended inference or missed check-ins. Automated tests validate dates, edits, and confirmation gating—including denial and stale approvals—without reading or changing real reminder/calendar accounts.

## Storage

App data lives in `~/Library/Application Support/Notadot/`:

- `settings.json`: provider and model choices, settings, and projects (no API keys).
- `session-<provider>.json`, `jobs-<provider>.json`: API provider transcripts and job metadata.
- `api-threads/<provider>/<id>.json`: API conversation history, tool results, and opaque provider signatures needed to resume. Interrupted tools are recorded as uncertain and never replayed automatically.
- `session-<time>.json`: conversations archived by New Session.
- `session.json`: current thread ID and local conversation transcript, written atomically. Streamed replies are checkpointed about once per second.
- `jobs.json`: past job metadata and transcripts, retained for reference.
- `notes.md`: persistent notes.
- `runtime-<project-id>.log`: output from each launched project.
- `api-usage.log`: one line per API model request with its input, cached, cache-write and output token counts. No message content. Requests keep a stable prefix so all three providers can cache it (Anthropic’s cache is requested explicitly and lasts five minutes); `cached` should rise above zero from the second request of a long enough chat.

For the legacy backend, Codex retains its own underlying session history in its usual data directory. Notadot resumes that same thread. An empty, unused thread ID is not persisted, because Codex does not save its rollout until the first turn. The visible chat renders the latest 250 messages to keep long sessions responsive; the full local transcript stays in the provider’s session file. Notes are separate from model context and survive compaction and computer restarts. Back them up like any other local files.

## Checks

```sh
bash scripts/build.sh
build/Notadot.app/Contents/MacOS/Notadot --self-test
python3 scripts/protocol-smoke.py
build/Notadot.app/Contents/MacOS/Notadot --ui-smoke
```

Native checks include delayed streaming fixtures for incremental text, UTF-8 framing, incomplete responses, cancellation, signature preservation, and deferring tools until completion. They also use an offline HTTP fixture to exercise all three API tool loops, credential redaction, denied commands, interrupted callbacks, history recovery, compaction, and provider isolation. They also exercise disk persistence, permission prompts, runtime start/stop, occupied-port refusal, unrelated-process protection, wrong-port shutdown, port validation, loading older settings, and run-command detection. They use temporary folders and local fixture listeners.

The legacy Codex protocol smoke test creates an isolated Codex home and deliberately unreachable local model provider. It checks initialization, tool registration, turn interruption, process restart, thread resume, and persisted native-tool definitions without sending a live model request. It requires Python 3 and the installed Codex binary.

The UI smoke test opens the main window with a draft message, notes view and Settings using temporary data. It captures light mode, dark mode, and a switch back to light mode under `/tmp/notadot-ui-smoke/` (`light-`, `dark-`, and `light-again-` images). It does not connect to a provider or capture other apps.

`python3 scripts/behavior-smoke.py` is a separate **live model check**. It uses the housekeeper model from app settings and the existing ChatGPT-plan Codex sign-in, so it uses model tokens. It sends four short acknowledgement/status messages in an ephemeral thread with synthetic notes and the app's actual instructions/tool definitions. Native tool requests are blocked and fail the test. Each turn must produce exactly one final answer, no commentary, and no tool calls. It never opens the real housekeeper conversation or reads the user's notes.

Integration reference: [official Codex app-server documentation](https://learn.chatgpt.com/docs/app-server). Protocol fields were also checked against JSON Schemas generated by the installed Codex binary, including its experimental dynamic-tool API.

API integration references: [Gemini generateContent](https://ai.google.dev/api/generate-content), [OpenAI Chat Completions](https://platform.openai.com/docs/api-reference/chat/create), and [Anthropic Messages](https://docs.anthropic.com/en/api/messages). Live provider checks require your API key and are separate from offline self-tests. Model catalogs may contain models without the tool or image capabilities this app needs; select a conversational model with function calling and vision support.
