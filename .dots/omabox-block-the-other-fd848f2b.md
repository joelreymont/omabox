---
title: Block the other local changes the system refuses
status: open
priority: 1
issue-type: task
created-at: "2026-12-22T17:48:48.630768+01:00"
---

Problem: a local change that the system refuses for one path (no write permission in its folder, an immutable entry, a mount) still ends the pass in the places that src/replay.f NOT-APPLIED does not cover, so all sync stops and is retried for ever. First, the rename of a case variant (src/reconcile.f, its call of LOCAL:RENAME-CASE-VARIANT): two spellings of a name in a read-only folder end every pass in its first step, before anything syncs. Then a pending delete or replacement whose folder cannot be searched (src/replay.f UNMOVED?); and a guard left beside a file in its place, which UNMOVED? passes, so its plan can be retired and nothing removes the guard. A guard holding other bytes than the baseline's beside a file in its place: EXISTING-GUARD throws E-OCCUPIED and ends every pass. A folder on a mount without unnamed files, the staging directory being elsewhere: its download ends every pass. The copy of Dropbox's file at a folder's name here (src/reconcile.f NEW-COLLISION), refused by Dropbox, holds its paths for the pass with nothing recorded, so omabox status does not name it and every pass tries it again; status then says that nothing needs attention. AGENTS.md says that one path must not stop unrelated work. Acceptance: each of them blocks its own path as local-rejected, or an operation stopped with its file moved aside is finished or undone first, every other path syncs in the same pass, omabox status names the path, a test in src/reconcile-test.f shows each, and the Failures paragraph of docs/habu-rewrite.md no longer lists them. Depends: none. Claim: unassigned.
