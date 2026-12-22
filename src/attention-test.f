\ attention-test.f - ATTENTION against the Rust version's status.rs tests
\ of the same names:
\ - status_snapshot_is_sorted_and_omits_internal_values
\ - status_never_initializes_or_migrates_a_journal
\ - status_diagnostics_redact_the_absolute_journal_path, over the lines
\   JOURNAL and ATTENTION log, which name `[Omabox journal]`
\ and its own:
\ - STATUS-READS-WHILE-THE-DAEMON-WRITES: the last commit shows at once
\   while another connection's open transaction has spilled its cache.
\ - A-JOURNAL-BELOW-A-FILE-IS-UNINSPECTABLE: ENOTDIR from stat is
\   E-INSPECT, its two lines logged, ENOTDIR left in FS:ERRNO.
\ - ONLY-HELD-FOLDER-DELETIONS-SHOW: d-held shows; e-empty (empty on
\   Dropbox), u/f (below unknown u) and x.dropbox (excluded) do not.
\ - A-BLOCKED-NEW-CONFLICT-SHOWS: c-diverged.txt, a new conflict whose
\   copy name is taken, shows with why; x.dropbox/c.txt (excluded) does
\   not.
\ - ONLY-A-KEPT-FOLDER-SHOWS-AS-KEPT: g-kept, a folder's local delete a
\   local object blocks, shows as kept here; f.txt's install, blocked
\   alike, shows as blocked.
\ - A-REFUSED-CHANGE-SHOWS-AS-REFUSED: a folder's local delete and an
\   install that the system refused show so, alike.
\ Each case runs in a directory of its own under TMPDIR and removes it;
\ a refusal's log lines are captured there, checked and removed.
\ Run from the repository root: hb --load src/attention-test.f </dev/null
require src/lib/error.f
require src/lib/arena.f
require src/lib/string.f
require src/lib/fmt.f
require src/lib/test/assert.f
require src/lib/test/stderr.f
require src/lib/fs.f
require src/lib/fs-mutate.f
require src/lib/sqlite.f
require src/lib/vector.f
require src/lib/adt/option.f
require src/dropbox.f
require src/model.f
require src/journal.f
require src/test-journal.f
require src/attention.f

package ATTENTION-TEST
private

TYPED-VARIABLE SUBJECT str
TYPED-VARIABLE SUBJECT-ARENA ^ARENA:arena
variable CAUSE      \ FS:ERRNO as RENDER left it


\ ---- a case's directory --------------------------------------------

\ dir/name.
: INSIDE ( str str ^ARENA:arena -- str )
   {: d:str n:str ar :}
   d str> {: p:^ pu:n :}
   n str> {: a:^ u:n :}
   ar pu u + 1+ ARENA:ALLOC drop {: dst:^ :}
   p dst pu BYTE-COPY
   47 dst pu + c!
   a dst pu + 1+ u BYTE-COPY
   dst pu u + 1+ >str ;

: SCRATCH ( ^ARENA:arena -- str )
   {: ar :}
   s" attention-test" FS:MKTEMP-DIR ar ARENA:COPY ;

: GONE ( str -- ) FS:REMOVE-TREE ;

: RENDER-SUBJECT ( -- ) SUBJECT @ SUBJECT-ARENA @ ATTENTION:RENDER drop ;

\ RENDER of path throws want, logging the text in dir/stderr.txt, which
\ is removed; FS:ERRNO as RENDER left it.
: REFUSED ( str n str ^ARENA:arena -- str n )
   {: path:str want:n dir:str ar :}
   path SUBJECT !  ar SUBJECT-ARENA !
   dir s" stderr.txt" ar INSIDE {: f:str :}
   [: [: RENDER-SUBJECT ;] [: FS:ERRNO CAUSE ! ;] finally ;] f ar
   STDERR:CAPTURING {: code:n e:str :}
   code want T=
   e CAUSE @ ;

\ The first line of the log, without its newline, and the rest.
: FIRST-LINE ( str -- str str )
   str> {: e:^ u:n :}
   u 0 ?do
      e i + c@ 10 = if e i >str e i + 1+ u i - 1- >str unloop exit then
   loop e u >str e u + 0 >str ;

