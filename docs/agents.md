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

## Usage by model

Open the **Usage & costs** card and choose **Models** on the dashboard. It starts just below **Usage limits** and has its own visibility, position and expansion settings. **TeamClaude accounts** stays inside **Usage limits** alongside the pool status.

The period report scans local Codex sessions and top-level Claude journals modified during the last 30 calendar days. It uses response timestamps in the Mac's local time zone. The dashboard's 40-journal limit applies only to the live session list. The initial scan starts when the report opens and can continue with the panel closed. Indexes stay in memory. While expanded, the report checks for changes about every 30 seconds.

- Codex uses individual response usage and deduplicates response IDs. A matching turn ID can supply the model when a response lacks one. Older journals with only token-count events use the last response counters keyed by cumulative total. Reasoning tokens are already part of output.
- Claude uses the last recorded usage for each message ID. Nested subagent transcripts, sidechains and synthetic replies are excluded. The original session ID determines the provider when a message has been copied. Without an unambiguous T3 mapping the provider is unknown. That label does not establish a personal subscription.
- Missing or undated records can leave gaps. The reader skips oversized lines above 8 MiB. A zero activity day has no row. Counts are limited to local responses and may differ from a provider's dashboard.

Standard text API rates were checked on 2026-12-23. The app prices each response separately before adding results. It applies the documented long-context thresholds, counts cached input once and assumes the shorter cache-write duration unless Claude supplies hourly counters. Unknown rates and incomplete price inputs are excluded from USD. Speed tiers, non-text rates, tools, discounts, subscriptions and pooled billing are outside this estimate.

