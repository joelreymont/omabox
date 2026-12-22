---
title: Forget a batch of finished downloads in one commit
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T16:19:38.382091+01:00"
closed-at: "2026-12-22T16:30:44.391377+01:00"
---

Problem: RETIRE-BATCH in src/reconcile.f forgets each completed download plan in a transaction of its own (JOURNAL:FORGET-COMPLETED-PLAN), four disk syncs each. After a first sync of 14,000 files this takes ten minutes at 23 plans a second, in which no change syncs, and SQLite's exclusive lock is held almost without a gap, so omabox status waits its five seconds and fails with 'database is locked' every time. Acceptance: the plans of a batch whose stages are settled are forgotten in one transaction; omabox status answers while thousands of finished plans are forgotten; a stop between removing the stages and forgetting the plans leaves nothing the next pass does not forget. Depends: none. Claim: worker workspace=.jj-ws.noindex/forgetbatch.
