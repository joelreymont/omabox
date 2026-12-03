# Omabox

Native, ARM64-first Dropbox sync for Omarchy in Habu, against Dropbox's
documented API and OAuth flow. `docs/habu-rewrite.md` is the plan for the
rewrite.

## Scope

- Run unattended as a systemd user service after one browser login.
- Keep real local files; do not implement a virtual filesystem.
- Keep the daemon headless and CLI/QML concerns separate.
- Prefer the smallest direct mechanism. Add architecture only for a measured need.
- Keep the idle daemon's heap to a few hundred kilobytes, a megabyte or two at
  most. What glibc's per-thread malloc cache keeps (about 110 kB) is accepted.

## Safety

- Record sync state in a durable, transactional journal.
- Stage and verify downloads; install with atomic renames.
- Make uploads conditional on the last known Dropbox revision.
- Preserve every conflict payload; never resolve destructively.
- Never infer deletions from uncertain, partial, stale, or inaccessible state.
- Recover automatically; users never manage locks, stale state, or recovery.

## Changes

- Write Habu as Habu's `docs/forth-card.md` says; repository rules may be
  stricter.
- Use `jj`. Make one commit per feature or significant fix and include its dot
  closure in that commit.
- Rebase every open line of work onto `master` periodically, and before it
  merges, so it never drifts far from `master`.
- Before landing, run the tests (`src/*-test.f`) of every package the change
  touches.
- `habu-revision` names the published Habu master commit on which every
  package's tests and both builds last passed. Move it to a later commit only
  once they all pass there and Habu's published seed builds that commit's
  `bin/hb`.
- Run the relevant TLC model after changing durable replay or concurrency.
- Keep real Dropbox tests opt-in and separate from unit tests.
- Classify and test every external/filesystem failure. Repeated bad input must
  neither crash-loop nor stop unrelated work.
- Never weaken a safety invariant to make a test pass.
- Never commit credentials, tokens, test accounts, or other secrets.
- Keep everything about the owner out of the repository, so anyone can clone
  it and deploy Omabox from the README: no machine, host or account names, no
  person's or agent's name and no personal path, in code, docs, tests or
  dots; a dot's claim names a role, such as lead or worker. Only `LICENSE`'s
  copyright line and the public repository URLs of Omabox and Habu carry the
  owner's name. `JOURNAL.md` is the owner's local notes: never commit it.
- Hold growable bytes in Habu's `VEC:vector<u8>`, never in BUF, and read JSON
  with Habu's JSON values (`JSON:value`), never the cursor reader
  (`JSON:READ-*`). Code that still uses either moves once Habu lands the
  replacement.
- Make no releases: no version tags or packages. Ship by building `omaboxd`
  and `omabox` with the installed Habu and putting them in `~/.local/bin`.
- Ship each change to the daemon or CLI once it lands, without asking, to
  every machine that runs Omabox: put the new binaries in `~/.local/bin`,
  then restart `omabox.service`. Ask
  before attaching a debugger to the live daemon or signalling it to debug.
