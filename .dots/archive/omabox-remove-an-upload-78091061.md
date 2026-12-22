---
title: "Remove an upload's staged copy when its pass starts over"
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T17:42:58.279629+01:00"
closed-at: "2026-12-22T17:48:59.115991+01:00"
---

Problem: a finished upload's staged copy is removed only by FINISH (src/reconcile.f), which runs when a pass completes. While a file is being written, passes answer fresh and FINISH never runs, so every file uploaded meanwhile keeps a second copy on disk until the busy file is quiet. Acceptance: with a file that changes in every pass, the staged copies of uploads that finished are gone by the next pass, and a restart at any point still finds the copy that an unfinished upload needs. Depends: the commit that syncs the other files while one is being written. Claim: worker workspace=.jj-ws.noindex/stagepile.
