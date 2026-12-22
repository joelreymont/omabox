---
title: "Test or drop replace-local's row where none exists"
status: closed
priority: 2
issue-type: task
created-at: "2026-12-22T12:40:41.397552+01:00"
closed-at: "2026-12-22T12:44:32.580966+01:00"
---

Problem: src/journal.f MADE-HERE also records a local row for a replace-local that finds none, and no test notices when it does not; no path that reaches that state has been found. Acceptance: either a test in src/reconcile-test.f that reaches it and fails without the row, or, if no path can reach it, replace-local records no row and the comment says why. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/replacerow.
