---
title: Find why a small file takes a second to sync
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T12:13:44.380724+01:00"
closed-at: "2026-12-22T14:09:21.789318+01:00"
---

Problem: a first sync of 14,557 files downloads one file at a time at 0.9 files a second when they are small (weltbau, 2026-12-22: 22 files and 1.5 MB in 25 s, daemon CPU 0 s, 34 ms round trip to Dropbox), so small files alone take over 4 hours. docs/habu-rewrite.md keeps downloads one at a time until a measured need; this is one. Acceptance: the second is attributed (Dropbox's answer, connection reuse, fsync, journal writes, waits between plans) by a trace of a real run, and the cause fixed or, where it is Dropbox's own answer time, downloads overlapped by a design of its own. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/slowsync.
