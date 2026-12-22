---
title: Record what a first sync creates as local
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T12:11:49.308953+01:00"
closed-at: "2026-12-22T12:40:41.090893+01:00"
---

Problem: a pass that creates a folder or installs a file writes its baseline (src/journal.f COMPLETE-FINAL) but no local row, so until the next scan the journal reads it as deleted here: omabox status lists folders nobody deleted (147 on a first sync of 93 GB), and only the scan always running before the planner keeps those rows from becoming deletions on Dropbox. Acceptance: finishing a create or an install writes the local row with the baseline, in one transaction; a first sync stopped midway shows no 'deleted here' line and, started again, sends no delete; a test in src/reconcile-test.f stops a first sync midway and shows both. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/firstsync.
