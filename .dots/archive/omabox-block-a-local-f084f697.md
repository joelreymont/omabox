---
title: Block a local delete the system refuses, not the pass
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T17:33:28.652942+01:00"
closed-at: "2026-12-22T17:48:48.654191+01:00"
close-reason: blocked as local-rejected
---

Problem: when a file or folder deleted on Dropbox cannot be removed here (no write permission in its folder, a mount point), the delete throws LOCAL:E-IO out of the pass (src/replay.f); the next pass throws in RECOVER before it lists Dropbox, so all sync stops, retried after 5 s to 300 s for ever. AGENTS.md says that one path must not stop unrelated work; docs/habu-rewrite.md states the throw as wanted. Acceptance: such a delete is blocked with its reason and tried again later, every other path syncs in the same pass, omabox status names it, and the doc says so. Depends: none. Claim: worker workspace=.jj-ws.noindex/denied.
