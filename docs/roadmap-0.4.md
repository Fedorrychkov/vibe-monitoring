# VibeMonitoring 0.4.0

One release, developed in small steps. The first audience is Mac users who run multiple local coding sessions. The primary question is “What needs me now, and where do I go?” Basic monitoring stays free, local and usable without an account. No paid tiers or promotional campaigns are planned.

## 1. Returning to work · implemented in the development branch

The existing journal refresh samples the macOS idle clock. At least five minutes away or an observed sleep interval can produce **While you were away**. The app reads elapsed time only. It never records input events. Turn the feature off under **Settings → Panel**. Closing the summary clears the interval. It also expires after 30 minutes or on quit.

The panel shows the latest recorded change per visible session during the interval, prioritizing open requests, interrupted turns and finished turns. Current filters apply. Silence, a stale journal and lack of an exit event are insufficient to declare failure. A resumed task can supersede an earlier result. Events lost before the next scan cannot be reconstructed. This is a snapshot, not an audit log.

Selecting an entry or an agent notification focuses that session in the dashboard. The source app, terminal resume, approval and message actions remain separate choices. Permission data stays out of notification text. The existing session identity is used for local navigation.

- [x] Cover idle, wake, startup, timestamps, duplicates, hidden sessions and agent identity in core tests.
- [x] Render synthetic data with `swift run VibeMonitoring --render-return-demo /tmp/vibe-return.png`. Use `swift run VibeMonitoring --demo-return` to explore a fixed example.
- [ ] Before release, test real lid sleep, wake, notification activation from a closed panel and overlapping Claude prompts. Check idle CPU and RAM on a large journal set.

## 2. Projects and results · implemented in the development branch

In 0.4.1, switch **Agents → Projects** in the menu bar panel or the full dashboard. The two views share the selection. In the panel, expanded checkouts show active, waiting and pinned sessions plus up to three recent sessions. Expand the list to see more. The project list uses the same visibility rules, session actions and attention signals. Projects waiting for input appear first. Recent projects start collapsed. The choice lasts for the current app run.

Worktree discovery reuses the existing local Git scan. A new session can appear under its folder until the next scan. If Worktrees is off, the view uses local folders alone. Missing paths appear under **Unknown project**. A checkout can show its branch, changed and untracked entries, and ahead or behind counts when known. Select the counts to see up to 50 Git status lines per checkout. A new untracked directory can occupy one line. The preview stays in memory and covers all contributors. It never opens the files.

- [x] Test independent worktrees, subdirectories, overlapping repositories, duplicate folder names, filtered rows, unavailable status and the preview limit.
- [x] Render a fictional example with `swift run VibeMonitoring --render-projects-demo /tmp/vibe-projects.png`.
- [x] Show CPU on both scales and reuse journal counters across T3 mapping changes. Check the three usage windows against the previous parser at a fixed cutoff.
- [x] Add an optional [read-only GitHub view](agents.md#github-prs-and-ci) for PRs and CI. Match by repository and commit SHA. Keep local information usable when access is missing, the network fails or checks are stale. A finished turn, green checks and a reviewed PR are three different states.

## 3. Understand interruptions and costs

- [x] Offer user-initiated [network checks](agents.md#agent-diagnostics) independent of VPN installation. Separate local process, DNS, HTTP, reported quota and provider status. Preserve unknown results. Never switch routes in response to a diagnostic.
- [x] Compare [usage by project](agents.md#usage-by-project) using the same calendar windows and token accounting as model totals. Keep unknown folders and unpriced tokens visible. Render with `swift run VibeMonitoring --render-costs-demo /tmp/vibe-costs.png`.
- [ ] Consider forecasts only with enough history. Keep API estimates separate from reported charges.
- [x] Show [processes to review](agents.md#processes-to-review) with match evidence and links to Finder and Activity Monitor. Render an example with `swift run VibeMonitoring --render-diagnostics-demo /tmp/vibe-diagnostics.png`.

## 4. Prepare one release

- [x] Add an inline guide and a compact layout. Keep existing preferences and show protection warnings in both editions.
- [x] Register a single opt-in macOS shortcut for the full dashboard. Check initial registration, conflicts, opening, replacement and release in an isolated app.
- [x] Build both editions from the shared version in `scripts/version.sh`. Set `VIBE_DIST_DIR` to an absolute path for separate staging. Verify ad-hoc signatures, extension inventory and matching build numbers.
- [x] Refresh the [release notes](releases.md), README and fictional previews. Render with `--render-welcome-demo`, `--render-upgrade-demo`, `--render-panel-projects-demo`, `--render-projects-demo` or `--render-settings-demo` followed by a PNG path.
- [ ] Verify first launch and the shortcut on a physical keyboard with the menu closed. Check real permission prompts, sleep and wake, notifications and the VPN upgrade path on device.
- [x] Sign and notarize the distribution artifacts. Update links for the GitHub pre-release. Firebase hosting is a separate decision.

## Optional analytics · design only

No PostHog SDK or event transport is included. Default off. Keep the app functional offline. If enabled later, show the exact data and allow immediate opt-out. Start only with counts of summary opens and session selections. Avoid screen capture, autocapture, prompt content, paths, project names, account names, device identifiers, network targets, costs, session IDs and raw errors.

To keep every PostHog token out of public releases, send a small fixed event schema to a dedicated HTTPS function. Validate allowed fields, types and size, reject arbitrary properties, limit traffic and minimize server logs. An endpoint shipped with the app is public and requests can be forged. Avoid forwarding client headers and IP addresses. A server-side project token in Secret Manager is sufficient for event capture. Never use a personal API key for this flow. Keep tokens out of source, build settings, archives, the landing page and CI logs. Validate the final binary and DMG contents and confirm zero analytics traffic before consent and after opt-out. No analytics deployment is required for 0.4.

References · [PostHog capture](https://posthog.com/docs/api/capture) · [API authentication](https://posthog.com/docs/api/overview) · [Firebase Hosting](https://firebase.google.com/docs/hosting) · [Function secrets](https://firebase.google.com/docs/functions/config-env)
