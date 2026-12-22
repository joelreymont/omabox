# The rest of the Habu rewrite

Everything above the Dropbox vocabulary (`docs/habu-dropbox.md`). The Habu
`omaboxd` and `omabox` replace the Rust ones in place. They keep the
journal, credential record, `config.toml`, CLI, `status.json` v3, unit and
widget. The Rust version is on the `rust` branch, and every `.rs` path here
names a file there.

## Habu libraries

General code goes into Habu's `src/lib`; sync policy stays here.

- **`SQLITE`:** libsqlite3. A connection belongs to the task that opened it;
  a statement is linear and lives inside `WITH-STATEMENT`; `WITH-TRANSACTION`
  is `BEGIN IMMEDIATE`; the caller sets the busy timeout. Every failure is
  logged once with SQLite's text and throws one of three codes, the classes
  `src/daemon.rs:803-843` tells apart: corrupt (CORRUPT or NOTADB), full, any
  other. The journal passes every failure up, so a result sum would only be
  matched and rethrown; Habu's `pg-rows.f` throws its refusals the same way.
- **`FS-ANCHORED`:** the `*at` calls `src/local.rs` makes, each on one name
  relative to a directory descriptor and never following a symlink: open a
  directory, a file to read or write, or any entry by `O_PATH`; `O_TMPFILE`
  named by linkat; rename with and without replace; remove a file or a
  directory; make a directory; stat. A name is checked as `OPEN-DIR-AT`
  checks one and opened with `O_NOFOLLOW`, which gives what openat2's resolve
  flags give and needs no glibc 2.43. Each answers a bool or an option, with
  errno in `FS:ERRNO`.
- **Descriptor words:** fstat with inode and device, the name length limit,
  chmod, seek, a directory listed by its descriptor, and the errno constants
  `src/local.rs` decides on.
- **`XATTR`:** get, add (create only), set and erase, for the stage and
  partial markers (`src/local.rs:38`).
- **statx:** birth time and subvolume, which the root binding stores.
- **`SECRET`:** `STORE!`, which AUTH binds to a store that runs
  `/usr/bin/secret-tool` per call with `src/auth.rs:26-35`'s arguments, so
  no program loads libsecret. Nothing in the Rust version erases the
  credential, so there is no erase.
- **`UTF8-LOSSY:REPAIR`:** Rust's `from_utf8_lossy`, for the paths in
  `status.json` (`src/runtime_status.rs:336`).

These take a string as one `str`, as the rest of Habu does, except the
`FS-ANCHORED` words, which take `^u8 n`.

SHA-256 is already in Habu core (`src/core/sha256.f`). A scan lists only the
folders inotify named since the last scan listed them. It lists the whole
tree, as the Rust daemon does every pass, at startup, after inotify's queue
overflows or it refuses, and hourly.

## Omabox packages

| Package | Does | Rust |
|---|---|---|
| `MODEL` | domain types; the JSON the journal stores, byte-identical to serde's | `model.rs` |
| `PLANNER` | `PLAN`, a decision table | `planner.rs` |
| `CONFIG` | paths, `config.toml`, the instance lock | `config.rs` |
| `STATUS` | `status.json`, rewritten every 20 s by its own task | `runtime_status.rs` |
| `JOURNAL` | schema 15; a listing publishes in one transaction | `journal.rs` |
| `LOCAL` | scan, hash, stage, install, guarded delete | `local.rs` |
| `AUTH` | the credential record, PKCE | `auth.rs` |
| `REPLAY` | pending plans: intent, guard, effect, complete | `recovery.rs` |
| `RECONCILE` | `PASS`: list, scan, plan, replay, download | `reconcile.rs` |
| `DAEMON` | `RUN`, and one table of failure dispositions | `daemon.rs` |

