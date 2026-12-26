# VibeMonitoring

**Your agents. One glance.**

A native macOS menu bar app for observing local Codex, Claude Code and Grok Build (formerly Cursor) agent sessions, with experimental support for Gemini CLI, Qwen Code, OpenCode, Cline and Roo Code. See recent activity, recorded token usage and quota reports without opening every terminal or chat.

[Download 0.5.21 for Apple silicon (DMG)](https://github.com/Fedorrychkov/vibe-monitoring/releases/download/v0.5.21/VibeMonitoring-0.5.21-arm64.dmg) · [Pre-release and checksums](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.5.21) · [Upgrade precautions](docs/releases.md#install-a-downloaded-build) · [Build from source](#run)

**Monitoring** · Fictional sessions

<img src="docs/panel-0.5.png" width="30%" alt="Panel with projects, task names and what each session needs"> <img src="docs/demo-preview.png" width="66%" alt="Dashboard with projects and three lanes: your turn, agent's turn, to review">

VibeMonitoring observes Codex, Claude Code and Cursor locally and can connect to Quickping for read-only service monitoring. Quickping defaults to `https://quickping.tech`; self-hosted origins are supported. The server needs [the desktop integration endpoints](docs/quickping-integration.md).

An **experimental VPN candidate** adds subscription import, server selection and separate macOS packet-tunnel and experimental network-lock system extensions. It is not installed or activated by the normal build. Installation is gated on signing and provisioning, and on-device crash/leak checks remain outstanding. **Do not rely on the candidate for protection yet.** See [VPN setup and validation](docs/vpn.md).

## 0.5.21 · Agent tasks on Mac and in Telegram

Choose **New task** and give Codex, Claude Code or TeamClaude one small change. The [Harness](docs/harness.md) starts from the last commit in a private Git worktree. It runs your project check, sends new failures back for repair and requests a second review. Inspect the diff, ask for a revision, bring the edits into your folder or save a local branch without switching. Nothing is pushed.

![A sample task with its check, review and diff](docs/tasks.png)

The optional [personal Telegram bot](docs/telegram.md) runs on your Mac. Pair a private chat, choose projects and permissions, then use `/new`, `/live` and `/results`. You can dictate a draft and confirm the text before starting. Keep the Mac awake and the app open. Telegram stores bot messages in the cloud. Agents can send project code to their provider and use your plan.

[Follow a task from a phone](https://vibemonitoring.web.app/en/articles/harness-telegram/) · [Access and privacy](SECURITY.md#personal-telegram-bot)

## Development Center

Open **Dashboard → Dev Center → Products** and choose a folder from Work. Group repositories, keep notes and run a checklist for a bug fix, a feature or a release. Edit pending steps, review an agent reply and save a repeatable template. Each step waits for your decision.

[Walkthrough](https://vibemonitoring.web.app/en/articles/dev-center-pipelines/) · [Local data and chat permissions](docs/development-center.md) · [Release notes](docs/releases.md)

![Development Center showing a three-step bug fix with sample data](docs/pipeline-0.5.12.png)

## What’s new in 0.5.0

- **Work** is the first tab: projects, their branches, and the sessions in them. A row shows the task name and what it needs: *Asks a question*, *Has a plan to approve*, *Asks for permission*, *Stopped at the length limit*, *Stopped with an error*. **Usage**, **Mac** and **Network** hold everything else.
- **To check** collects what the monitor cannot know: a turn that went silent, or a Claude Code tool call that [may need permission](docs/agents.md#may-need-permission).
- **New results** stay marked until you look at them, so nothing is lost after a break. A finished turn is *not checked* unless CI passed for exactly the commit on disk. This replaces **While you were away** and the Status view.
- The **Dashboard** window shows *Your turn*, *Agent's turn* and *To review* for all projects or one of them.
- A VPN problem is one strip on every tab with one action.
- **Keys**: ↑ ↓ choose a task, Return opens it, Escape goes back, ⌘1–⌘4 switch tabs, ⌘D opens the dashboard. *Allow once* has no shortcut on purpose.
- Refresh, diagnostics, the guide, settings and quit are in the **•••** menu. Customize panel changes the order and visibility of blocks inside their tabs.

## More

**Settings → Panel → Dashboard shortcut** can open the full dashboard from any app with Control–Option–V, M or D. The shortcut starts off. macOS registers only the chosen combination. If the combination is taken, the previous shortcut stays active.

With Worktrees enabled, past T3 sessions and Cursor workspaces are [matched to their projects](docs/agents.md#project-matching-in-042). Select a change count for a local Git preview. The list covers the whole checkout, including changes made outside an agent.

For a GitHub.com project, expand the repository and enable **GitHub PRs & CI**. The app uses your installed, signed-in GitHub CLI to check each displayed commit. Select the CI result or PR number to open GitHub. See [matching rules and refresh intervals](docs/agents.md#github-prs-and-ci).

In **Usage & costs** (called **Usage by model** in 0.3.24), choose **Projects** to compare estimates. Select any row to see its models, providers and daily totals. The app uses the same local responses for both views.

In **Mac**, CPU is the share across all cores: a process that keeps one core busy on a 12-core Mac uses about 8%. Point at a value for the Activity Monitor scale.

Use **••• → Diagnose agents…** or **Diagnose session…** to review the local process, quota report and [network checks](docs/agents.md#agent-diagnostics). **Run check** tests the chosen public destination over the current route. The **Processes to review** list explains long periods without journal updates and resource use after a turn. It can open Finder or Activity Monitor.

## What works

- Menu bar indicator with the number of sessions waiting for you and of active turns.
- **Customizable panel**: reorder or hide blocks inside their tabs, close them, pin or hide projects and sessions. Hiding changes only the view, and a VPN problem is shown even when its block is hidden. The layout is stored locally.
- Experimental readers for Gemini CLI, Qwen Code, OpenCode (read-only SQLite), Cline and Roo Code. Any model used through a supported agent, such as DeepSeek, Llama or a local Ollama model, is shown by name. Cline and Roo Code tasks that stop for approval or an answer are shown as needing attention. These readers follow each agent's public source and are not yet confirmed on real installations; see [agent formats](docs/agents.md).
- Explicit relative timestamps; completed turns keep their completion time. Recorded turn duration is shown in details when available.
- Cumulative input, cached input and output token snapshots from Codex.
- Last reported short and long usage windows, when present in the journals.
- **Usage limits** card: Codex limits from its journals and Claude Code 5-hour/weekly limits through an optional status line bridge. Cursor does not store usage locally and is shown as unavailable.
- **Usage & costs** shows token counts and estimated API costs across providers. Move or hide this card independently of **Usage limits** in Customize panel.
- **[TeamClaude in T3 Code](docs/agents.md#teamclaude-in-t3-code)** (opt-in) shows shared activity and rotation, pool restrictions, five-hour and weekly account usage, and your own seven-day request, token and share totals. Matched sessions use `tcclaude` for terminal resume.
- **Agent worktrees** window: linked git worktrees of repositories agents work in, grouped by repository and by the agent that likely created them, with uncommitted/unpushed/merged state, active-session links, on-demand disk usage, Finder/Terminal/editor shortcuts and `git worktree prune` for records whose folders are gone.
- **Open a session** where it lives: the app or terminal that shows it, Codex by link, or `--resume` in a terminal. A Claude Code session that is open elsewhere is not resumed twice.
- **Agent control, off by default** (Settings › Agents): send a message to a Codex session through `codex queue`, and answer Claude Code permission prompts with *Allow once* or *Deny*. Nothing is approved without a click; without an answer in a minute, or while the app is closed, Claude Code asks as usual. See [agent formats](docs/agents.md#agent-control). Not yet confirmed on live sessions.
- **Load** card: CPU and memory of agent sessions (including the builds and tools they start), agent apps such as T3 Code, Claude, Codex or Cursor, and any other process that is heavy (25% of a core for about 10 seconds, or 1.5 GB). The session card shows its agent's load, and a quiet running session can stay *Running* while its processes are busy. Cards, sorting and active-turn counts use the same status. Ambiguous project/session matches are marked `≈` and do not change session status; process samples older than 15 seconds do not extend it. Can be turned off in Settings.
- Optional notifications when a turn observed as active finishes, and when an agent needs you.
- Custom Codex home directory, refresh controls and a separate dashboard window.
- A demo mode using fictional data for screenshots and development.
- VPN candidate: expandable protection controls, menu status shield, passive receive/send rates, manual TCP availability and phased DNS/HTTPS checks. The independent network lock is experimental; device crash/startup/leak checks remain outstanding. In-place server switching is experimental and can interrupt existing connections.
- VPN routing (experimental): sites, IP addresses and networks can go direct or through the VPN, edited in a window instead of configuration files. Optional suggestions find API/CDN domains a site needs from the active browser tab and connection site names (memory only). Connection history with stability checks, warnings and optional automatic switching within the selected server’s [Happ group](docs/vpn.md#happ-route-groups). Personal and TCP-only routes stay manual.
- Optional Quickping sign-in through the system browser, with PKCE, explicit read-only consent and credentials in macOS Keychain.
- Quickping service status, last check results, latency and open incident counts. Failed requests preserve previous results and mark them stale.
- Optional Brave download/privacy-help links. No browser or personal browser profile is bundled or imported.

Agent monitoring requires no account, API key or server. Quickping is optional. No third-party Swift package is required.

## Run

Requires macOS 13+ and a Swift 5.9+ toolchain, available with Xcode or Command Line Tools.

```sh
git clone https://github.com/Fedorrychkov/vibe-monitoring.git
cd vibe-monitoring
./scripts/build-app.sh
open dist/VibeMonitoring.app
```

The script builds and ad-hoc signs the monitoring-only `.app`. It leaves out both VPN extensions and skips loading VPN credentials. A previous protection request still shows a warning. Use the VPN edition to check its status. It does not install a helper, change login items or modify system networking. Ready-made downloads, when published, are listed on [GitHub Releases](https://github.com/Fedorrychkov/vibe-monitoring/releases). Experimental builds are labeled pre-release; drafts are visible only to maintainers. See [installation, release status and source builds](docs/releases.md). The VPN candidate has a separate build command and certificate requirements in [the VPN guide](docs/vpn.md).

Distribution is through this open-source repository and GitHub Releases only. The ready-to-install format is a Developer ID-signed, notarized DMG; there is no App Store release planned. People downloading that build will not need Xcode or an Apple Developer account.

To run with fictional demo data:

```sh
open dist/VibeMonitoring.app --args --demo
```

Development and checks:

```sh
swift test
swift run vibe-monitoring-scan --demo
swift run vibe-monitoring-scan
```

The scan command prints aggregate counts only; it does not print project paths, session IDs, prompts or credentials.

## How status is determined

VibeMonitoring reads local JSONL journals under `~/.codex/sessions`, or the configured Codex home. `CODEX_HOME` is used as the initial default when inherited by the process; Settings can override it for apps launched from Finder.

| Display | Evidence |
| --- | --- |
| Active turn | A `task_started` event with no matching completion, and a local event within the last three minutes |
| Turn finished | A matching `task_complete` event |
| Interrupted | A matching `turn_aborted` event |
| Needs attention | An explicit approval, user-input or error event, if the Codex version records one |
| No recent signal | An unfinished turn whose journal stopped emitting events |
| No turn signal | The available tail contains no recognizable turn lifecycle event |

**These are observed journal states, not a process-liveness guarantee.** A crash may leave an unfinished turn behind; long model calls may also stop producing events temporarily. Neither case is automatically declared a failed agent. Not all Codex versions persist approval events, so missing activity is never guessed to mean “waiting for permission.” Cloud-only sessions that do not have local journals are not covered.

The reader examines the 40 most recently modified journal files. The app walks the journal directories every 10 seconds (or on Refresh), so a new session can take that long to appear; known journals are checked every 2 seconds. On first read it loads a metadata prefix and a 2 MiB activity/token tail. It also searches backward in 64 KiB blocks to recover the latest turn's lifecycle, which may start much earlier in a long journal. Subsequent refreshes read only appended bytes; large gaps trigger recovery again. It handles incomplete lines, truncation and replacement, skips symlinked journals, and bounds individual records. Unknown record types are ignored. Earlier turns outside the available tail are not reconstructed.

Codex's journal format is an internal format and can change. The parser supports the `session_meta`, `turn_context`, `event_msg` and `token_usage_record` structures observed in Codex 0.160–0.169 journals. Parser tests use synthetic examples, not exported user sessions.

### Claude Code and Cursor

Each agent can be turned off in Settings; a missing directory for an agent you do not use is not reported as a problem. Each source reads its own 40 most recent transcripts with the same bounded tail reader.

- **Claude Code** — `~/.claude/projects/<project>/<session>.jsonl` (or `$CLAUDE_CONFIG_DIR`). A user prompt starts a turn; an assistant message with `end_turn` finishes it; `[Request interrupted…]` marks it interrupted; a pending `AskUserQuestion`/`ExitPlanMode` call or a `max_tokens`/`refusal` stop shows Needs attention. Local slash commands, meta records and subagent (sidechain) transcripts are not turns. The latest local cost snapshot supplies model totals when available. Further messages add usage including cache reads and writes. Without a snapshot, long transcripts show partial totals. Permission prompts are not recorded in the transcript, so they appear as a quiet active turn.
- **Cursor** — `~/.cursor/projects/<workspace>/agent-transcripts/<id>/<id>.jsonl`. These lines have no timestamps, model or token counts. Status is inferred: a pending request or tool call is active; a reply followed by 20 s without writes, or a `turn_ended` record, is finished; an unanswered request quiet for 10 minutes shows No turn signal. The workspace folder name is resolved against existing directories.

Both formats are internal and undocumented; they were checked against Claude Code and Cursor transcripts present in November 2026.

## Worktrees

Repositories are found from session project folders and from `~/.codex/worktrees`, `~/.claude/worktrees`, `~/.cursor/worktrees` and `~/.t3/worktrees` (two levels deep). For each repository the app runs `git worktree list --porcelain`, then `git status`, `git log -1` and `git merge-base --is-ancestor` per worktree, at most once a minute and with `GIT_OPTIONAL_LOCKS=0`, so it never writes an index an agent is using.

| Owner | Evidence |
| --- | --- |
| Codex | Path under `.codex/worktrees/`, or branch `codex/…` |
| Claude Code | Path under `.claude/worktrees/` or a Claude Code session scratchpad in `/tmp/claude-<uid>/`, or branch `claude/…` / `worktree-…` |
| Cursor, T3 Code | Path under `.cursor/worktrees/` / `.t3/worktrees/` |
| Other | Anything else, e.g. detached review checkouts in `/tmp` |

"Looks finished" means: no uncommitted or untracked files, no active session, and HEAD is contained in the default branch. A deleted upstream alone is not enough — git then reports no ahead count, so such a worktree is shown as "upstream deleted · publish state unknown". Squash merges are not detected as merged.

**The app does not delete worktrees or branches.** The only changing action is *Prune*, which first shows git's dry-run list and then removes git's records of worktrees whose folders no longer exist; locked worktrees are skipped and no files are removed. If a missing worktree's HEAD is the only reference to its commits (typically a detached review checkout), pruning would let a later `git gc` delete them, so the app first creates `recovery/<folder>-<sha>` branches for them and re-checks right before pruning; it refuses to prune if any such record remains. Folders found outside a repository are re-checked after 5 minutes or on manual refresh. Disk usage runs `du` only when requested.

## Usage limits

- **Codex:** the newest `rate_limits` report among recent journals.
- **Claude Code:** it passes `rate_limits.five_hour` / `seven_day` only to its status line command. *Settings › Limits › Connect* sets `statusLine` in `~/.claude/settings.json` (backup: `settings.json.vibemonitoring-backup`; the file is rewritten with sorted keys) to a small shell script. The script saves its input to `~/Library/Application Support/VibeMonitoring/claude-statusline.json` (mode 0600, through a per-run temporary file and atomic rename, so parallel sessions do not collide) when it contains limits, then runs your previous status line command so its output is unchanged. That input also contains the session ID, working directory and model; only `rate_limits` is read. *Disconnect* restores the previous command and removes the files. Reports update when Claude Code refreshes its status line; API-key sessions have no plan limits.
- **Cursor:** only the subscription type is stored locally. Live usage would need Cursor's sign-in token, which is not read.

## Tokens and costs

Open the separate **Usage & costs** card below **Usage limits** and select **Today**, **7 days** or **30 days**. Days start at local midnight and include today through the displayed time. Expand **Daily totals** to see days with activity. New input, cache reads, cache writes and output each show tokens and estimated USD. The first read scans local journals and can take a minute. Subsequent reads reuse the in-memory index.

- The report uses dated Codex and Claude responses. It excludes shared pool statistics and session-wide cost snapshots. Matched T3 TeamClaude sessions, other T3 providers and sessions with unknown providers have separate rows when TeamClaude monitoring is enabled.
- Dollar amounts estimate standard text API costs using a built-in rate table. Actual subscription or team charges can differ. The app counts tokens without a known rate and identifies them in partial estimates. See [sources and accounting scope](docs/agents.md#usage-by-model).
- Session details still show recorded thread totals and any available Claude session estimate. For long Codex threads, **Read full model breakdown** loads earlier records on demand. Cursor transcripts provide no model or token counts.

## Privacy

- The [personal Telegram bot](docs/telegram.md) is optional and disabled by default. Pair one private chat, choose folders on the Mac and grant individual actions. You can share names and statuses for all projects, including new ones. Content and commands stay limited to selected folders. Optional access covers assistant replies, task details, source diffs, existing Codex threads and isolated tasks. Use /projects to switch, /live to follow progress and /results to review finished work. Voice navigation and drafts use local speech recognition after Telegram delivers the recording.

- **Run check** performs system DNS and unauthenticated HTTPS requests to the displayed destination and, where supported, its public status feed. These services can see the connection’s source IP. The check sends no session text, project paths, access tokens or account identifiers. The app does not switch routes or stop processes in response to a diagnostic.
- GitHub checks are off by default. Enabling them for a project sends its GitHub repository name and commit IDs through the local GitHub CLI for the current app run. Session transcripts, local paths and costs stay local. The app does not request or store a GitHub token.
- Journal scanning is local. Optional TeamClaude monitoring uses the installed client to contact its configured service. Saved Quickping connections resume polling every 30 seconds on launch.
- Quickping authorization and monitoring contact only the selected server. API redirects are rejected, browser cookies are not copied into API requests, and the read-only token is stored in macOS Keychain. Disconnect removes local access and attempts server revocation; if offline, the app explains how to revoke it on the website.
- No telemetry, analytics or crash-upload SDK.
- The local scanner skips `auth.json`, API keys, Claude/Cursor sign-in tokens and subscription links. TeamClaude authentication stays in the client process.
- Agent folders are only written on explicit request: *Prune* (git worktree metadata) and the Claude status line bridge (`~/.claude/settings.json`).
- Conversation text, command arguments and tool outputs are not displayed, persisted or uploaded. The JSONL files themselves contain these fields; the parser extracts only the metadata it needs.
- macOS UserDefaults stores panel layout, pinned and hidden identifiers, guide dismissal, shortcut choice, agent settings, notification preferences and the non-secret Quickping server origin.
- VPN routing suggestions are off by default. When on, the app reads the active browser tab's address via Apple Events and the tunnel reads site names from Xray's log through a FIFO; both stay in memory for 30 minutes and are never written or sent. Connection history (`~/Library/Application Support/VibeMonitoring/vpn-history.json`) holds check results and server names only.
- The VPN candidate stores the subscription in the user's Keychain. Before enabling a VPN configuration, the app resolves the selected server and sends its credentials to the system extension over XPC with signing requirements on both peers. The system extension writes credentials to the file-based System Keychain, accessible to its own signed code. VPN preferences contain a persistent Keychain reference, a non-secret node ID and validated server IP addresses; no subscription URLs or credential UUIDs are written there.
- Task names come from Claude Code journals and the Codex `session_index.jsonl`. They paraphrase the conversation, so they are shown only on screen, kept in memory, never put in notifications or sent, and can be turned off (**Filter** menu or **Settings → Panel**). The list of seen results holds session ids and times.
- Claude Code permission prompts, only after you connect them, are passed to the app over a Unix socket that only your user can open. The complete tool input is shown on screen, kept in memory until answered, and never written to disk, logs or notifications. Messages you type for Codex are handed to the local `codex` command and not stored by the app.
- The Load card reads the current user's process table locally every 3 seconds (libproc, no privileges). Agent diagnostics also show process IDs and match confidence. Command arguments are read only for `node`/`bun` to recognise an agent package and are not displayed or kept. Other users' system processes are not readable and count only in the totals.
- Project folder names appear locally in the UI and, if enabled, finish notifications. Use `--demo` for public screenshots.

## Next modules

1. **Quickping:** finish a live browser sign-in check against a deployed server; add per-service incident history later. Current integration covers the account's first 100 active services, with explicit truncation and unknown status for overdue server checks.
2. **Network protection:** provision/notarize the candidate and complete crash, DNS/IPv6, wake, network-change and reboot checks. Provider code and status evaluation are implemented, but compile/unit tests are not leak tests.
3. **Connections:** extend the tested transport/format set after the initial plain/Base64 VLESS, VMessAEAD and Trojan paths. No assumption that another app's private configuration is an import API.
4. **Other agents:** provider-specific event adapters. Claude Code is a candidate for hooks/OpenTelemetry; unknown processes must not be given invented progress or cost data.

## Contributing

Small changes and synthetic regression tests are welcome. Do not attach real Codex, Claude Code or Cursor transcripts, account data, auth files, VPN subscriptions or private project paths to issues or pull requests. See [CONTRIBUTING.md](CONTRIBUTING.md).

MIT licensed. Independent project, not affiliated with OpenAI.