: NOT-SET-UP$ ( -- str )
   s\" Omabox is not set up; run `omabox setup [REMOTE_ROOT]`.\n" ;

: HELP$ ( -- str )
   s" attention: help: Check access to the Omabox state directory, then retry `omabox status`." ;


\ ---- fixtures ------------------------------------------------------

: PATH ( str -- MODEL:path ) MODEL:>PATH ;
: HASH ( str -- DROPBOX:hash ) DROPBOX:>HASH ;
: REV ( str -- DROPBOX:rev ) DROPBOX:>REV ;

: REMOTE ( str str -- MODEL:remote )
   {: c:str r:str :}
   c HASH r REV MODEL-REMOTE:MAKE ;

: LOCAL-UNKNOWN
   ( MODEL:unknown-reason -- MODEL:observation<MODEL:local> )
   MODEL-OBSERVATION:UNKNOWN ;

: REMOTE-UNKNOWN
   ( MODEL:unknown-reason -- MODEL:observation<MODEL:remote> )
   MODEL-OBSERVATION:UNKNOWN ;

: REMOTE-DIRECTORY ( -- MODEL:observation<MODEL:remote> )
   MODEL-OBSERVATION:DIRECTORY ;

: BOUND? ( JOURNAL:dropbox-binding-write -- bool )
   MATCH JOURNAL:dropbox-binding-write
      bound OF true ENDOF
      already-bound OF false ENDOF
      mismatch OF drop false ENDOF
   ;MATCH ;

: BIND ( JOURNAL:journal ^ARENA:arena -- )
   {: j ar :}
   s" account-id-must-not-render"
   s" namespace-id-must-not-render"
   s" /remote-root-must-not-render"
   JOURNAL-DROPBOX--BINDING:MAKE {: b :}
   j b ar JOURNAL:BIND-DROPBOX-ROOT BOUND? TTRUE ;

: ACTIVATED ( JOURNAL:local-root-activation -- ) drop ;

: ROOT ( -- JOURNAL:local-root-binding )
   s" /sync" 2 1700000000 5 JOURNAL-BIRTH--TIME:MAKE OPTION:SOME
   256 OPTION:SOME JOURNAL-LOCAL--ROOT--BINDING:MAKE ;

\ The local inventory: each path unknown as inaccessible.
: LOCALS ( ^VEC:vector<MODEL:path> JOURNAL:journal ^ARENA:arena -- )
   {: paths j ar :}
   ROOT {: root :}
   j root ar JOURNAL:ACTIVATE-LOCAL-ROOT ACTIVATED
   ar ARENA:ALLOCATOR 0 [type] MODEL:local-record VEC:NEW {: v :}
   paths VEC:COUNT 0 ?do
      paths i VEC:AT @ MODEL-UNKNOWN--REASON:INACCESSIBLE LOCAL-UNKNOWN
      MODEL-LOCAL--RECORD:MAKE v VEC:PUSH !
   loop
   ar ARENA:ALLOCATOR 0 [type] MODEL:hash-record VEC:NEW {: none :}
   j root v none JOURNAL:PUBLISH-LOCAL-SCAN TTRUE ;

: PATHS ( ^ARENA:arena -- ^VEC:vector<MODEL:path> )
   ARENA:ALLOCATOR 0 [type] MODEL:path VEC:NEW ;

: STALE-REMOTE ( JOURNAL:journal ^ARENA:arena -- )
   {: j ar :}
   s" a-remote.txt" PATH {: p :}
   ar ARENA:ALLOCATOR 0 [type] MODEL:remote-record VEC:NEW {: v :}
   p ar MODEL:FOLD p MODEL-UNKNOWN--REASON:STALE REMOTE-UNKNOWN
   MODEL-REMOTE--RECORD:MAKE v VEC:PUSH !
   j s" cursor-must-not-render" DROPBOX:>CURSOR v
   JOURNAL:UPSERT-REMOTE-RECORDS ;

: RECORDED ( JOURNAL:plan-write -- JOURNAL:plan-record )
   MATCH JOURNAL:plan-write
      recorded OF ENDOF
      already-live OF ENDOF
   ;MATCH ;

