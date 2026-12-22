---
title: Keep a moved file on Dropbox until its new name is there
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T18:01:51.638024+01:00"
closed-at: "2026-12-22T19:13:34.260414+01:00"
---

Problem: a move here is planned as a delete of the old name and an upload of the new one, each on its own. The delete goes to Dropbox although the upload does not follow: the new name is still being written, the scan could not read it, or Dropbox refuses it, for example for space. Other machines then drop their copy, and the only live one is here. Acceptance: in each of the three cases the old name stays on Dropbox until the new name's content is there or the user deletes it, and a plain delete beside a busy file still reaches Dropbox in the same pass. Depends: none. Claim: unassigned.
