---
title: "Drop the pass machine's unused fresh answer of planning"
status: open
priority: 2
issue-type: task
created-at: "2026-12-22T18:01:51.648030+01:00"
---

Problem: planning no longer answers fresh, so the line deciding fresh -> stale of the pass machine (the table in src/reconcile.f, formal/SyncPass.tla, SyncPassTable.tla, SyncPassFollows.tla) is never taken. Acceptance: the planning words answer the machine's input themselves, as RECOVER and LIST-REMOTE do, the line is gone in all four places, and the table and the spec still agree. Depends: none. Claim: unassigned.