: FRESH? ( JOURNAL:plan-write -- bool )
   MATCH JOURNAL:plan-write
      recorded OF drop true ENDOF
      already-live OF drop false ENDOF
   ;MATCH ;

: PLAN ( JOURNAL:journal str ^VEC:vector<MODEL:operation>
     ^ARENA:arena -- JOURNAL:plan-record )
   {: j p:str ops ar :}
   j p PATH ops JOURNAL-OPERATION--PLAN:MAKE ar JOURNAL:RECORD-PLAN
   {: w :}
   w FRESH? TTRUE
   w RECORDED ;

: OPERATIONS ( ^ARENA:arena -- ^VEC:vector<MODEL:operation> )
   ARENA:ALLOCATOR 0 [type] MODEL:operation VEC:NEW ;

: INTENT? ( JOURNAL:recovery-write -- bool )
   MATCH JOURNAL:recovery-write
      recorded OF drop true ENDOF
      already-recorded OF drop false ENDOF
      operation-not-found OF false ENDOF
      operation-completed OF false ENDOF
      operation-not-destructive OF false ENDOF
   ;MATCH ;

\ m-pending.txt: preserve then delete, its recovery intent recorded at
\ an absolute path.
: PENDING-WITH-RECOVERY ( JOURNAL:journal ^ARENA:arena -- )
   {: j ar :}
   s" content-id-must-not-render" HASH {: displaced :}
   ar OPERATIONS {: ops :}
   displaced MODEL-LOCAL:MAKE MODEL-OPERATION:PRESERVE-LOCAL
   ops VEC:PUSH !
   displaced MODEL-OPERATION:DELETE-LOCAL ops VEC:PUSH !
   j s" m-pending.txt" ops ar PLAN JOURNAL-PLAN--RECORD:UNMAKE
   {: id p planned s :}
   planned 1 VEC:AT @ JOURNAL-PLANNED--OPERATION:UNMAKE {: oid at o st :}
   j oid s" /private/absolute-state-sentinel" PATH ar
   JOURNAL:RECORD-RECOVERY-INTENT INTENT? TTRUE ;

: BLOCKED? ( JOURNAL:plan-block -- bool )
   MATCH JOURNAL:plan-block
      not-found OF false ENDOF
      already-completed OF false ENDOF
      blocked OF true ENDOF
   ;MATCH ;

\ n-blocked.txt's download, blocked by HTTP 409.
: BLOCKED-DOWNLOAD ( JOURNAL:journal ^ARENA:arena -- )
   {: j ar :}
   ar OPERATIONS {: ops :}
   s" blocked-content-must-not-render"
   s" blocked-revision-must-not-render" REMOTE
   MODEL-OPERATION:INSTALL-LOCAL ops VEC:PUSH !
   j s" n-blocked.txt" ops ar PLAN JOURNAL-PLAN--RECORD:UNMAKE
   {: id p planned s :}
   j id 409 MODEL-BLOCKAGE:DOWNLOAD-UNAVAILABLE 1700000000 ar
   JOURNAL:BLOCK-PLAN BLOCKED? TTRUE ;

: CONFLICTS ( JOURNAL:journal ^ARENA:arena -- )
   {: j ar :}
   j s" b-diverged.txt" PATH
   s" local-secret-sentinel" HASH MODEL-LOCAL:MAKE
   MODEL-CONFLICT:REMOTE-DELETED ar JOURNAL:RECORD-CONFLICT drop
   j s" c-diverged.txt" PATH
   s" remote-secret-sentinel" s" revision-must-not-render" REMOTE
   MODEL-CONFLICT:LOCAL-DELETED ar JOURNAL:RECORD-CONFLICT drop ;


\ ---- status.rs's tests -------------------------------------------

: SNAPSHOT$ ( -- str )
   s\" Omabox status:\n- a-remote.txt: Dropbox status unknown: inventory is stale\n- m-pending.txt: pending sync: 2 remaining; next: preserve displaced local payload\n- m-pending.txt: recovery copy is pending\n- n-blocked.txt: blocked sync: Dropbox download returned HTTP 409; retry is scheduled\n- z-local.txt: local status unknown: path is inaccessible\n" ;

