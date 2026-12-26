# Downloads and source builds

## 0.5.21 (build 55) · experimental pre-release

[Apple silicon DMG, checksums and source](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.5.21) · macOS 13 or later.

- Start a [Harness task](harness.md) directly from Work or a pipeline. The agent edits a private checkout of the last commit. See checks, retries, a second review and the diff before deciding what to keep.
- Save a branch without switching, bring changes into the working folder when files do not conflict, or request a revision. A project can have unrelated local edits.
- Pair a [personal Telegram bot](telegram.md) to switch projects, follow live cards, send a voice draft and open results. Choose access to content and actions separately. The Mac must be awake and online.
- Follow the system language or choose English or Russian. VPN and Network Lock are optional, experimental and bundled at build 55. Read the [upgrade precautions](#install-a-downloaded-build) before replacing an active setup.

## 0.5.12 (build 46) · experimental pre-release

[Apple silicon DMG, checksums and source](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.5.12) · macOS 13 or later.

- Use [Dev Center](development-center.md) to group project folders, record decisions and create a pipeline. Start from a bug, feature or release example. Review each result, edit steps and repeat the workflow with fresh evidence.
- Draft a question for an installed Codex, Claude Code or TeamClaude CLI. Chat starts in an empty folder and shows the input for approval. Provider usage can count towards your plan.
- Localhost, Dev Doctor and MCP & Skills load when opened. Pin a folder even before starting an agent. Filtering sessions keeps project history visible.
- Launch at login and restoring Dashboard are optional. Network shows the build of each component separately. The app includes VPN and Network Lock build 46. Monitoring works without activating either component.

Read the [upgrade precautions](#install-a-downloaded-build) before replacing an active setup. Live filter replacement, recovery after restart and leak checks remain unverified.

## 0.5.0 (build 33) · experimental pre-release

[Apple silicon DMG, checksums and source](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.5.0) · macOS 13 or later.

- Projects are the main view; Usage, Mac and Network are tabs. The dashboard window has lanes for your turn, the agent's turn and results to review.
- Task names from Claude Code and Codex, the reason a session waits, and an honest *may need permission*.
- Finished turns stay new until seen. This replaces the return summary, so the idle clock is no longer read.
- Removed: guessed TeamClaude accounts in session rows, the Status view and the compact layout choice. Saved layouts, pins and hidden items are kept.
- Dates follow the English interface; clock and currency format follow the region.
- Suggested VPN switches use the same confirmation as manual switches. Routing and automatic failover rules are unchanged.

The DMG includes VPN and Network Lock build 33. Read the [upgrade precautions](#install-a-downloaded-build) before replacing an active setup. Monitoring works without activating either extension.

## 0.4.2 (build 32) · experimental pre-release

[Apple silicon DMG, checksums and source](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.4.2) · macOS 13 or later.

- **Agents → Projects** and **Usage & costs → Projects** can recover the parent repository of a removed T3 worktree. Expand a project to see **T3 · project history**. Branch status stays with live checkouts.
- Cursor project matching now handles dots in account names and can recover missing paths from local workspace records. See [matching rules](agents.md#project-matching-in-042).
- The first usage report regroups cached events when project discovery finishes. Token counts and estimates stay the same.

The app and disk image are Developer ID signed and notarized by Apple. The optional VPN and Network Lock components both carry build 32. See the [upgrade precautions](#install-a-downloaded-build).

## 0.4.1 (build 31) · experimental pre-release

[Apple silicon DMG, checksums and source](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.4.1) · macOS 13 or later.

The application and disk image are Developer ID signed and notarized by Apple. The optional VPN and Network Lock components both carry build 31. See the [upgrade precautions](#install-a-downloaded-build) before replacing an active VPN installation.

- Switch **Status / Projects** in the menu bar panel. The **Dashboard** button opens the full view using the same grouping. The panel limits recent history per checkout with a button to reveal the rest.
- Returning users get a dismissible **What’s new in 0.4** card. The **?** button opens the guide in place. Existing layouts stay intact unless you explicitly change them.

## 0.4.0 (build 30) · experimental pre-release

[Download the signed Apple silicon DMG, checksums and source](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.4.0) · macOS 13 or later.

The application and disk image are Developer ID signed and notarized by Apple. The DMG includes the optional VPN and Network Lock components. Follow the [upgrade precautions](#install-a-downloaded-build) and update both components to build 30 before using VPN features. Monitoring works without activating either extension. Device leak and recovery checks are still outstanding.

- Use the [first-run guide](welcome-0.4.png) to keep the current layout or switch to agents, usage and load. Reopen it in **Settings → Panel**. A global dashboard shortcut is optional and starts off.
- After time away, review requests, interrupted turns and completions in the return summary. Select an entry to open its session.
- Switch to [Projects](projects-0.4.png) in the dashboard to inspect local Git changes. Enable [GitHub PRs & CI](agents.md#github-prs-and-ci) per repository using an authenticated GitHub CLI.
- Compare [usage by project](agents.md#usage-by-project) or model across today, seven days and 30 days. Dollar values estimate API usage. **Load** shows both one-core and whole-Mac CPU percentages.
- Use [Agent diagnostics](agents.md#agent-diagnostics) to check a connection on demand and review processes with signs of prolonged activity. The checks leave processes and network routes alone.
- The monitoring app excludes the VPN extensions and hides the associated controls. If a previous installation requested protection, open the VPN edition to verify it. Both editions use the same bundle ID and settings. Run one at a time.

## 0.3.24 (build 29) · experimental pre-release

[Apple silicon download and checksums](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.3.24) · macOS 13 or later.

**Usage by model** has its own panel block across providers. TeamClaude accounts stay with their provider. Refresh a compatible subscription to import [Happ route groups](vpn.md#happ-route-groups). Personal routes and routes marked **TCP only** stay manual. See [upgrade precautions](#install-a-downloaded-build).

## 0.3.23 (build 28) · experimental pre-release

[Apple silicon download and checksums](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.3.23) · macOS 13 or later.

**Usage limits → Usage by model** shows local calendar periods for today, seven days and 30 days. Compare tokens and estimated API costs by day, provider, model and token category. TeamClaude, other T3 providers and unknown Claude providers appear separately when the integration is enabled. See [sources and scope](agents.md#usage-by-model).

VPN and Network Lock logic is unchanged. Both optional components carry build 28. Review the [upgrade precautions](#install-a-downloaded-build).

## 0.3.22 (build 27) · experimental pre-release

[Apple silicon download and checksums](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.3.22) · macOS 13 or later.

**Usage limits → Usage by model** groups recent local sessions by provider and model. Session details include token counts and any available Claude USD estimates. Read earlier Codex records on demand. See [accounting scope](../README.md#tokens-and-costs).

[TeamClaude](agents.md#teamclaude-in-t3-code) shows shared model activity, rotation and possible account matches. Active runs refresh pool status about every ten seconds with the panel open. No request-level identity is available.

The VPN and Network Lock code is unchanged. Both optional components carry build 27. Review the [upgrade precautions](#install-a-downloaded-build).

## 0.3.21 (build 26) · experimental pre-release

[Apple silicon download and checksums](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.3.21) · macOS 13 or later.

Settings → Agents → TeamClaude enables pool monitoring for T3 Code. Usage limits shows the team pool, your seven-day totals, and an expandable account list. A separate notification option warns when at most two accounts have no reported restrictions. Matched terminal resumes use the TeamClaude client. See [configuration and limits](agents.md#teamclaude-in-t3-code).

The VPN and Network Lock code is unchanged from 0.3.20. Both optional components carry build 26. The [upgrade precautions](#install-a-downloaded-build) still apply.

## 0.3.20 (build 25) · experimental pre-release

[Download the signed Apple silicon build and checksums](https://github.com/Fedorrychkov/vibe-monitoring/releases/tag/v0.3.20). Requires macOS 13 or later.

The panel puts waiting and working sessions first. Reorder or hide blocks, pin sessions, and configure notifications in the new tabbed settings. Known journals are checked every two seconds, with a directory scan every ten seconds or on manual refresh. The panel suspends rendering while closed.

[Agent control](agents.md#agent-control) is optional. Codex messages can start a new turn and use quota. Connecting Claude Code adds a local permission hook and backs up the user settings file. Live agent interactions still need validation.

Changes since 0.3.14 also include process load, foreground and background Claude subagent tracking, additional experimental agent readers, XHTTP import and the [packet-flow bridge](packet-flow.md). Device recovery and leak tests are still outstanding. If you use the optional VPN, update both components to build 25 before testing. Monitoring works without activating either component.

## Previous local 0.3.19 candidate

The `process-load` branch targets **0.3.19 (build 24)** in the monitoring app and both optional VPN components. It adds local CPU/memory sampling, marks ambiguous session attribution with `≈`, and uses the same process-aware status for session cards, sorting, active-turn counts and the menu bar. Only a fresh sample (at most 15 seconds old) with one eligible session and agent process in the project can extend a quiet running turn; completed, interrupted and attention states are not promoted by CPU activity.

0.3.19 was a local build and was never published on GitHub.

Release files live on [GitHub Releases](https://github.com/Fedorrychkov/vibe-monitoring/releases). A release has a version tag, the matching source archives, a signed/notarized DMG and a SHA-256 checksum. Experimental builds are marked **Pre-release**. Drafts are visible only to repository maintainers until published.

## Earlier development candidates

The local `release/0.3.18` candidate targets **0.3.18 (build 23)**. It fixes a missed case in 0.3.17: active Claude Code `foreground` subagents are now counted alongside background subagents. A terminal response in the child transcript also closes its activity when metadata is not updated. The footer badge is now “subagents”, with separate foreground/background counters in the CLI.

The local `release/0.3.17` candidate targets **0.3.17 (build 22)**. It includes the 0.3.16 packet-flow bridge, Claude Code background-agent activity, and the app version/build in the dashboard footer. Only metadata explicitly identifying a background agent is counted; missing/unknown request shapes are not treated as active background work. The original background-agent change is `3ece23f`. This candidate is not a published release and does not establish that device VPN recovery or leak checks have passed.

The `fix/packet-flow-bridge` branch targets **0.3.16 (build 21)**. It replaces direct system-utun FD I/O with the public packet-flow API and exposes aggregate packet counters. Local tests and offline loopback fixtures do not establish that the real-device outage is fixed. See [packet-flow investigation](packet-flow.md).

The `dev` branch targets **0.3.15 (build 20)**: XHTTP subscriptions and experimental Gemini CLI, Qwen Code, OpenCode, Cline/Roo readers. It does not import arbitrary JSON profiles. XHTTP has synthetic checks against the pinned engine; new readers have fixture tests but still need real-installation validation. The network lock's outstanding device checks below remain applicable. Development builds are not the published 0.3.14 release.

## Install a downloaded build

The current binary architecture is **Apple silicon (arm64)**, requiring macOS 13 or later. Intel binaries are not supplied by this candidate.

1. Read the release notes and download its `.dmg` and `.dmg.sha256` files. Compare `shasum -a 256 VibeMonitoring-VERSION-arm64.dmg` with the checksum file.
2. Open the DMG and drag **VibeMonitoring.app** to **Applications**. Downloads do not require Xcode or a Developer account.
3. Launch the app. Codex, Claude Code and Cursor monitoring work without VPN installation. VPN and Network Lock components require separate explicit installation and macOS approval in the app's Protection controls.

Before replacing an existing experimental VPN build, choose **Allow direct Internet** and verify that your network works through your chosen connection. Wait for the app to finish before enabling Happ or another VPN. Updating the app/components can interrupt an active tunnel; do not update while relying on it.

**Historical release 0.3.14 (build 19)** added per-site/network routing, related-domain suggestions, connection history, optional server failover and recovery for stalled tunnels after sleep or network changes. Monitoring Codex, Claude Code and Cursor does not require enabling VPN or Network Lock.

The app and DMG are Developer ID signed and notarized. The ready-made binary is arm64, macOS 13+. Bundle versions match across the app, tunnel and lock. Upgrade both optional components before testing the new recovery logic; the previous filter does not implement the new resolver exception.

Device sleep/wake, Wi-Fi-change, blocked-server, restart, leak and handoff checks remain outstanding. A stale endpoint before the provider starts is not covered by the address-refresh path. Signing/notarization does not certify VPN privacy, absence of leaks or successful recovery. Keep an alternative connection available when testing the experimental VPN.

With explicit direct-routing rules, matching destinations see the real network address while the tunnel binding is live. Related-domain suggestions are heuristic and require review; they are not a browser-only network trace. See [routing and recovery details](vpn.md).

## Build the monitoring app yourself

Install Xcode or Command Line Tools providing Swift 5.9+, then check out the release's exact tag:

```sh
git clone https://github.com/Fedorrychkov/vibe-monitoring.git
cd vibe-monitoring
git checkout v0.5.21
swift test
bash scripts/build-app.sh
open dist/VibeMonitoring.app
```

This creates a local ad-hoc-signed monitoring app; it does not install system extensions or change networking. GitHub's **Source code (zip/tar.gz)** downloads contain the same tagged source. Run the build scripts from the extracted source root if using an archive.

## Build the optional VPN candidate

```sh
python3 -m unittest discover -s Tests/BuildScriptsTests -v
bash scripts/build-vpn-app.sh
```

The script downloads and verifies the pinned libXray library and builds a local candidate with fictional configuration checks. It does not start a tunnel. Ad-hoc system extensions cannot be installed as a supported VPN build. Direct distribution requires an Apple Developer team, Developer ID certificate, and matching Network Extension provisioning profiles for the app, tunnel and filter. The repository's bundle IDs are fixed: another signing team needs to update the IDs consistently in source, bundle-generation/signing scripts and provisioning. This is an advanced development step, not a certificate bypass.

See [VPN building/signing](vpn.md) and [network-lock guarantees and outstanding tests](network-lock.md). Private keys, provisioning profiles, subscription links and diagnostic captures are not distributed with the source.
