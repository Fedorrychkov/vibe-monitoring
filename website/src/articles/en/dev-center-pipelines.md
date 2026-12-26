---
title: "How to verify a bug fix with an agent in Dev Center 0.5.12"
description: "Recreate a real VibeMonitoring bug where filtering hid projects. Build a pipeline, share evidence with an agent and save a regression test for the next release."
category: "Dev Center"
date: "2026-12-25"
version: "0.5.12"
featured: false
image: "/pipeline.png"
---

The Mac menu bar panel showed all our projects. Dashboard showed only the folder we had just added. Had we overwritten our history? Two details suggested another explanation. The header still counted 99 sessions, and the selected **New** filter showed zero results.

We fixed the sidebar in this release. Here’s how to turn that incident into a regression test using two sample projects. In **Pipeline**, each step has instructions, an owner and a place to record the result.

## 1. Define what should happen

Open **Dashboard → Dev Center → Products**. Choose **Open from Work** or click **+ → New from folder…**. If your frontend and server live in separate repositories, link both folders to the same product.

In **Notes**, save a requirement and its source, such as the person who reported it or the issue number. Our requirement was simple. “New filters the tasks. The sidebar keeps every project visible.”

Choose **Pipeline → Fix a bug**. Enter “Projects disappear when New has zero results” under **Goal**. Read the three proposed steps, click **Customize steps** and then **Create pipeline**.

[![Preview of a three-step bug fix in Dev Center](/pipeline.png)](/pipeline.png)

## 2. Record what you saw

For the first **Manual check**, open two projects where you have already reviewed all results. Select **New** in Dashboard. Compare the sidebar with the menu bar panel, then clear the filter. Write an observation someone else could reproduce in **Your result**.

> Before the fix, the menu bar showed Orbit and Studio. With New at zero, only the pinned folder appeared in Dashboard. Clearing the filter brought both folders back.

Click **Accept & continue**. You have confirmed the observation. The fix still needs testing.

## 3. Give the agent the evidence it needs

On **Plan**, expand **Previous result**. Select **Include previous result** and click **Draft in Chat**. Add a focused question.

> Suggest a test that distinguishes lost history from a filtering bug. What else should we check when switching projects?

Choose Codex, Claude Code or TeamClaude. Turn on **Enable chat until quit** and open **Review & send**. Check the text before clicking **Send once**. In 0.5.12 the CLI starts in an empty folder. Paste a relevant code excerpt if needed. The CLI may send it to your provider and use your plan quota.

Choose **Review result in Pipeline → Use reply as draft**. Edit the response down to a testable decision. In our case, the sidebar needed the full project history while the filter applied to task cards. You can also write the plan yourself and complete this workflow without AI.

## 4. Add an independent check

Choose **Edit steps** and select **Insert after**. For an **AI review**, paste the relevant diff into the chat draft and ask when the selected project could still disappear. Use the arrows to put this review ahead of the final manual test.

[![Step editor with instructions, type selector and ordering controls](/pipeline-editor.png)](/pipeline-editor.png)

For a GitHub project, add **GitHub CI**, enable checks for the repository and select the checkout. This step reads an existing report. Acceptance requires a clean working tree, a recent Git snapshot and [passing checks for that exact commit](/en/articles/github-checks/).

## 5. Repeat the original test

Apply the change in your editor and launch the updated build. Select **New** with zero results. Verify that both projects remain visible, you can switch between them and clearing the filter restores the tasks. If a check fails, choose **Pause** and record the reason.

Once the test passes, record the version and actual outcome, then click **Accept & finish**. Find the accepted answers in **Results & history**. **Save template** keeps the instructions and order. **Repeat pipeline** opens those steps with fresh result fields for the next run.

[![A completed pipeline with history and a reusable template](/pipeline-results.png)](/pipeline-results.png)

Next time, reuse this template with Working instead of New. One bug report has given you a repeatable check for the next release.