\ Nothing the journal holds but paths and texts shows.
: OMITS ( str -- )
   {: r:str :}
   r s" absolute-state-sentinel" STR:CONTAINS? TFALSE
   r s" cursor-must-not-render" STR:CONTAINS? TFALSE
   r s" content-id-must-not-render" STR:CONTAINS? TFALSE
   r s" revision-must-not-render" STR:CONTAINS? TFALSE
   r s" blocked-content-must-not-render" STR:CONTAINS? TFALSE
   r s" blocked-revision-must-not-render" STR:CONTAINS? TFALSE
   r s" local-secret-sentinel" STR:CONTAINS? TFALSE
   r s" remote-secret-sentinel" STR:CONTAINS? TFALSE
   r s" account-id-must-not-render" STR:CONTAINS? TFALSE
   r s" namespace-id-must-not-render" STR:CONTAINS? TFALSE
   r s" remote-root-must-not-render" STR:CONTAINS? TFALSE
   r s" b-diverged.txt" STR:CONTAINS? TFALSE
   r s" c-diverged.txt" STR:CONTAINS? TFALSE ;

: STATUS-SNAPSHOT-IS-SORTED-AND-OMITS-INTERNAL-VALUES ( ^ARENA:arena -- )
   {: ar :}
   s" status_snapshot_is_sorted_and_omits_internal_values" T-LABEL
   ar SCRATCH {: d:str :}
   d s" journal.sqlite3" ar INSIDE {: p:str :}
   p JOURNAL:OPEN {: j :}
   j ar BIND
   ar PATHS {: locals :}
   s" z-local.txt" PATH locals VEC:PUSH !
   locals j ar LOCALS
   j ar STALE-REMOTE
   j ar PENDING-WITH-RECOVERY
   j ar BLOCKED-DOWNLOAD
   j ar CONFLICTS
   j JOURNAL:CLOSE
   p ar ATTENTION:RENDER {: r:str :}
   r SNAPSHOT$ T$=
   r OMITS
   d GONE ;

\ Status reads the last commit at once while the daemon's connection holds
\ a transaction open whose pages SQLite has begun to write to disk.
: STATUS-READS-WHILE-THE-DAEMON-WRITES ( ^ARENA:arena -- )
   {: ar :}
   s" status reads while the daemon writes" T-LABEL
   ar SCRATCH {: d:str :}
   d s" journal.sqlite3" ar INSIDE {: p:str :}
   p JOURNAL:OPEN {: j :}
   j ar BIND
   j ar BLOCKED-DOWNLOAD
   p ar ATTENTION:RENDER {: before:str :}
   before s" n-blocked.txt" STR:CONTAINS? TTRUE
   j JOURNAL:SPILL
   p ar ATTENTION:RENDER before T$=
   j JOURNAL:UNSPILL
   j JOURNAL:CLOSE
   d GONE ;

\ The bytes of the file at path.
: SIZE ( str -- n ) FS:FILE-SIZE ;

: USER-VERSION ( str -- n )
   SQLITE:OPEN-READ {: c :}
   c s" PRAGMA user_version" [: SQLITE:STEP drop 0 SQLITE:COL-INT swap ;] SQLITE:WITH-STATEMENT
   c SQLITE:CLOSE ;

: STATUS-NEVER-INITIALIZES-OR-MIGRATES-A-JOURNAL ( ^ARENA:arena -- )
   {: ar :}
   s" status_never_initializes_or_migrates_a_journal" T-LABEL
   ar SCRATCH {: d:str :}
   d s" absent.sqlite3" ar INSIDE {: absent:str :}
   absent ar ATTENTION:RENDER NOT-SET-UP$ T$=
   absent FS:EXISTS? TFALSE
   d s" empty.sqlite3" ar INSIDE {: empty:str :}
   empty s" " FS:WRITE-ALL
   empty ATTENTION:E-JOURNAL d ar REFUSED 2drop
   empty SIZE 0 T=
   d s" version-zero.sqlite3" ar INSIDE {: zero:str :}
   zero SQLITE:OPEN SQLITE:CLOSE
   zero ATTENTION:E-JOURNAL d ar REFUSED 2drop
   zero USER-VERSION 0 T=
   d s" version-eight.sqlite3" ar INSIDE {: eight:str :}
   s" src/oracle/journal.sqlite3" eight FS:COPY-FILE-STREAM
   eight ATTENTION:E-JOURNAL d ar REFUSED 2drop
   eight USER-VERSION 8 T=
   d s" unbound.sqlite3" ar INSIDE {: unbound:str :}
   unbound JOURNAL:OPEN JOURNAL:CLOSE
   unbound ar ATTENTION:RENDER NOT-SET-UP$ T$=
   d GONE ;

