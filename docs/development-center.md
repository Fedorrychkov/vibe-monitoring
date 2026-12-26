# Development Center · local 0.5.19 (53)

[Personal Telegram bot](telegram.md) covers pairing, voice drafts and managing tasks from a phone.

The [task guide](harness.md) covers giving a change to an agent, its checks and taking the result, plus read-only reviews of existing changes. The public 0.5.12 download supports manual chat drafts and pipelines.

Open **Dashboard → Dev Center**. For a first run, try the [bug fix example](#example-workflow).

## Interface language

Open **Settings → Panel → Language**. **System default** follows the first supported language in the macOS list and falls back to English. Choose **English** or **Русский** to override it for this app. The choice persists across launches. Project names, notes, commands and agent replies stay in their original language.

## Local UI preview

After building a local VPN candidate, run `scripts/package-ui-preview.sh` with the same `VIBE_DIST_DIR`. Open **VibeMonitoring Preview.app** alongside the installed app. It has a separate bundle identifier, no embedded network extensions and fictional data. Product edits stay in memory. Agent requests and live diagnostics are disabled in the preview.

On Work, click **Your turn**, **Working** or **New** to filter sessions across projects. The Dashboard sidebar keeps the project list from Work, including history and folder shortcuts. Activity filters only narrow the session board. Click **Show all sessions**, choose a project or click **All projects** to clear the activity filter. The **Agent**, **Show finished** and hidden-session settings still apply. Your turn includes sessions that need a status check. Open **Dev Center → Products → Orbit** to explore the overview, select **Pipeline** to review steps or **Notes** to add an example decision. **Studio** illustrates a paused pipeline and **Design Kit** starts empty.

## Getting started

1. Open **Work → Workspace → Add folder**. The folder remains visible without agent history. Worktree discovery groups recognized checkouts when enabled. Removing a shortcut leaves files and sessions alone.
2. Open **Dev Center → Products**. Choose **+ → New from folder…** to create one product per folder. Existing links open their product. A folder added in earlier versions appears under **From Work** in an empty library or **Open from Work** in the sidebar. You can also choose **+ → New empty product…** and name it. Inside a product, **Add folder…** links one or more folders directly and keeps them on Work. **Link from Work** links known paths. Unlinking leaves Work shortcuts intact. Use the sliders beside **Workspace** to show product progress, activity counts, reminders and folder shortcuts in the panel. **Review later** in session details survives marking a result as seen.
3. Save requirements, decisions, open questions and hypotheses with their sources. Add steps to a pipeline. Use the arrows to reorder, pause with a reason, or resume. An accepted step keeps its evidence. Deleting a product removes its saved notes and pipeline history.
4. **Plan** and **AI review** prepare a draft. Add relevant excerpts and choose a CLI before sending. **Manual check** records a human decision. **GitHub CI** uses the existing per-repository GitHub opt-in and requires a successful report for the matching SHA and a clean Git snapshot no older than 90 seconds. Refresh Git after changing files. A snapshot can become outdated before the next read. Acceptance records the observed SHA and checkout.
5. Refresh usage explicitly. Each matched repository contributes once per product. The same repository can be linked to different products, so totals can overlap. An accepted step may reference one reported session snapshot, once per product. A session can cover many tasks. Missing dollar amounts mean the journal supplied no usable estimate. Product estimates use the existing journal rate table. Neither figure establishes a charge.

## Example workflow

1. Open a product and choose **Pipeline → Fix a bug**. Enter “Search loses the selected folder” as the goal. The preview shows who handles each step. **Build a feature** adds a review. **Check a release** includes GitHub CI and needs a linked checkout.
2. Select **Customize steps**. Choose a step, edit its instructions, insert a step after it, duplicate it or move it with the arrows. **Create pipeline** saves your queue locally. Nothing runs on creation.
3. Reproduce the issue and enter the observed behavior under **Your result**. Click **Accept & continue**. On the planning step, inspect **Previous result**. Optionally select **Include previous result** before **Draft in Chat**. Review the input before sending. Return with **Review result in Pipeline** and choose **Use reply as draft**. Edit the answer before accepting it. You can also write your own plan without sending anything.
4. Implement the change in your editor. Repeat the test, record the result and choose **Accept & finish**. Accepted results appear in **Results & history**. Unsaved results stay in memory until quit.
5. Use **Edit steps** for pending work, **Add step** to extend the queue, or **Add as step** on a saved note. **Save template** keeps the instructions and checkout paths for this product. Append a template to a queue or start a fresh run. **Repeat pipeline** lets you review the steps before starting over. Prior results, session usage and CI evidence stay in the earlier run.

## Local tools

Opening a tool tab automatically reads a local snapshot. Switching back shows the previous snapshot while updating it. **Refresh** repeats the read on demand. Each tab tracks its own progress, with no background polling. The demo uses sample data only.

- **Localhost** reads a snapshot of TCP listeners belonging to the current user. Loopback and wildcard bindings are shown. Wildcard listeners can also be reachable on other interfaces. Use the browser action only for a known web service. There are no background port checks, probes, stop buttons or process restarts.
- **Dev Doctor** checks common locations, nvm installations, numeric Node versions in up to 80 project folders, and the recognized TeamClaude wrapper in T3. It does not source shell profiles. A discovered binary may still need a working login.
- **MCP & Skills** lists names from common user-level JSON configurations, basic Codex TOML section headers and skill directories. Complex TOML, plugins and remote or project-specific configurations may be missed. **Save to…** adds a product reference. It grants no permissions and writes no provider configuration.

## Chat boundaries

Open **Chat** from a product or directly in Dev Center. This is a separate conversation. Existing sessions remain in **Work**. Choose an agent and, optionally, a product before typing. **CLI found** confirms the executable was detected. Login is unverified. Chat starts disabled on each launch. Use **Enable chat until quit** or Settings → Agents. **New chat…** asks before clearing messages and the draft. Use a macOS Dictation shortcut in the focused message field for voice input. There is no background microphone capture or voice call.

**Review & send** displays the exact input VibeMonitoring passes to the CLI. Product notes are opt-in. The last four exchanges are included by default in a continuing conversation. No folder, transcript, saved tool reference or CI log is attached automatically. A provider can add its own instructions and retain requests. TeamClaude can start its own proxy. The CLI uses its own authentication, provider and quota. A local CLI can use a remote model.

Each **Send once** starts one process in a fresh temporary directory. The request travels over standard input. Codex is asked for an ephemeral read-only session with user config, shell tools, hooks and web search disabled. Claude Code and TeamClaude are asked for safe mode, empty tools and no session persistence. Support depends on the installed client and managed settings. These flags are not a system security boundary. The app does not fall back to another provider. Stop requests termination of that process. The provider may already have received the request. The app retains the most recent 20 exchanges in memory until cleared or quit.

## Storage and verification

Product data is local, unencrypted JSON in ~/Library/Application Support/VibeMonitoring/Workspace/products.json. Keep sensitive content out of notes and evidence. Folder paths, review identities and UI preferences use app defaults. An unreadable product library disables saving to preserve existing data.

See [Startup and recovery](network-lock.md#052--startup-and-recovery) for the distinction between restoring windows and enforcing a packet filter. Launch at login is opt-in in Settings → Panel.

Before installing a VPN build, sign the app and both embedded extensions, notarize the final archive, staple the app and download the accepted JSON report using `xcrun notarytool log`. Run `scripts/verify-vpn-install.sh /path/to/VibeMonitoring.app /path/to/ticket.json`. This checks the three bundles without activating extensions.

For further on-device testing, verify upgrades from older builds, dashboard and panel sizing, reopening, denied login registration, saved pause, delayed filter, unavailable Keychain, wake, and recovery with a disconnected tunnel. Check for direct traffic during boot separately. Exercise all three CLIs with a disposable prompt, cancel a request, verify no provider fallback and validate stale CI handling. Measure idle CPU with the windows closed. These runtime checks are outstanding.