- **Journal.** Opens schema 15, creates it from `migrations/` or migrates
  schemas 8 to 14 to it; refuses every other version. It keys local observations by
  canonical path, as the user chose on 2026-11-18, and holds baselines,
  observations and the hash cache in typed columns; the Rust version cannot
  open it. It commits to SQLite's write-ahead log with full synchronization:
  a commit syncs the disk, usually once, and is durable when it returns, and
  `omabox status` reads while the daemon writes. The log is
  `journal.sqlite3-wal`; a copy of the journal takes it too.
  The unit marks the state folder so that btrfs writes the log's files in
  place: on a full disk a store to the mapped `journal.sqlite3-shm` would
  otherwise kill the process. This holds from Linux 6.17, and while no
  snapshot shares the files. A log file made before the mark stays unmarked
  until a writable opening closes in order.
- **Values.** `MODEL` holds types, equality and JSON, no state. A display path
  and its Dropbox identity, `FOLD`'s answer, are `DEFTYPE`s over `str`; the
  hash, revision and cursor roles are `DROPBOX`'s. A value travels by value;
  its strings are borrowed, and a reader copies them into the arena the caller
  passes, one per pass. Operations, conflicts, blockages and a recovery's
  content are stored as serde's bytes, each with a writer and a reader; a
  stored value this version cannot read throws `MODEL:E-STORED`.
- **Decisions.** A no-op carries only its baseline, a block is unknown or
  occupied, and an operating decision carries one operation: production reads
  no more (`src/reconcile.rs:1085-1300`). `PLAN` is a nested `MATCH`, its
  exhaustiveness the checker's.
- **`CONFIG`** loads, prepares and locks (flock on the `daemon.lock` the Rust
  daemon locks); its writer comes with the CLI.
- **`STATUS`** keeps one transfer, as one task syncs. Tasks are threads, so
  one `TASK:FACILITY` guards the snapshot the sync task and the heartbeat
  share.
- **One task does the sync.** Downloads are read, hashed and installed one at
  a time, in plan order. Most of a small file's second is Dropbox's time to
  answer, so `RECONCILE` asks for the next eight downloads ahead through
  `DROPBOX:PREFETCH`, and their answers wait on connections of their own.
  A 429 ends the pass, the daemon waits as for any retry, and the next pass
  asks ahead again. The Rust daemon's four download workers and parallel
  hashing come back only for a measured need.
- **Memory.** A pass holds no inventory. It walks the known paths a key at a
  time and keeps only what is not a no-op, records its plans in batches and
  reads them back a batch at a time. Each path's decision, each download and
  each listing batch has an arena of its own, reset when it ends, so a pass's
  memory does not grow with the tree.
- **Failures.** A path's failure becomes its plan's block at the call that
  meets it; a transport, journal or root failure ends the pass. A plan's
  local delete, new folder, download or install that the system refuses for
  its path (no permission, an immutable entry, a name too long, a mount in use
  or read-only below the root) blocks that plan as `local-rejected`, a sync
  error tried again as any block is, once `LOCAL` has logged the refusal, with
  the directory that denies it where permission was denied.
  Such a refusal ends the pass when the root itself takes no changes, and when
  a delete or replacement no longer finds its file where the plan has it: it
  may have stopped with the file moved aside, which a scan would read as
  deleted here. A download is refused before anything is fetched for it:
  `LOCAL:INSTALL-DOWNLOAD-AT` answers that one is required only when the
  path's folder takes a new file; a folder that turns read-only during the
  fetch ends that pass, and the next blocks the path. A conflict's copy that
  the system refuses, even during its fetch, blocks the conflict, planned or
  new, as `local-rejected` too, and both copies are tried again when it is
  due. A folder collision the system refuses to settle, by the copy of
  Dropbox's file beside the folder here or by the rename of the file here to its
  copy name, blocks its path the same way, with every path beneath it held. A
  rename of a case variant still ends the pass when the system refuses it.
  One word, `REPLAY:DOWNLOAD-BLOCKAGE`, classifies every
  Dropbox answer that fails a download. One table maps each code and
  `DROPBOX:reply` to a disposition and status text.
- **Machines.** `RECONCILE:PASS`, its listing and each download, a
  `REPLAY` operation, `DAEMON:RUN`, `SERVICE`'s drive and `DROPBOX`'s
  download and upload session are `fsm.f` tables. Of the `formal/` models,
  `SyncPass` describes the pass's table, `InventoryPublication` the
  listing's, `DownloadExecutor` the download's, `LocalLifecycle` a local
  operation's, `RemoteLifecycle` a remote operation's, `ServiceDrive`
  `SERVICE`'s drive, `DaemonRun` the daemon's run, `Downloading` a
  download's transfer, `UploadSession` an upload's session and
  `MutationLifecycle` what a local operation's apply does.
