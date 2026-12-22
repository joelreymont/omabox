---
title: Check Dropbox before a listing undoes new work here
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T18:25:55.059871+01:00"
closed-at: "2026-12-22T18:39:09.308544+01:00"
---

Problem: a change list can hold an older entry of a path and not yet the newer one. That entry alone then puts the first of two own uploads back over the edit, deletes a file made again after its deletion, deletes a file uploaded into a folder that had been deleted, or brings back a file deleted here (src/planner.f REMOTE-DELETED, EDITED and STILL-ABSENT); a full listing after a cursor reset that omits a finished upload deletes that file here (src/journal.f LISTING-WRITTEN). AGENTS.md: never infer deletions from stale state. Acceptance: in each of these cases nothing here is installed, replaced or deleted unless Dropbox, asked for the path at that moment, still holds what the listing said; a real change on Dropbox still arrives in the same pass; LocalLifecycle and its table hold the step. Depends: none. Claim: unassigned.
