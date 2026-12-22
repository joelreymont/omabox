---
title: Put back a folder moved aside for a file
status: closed
priority: 1
issue-type: task
created-at: "2026-12-22T19:49:51.441370+01:00"
closed-at: "2026-12-22T19:49:56.605758+01:00"
---

Problem: a delete or replacement here moves the file to a guard and only then looks at what it moved (src/local.f DISPLACE, then DELETE-EXPECTED; MOVE-TO-GUARD, then VERIFY-DISPLACED). A folder or symlink that takes the file's place between the hash check and that move lands at the guard, HASH-AT-IF-PRESENT throws E-UNSUPPORTED, src/replay.f NOT-APPLIED blocks the plan, and the scan reads the name as deleted: the entry stays under .omabox-deleted- or .omabox-displaced- for good, a folder is uploaded to Dropbox under that name, and with the baseline's file on Dropbox the pass deletes it there. Acceptance: the folder or symlink is back at its name in the same pass, no delete is sent for it and no guard stays; the folder then goes through the ordinary collision route; tests in src/reconcile-test.f show a folder and a symlink swapped in during a delete and a replacement. Depends: none. Claim: agent=worker workspace=.jj-ws.noindex/aside.
