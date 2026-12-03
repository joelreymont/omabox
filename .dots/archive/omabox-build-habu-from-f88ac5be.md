---
title: Build Habu from its published seed
status: closed
priority: 2
issue-type: task
created-at: "2026-12-03T14:49:19.328438+02:00"
closed-at: "2026-12-03T14:49:19.341856+02:00"
---

Problem: README.md Install builds Habu's bin/hb as Habu's docs/bootstrap.md says, which needs a trusted hb; Habu now publishes one (release seed-02d9d4f0), but Install does not say so, and AGENTS.md lets habu-revision move to a commit the seed cannot build. Acceptance: Install builds bin/hb from Habu's published seed per bootstrap.md Recovery; AGENTS.md moves habu-revision only to a commit the published seed builds. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/omabox-seed.
