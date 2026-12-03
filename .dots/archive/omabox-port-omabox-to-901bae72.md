---
title: Port Omabox to current Habu
status: closed
priority: 2
issue-type: task
created-at: "2026-12-03T13:52:19.311436+02:00"
closed-at: "2026-12-03T14:12:02.261799+02:00"
---

Problem: Omabox master (3e4731e4) does not build on Habu master, which removed AIO's transfers, FD:DUPLICATE, FS:EUID, FS:FD-NAME-MAX, FS:TRY-OPEN-READ-AT, ARENA:TRIM and HB-TARGET-LINUX-X86-64?, changed UNICODE:LOWER, FS:READ-SIZED and SECRET:DIR-BIND, and deleted JSON:WRITE-ASCII! (restored in Habu 5c81102e). Acceptance: omaboxd and omabox build and every src/*-test.f passes on Habu master, each failure keeping its outcome and log text. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/omabox-port-aio.
