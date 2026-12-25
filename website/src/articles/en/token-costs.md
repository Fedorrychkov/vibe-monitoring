---
title: "How many tokens did a project use?"
description: "Compare two projects over a week and find out why a higher token count may cost less at API rates."
category: "Usage"
date: "2026-12-25"
version: "0.5.0"
---

Project A used ten million tokens this week. Project B used three million. To compare estimated API spend, look at the model and the type of tokens in each response. Most of the first project's context may have come from cache.

## Find the breakdown

1. Open **Usage → Usage & costs → Projects** in the menu bar.
2. Choose **7 days**. You can close the panel while the first scan runs.
3. Open a project and compare models and token categories. Expand **Daily totals** and match the busiest day to a task.

Search uses full paths. The overall total includes projects hidden by your filter. Each response contributes to the project and model reports, so adding the two totals would count the same work twice.

![Sample usage report in VibeMonitoring](/usage.png)

## Read the categories

**New input** is fresh context. **Cache read** counts reused context. **Cache write** measures writes when reported. **Output** is the response. Codex already includes reasoning tokens in output.

Suppose nine million of A’s ten million tokens came from cache while half of B’s three million were output. Look at the dollar estimate for each category before drawing a conclusion. If a model has no known price, the cost is omitted. Treat that gap as unknown.

## Compare with provider records

VibeMonitoring uses local responses and the calendar on your Mac. Deleted logs, remote-only sessions and missing timestamps can cause gaps. If a Claude session has no unambiguous provider match in T3, the label stays unknown. It could still be a TeamClaude session.

Subscriptions, discounts and team agreements affect actual charges. Check your provider’s billing records to reconcile payments. To compare two approaches to a task, use the same time range and compare the shares of cached input and output.
