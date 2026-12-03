---
title: Install Omabox from source
status: closed
priority: 2
issue-type: task
created-at: "2026-12-03T14:13:56.124727+02:00"
closed-at: "2026-12-03T14:30:26.423924+02:00"
---

Problem: the user asked that anyone can take the repository and deploy Omabox, and that there be no releases or packages; README installs an Arch package (packaging/arch) that fetches a release tag, and omabox setup links the widget the package installs. Acceptance: README installs, upgrades and removes Omabox from a build of the checkout for one user under ~/.local/bin, ~/.config/systemd/user and Omarchy's plugins folder; the unit runs %h/.local/bin/omaboxd; setup leaves the widget alone; packaging/arch is gone. Depends: none. Claim: agent=lead workspace=.jj-ws.noindex/omabox-pass-lead.
