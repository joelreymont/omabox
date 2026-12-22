---
title: Start the wait over once files came through
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T14:46:17.962579+01:00"
closed-at: "2026-12-22T14:52:17.694352+01:00"
---

Problem: WAITED in src/daemon.f doubles its wait from 5 s to 5 minutes, and only CYCLED starts it over; a first sync is one cycle of hours, so failures far apart, each after hundreds of files, still add up to waits of 5 minutes. STATUS already ends a retried failure when an operation completes (RECOVERED). Acceptance: a failure after an operation completed waits from 5 s again, a failure right after another still doubles, and the wait Dropbox asks for is kept; DAEMON-RUN keeps its states. Depends: none. Claim: unassigned.
