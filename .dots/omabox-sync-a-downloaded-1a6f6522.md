---
title: Sync a downloaded file to disk fewer times
status: open
priority: 2
issue-type: task
created-at: "2026-12-22T14:09:21.849216+01:00"
---

Problem: one small download makes 15 disk syncs, 13% of the 1,071 ms it takes on weltbau; with downloads asked for ahead they become a large part of what is left. Acceptance: the syncs a crash needs are named against formal/DownloadLifecycle.tla, the others gone, and the time of a small file measured before and after. Depends: none. Claim: unassigned.