: STATUS-DIAGNOSTICS-REDACT-THE-ABSOLUTE-JOURNAL-PATH ( ^ARENA:arena -- )
   {: ar :}
   s" status_diagnostics_redact_the_absolute_journal_path" T-LABEL
   ar SCRATCH {: d:str :}
   d s" absolute-journal-path-sentinel" ar INSIDE {: p:str :}
   p SQLITE:OPEN SQLITE:CLOSE
   p ATTENTION:E-JOURNAL d ar REFUSED drop {: e:str :}
   e s" absolute-journal-path-sentinel" STR:CONTAINS? TFALSE
   e FIRST-LINE swap
   s" journal: journal `[Omabox journal]` has unsupported schema version 0; supported version is 15"
   STR:ENDS-WITH? TTRUE
   FIRST-LINE swap
   s" attention: could not open the journal read-only" STR:ENDS-WITH? TTRUE
   FIRST-LINE {: rest:str :}
   HELP$ STR:ENDS-WITH? TTRUE
   rest STR:len 0 T=
   d GONE ;


\ ---- failures and order -------------------------------------------

: A-JOURNAL-BELOW-A-FILE-IS-UNINSPECTABLE ( ^ARENA:arena -- )
   {: ar :}
   s" A-JOURNAL-BELOW-A-FILE-IS-UNINSPECTABLE" T-LABEL
   ar SCRATCH {: d:str :}
   d s" file" ar INSIDE {: f:str :}
   f s" bytes" FS:WRITE-ALL
   f s" journal.sqlite3" ar INSIDE {: p:str :}
   p ATTENTION:E-INSPECT d ar REFUSED {: e:str cause:n :}
   cause FS:ENOTDIR T=
   e FIRST-LINE swap
   s" attention: could not inspect Omabox setup state" STR:ENDS-WITH? TTRUE
   FIRST-LINE {: rest:str :}
   HELP$ STR:ENDS-WITH? TTRUE
   rest STR:len 0 T=
   d GONE ;


\ ---- held local deletions -------------------------------------------

: NOOP-RECORDED? ( JOURNAL:noop-write -- bool )
   MATCH JOURNAL:noop-write
      recorded OF true ENDOF
      live-plan OF drop false ENDOF
   ;MATCH ;

\ A directory baseline at each path.
: FOLDERS ( ^VEC:vector<MODEL:path> JOURNAL:journal ^ARENA:arena -- )
   {: paths j ar :}
   paths VEC:COUNT 0 ?do
      j paths i VEC:AT @ MODEL-BASELINE:DIRECTORY ar JOURNAL:RECORD-NOOP
      NOOP-RECORDED? TTRUE
   loop ;

: REMOTE+ ( str MODEL:observation<MODEL:remote> ^VEC:vector<MODEL:remote-record>
     ^ARENA:arena -- )
   {: p:str o v ar :}
   p PATH {: path :}
   path ar MODEL:FOLD path o MODEL-REMOTE--RECORD:MAKE v VEC:PUSH ! ;

: DROPBOX-FOLDER ( str ^VEC:vector<MODEL:remote-record> ^ARENA:arena -- )
   {: p:str v ar :}
   p REMOTE-DIRECTORY v ar REMOTE+ ;

: DROPBOX-FILE ( str ^VEC:vector<MODEL:remote-record> ^ARENA:arena -- )
   {: p:str v ar :}
   p s" held-content" s" held-revision" REMOTE MODEL-OBSERVATION:PRESENT
   v ar REMOTE+ ;

: REMOTES ( ^ARENA:arena -- ^VEC:vector<MODEL:remote-record> )
   ARENA:ALLOCATOR 0 [type] MODEL:remote-record VEC:NEW ;

