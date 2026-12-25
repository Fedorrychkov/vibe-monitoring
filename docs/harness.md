# Harness · local 0.5.16 (50)

Open **Dev Center → Products**, link a local Git root and choose **Harness**. Use **Code task** to create a change, or **Review existing changes** for a staged patch or the last commit.

## Try an autonomous task

Choose **Code task → Autonomous**, pick a repository and describe an observable result. Try this example with a project that has a sidebar and a task filter.

> Keep every project visible in the sidebar when I filter tasks. Add a regression test with two projects and zero unread results. Filtering should only affect the board.

1. Choose Codex, Claude Code or TeamClaude and **Preview run**. **From Pipeline** can supply a starting goal. Harness creates a private checkout from the current branch’s last commit. Your uncommitted changes stay in the original folder.
2. Check the suggested command, provider and retry count. During this app session Harness remembers the last test command you accepted for each repository. **Back to settings** lets you change them. If detection misses the test entry point, enter one command such as `sh scripts/test-sidebar.sh`. Enable chat for this launch and select **Start run**. This approves the full sequence including test execution, sending diagnostics and reusing the chosen provider for review. Only run trusted projects. The provider may receive source, logs and findings and charge your plan.
3. The CLI explores and edits a disposable Git worktree. Harness validates the text changes and saves them in the task’s private checkout. It runs the approved command on a fresh export. Code edited by the agent, including modified test scripts, can run at this stage. Inspect the final diff and log to check what actually ran.
4. A failure returns the last 12,000 bytes of test output to the agent along with the prior edits. A pass starts a fresh review session. A blocking review also triggers repair and a new test. By default both share two repair attempts. Choose zero to three. A repeated test failure with the same output, an execution permission error, exit 126 or 127, a timeout or an unclear review stops the loop. The timeline shows the last completed action. Use **Stop** to interrupt a run. It cannot recall data already sent.
5. Inspect the passing diff and findings. Edit the proposed decision as needed. **Preview acceptance → Accept & stage** updates the original files and index, records the decision in Notes and removes the private checkout. Inspect `git diff --cached`. You control commits and publication. A code task never advances a pipeline step automatically.

The agent works from the whole checkout without a file count limit. Each workspace call has 15 minutes. A task diff above 42,000 bytes goes to the reviewer in a local `changes.diff` file for section-by-section reading. Smaller diffs use a text request with a three-minute timeout. A review is an opinion. Check for skipped sections, weakened tests and unintended changes before staging.

## Choose files manually

Use **Selected files** for a narrow request. Create the worktree and search for files. Type a full relative path and use **Add new path** to create a file. The CLI receives the selected content as text in an empty directory. Each request and returned patch must fit in 64,000 bytes. Inspect the preview and choose **Send once**. Harness rehearses the patch on a private Git index. Run a test, request a review or a second opinion, then decide whether to accept. Each call needs confirmation. **Request changes** lets you edit the feedback for a revision. New edits require new tests and review.

## Isolation and recovery

- A product can have one task on disk. Use **… → Park task** to switch products. The goal, source path, branch, base and private checkout remain under `~/Library/Application Support/VibeMonitoring/Harness/<product UUID>`. These files are local and unencrypted. After parking or quitting, **Resume task** restores the patch. File selection, test results and reviews must be supplied again.
- The detached worktree uses a private bare repository with read access to the original Git object store. Keep that repository available. Use a standard SHA-1 Git repository on a local branch. Avoid editing the private files directly. **Discard task** deletes the entire private copy, including manual edits inside it. Successful acceptance removes that copy too.
- Acceptance requires the original branch and commit, a clean index and working directory, no pending merge or rebase and the reviewed patch. Harness checks applicability before staging and compares the resulting Git tree with the private index. Git checks are snapshots. Avoid concurrent edits during acceptance. If a check fails, inspect the destination and use **Copy full patch** before starting over. Harness never resets or stashes your files.
- Harness keeps up to 16 MiB of cumulative Git diff per task to bound local memory use. Changes must be regular text. Binary changes, links, submodules, permissions and changes to Git attributes are unsupported. Ignored build output in disposable agent worktrees stays out of the task.
- Worktrees isolate edits. They do not provide full machine isolation. Codex uses workspace-write with shell networking disabled. Claude uses restricted file tools. Keep sensitive data out of the repository. Review the CLI permissions and use only accounts you trust.
- Run trusted projects only. Each test receives a fresh export of the private index, a clean environment and disposable home. Its arguments are separated by whitespace. Use a checked-in script for quoting or multiple commands. Local dependencies such as `node_modules`, untracked secrets and Git metadata are absent. Tests can read local files. The macOS sandbox restricts network access and writes. There is no unrestricted fallback. The Swift preset uses the native builder with SwiftPM’s nested sandbox disabled inside the Harness sandbox. The outer policy also permits SwiftPM’s temporary file replacement directories. Projects requiring downloads, simulator services or other caches may fail. The runner stops after five minutes and retains the last 64 KB of output.
- Local checks do not replace GitHub CI.

## Review existing changes

Open **Dev Center → Products**, link a Git repository root, and choose **Harness → Review existing changes**. To associate the decision with a pipeline, first make **AI review** its current step. Choose **Review Git changes in Harness** on that step. A standalone review saves a decision in Notes.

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
