# Tasks

![A finished task](tasks.png)

A task is one change you describe in plain text. An agent makes it in a private copy of the project, the project's own check runs, failures go back to the agent, and a second session looks at the result. You take it or send it back.

Start one from **New task** in the panel, the dashboard, a project or a product, or from **Give this step to an agent** in a pipeline. No product is needed.

1. Choose a project, describe the change and press **Start** (⌘ Return). Each agent asks for permission once. **Settings → Agents → Take back permission** withdraws it and stops running tasks.
2. Close the window if you like. Two tasks run at a time and others wait. Results appear in the panel, in the menu bar count and, with notifications on, as a notification that names only the project.
3. Read what the agent did, the check, the review and the change. Then choose:
   - **Put into my folder**: ordinary uncommitted edits. Other uncommitted files stay as they are. It refuses when you changed the same files, switched branches, or a merge is in progress.
   - **Save as a branch**: one commit on a new `agent/…` branch with your Git identity. The folder, index and current branch stay as they were. Copy the displayed `git show` command to inspect the result without switching branches.
   - **Send back**: say what to change. The agent continues from its earlier edits.

Nothing is pushed. A task never advances a pipeline step.

## What the result says

- **Ready, checked** needs both a passing check and a review without a blocking problem.
- **The check already failed before this change**: the same command fails on the code from before the task, so it proves nothing. No repair is spent on it.
- **The check cannot run here**: a missing tool, or something the sandbox refuses. Tests that open local ports are in this group.
- A failing check returns to the agent up to twice. The same output twice in a row stops the task.
- A review is an opinion of a second session, not proof.

## The check

The app looks for checks in the last commit. Staged and untracked scripts are excluded because they are absent from the task copy. The first match is used: a `test`, `typecheck`, `lint` or `build` script in `package.json`, Swift, `scripts/test.sh`, `test.sh`, Gradle, Maven, pytest, Cargo, Go or a `test` target in a Makefile. Click it to change it; your choice is remembered per project. An empty command skips checks. **Detect from last commit** clears the override for this project. Arguments are split at spaces, so put complex commands into a script.

It runs in a clean copy without network access and can write only there. It can read local files, so run tasks only in projects you trust. Node comes from `.nvmrc`, then nvm's default, then the newest installed version. Installed `node_modules` are linked read-only, tool caches go to the copy, and packages of the same workspace use the edited code. A `.venv` is found too. Swift packages with remote dependencies, untracked `.env` files and generated code are not available there. The limit is 10 minutes.

## The copy

The copy starts from the last commit of the current branch. Uncommitted files are not in it; the form shows how many there are. It is a detached worktree of a private bare repository in `~/Library/Application Support/VibeMonitoring/Harness`, so the project gets no worktree entry or branch until you ask for one. Records and copies are local and unencrypted. A copy is deleted when you take the result or remove the task.

Quitting stops running agents. Finished edits stay, and **Try again** continues. Only regular text files are accepted: no binary files, links, submodules or permission changes, up to 16 MiB of diff.

Codex runs in its workspace sandbox without network access for commands. Claude Code and TeamClaude get file tools only, no shell, no hooks or plugins, and are asked to read `CLAUDE.md` themselves. The CLI sends code to its provider and uses your plan. One call can take 30 minutes.

## Try it from a terminal

`VibeMonitoring --check-task FOLDER Codex "What to change"` runs the same path without the window and saves a branch in that folder.

## Review existing changes

Open **Dev Center → Products**, link a Git repository root, and choose **Review**. To associate the decision with a pipeline, first make **AI review** its current step. Choose **Review Git changes** on that step. A standalone review saves a decision in Notes.

1. Choose a linked repository and **Staged changes** or **Last commit**. Staged changes compare the index to HEAD. Last commit compares HEAD with its parent or an empty tree for the first commit. A new repository needs an initial commit. Merge commits are unsupported.
2. Enter a goal. For example, “Can filtering tasks hide a project with no active sessions? Identify which collection drives the sidebar and suggest a regression test.”
3. Click **Inspect diff**. This only reads Git locally. Expand the patch and check the commit ID. A passing Git whitespace check says nothing about compilation, tests or GitHub CI.
4. Choose Codex, Claude Code or TeamClaude and enable local agent chat for this launch. **Preview request…** shows the prompt, patch, executable and size. Check the content for private code, credentials and personal information. Cancel to leave it on your Mac. **Send once** gives this input to the selected CLI, which may send it to a provider and use plan quota.
5. Read the reply. A second opinion is optional. Its preview includes the same patch and the first answer. Selecting a different provider can disclose both to that provider. Each call needs its own confirmation.
6. Write your own decision. For example, “Build the sidebar from all known projects. Test with two projects and zero unread results.” Save to Notes, or choose **Accept review & continue** for a linked step. If the review found a blocker, leave the step pending or pause the pipeline.

### What a standalone review saves

Only a confirmed decision is persisted. The local product file stores the written decision and a reference with repository name, scope, abbreviated commit and patch fingerprint, whitespace check outcome and reviewer names. Raw diffs and replies stay in the review window's in-memory session. They are cleared after saving, discarding the review or quitting. The CLI and its provider have separate retention policies. Product files are unencrypted. Anything you copy into a decision becomes part of that record.

One review can be open at a time. Switching tabs preserves it. A new review requires discarding the old one or saving the decision. A pipeline review is tied to a specific step ID. The app compares Git again before each submission, after each response and before saving. A different HEAD, modified staged patch, removed folder or changed review step requires another inspection. Git reads are snapshots, and files can still change after a check.

### Review boundaries

This review uses the existing local chat CLI arguments and network permission checks. Each invocation runs from a temporary directory, with prompts sent over standard input, no automatic retries and a 180-second timeout. The CLI is asked for text only. Its flags do not provide a general security boundary. Stop targets the request started here. It cannot recall data already sent.

Unstaged and untracked files are excluded. Review a small text change, up to 42,000 bytes of Git output and 64,000 bytes of combined request text. The tool rejects binary changes, invalid text, unsupported merges, missing roots and over-limit output. This review mode does not apply patches, run project scripts, publish changes, activate MCP tools or modify network settings.
