# Agent formats

VibeMonitoring reads what each agent already writes to disk. Local scanning needs no credentials. Optional [TeamClaude monitoring](#teamclaude-in-t3-code) uses the configured client to query its pool. [Agent control](#agent-control) acts only on your click. An agent that is not installed is skipped without an issue. Each one can be turned off in Settings → Agents.

Models are not agents. DeepSeek, Llama, Qwen or a local Ollama/LM Studio model used through any agent below shows up under that agent with its model name.

| Agent | Status | Where | How it is read |
| --- | --- | --- | --- |
| Codex | Stable | `~/.codex/sessions` (`$CODEX_HOME`) | Appended JSONL |
| Claude Code | Stable | `~/.claude/projects` (`$CLAUDE_CONFIG_DIR`) | Appended JSONL |
| Grok Build (Cursor) | Stable | `~/.cursor/projects/*/agent-transcripts` | Appended JSONL, no timestamps or tokens |
| Gemini CLI | Experimental | `~/.gemini/tmp/<project>/chats/session-*.jsonl` (`$GEMINI_CLI_HOME`) | Appended JSONL; the last copy of a message wins |
| Qwen Code | Experimental | `~/.qwen/projects/<cwd>/chats/<id>.jsonl` (`$QWEN_HOME`, `$QWEN_RUNTIME_DIR`) | Appended JSONL |
| OpenCode | Experimental | `~/.local/share/opencode/opencode*.db` (`$XDG_DATA_HOME`, `$OPENCODE_DB`) | SQLite, read-only |
| Cline, Roo Code | Experimental | `<editor>/User/globalStorage/{saoudrizwan.claude-dev,rooveterinaryinc.roo-cline}/tasks/<id>/ui_messages.json` for VS Code, Insiders, Cursor, Windsurf, VSCodium, Antigravity, Trae and Kiro; `~/.cline/data` | JSON rewritten per change |
| Cline 4.x SDK engine and CLI | Experimental | `~/.cline/data/db/sessions.db` (`$CLINE_DATA_DIR`, `$CLINE_DB_DATA_DIR`) | SQLite, read-only |

"Experimental" means the reader was written from the agent's public source (December 2026 versions: gemini-cli 0.73, qwen-code 0.29, opencode main, Cline 4.0.12/4.1.28, Roo Code 3.53) and tested on fictional samples, not confirmed on a real installation. If you use one of these agents and something looks wrong, an issue with `vibe-monitoring-scan` output (aggregate counts only, no paths or prompts) helps.

## What each agent records

- **Waiting for approval.** Only Cline and Roo Code write that a task stopped to ask for approval or an answer; those tasks show as *Needs attention*. Gemini CLI, Qwen Code, OpenCode and the Cline SDK engine keep approval prompts in memory, so a turn waiting for approval looks like an active turn.
- **Crashes.** No agent marks a crash. A turn that stops producing writes is shown as *No recent signal* after three minutes, as for Codex and Claude Code.
- **Claude Code subagents.** Both `foreground` and `background` agents are counted on their parent session; they are not separate top-level sessions. Their transcripts are `<session id>/subagents/agent-<id>.jsonl`. The parent stays *Running* while a recognized agent wrote in the last 20 minutes, its metadata does not mark it finished/stopped, its bounded transcript tail has no final answer/interruption as its latest turn state, and the parent has not received a later task notification. Completed transcript turns are excluded even when `meta.json` has no `finished` flag. The UI shows the total as “subagents”; CLI reports foreground/background separately. Quiet work is still inferred and can become *No recent signal* after 3 minutes. Background shell commands are not counted: they are often long-lived dev servers.
- **Tokens.** Gemini CLI and Qwen Code record usage per response; totals cover the part of the chat that was read (the last 2 MiB of a long chat). OpenCode and Cline keep running totals. Roo Code records the provider profile name instead of a model ID.
- **Limits.** None of these agents store plan limits locally, so they are not in the Usage limits card.

## SQLite databases

OpenCode and the Cline SDK engine keep sessions in SQLite with write-ahead logging. VibeMonitoring opens them read-only with a 200 ms busy timeout, runs one bounded query and closes the connection. It queries again only when the database or its WAL file changes. An unknown schema is reported as an issue instead of being guessed at.

## Grok Build

Cursor was renamed Grok Build on 2026-11-30. Its transcripts are still read from `~/.cursor`. If a later version moves them, the agent will show as not found rather than with wrong data.

## Not supported yet

- **Antigravity** agent conversations. Cline or Roo Code running inside Antigravity are read.
- **Aider** keeps a Markdown history in each project, which does not record turn state reliably.
- **Ollama and LM Studio** are model servers, not agents, and have no sessions.

## Agent control

Everything here is off until enabled in Settings › Agents. Checked with unit tests, including the real hook script against the real socket, but not yet on live sessions.

- **Claude Code permission prompts.** *Connect* adds one `PermissionRequest` hook to `~/.claude/settings.json` (other hooks stay, a backup is written). The hook hands the request to the app over `claude.sock` in the app's support folder and prints the app's answer.
  - Only *allow this once* and *deny* exist. A timeout, a closed app, malformed input, or input longer than 6,000 characters gives no decision, and Claude Code asks as usual.
  - Questions (`AskUserQuestion`) and plans (`ExitPlanMode`) are never answered here; the session is marked as waiting.
  - Control and formatting characters in a command are spelled out, so it cannot be disguised.
  - In sessions run by an SDK host, such as T3 Code, the documentation says the hook and the host run side by side and the first answer wins. For a plain terminal it does not say whether the prompt is visible while a hook runs, so it may appear only after the minute; *Answer in Claude Code* releases it at once.
- **Codex messages.** `codex queue --thread <id> --message=<text>`; `--resume` is added for a session that is not running, which starts a turn and uses its limits. The text is briefly visible to your own processes as a command argument.
- **Resume in a terminal.** `claude --resume`, `codex resume` or `cursor-agent --resume` in the project folder. For Claude Code, `claude agents --json` is checked first, because two processes in one session write to the same transcript. There is no such check for Codex and Cursor beyond the observed status.

## TeamClaude in T3 Code

Enable **Monitor Claude Code** and **TeamClaude** under Settings → Agents. This integration is off by default. It requires a single enabled T3 Claude Agent provider using an absolute path to the npm-installed `tcclaude` in a standard bin directory or an NVM Node version. It was checked with T3 Code Beta 0.1.9. The TeamClaude client and its credentials are not bundled.

- The installed npm client's status and config modules run in a local Node process. The client handles authentication. The monitor receives formatted account rows, personal totals and recent shared activity. It keeps these in memory. An older client without those modules falls back to `tcclaude --status` for the minute report. Expired personal Claude reports are hidden when the pool is enabled.
- By default a full check requests status and seven-day usage about once per minute. During an active matched run with the dashboard open, only status refreshes more often, at most every ten seconds. Automatic checks then use up to seven HTTP requests per minute in total. Manual refresh asks for a full check. Failures pause checks for one to five minutes.
- **Shared pool** shows accounts in rotation and recent events by model across the team. Events disappear after ten minutes. A running session shows possible accounts for events on the same model within 12 seconds of local activity, at most 30 seconds old. These coincidences cannot prove who served a request. No account is chosen when several match. This hint never changes session routing or cost attribution.
- **Unflagged** counts accounts without a restriction in the client report. A model can still have a separate limit. A dash means no reading. Reset times are rounded by the client. Your seven-day percentage is your share of pool usage. Low-pool notifications are optional and fire once per low period at two or fewer unflagged accounts. Failed refreshes mark the last reading stale.
- Session matching uses the provider instance ID and native thread ID in the local T3 database, opened read-only. For a terminal resume the monitor checks open Claude sessions, rechecks the mapping and launches `tcclaude --resume` for a match. If it cannot verify the mapping it pauses terminal resume. Opening an existing host still focuses the app. No chat text is needed for matching.
- To diagnose the integration, run `/Applications/VibeMonitoring.app/Contents/MacOS/VibeMonitoring --check-teamclaude`. This explicitly performs a status request and prints aggregate counts only. Changes to the client’s text format or T3's local database schema may require an update.
