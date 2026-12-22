---
title: Measure downloads asked for ahead at 2, 4 and 8
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T14:09:21.817400+01:00"
closed-at: "2026-12-22T16:07:41.284629+01:00"
---

Problem: AHEAD-MAX in src/dropbox.f is 8, and nothing has shown how Dropbox answers that many requests at once: the wait of DAEMON-RUN after a 429 doubles from 5 s to 5 minutes and starts over only once a cycle completes, so repeated 429s in a first sync could cost more than asking ahead saves. Acceptance: a first sync run at widths 2, 4 and 8 on real downloads gives files a second, bytes a second, 429s and the time waited for each; the width kept is the fastest, and the release that carries it comes after. Depends: none. Claim: agent=lead workspace=none.