Rate sources include [Anthropic pricing](https://platform.claude.com/docs/en/about-claude/pricing) and OpenAI model pages for [GPT-6.3 Astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra), [GPT-6.2 Astra](https://developers.openai.com/api/docs/models/gpt-6.2-astra), [GPT-6.2 Sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol), [GPT-6.1 Sol](https://developers.openai.com/api/docs/models/gpt-6.1-sol), [GPT-6 Astra](https://developers.openai.com/api/docs/models/gpt-6-astra) and [GPT-6 Sol](https://developers.openai.com/api/docs/models/gpt-6-sol).

## Usage by project

Choose **Projects** in **Usage & costs**. The first six rows are ordered by estimated USD. Search matches full local paths. The overall total includes rows outside the filter. Select a row to inspect that project's token categories, providers and models. For 7 or 30 days, expand **Daily totals** to see days with activity.

The same deduplicated and priced response contributes once to the overall total and once to a project in each applicable period. For Codex, an explicit response folder takes priority over the current turn context and session metadata. A conflicting turn ID prevents use of that turn's context. Claude uses the assistant record's working folder. Missing or unusable paths remain under **Unknown project**. A folder can be known even when the Claude provider is unknown.

Known worktrees and their subfolders share a total under the main project folder. This uses the current local Git snapshot. With Worktrees off, totals are grouped by recorded folder. Names alone never establish a match. Project paths stay in memory, and changing the grouping needs no extra scan of agent files.

### Project matching in 0.4.2

With Worktrees enabled, both Projects views and the usage report can recover past T3 checkouts. Live Git matches take priority. For a folder under `~/.t3/worktrees`, a read-only query of `~/.t3/userdata/statev2.sqlite` matches the worktree path to a unique project root, including archived threads. **T3 · project history** keeps these sessions together without showing a current branch or changes for a missing checkout. This local lookup is independent of TeamClaude pool monitoring. Missing or conflicting records leave the original folder visible.

Cursor can replace punctuation in the home folder with dashes. The reader checks the actual home path as well as dashed folder names. When a path cannot be resolved on disk, Worktrees also checks the local folder URLs in `~/Library/Application Support/Cursor/User/workspaceStorage/*/workspace.json`. Conflicting workspace records and remote URLs are ignored. Sessions without a match stay under **Unknown project**. Neither T3 nor Cursor metadata overrides the working directory for agent actions.

## GitHub PRs and CI

Choose **Agents → Projects** in the menu bar panel (0.4.1+) or the full dashboard. Enable Worktrees in Settings if needed. For a recognized GitHub.com origin, expand a project and turn on **GitHub PRs & CI**. This applies to the local repository and matching origin until quit. Use the same checkbox to stop polling. A request already in flight may finish.

The app uses the signed-in [GitHub CLI](https://cli.github.com/manual/gh_api) from a standard system, Homebrew or MacPorts location. Run `gh auth status --hostname github.com` to check your sign-in. Supported origins use HTTPS, `git@github.com:owner/repo.git` or `ssh://git@github.com/owner/repo.git`. Other hosts, custom SSH aliases and origins with embedded passwords are skipped.

Each read-only [commit query](https://docs.github.com/en/graphql/reference/commits) uses the owner, repository and full local HEAD SHA. The check count is the total number of reported contexts. It includes commit statuses and check runs. PRs must match the base repository and either the [PR head](https://docs.github.com/en/graphql/reference/pulls) or the merge commit of a merged PR. The app checks up to 20 associated PRs and flags a truncated result. A missing commit, no reported checks, CI success and review approval have separate meanings. Uncommitted changes are outside CI coverage.

While the project is expanded in the open panel or dashboard, pending checks refresh after two minutes, other results after four, and failures to fetch after five. The refresh button requests an immediate update. The cache uses the repository and full SHA. Results older than five minutes or affected by a refresh error are marked stale. Local monitoring works without the CLI or a network connection.

## Agent diagnostics

Open the stethoscope in the panel or choose **Diagnose session…** from the session menu. The local view uses existing process and journal samples. A CLI may be invisible when an agent runs remotely or inside a desktop app. Session limits take priority for Codex when available. Other local reports may describe a different session. Reports older than 15 minutes, future timestamps and expired windows cannot establish current exhaustion. The TeamClaude pool uses its own freshness threshold of 150 seconds. A pool count does not identify the account handling a request.

**Run check** is manual and works without the VPN extension. It runs a system DNS lookup and a separate HTTPS HEAD request over the Mac’s current route. The check uses a temporary session without stored credentials, cookies, cache or redirect following. It sends no prompt or inference request. The public endpoint is a reference. A custom proxy, TeamClaude gateway, streaming connection or authenticated call may take another route or behave differently. Change the target in the picker to compare services. Results stay in memory and are marked stale after five minutes.

| Reference | HTTPS HEAD destination | Provider information |
| --- | --- | --- |
| Codex via ChatGPT | `chatgpt.com/` | [OpenAI](https://status.openai.com/api/v2/summary.json) · Codex API, Desktop and CLI |
| OpenAI API | `api.openai.com/v1/models` | [OpenAI](https://status.openai.com/api/v2/summary.json) · Responses |
| [Claude](https://code.claude.com/docs/en/network-config) | `api.anthropic.com/v1/models` | [Claude](https://status.claude.com/api/v2/summary.json) · Claude Code and Claude API |
| [Grok Build / Cursor](https://cursor.com/docs/enterprise/network-configuration) | `api2.cursor.sh/` | [Manual status link](https://status.x.ai/) |
| [Gemini API](https://ai.google.dev/api) | `generativelanguage.googleapis.com/v1beta/models` | [Manual Google Cloud status link](https://status.cloud.google.com/) |

OpenAI and Claude checks also read a public summary with a GET request. Missing components or an unreadable feed leave status unknown. A response such as 401, 403, 404 or 405 confirms an HTTP reply. A 429 applies to this unauthenticated probe. None of these establishes the account’s quota. DNS has an eight-second deadline and HTTPS has a six-second deadline. Cancellation discards late results. The check never edits routing rules, changes VPN servers or recovers a session automatically.

## Processes to review

The **Load** sampler already runs every three seconds while enabled. The stethoscope turns orange when there is a finding. Review the PID, program, one-core CPU percentage, memory, reason and attribution in **Agent diagnostics**. The project link reveals the folder in Finder. Search for the PID in Activity Monitor.

- A running turn needs at least ten minutes without a new journal signal and five continuous minutes with either less than 1% of one core across the measured tree or at least 90% of one core in an individual process.
- After a recorded completion or interruption, an individual process needs at least two continuous minutes at 25% of a core or 1.5 GiB of physical footprint. A process started after the turn ended is excluded.
- **Unassigned agent processes** shows agent processes running outside known project folders. Expand a row to compare each child PID, CPU use and memory. A process using at least 90% of a core for ten continuous minutes is flagged as sustained load with no session attribution. This can happen when a desktop application shares one server across multiple sessions.
- For session-specific findings, ambiguous matches, hidden sessions, known input requests and active subagents are excluded. Process IDs are paired with launch timestamps. A child reparented to launchd can keep its prior attribution only while continuously observed after its parent exits. Sampling gaps over 15 seconds reset the observation.
- Builds, language servers and long network waits can meet these thresholds. Review is advisory. It never changes the reported turn phase or sends signals to a process. Turning off Load clears the observations.

## SQLite databases

OpenCode and the Cline SDK engine keep sessions in SQLite with write-ahead logging. VibeMonitoring opens them read-only with a 200 ms busy timeout, runs one bounded query and closes the connection. It queries again only when the database or its WAL file changes. An unknown schema is reported as an issue instead of being guessed at.

## Grok Build

Cursor was renamed Grok Build on 2026-11-30. Its transcripts are still read from `~/.cursor`. If a later version moves them, the agent will show as not found rather than with wrong data.

## Not supported yet

- **Antigravity** agent conversations. Cline or Roo Code running inside Antigravity are read.
- **Aider** keeps a Markdown history in each project, which does not record turn state reliably.
- **Ollama and LM Studio** are model servers, not agents, and have no sessions.

## May need permission

Claude Code does not record that it waits for permission. Without the hook below, the panel can only guess, and says so: *Quiet, may need permission*. All of these must hold:

- the last known permission mode asks (`default`, `manual`, `acceptEdits` or `plan`). In `bypassPermissions`, `dontAsk` and `auto` nothing is guessed;
- a tool call that can ask has no result, the journal has been silent for 45 seconds, and no subagent is working;
- the session's process uses less than 10% of a core, when it can be matched.

A command that waits for the network looks the same, so this never sends a notification and is listed under *to check*, not *needs you*. The rule was checked against the author's journals (126,668 finished calls): 1,886 took a minute or longer, and the modes above leave 6 of them. That sample is almost entirely `bypassPermissions`, so how often it finds real prompts is not known.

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
- By default a full check requests status and seven-day usage about once per minute. During an active matched run with the dashboard open, only status refreshes more often, at most every ten seconds. Under normal conditions automatic checks use up to seven HTTP requests per minute. A timeout or transient connection failure can retry the affected read once within the same check. HTTP errors, including sign-in failures and rate limits, do not trigger this retry. Failures pause automatic checks for one to five minutes. The refresh button next to TeamClaude requests a full check even during that pause. It allows one request at a time and at most one manual check every two seconds.
- **Shared pool** shows accounts in rotation and recent events by model across the team. Events disappear after ten minutes. Nothing links an event to a session, so sessions show no account.
- **Unflagged** counts accounts without a restriction in the client report. A model can still have a separate limit. A dash means no reading. Reset times are rounded by the client. Your seven-day percentage is your share of pool usage. Low-pool notifications are optional and fire once per low period at two or fewer unflagged accounts. Failed refreshes mark the last reading stale.
- Session matching uses the provider instance ID and native thread ID in the local T3 database, opened read-only. For a terminal resume the monitor checks open Claude sessions, rechecks the mapping and launches `tcclaude --resume` for a match. If it cannot verify the mapping it pauses terminal resume. Opening an existing host still focuses the app. No chat text is needed for matching.
- To diagnose the integration, run `/Applications/VibeMonitoring.app/Contents/MacOS/VibeMonitoring --check-teamclaude`. This explicitly performs a status request and prints aggregate counts only. Changes to the client’s text format or T3's local database schema may require an update.
