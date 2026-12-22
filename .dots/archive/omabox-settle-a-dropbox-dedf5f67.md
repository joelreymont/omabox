---
title: Settle a Dropbox folder deletion that an ignored file blocks
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T17:16:37.135050+01:00"
closed-at: "2026-12-22T17:41:19.084459+01:00"
---

Problem: when a folder is deleted on Dropbox and the local folder still holds a file that sync ignores, such as .DS_Store, the local removal fails, the plan is superseded as stale and the pass answers fresh; the scan never sees the ignored file, so the next pass plans the same removal again, one second later (FRESH-MS in src/daemon.f), without end. Acceptance: such a folder settles in one pass, in a state formal/DirectoryDeletion.tla names, nothing the user made is lost, and omabox status says what is left and why. Depends: none. Claim: worker workspace=.jj-ws.noindex/dirstale.
