---
title: Record what a pass planned before a file changed under it
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T17:33:28.256477+01:00"
closed-at: "2026-12-22T17:41:13.169576+01:00"
---

Problem: when a file is written during every pass, planning ends at it before its batch is recorded (STALE paths of the decision walk in src/reconcile.f) and the pass answers fresh; six passes in a row did so, and a quiet new file beside it never uploaded. One busy file so holds up everything else for as long as it is written. Acceptance: with a file that changes in every pass, the other changes of the same pass sync in that pass, and the busy file syncs once it is quiet. Depends: none. Claim: worker workspace=.jj-ws.noindex/busyfile.
