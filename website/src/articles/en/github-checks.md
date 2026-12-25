---
title: "How to verify CI for an agent task"
description: "Match a local checkout to the commit on GitHub and see whether the passing checks apply to your files."
category: "GitHub"
date: "2026-12-25"
version: "0.5.0"
---

An agent can finish while tests are still queued. A passing run on GitHub is useful only if you know which commit it covered.

## Connect a repository

Enable **Worktrees** and open the project in **Work**. Turn on **GitHub PRs & CI** for a recognized GitHub.com repository. The switch is per repository. VibeMonitoring uses your local GitHub CLI. Check the current login from Terminal.

```sh
gh auth status --hostname github.com
```

If you cannot see the switch, check that the project has a GitHub.com remote. Run these commands in the agent’s working folder to see the local commit and pending changes.

```sh
git rev-parse HEAD
git status --short
```

## Check the folder

One repository can have several checkouts. Your main folder might point to main while Claude works in feat/invoices. Open the correct worktree before comparing commits. Archived T3 folders no longer have live branches.

![Sample Git worktrees and changes](/worktrees.png)

## Interpret the check

If the agent edited a file after a successful run, the files on disk differ from the tested commit. Review the diff. A completed task gets a green check when its checkout is clean and its exact commit has a fresh passing result.

If the check is missing, follow the link to GitHub. The branch might still be local, tests might be running or the last result might be stale. Pending checks refresh roughly every two minutes while the project is expanded. Look at the actual jobs to confirm they cover the changes you care about.

Before merging, review the code and ask the agent which tests it ran locally. [Return to the session guide](/en/articles/agent-sessions/).