: PUBLISHED ( JOURNAL:journal ^VEC:vector<MODEL:remote-record> -- )
   {: j v :}
   j s" held-cursor" DROPBOX:>CURSOR v
   JOURNAL:UPSERT-REMOTE-RECORDS ;

: HELD-FOLDER
   ( ^VEC:vector<MODEL:path> ^VEC:vector<MODEL:remote-record>
     ^ARENA:arena -- )
   {: bs rs ar :}
   s" d-held" PATH bs VEC:PUSH !
   s" d-held" rs ar DROPBOX-FOLDER
   s" d-held/x.txt" rs ar DROPBOX-FILE ;

\ The status of a journal holding baselines bs, the local scan of the
\ unknown paths us and the remote inventory rs.
: HELD-STATUS
   ( ^VEC:vector<MODEL:path> ^VEC:vector<MODEL:path>
     ^VEC:vector<MODEL:remote-record> str ^ARENA:arena -- str )
   {: bs us rs d:str ar :}
   d s" journal.sqlite3" ar INSIDE {: p:str :}
   p JOURNAL:OPEN {: j :}
   j ar BIND
   us j ar LOCALS
   j rs PUBLISHED
   bs j ar FOLDERS
   j JOURNAL:CLOSE
   p ar ATTENTION:RENDER ;

: HELD-UNKNOWN$ ( -- str )
   s\" Omabox status:\n- d-held: deleted here, kept on Dropbox: its Dropbox folder still holds entries\n- u: local status unknown: path is inaccessible\n" ;

: ONLY-HELD-FOLDER-DELETIONS-SHOW ( ^ARENA:arena -- )
   {: ar :}
   s" ONLY-HELD-FOLDER-DELETIONS-SHOW" T-LABEL
   ar SCRATCH {: d:str :}
   ar PATHS {: bs :}  ar PATHS {: us :}  ar REMOTES {: rs :}
   bs rs ar HELD-FOLDER
   s" e-empty" PATH bs VEC:PUSH !
   s" e-empty" rs ar DROPBOX-FOLDER
   s" u/f" PATH bs VEC:PUSH !
   s" u" PATH us VEC:PUSH !
   s" u" rs ar DROPBOX-FOLDER
   s" u/f" rs ar DROPBOX-FOLDER
   s" u/f/y.txt" rs ar DROPBOX-FILE
   s" x.dropbox" PATH bs VEC:PUSH !
   s" x.dropbox" rs ar DROPBOX-FOLDER
   s" x.dropbox/z.txt" rs ar DROPBOX-FILE
   bs us rs d ar HELD-STATUS
   HELD-UNKNOWN$ T$=
   d GONE ;

\ c-diverged.txt's new conflict, its copy name taken.
: BLOCKED-CONFLICT$ ( -- str )
   s\" Omabox status:\n- c-diverged.txt: blocked sync: another file holds this path's conflict copy name; retry is scheduled\n" ;

: A-BLOCKED-NEW-CONFLICT-SHOWS ( ^ARENA:arena -- )
   {: ar :}
   s" A-BLOCKED-NEW-CONFLICT-SHOWS" T-LABEL
   ar SCRATCH {: d:str :}
   d s" journal.sqlite3" ar INSIDE {: p:str :}
   p JOURNAL:OPEN {: j :}
   j ar BIND
   j s" c-diverged.txt" PATH MODEL-BLOCKAGE:CONFLICT-COPY-OCCUPIED
   1700000000 ar JOURNAL:BLOCK-NEW-CONFLICT
   j s" x.dropbox/c.txt" PATH MODEL-BLOCKAGE:CONFLICT-COPY-OCCUPIED
   1700000000 ar JOURNAL:BLOCK-NEW-CONFLICT
   j JOURNAL:CLOSE
   p ar ATTENTION:RENDER BLOCKED-CONFLICT$ T$=
   d GONE ;

