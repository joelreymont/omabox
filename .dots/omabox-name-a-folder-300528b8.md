---
title: Name a folder moved aside twice over
status: open
priority: 3
issue-type: task
created-at: "2026-12-22T19:52:21.879772+01:00"
---

Problem: a folder that took a file's place just before the file was moved aside lands at the guard; when another entry is at the name by then too, src/local.f ASIDE-CONTENT leaves the folder at the guard, where it stays hidden under .omabox-deleted- or .omabox-displaced- and is uploaded to Dropbox under that name. Both are the user's and nothing is deleted. Acceptance: the folder ends under a visible name the user can find, as a folder collision's copy does, no guard name goes to Dropbox, and a test in src/reconcile-test.f shows it. Depends: none. Claim: unassigned.
