---
title: Block the other local changes the system refuses
status: open
priority: 2
issue-type: task
created-at: "2026-12-22T17:48:48.630768+01:00"
---

Problem: a local change that the system refuses for one path (no write permission in its folder, an immutable entry, a mount) still ends the pass in the places that src/replay.f NOT-APPLIED does not cover, so all sync stops and is retried for ever: a download's stage in a folder Omabox may not write, which one new Dropbox file is enough for (src/reconcile.f STAGE, FETCH-CONVERTS? and THROWN-AS); the rename of a case variant (src/reconcile.f, its call of LOCAL:RENAME-CASE-VARIANT); the copy a folder collision makes (src/reconcile.f, its call of LOCAL:RENAME-FILE-COPY); conflict copies (src/replay.f COPY-IN, COPY-FROM and FETCH-FAILED); and a pending delete or replacement whose folder cannot be searched (src/replay.f UNMOVED?); and a guard left beside a file in its place, which UNMOVED? passes, so its plan can be retired and nothing removes the guard. AGENTS.md says that one path must not stop unrelated work. Acceptance: each of them blocks its own path as local-rejected, or an operation stopped with its file moved aside is finished or undone first, every other path syncs in the same pass, omabox status names the path, a test in src/reconcile-test.f shows each, and the Failures paragraph of docs/habu-rewrite.md no longer lists them. Depends: none. Claim: unassigned.
