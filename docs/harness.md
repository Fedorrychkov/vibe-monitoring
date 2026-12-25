# Harness · local 0.5.13 preview

## Review a change

Open **Dev Center → Products**, link a Git repository root, and choose **Harness**. To associate the decision with a pipeline, first make **AI review** its current step. Choose **Review Git changes in Harness** on that step. A standalone review saves a decision in Notes.

1. Choose a linked repository and **Staged changes** or **Last commit**. Staged changes compare the index to HEAD. Last commit compares HEAD with its parent or an empty tree for the first commit. A new repository needs an initial commit. Merge commits are unsupported.
2. Enter a goal. For example, “Can filtering tasks hide a project with no active sessions? Identify which collection drives the sidebar and suggest a regression test.”
3. Click **Inspect diff**. This only reads Git locally. Expand the patch and check the commit ID. A passing Git whitespace check says nothing about compilation, tests or GitHub CI.
4. Choose Codex, Claude Code or TeamClaude and enable local agent chat for this launch. **Preview request…** shows the prompt, patch, executable and size. Check the content for private code, credentials and personal information. Cancel to leave it on your Mac. **Send once** gives this input to the selected CLI, which may send it to a provider and use plan quota.
5. Read the reply. A second opinion is optional. Its preview includes the same patch and the first answer. Selecting a different provider can disclose both to that provider. Each call needs its own confirmation.
6. Write your own decision. For example, “Build the sidebar from all known projects. Test with two projects and zero unread results.” Save to Notes, or choose **Accept review & continue** for a linked step. If the review found a blocker, leave the step pending or pause the pipeline.

## What changes on disk

Only a confirmed decision is persisted. The local product file stores the written decision and a reference with repository name, scope, abbreviated commit and patch fingerprint, whitespace check outcome and reviewer names. Raw diffs and replies stay in the review window's in-memory session. They are cleared after saving, discarding the review or quitting. The CLI and its provider have separate retention policies. Product files are unencrypted. Anything you copy into a decision becomes part of that record.

One review can be open at a time. Switching tabs preserves it. A new review requires discarding the old one or saving the decision. A pipeline review is tied to a specific step ID. The app compares Git again before each submission, after each response and before saving. A different HEAD, modified staged patch, removed folder or changed review step requires another inspection. Git reads are snapshots, and files can still change after a check.

## Runtime boundaries

The harness uses the existing local chat CLI arguments and network permission checks. Each invocation runs from a temporary directory, with prompts sent over standard input, no automatic retries and a 180-second timeout. The CLI is asked for text only. Its flags do not provide a general security boundary. Stop targets the request started here. It cannot recall data already sent.

Unstaged and untracked files are excluded. Review a small text change, up to 42,000 bytes of Git output and 64,000 bytes of combined request text. The tool rejects binary changes, invalid text, unsupported merges, missing roots and over-limit output. It does not apply patches, run project scripts, publish changes, activate MCP tools or modify network settings.
