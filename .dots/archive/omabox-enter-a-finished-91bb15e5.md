---
title: Enter a finished upload in the stored Dropbox view
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T18:01:26.143855+01:00"
closed-at: "2026-12-22T18:12:09.745497+01:00"
---

Problem: when an operation on Dropbox ends, COMPLETE-FINAL (src/journal.f) writes the baseline but not remote_observations. Until a listing shows the change, the planner reads Dropbox's side as deleted or old: a change list that does not hold a finished upload yet makes the next pass delete the new file here, or install the previous revision over an edit. AGENTS.md: never infer deletions from stale state. Acceptance: after an upload, a folder made, or a delete on Dropbox, a change list that omits it changes nothing here; the listing that holds it changes nothing either; a later change on Dropbox still arrives. Depends: none. Claim: worker workspace=.jj-ws.noindex/remoterow.
