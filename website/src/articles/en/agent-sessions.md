---
title: "Which Claude Code or Codex session needs you?"
description: "Tell a question from a long build and return to the right task from your Mac menu bar."
category: "Sessions"
date: "2026-12-25"
version: "0.5.0"
---

Codex is compiling an app, Claude Code is preparing a migration and Cursor has finished a form. One terminal has been quiet for several minutes. Before restarting anything, check the last event written to its journal.

## Start with the project

Click the pulse in the menu bar and open **Work**. Expand the project to see its agents, states and available task names. Turn off **Filter → Show task names** when sharing your screen.

Use ↑ and ↓ to select visible tasks needing attention. Return opens the session when a supported app or terminal is available. If a project is folded, expand it first.

## Read the signal

- **Asks a question** means the agent needs an answer. For a migration, it may need to know which database to target.
- **Has a plan to approve** means Claude Code has proposed a plan. Check the directory and proposed changes.
- **May need permission** is an inference. The journal includes a tool call without a result. A quiet tool alone cannot confirm a permission dialog. Check the original terminal before acting.

![Sample sessions and waiting states](/panel.png)

## When output stops

Choose **Diagnose session** in the session menu. Compare the last journal entry with process activity. A compiler can keep working without writing to the agent journal. Check the PID in Activity Monitor, particularly if multiple agents share a directory.

If connectivity looks suspect, select **Run check**. It tests DNS and HTTPS over your current route. A reachable service can still reject a session with expired credentials.

## Review a result

Press ⌘D, pick your project and look in **To review**. Read the changes before merging. See [how GitHub checks match a local commit](/en/articles/github-checks/) to understand when a green check appears.
