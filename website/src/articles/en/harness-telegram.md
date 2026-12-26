---
title: "Give Codex a task via Telegram and check the result in Harness"
description: "Follow a terrain generator fix from a voice message to a local Git branch on Mac. Set up a personal bot, track progress and check what the tests actually covered."
category: "Harness"
date: "2026-12-26"
version: "0.5.21"
featured: true
image: "/tasks-en.png"
---

A game’s terrain generator returned `NaN` when we asked for zero layers of noise. A one-line fix seemed likely. The harder question was how to check from a phone that the same map would still look familiar after the change.

We sent Codex the task through a personal VibeMonitoring bot. Here’s what helped us evaluate the result, including one thing the green check missed. We’ll call the project **terrain-demo**.

## Decide what to share

On your Mac, click **New task** in the VibeMonitoring menu. Choose the root of a Git project with a commit on a branch and authorize your installed Codex agent for tasks. You can skip creating a product in Dev Center. To work entirely on Mac, paste the request from the next section into that window.

For phone access, keep your Mac awake, online and running VibeMonitoring. The app polls Telegram directly. There’s no server to deploy. While the Mac sleeps, the bot can’t answer.

1. Create a dedicated bot with `/newbot` in [@BotFather](https://t.me/BotFather). Paste the token only into **Settings → Telegram** on Mac.
2. Scan the QR code on your phone, press **Start** and verify your account name and numeric ID on Mac. Before approving, check whether you want to show status for all projects, including new ones. This is on for new pairings.
3. Under **Shared projects**, select the folder. Enable task management and reading results. Diff previews and saving branches have separate permissions. Send `/status` for a fresh menu.

If you can see a project but can’t read the reply, check the selected folders and permissions. The overview can include projects shared for status only.

## Ask for a change you can verify

Send `/projects terrain`, select the project, send `/new` and choose Codex. Here’s a request you could use for this particular repository.

> In src/noise.ts, fbm(x, y, oct) returns NaN for zero octaves. Return 0 for zero or negative counts. Keep the existing values for positive counts. Add tests for all three cases and tell me how to run them.

To dictate the task, enable voice recognition in Telegram settings and check access on Mac. You’ll need ffmpeg and on-device support for your language. Each recording can be up to 55 seconds and 4 MiB. Check the function name, comparison sign, project, branch and check command in the draft. Confirm with the button.

Your Mac transcribes the audio. Telegram stores messages and recordings in cloud chats, and your agent may send context to its provider. Keep credentials out of the conversation.

## Follow the work

Harness creates a separate Git worktree from the selected commit. Uncommitted edits in your folder stay behind. The agent explores the project and edits files. Harness then runs the project check without network access. Use trusted repositories because the check executes project code.

For a new failure, the agent receives the output and gets up to two repair attempts. If the command already failed on the original code, the report flags that separately. A second session reviews the changes.

In **0.5.21**, a task card appears on launch. It shows the stage, attempt, check and review. Use `/live` for an overview that updates in place. Switch projects with `/projects` and the task card keeps tracking the original job. Use `/all` to return to the combined view.

## What the green check missed

Our run on 0.5.20 used `npm run typecheck`. TypeScript considers `NaN` a `number`, so the original bug could pass that check too.

We opened the result and ran the new tests separately on Node 22.14.0.

```sh
node --experimental-strip-types --test tests/noise.test.mjs
```

All three tests passed. We also compared the original and updated functions on 1,000 inputs with positive octave counts. Every value matched. That gave us evidence for the part of the game we wanted to preserve.

## Keep the fix or ask for another pass

Open `/results`, select the task and read the report and review. Check which command ran and look for the actual tests in the diff. If all you see is a type check, send the task back and ask the agent to run the tests and include their output. It continues from its edits.

![Harness report on Mac with the project check, review and code changes](/tasks-en.png)

*Here’s the report layout on Mac, illustrated with a different demo task about a filter.*

**Save as a branch** finishes the task with one commit on a new local `agent/…` branch. On Mac, use `git show` with that branch name to inspect the commit. Your current branch and working files stay in place. Nothing gets pushed to GitHub.

If you want uncommitted changes in your working folder instead, use **Put into my folder** on Mac. The app stops if the change overlaps your edits. [Download VibeMonitoring and verify the checksum](/en/releases/).
