# Harness · local 0.5.14 (48)

Open **Dev Center → Products**, link a local Git root and choose **Harness**. Use **Code task** to create a change, or **Review existing changes** for a staged patch or the last commit.

## Try a code task

For example, suppose a project search hides the entire sidebar when there are no matches. The product needs to keep the project list visible while filtering the task board.

1. Choose the repository, select **Fix a bug** and adapt the example. Ask for the two-project regression test. **Create worktree** checks out the selected branch’s last commit. Uncommitted edits stay in the original folder. **From Pipeline** copies the current instruction into a draft when there is an active step.
2. **Implement** lets you search for the project list, filter and test files. Select only what the agent needs. To create a test file, type its full relative path and choose **Add new path**. The private checkout starts with committed files. The CLI starts separately in an empty directory.
3. Pick Codex, Claude Code or TeamClaude. Enable chat for this launch and **Preview task**. Look for secrets in the exact request. **Send once** may use the provider’s network and quota. The CLI returns a patch. Harness rehearses the patch on a temporary Git index and checks the paths and file modes before applying it to the private checkout.
4. **Test** shows the combined changes. Read the diff, including changes to test scripts. Choose a preset or enter one command, for example `sh scripts/test-sidebar.sh`, and confirm **Run once**. Exit 0 means the command succeeded. Check the log to see which tests actually ran. A failure keeps acceptance locked. Correct the command or click **Request changes** to start a revision with an editable excerpt of the log.
5. **Review** sends the task and current diff to a fresh CLI session after another preview. You can switch reviewers or request a second opinion that includes the first answer. A review can contain blockers. Read the findings and request changes when necessary. New edits require a fresh test and review.
6. **Accept** shows the branch, destination, successful command, diff and reviews. Write your own decision, for example “Both projects remain visible with zero results. The regression test passes.” **Preview acceptance** opens one final check. **Accept & stage** updates the original files and Git index. Inspect them with `git diff --cached`. You control commits and publication. The app saves the decision and a short reference in Notes. It never advances a pipeline step automatically.

## Isolation and recovery

- A product can have one task on disk. Use **… → Park task** to switch products. The goal, source path, branch, base and private checkout remain under `~/Library/Application Support/VibeMonitoring/Harness/<product UUID>`. These files are local and unencrypted. After parking or quitting, **Resume task** restores the patch. File selection, test results and reviews must be supplied again.
- The detached worktree uses a private bare repository with read access to the original Git object store. Keep that repository available. Use a standard SHA-1 Git repository on a local branch. Avoid editing the private files directly. **Discard task** deletes the entire private copy, including manual edits inside it. Successful acceptance removes that copy too.
- Acceptance requires the original branch and commit, a clean index and working directory, no pending merge or rebase and the reviewed patch. Harness checks applicability before staging and compares the resulting Git tree with the private index. Git checks are snapshots. Avoid concurrent edits during acceptance. If a check fails, inspect the destination and use **Copy full patch** before starting over. Harness never resets or stashes your files.
- Select up to 12 regular text paths. The combined request and each agent response are limited to 64,000 bytes, the cumulative Git diff to 42,000 bytes. Binary changes, links, submodules, permissions and changes to Git attributes are unsupported. A malformed response can be inspected and retried.
- Run trusted projects only. Each test receives a fresh export of the private index, a clean environment and disposable home. Its arguments are separated by whitespace. Use a checked-in script for quoting or multiple commands. Local dependencies such as `node_modules`, untracked secrets and Git metadata are absent. Tests can read local files. The macOS sandbox restricts network access and writes. There is no unrestricted fallback. The Swift preset uses the native builder with SwiftPM’s nested sandbox disabled inside the Harness sandbox. The outer policy also permits SwiftPM’s temporary file replacement directories. Projects requiring downloads, simulator services or other caches may fail. The runner stops after five minutes and retains the last 64 KB of output.
- Requests to an agent require separate confirmation. **Stop** cannot recall a sent request. Review the log excerpt or findings before sharing them with a different provider. Local checks do not replace GitHub CI.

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
