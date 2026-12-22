---
title: Let the stored stream read to its end
status: open
priority: 2
issue-type: task
created-at: "2026-12-22T18:03:56.953990+01:00"
---

Problem: the stored stream of a local scan resets after BATCH-BOUND rows and resumes above the held path (RESUMED, called by NEXT-GROUP, and the row count STORED-ROWS in src/journal.f). The bound kept the stream from holding the rollback journal's read lock for long. In the write-ahead log an open read blocks neither readers nor the writer, and while a scan's stream stands the program writes only temporary tables, so the bound serves nothing. Acceptance: RESUMED, STORED-ROWS and the test A-STORED-STREAM-RESUMES-PAST-ITS-BOUND (src/journal-test.f) with the words only it uses are gone, BATCH-BOUND is only a plan batch's most plans, and every scan test passes. Depends: none. Claim: unassigned.
