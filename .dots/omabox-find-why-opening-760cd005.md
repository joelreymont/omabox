---
title: Find why opening the journal on a full btrfs takes minutes
status: open
priority: 3
issue-type: task
created-at: "2026-12-22T19:29:21.161895+01:00"
---

Problem: on a full 256 MB btrfs, with the state folder marked no-copy-on-write (chattr +C, packaging/systemd/omabox.service), one opening of the journal after a kill was still going after 154 s for a log of about 700 frames, where the rollback journal opened at once; the unit's TimeoutStartSec is 5 minutes. Acceptance: the wait is explained from /proc/PID/stack with and without the mark, and shown to end well inside that time, or cured. It needs a mounted test disk, which takes root. Depends: none. Claim: unassigned.
