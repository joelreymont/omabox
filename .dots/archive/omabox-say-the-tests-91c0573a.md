---
title: Say the tests need tlc
status: closed
priority: 2
issue-type: task
created-at: "2026-12-03T14:46:54.611579+02:00"
closed-at: "2026-12-03T14:46:54.623866+02:00"
---

Problem: README.md Develop does not say how to run the tests or that their formal cases run tlc from PATH; on a host without tlc every formal_holds case fails with exit 127 (src/test-formal.f:30). Acceptance: Develop says how to run a package's tests and that tlc must be on PATH. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/omabox-readlink.
