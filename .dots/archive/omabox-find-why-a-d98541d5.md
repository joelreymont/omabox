---
title: Find why a closed connection ended a pass
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T14:46:17.922223+01:00"
closed-at: "2026-12-22T16:03:51.152351+01:00"
---

Problem: with 8 downloads asked for ahead, one pass ended with 'files/download got no answer: the server closed the connection before the answer ended' (2026-12-22, 82 s and 483 files in), though DOWNLOAD-EXECUTOR asks again for a lost answer. Acceptance: the path and the reason for the close are named by a reproducer, and that close no longer ends a pass, inside the machines that exist. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/askclose.