\ p's plan of one operation o, blocked for why.
: OP-BLOCKED
   ( JOURNAL:journal str MODEL:operation MODEL:blockage ^ARENA:arena -- )
   {: j p:str o why ar :}
   ar OPERATIONS {: ops :}
   o ops VEC:PUSH !
   j p ops ar PLAN JOURNAL-PLAN--RECORD:UNMAKE {: id q planned s :}
   j id why 1700000000 ar JOURNAL:BLOCK-PLAN BLOCKED? TTRUE ;

: OBJECT-BLOCKED ( JOURNAL:journal str MODEL:operation ^ARENA:arena -- )
   MODEL-BLOCKAGE:LOCAL-OBJECT-IN-WAY swap OP-BLOCKED ;

: SYSTEM-REFUSED ( JOURNAL:journal str MODEL:operation ^ARENA:arena -- )
   MODEL-BLOCKAGE:LOCAL-REJECTED swap OP-BLOCKED ;

: KEPT-FOLDER$ ( -- str )
   s\" Omabox status:\n- f.txt: blocked sync: a local object blocks the download path; retry is scheduled\n- g-kept: deleted on Dropbox, kept here: its local folder still holds entries, such as files Omabox ignores; retry is scheduled\n" ;

: ONLY-A-KEPT-FOLDER-SHOWS-AS-KEPT ( ^ARENA:arena -- )
   {: ar :}
   s" ONLY-A-KEPT-FOLDER-SHOWS-AS-KEPT" T-LABEL
   ar SCRATCH {: d:str :}
   d s" journal.sqlite3" ar INSIDE {: p:str :}
   p JOURNAL:OPEN {: j :}
   j ar BIND
   j s" g-kept" MODEL-OPERATION:DELETE-LOCAL-DIRECTORY ar OBJECT-BLOCKED
   j s" f.txt" s" held-content" s" held-revision" REMOTE
   MODEL-OPERATION:INSTALL-LOCAL ar OBJECT-BLOCKED
   j JOURNAL:CLOSE
   p ar ATTENTION:RENDER KEPT-FOLDER$ T$=
   d GONE ;

: REFUSED-CHANGES$ ( -- str )
   s\" Omabox status:\n- gone: blocked sync: the system refused to change it here; retry is scheduled\n- n.txt: blocked sync: the system refused to change it here; retry is scheduled\n" ;

: A-REFUSED-CHANGE-SHOWS-AS-REFUSED ( ^ARENA:arena -- )
   {: ar :}
   s" A-REFUSED-CHANGE-SHOWS-AS-REFUSED" T-LABEL
   ar SCRATCH {: d:str :}
   d s" journal.sqlite3" ar INSIDE {: p:str :}
   p JOURNAL:OPEN {: j :}
   j ar BIND
   j s" gone" MODEL-OPERATION:DELETE-LOCAL-DIRECTORY ar SYSTEM-REFUSED
   j s" n.txt" s" new-content" s" new-revision" REMOTE
   MODEL-OPERATION:INSTALL-LOCAL ar SYSTEM-REFUSED
   j JOURNAL:CLOSE
   p ar ATTENTION:RENDER REFUSED-CHANGES$ T$=
   d GONE ;

: CASES ( ^ARENA:arena -- )
   {: ar :}
   ar STATUS-SNAPSHOT-IS-SORTED-AND-OMITS-INTERNAL-VALUES
   ar STATUS-READS-WHILE-THE-DAEMON-WRITES
   ar STATUS-NEVER-INITIALIZES-OR-MIGRATES-A-JOURNAL
   ar STATUS-DIAGNOSTICS-REDACT-THE-ABSOLUTE-JOURNAL-PATH
   ar A-JOURNAL-BELOW-A-FILE-IS-UNINSPECTABLE
   ar ONLY-HELD-FOLDER-DELETIONS-SHOW
   ar A-BLOCKED-NEW-CONFLICT-SHOWS
   ar ONLY-A-KEPT-FOLDER-SHOWS-AS-KEPT
   ar A-REFUSED-CHANGE-SHOWS-AS-REFUSED ;

: TESTS ( -- )
   T-RESET
   ARENA:NEW {: ar :}
   [: ar CASES ;] [: ar ARENA:RELEASE ;] finally
   s" attention-test: " type T-CASES FMT:.INT s"  checks" type cr
   T-REPORT ;

TESTS

;package
