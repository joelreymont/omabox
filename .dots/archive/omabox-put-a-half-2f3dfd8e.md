---
title: Put a half-replaced file back before its block
status: closed
priority: 1
issue-type: task
created-at: "2026-12-22T19:17:33.097744+01:00"
closed-at: "2026-12-22T19:21:47.484643+01:00"
---

Problem: a replacement that ended with its file at its guard and its stage gone is blocked when its download fails for its path (src/reconcile.f THROWN-AS, STAGED-AS); the scan then reads the file as deleted here, and if Dropbox holds the baseline's bytes again the pass deletes it there. Acceptance: the file is put back before the plan can block; a whole-pass test shows no delete sent. Depends: none. Claim: agent=worker workspace=.jj-ws.noindex/putback.
