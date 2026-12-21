---
title: "Wait without end where Omabox's HTTPC deadlines say 0"
status: open
priority: 2
issue-type: task
created-at: "2026-12-21T15:37:24.190000+01:00"
---

Problem: src/dropbox.f PREPARE (:407), STALLED (:1342), LONG-POLL (:2176) and PATIENT (:2828) pass 0 to HTTPC:DEADLINES! meaning no limit, which the pinned Habu (habu-revision 02d9d4f0) reads so; from Habu 25f86704 a window of 0 checks once, and from the Habu commit that closes habu-give-a-wait-f54d21af a negative window waits without end (poll(2)'s rule). On the pinned Habu a negative window has already passed, so the change goes with the pin. Acceptance: the commit that moves habu-revision past 25f86704 passes -1 at those four sites, and src/dropbox-test.f passes on it. Depends: none. Claim: unassigned.
