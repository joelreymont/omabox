---
title: Test that a download is on disk before the journal says so
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T16:15:36.240301+01:00"
closed-at: "2026-12-22T16:19:53.116367+01:00"
---

Problem: an install syncs the file's bytes, then its name in the target directory, and only then records the file as installed in the journal. If the record outlived a power cut and the name did not, the next pass would read a local delete and delete the file on Dropbox (planner.f, LOCAL-DELETED). formal/DownloadLifecycle.tla promises the order as CompletionImpliesInstalledBaseline, but no test fails when one of these syncs is dropped or moved. Acceptance: a case in the package's tests fails when the sync of the bytes, of the target directory or of the installed file is removed, or comes after the step it must precede. Depends: none. Claim: worker workspace=.jj-ws.noindex/syncorder.
