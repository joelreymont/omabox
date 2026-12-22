---
title: Hold a finished upload whose name Dropbox folds otherwise
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T18:25:55.081731+01:00"
closed-at: "2026-12-22T18:35:25.906982+01:00"
---

Problem: Dropbox lowercases some names, Cherokee letters among them, in another way than Omabox. A finished upload of such a name writes its row in the stored Dropbox view under Omabox's key, beneath the hold that the listing then sets; when the file is deleted on Dropbox, only the hold goes, the row agrees with the baseline, and the file stays here in silence. Everything beneath a folder so named is affected too. Acceptance: such a file or folder, uploaded here, listed and then deleted on Dropbox, is deleted here; the completion sets the hold that the listing would set, from the path_lower that Dropbox answered (src/journal.f WRITE-REMOTE, HOLD-WRITTEN; src/reconcile.f SHARED-MISMATCHED); an ordinary name is unchanged. Depends: none. Claim: worker workspace=.jj-ws.noindex/remoterow.
