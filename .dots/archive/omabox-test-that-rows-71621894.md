---
title: Test that rows missing locally come back before planning
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T16:04:56.524317+01:00"
closed-at: "2026-12-22T16:07:17.201108+01:00"
---

Problem: a journal written by 0.2.1 can hold baselines without a local row; planned as it is, every such file and empty folder would be deleted on Dropbox. The pass scans before it plans, which formal/SyncPass.tla checks as PlanOnCurrentViews, but no test runs the code on such a journal. Acceptance: a case in src/reconcile-test.f whose journal has lost its local rows ends its next pass with the rows back and no delete request, and fails if planning runs without the scan. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/lostrows.
