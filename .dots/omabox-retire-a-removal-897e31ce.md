---
title: Retire a removal whose folder Dropbox holds again
status: open
priority: 3
issue-type: task
created-at: "2026-12-22T19:13:34.285843+01:00"
---

Problem: a folder whose name Dropbox lowercases otherwise (Cherokee letters) is deleted on Dropbox while a file here keeps it, so its removal here is blocked and retried each hour; the file's upload then makes the folder on Dropbox again, which only holds its key, and the blocked removal is neither superseded nor finished (src/reconcile.f LIVE-BLOCKED). If the user empties the folder here, the retry removes it although Dropbox holds it. An ordinary name's removal is superseded when its listing shows the folder. Acceptance: a listing that holds a key ends a pending removal of its path, shown by a whole pass in src/reconcile-test.f. Depends: none. Claim: unassigned.
