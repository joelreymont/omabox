---
title: Let status read the journal while the daemon commits
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T17:16:36.964920+01:00"
closed-at: "2026-12-22T17:36:38.020107+01:00"
---

Problem: CONFIGURE-WRITABLE in src/journal.f keeps SQLite's rollback journal, whose every commit syncs the disk four times and locks readers out meanwhile. Loops that commit once per plan (SUPERSEDE-ALL-UNDER, RECORD-LOCAL-BLOCKS, the decision walk's UNBLOCK and SUPERSEDE in src/reconcile.f, the stale plans of src/replay.f) therefore fail omabox status with 'database is locked': at 3,000 plans in 37 to 54 of 53 to 68 tries, for more than four minutes. Acceptance: the journal is kept in SQLite's write-ahead log with full synchronization; in each of those loops at 3,000 plans no read-only opening fails; a commit survives a killed daemon; a journal of an earlier build opens, and an earlier build opens this one. Depends: none. Claim: worker workspace=.jj-ws.noindex/journalwal.