- **`RECONCILE:PASS`** answers `complete` with its counts, `fresh` (rescan) or
  `root-changed`; a Dropbox answer that ends it is in the link, as `REPLAY`'s.
  Apart from Rust, a path that changed since the scan is left out of that
  pass, which syncs the others before it answers `fresh`.
  `DAEMON` validates the account, not the pass. Apart from Rust, a download
  refused `locked` blocks its path, and so does a replayed conflict's remote
  copy whose download fails for its path. A directory collision's copy that
  Dropbox refuses or that fails verification blocks its path, with every path
  beneath it, for that pass, unplanned; one the system refuses is blocked
  until its retry time, as the Failures item says. An upload Dropbox refuses
  for a content hash mismatch blocks its path too, where Rust ends the pass.
- **A listing is taken as current.** An older entry of a path listed without
  the newer one would put an old version back here, or delete a file made
  again. That takes two lists in a row that lag Omabox's own finished
  changes, or one stale full listing: a list always comes between two changes
  of one path. Dropbox's staff say that listing has no such delay (their
  forum's comment 271393), though no document promises it, and the next list
  brings the newer version. Asking Dropbox about each path before each local
  change would double a first sync's requests; if a list is ever seen to lag,
  mark Omabox's own changes until a list shows them.
- **A move is a delete and an upload,** each planned on its own. While the
  new name cannot go up (still being written, unreadable, refused), Dropbox
  has no copy, as of any file not yet uploaded; the file itself is here.
  Holding the delete until the upload ends would leave a move undone for good
  on a full Dropbox: the delete frees the space that the upload needs.
- **Upload progress.** `DROPBOX:UPLOAD` takes a quotation `[ n -- ]`, called
  with the bytes Dropbox has accepted, and one `[ str n -- ]`, called at each
  accepted append with the session's id and the bytes it confirmed, which
  REPLAY checkpoints in the journal's upload session record.
- **Install.** The README's build and copy into `~/.local/bin`, the user's
  systemd units and Omarchy's plugins folder replaces Rust's `omabox install`,
  `upgrade` and `uninstall`. Apart from Rust, an upgrade cannot roll back: an
  earlier revision refuses a journal a later one has migrated. `omabox setup`
  leaves the widget alone.

## Tests

- The tests of `tests/dropbox_fake.rs`, ported under their names, each against
  the fake Dropbox: a pass's through `RECONCILE:PASS`, one word's through that
  word. The four-worker pool's three (:846, :4081, :4194) do not apply; four
  (:7330, :8053, :8073, :8137) are `DAEMON`'s. Three (:3313, :5113, :5220)
  assert what `docs/habu-dropbox.md` changes on purpose: an upload session
  restarts, and REPLAY, not `DROPBOX`, reads back a mutation's conflict or
  5xx.
- The planner's table, every value's JSON and `FOLD` over a case corpus,
  against what the Rust version prints (`src/oracle/`).
- A Habu-made schema against the Rust-made one as `migrations/0009.sql`
  changes it (`sqlite_master`), and a journal the Rust daemon wrote,
  migrated and read back.
- Startup and crash tests of the built `omaboxd`.
- The widget's QML tests, through Qt 6's `qmltestrunner` (README, "Develop").

## Order

1. The vocabulary, JSON header mode, `CURL:RESET`.
2. Habu's libraries; in parallel, `MODEL`, `PLANNER`, `CONFIG`, `STATUS`.
3. One Habu install.
4. `JOURNAL`, `LOCAL`, `AUTH`.
5. `REPLAY`, then `RECONCILE` with the ported tests.
6. `DAEMON` and `omaboxd`.
7. Cutover of the daemon; the Rust CLI keeps working. Reinstalling the Rust
   `omaboxd` is the way back.
8. CLI and service; the README's build and copy installs them in place of
   Rust's installer.
