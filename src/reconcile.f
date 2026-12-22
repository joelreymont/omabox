\ reconcile.f - package RECONCILE: one sync pass (rust src/reconcile.rs):
\ list Dropbox, scan the root, plan each path, replay the pending plans
\ and run their downloads, asking Dropbox for the next ones ahead and
\ reading and installing one at a time. A journal answer the pass refuses
\ is logged once with the Rust version's text, naming the path, then
\ thrown as E-INVALID-STATE.
\ A listing's entries become inventory changes. A full listing's go to
\ the journal's staging a batch at a time. A delta's are numbered in
\ order: the last delete over a key is the largest number among the
\ deletes at it or an ancestor, a binary search per prefix, and a
\ folder's spelling comes from its key's writes numbered after that
\ delete: no change is replayed against the whole inventory.
\ STORAGE CLASS. No state of its own. CALLER-OWNED: every value a pass
\ keeps lies in the arena the caller passes; the walk of known paths,
\ each known path's decision, each download, each listing batch and each
\ stage retirement use an arena of their own, released or reset when
\ they end.

require src/lib/error.f
require src/lib/string.f
require src/lib/arena.f
require src/lib/log.f
require src/lib/adt/option.f
require src/lib/vector.f
require src/lib/sort.f
require src/lib/utf8-scalar.f
require src/lib/unicode.f
require src/lib/fmt.f
require src/lib/fs-anchored.f
require src/lib/fsm.f
require src/lib/fs.f
require src/model.f
require src/planner.f
require src/journal.f
require src/local.f
require src/dropbox.f
require src/replay.f
require src/status.f

package RECONCILE
public

-100800 constant E-FIRST
-100899 constant E-LAST
-100800 s" journaled reconciliation state is invalid"
   ERROR:CODE E-INVALID-STATE
-100801 s" two local paths have one Dropbox path identity"
   ERROR:CODE E-CASE-COLLISION
-100802 s" Dropbox's listing does not fit the configured root"
   ERROR:CODE E-LISTING

private

\ ---- failures ------------------------------------------------------

: INVALID ( MODEL:path str -- )
   {: path detail:str :}
   LOG:ERROR s" reconcile" LOG:LINE
   s" reconciliation found invalid journal state for `" LOG:TEXT+
   path MODEL:PATH>STR LOG:TEXT+ s" `: " LOG:TEXT+
   detail LOG:TEXT+ LOG:;LINE
   E-INVALID-STATE throw ;


\ ---- plan batches --------------------------------------------------

\ Works each batch read answers in a child of ar, reset after each:
\ true once a batch is empty, false once work answers false.
: EACH-BATCH
   ( JOURNAL:journal
     [ JOURNAL:journal option<JOURNAL:plan-id> ^ARENA:arena
       -- ^VEC:vector<JOURNAL:plan-record> ]
     [ ^VEC:vector<JOURNAL:plan-record> ^ARENA:arena -- bool ]
     ^ARENA:arena -- bool )
   {: j read work ar :}
   ar ARENA:NEW-IN {: b :}
   [: j read [: work execute b ARENA:RESET ;] b JOURNAL:EACH-BATCH ;]
   [: b ARENA:RELEASE ;] finally ;


\ ---- known paths ---------------------------------------------------

$2F constant SEPARATOR
$2E constant PERIOD

\ The bytes of p from from up to to.
: PART ( str n n -- str )
   {: p:str from:n to:n :}
   p str> drop from + to from - >str ;

: PENDING? ( JOURNAL:record-status -- bool )
   MATCH JOURNAL:record-status
      pending OF true ENDOF
      completed OF false ENDOF
   ;MATCH ;

\ The count of want matched so far, one more when planned is pending
\ and is want's next, or -1 once one is not.
: MATCHED
   ( n JOURNAL:planned-operation ^VEC:vector<MODEL:operation> -- n )
   {: k:n planned want :}
   planned JOURNAL-PLANNED--OPERATION:UNMAKE {: id at o s :}
   k 0 < if k exit then
   s PENDING? 0= if k exit then
   k want VEC:COUNT >= if -1 exit then
   o want k VEC:AT @ MODEL:OPERATION= if k 1+ exit then
   -1 ;

\ The pending plan's operations not yet completed are the fresh plan's.
: REMAINING-OPERATIONS-MATCH?
   ( JOURNAL:plan-record JOURNAL:operation-plan -- bool )
   {: pending fresh :}
   fresh JOURNAL-OPERATION--PLAN:UNMAKE {: want :}
   pending JOURNAL-PLAN--RECORD:UNMAKE {: id p ops s :}
   0 ops VEC:COUNT 0 ?do ops i VEC:AT @ want MATCHED loop
   want VEC:COUNT = ;

\ A path's decision as DECIDE acts on it.
STRUCTURE path-decision
   FIELD key MODEL:key
   FIELD path MODEL:path
   FIELD baseline-matches-noop bool
   FIELD decision MODEL:decision
;STRUCTURE

: DELETES-LOCAL-DIRECTORY? ( MODEL:operation -- bool )
   MATCH MODEL:operation
      create-local-directory OF false ENDOF
      create-remote-directory OF false ENDOF
      delete-local-directory OF true ENDOF
      delete-remote-directory OF false ENDOF
      create-remote OF drop false ENDOF
      install-local OF drop false ENDOF
      preserve-local OF drop false ENDOF
      replace-local OF drop drop false ENDOF
      delete-local OF drop false ENDOF
      preserve-remote OF drop false ENDOF
      replace-remote OF drop drop false ENDOF
      delete-remote OF drop false ENDOF
   ;MATCH ;

: LOCAL-DIRECTORY-DELETE? ( MODEL:decision -- bool )
   MATCH MODEL:decision
      noop OF drop false ENDOF
      operate OF DELETES-LOCAL-DIRECTORY? ENDOF
      blocked OF drop false ENDOF
      conflicted OF drop false ENDOF
      collided OF drop false ENDOF
   ;MATCH ;

\ A path's leading root or ".", which Path::iter yields first.
: LEAD ( str -- n )
   str> {: p:^ u:n :}
   u 0= if 0 exit then
   p c@ SEPARATOR = if 1 exit then
   p c@ PERIOD <> if 0 exit then
   u 1 = if 1 exit then
   p 1+ c@ SEPARATOR = if 1 exit then
   0 ;

\ A name Path::iter yields: neither empty nor ".".
: NAME? ( str -- bool )
   str> {: p:^ u:n :}
   u 1 = if p c@ PERIOD <> exit then
   u 0 > ;

\ Runs q on the name from at, when NAME? accepts it; the index after
\ it, or -1 past the last.
: NEXT-NAME ( n str n [ n str -- n ] -- n n )
   {: acc:n p:str at:n q :}
   p SEPARATOR at STR:SPLIT-NEXT 0= if 2drop acc -1 exit then
   {: s:str next:n :}
   s NAME? if acc s q execute next exit then
   acc next ;

\ Runs q on each of Path::iter's components of the bytes, a slice of
\ them, threading n.
: EACH-COMPONENT ( n str [ n str -- n ] -- n )
   {: p:str q :}
   p LEAD {: lead:n :}
   lead 0 > if p 0 lead PART q execute then
   lead begin p swap q NEXT-NAME dup 0< until drop ;

: COMPONENTS ( str ^ARENA:arena -- ^VEC:vector<str> )
   {: s:str ar :}
   ar ARENA:ALLOCATOR 0 [type] str VEC:NEW {: v :}
   0 s [: v VEC:PUSH ! ;] EACH-COMPONENT drop
   v ;

: RECORD-PATH ( MODEL:local-record -- MODEL:path )
   MODEL-LOCAL--RECORD:UNMAKE {: p o :} p ;

: REMOTE-KEY ( MODEL:remote-record -- MODEL:key )
   MODEL-REMOTE--RECORD:UNMAKE {: k p o :} k ;

: REMOTE-OBSERVATION
   ( MODEL:remote-record -- MODEL:observation<MODEL:remote> )
   MODEL-REMOTE--RECORD:UNMAKE {: k p o :} o ;

: KEY-BYTES ( MODEL:key -- str ) MODEL:KEY>STR ;

\ The indices 0 to n-1 in the order less gives.
: ORDER ( n [ n n -- bool ] ^ARENA:arena -- ^VEC:vector<n> )
   {: k:n less ar :}
   ar ARENA:ALLOCATOR k [type] n VEC:NEW {: v :}
   k 0 ?do i v i VEC:AT ! loop
   k 1 > if v 0 VEC:AT k less SORT:SORT! then
   v ;

\ Rust's sort_by is stable: equal items keep their order.
: STABLE< ( n n n -- bool )
   {: x:n y:n c:n :}
   c 0<> if c 0 < exit then
   x y < ;

\ The indices 0 to n-1 in the order cmp gives.
: STABLE-ORDER ( n [ n n -- n ] ^ARENA:arena -- ^VEC:vector<n> )
   {: k:n cmp ar :}
   k [: 2dup cmp execute STABLE< ;] ar ORDER ;

: UNSUPPORTED-REASON? ( MODEL:unknown-reason -- bool )
   MATCH MODEL:unknown-reason
      incomplete OF false ENDOF
      inaccessible OF false ENDOF
      unavailable OF false ENDOF
      stale OF false ENDOF
      cursor-reset OF false ENDOF
      unsupported OF true ENDOF
   ;MATCH ;

: UNSUPPORTED? ( MODEL:local-record -- bool )
   MODEL-LOCAL--RECORD:UNMAKE {: p o :}
   o MATCH MODEL:observation
      present OF drop false ENDOF
      directory OF false ENDOF
      absent OF false ENDOF
      unknown OF UNSUPPORTED-REASON? ENDOF
   ;MATCH ;

\ Whether every record is unsupported.
: UNSUPPORTED-ONLY? ( ^VEC:vector<MODEL:local-record> -- bool )
   {: v :}
   true v VEC:COUNT 0 ?do v i VEC:AT @ UNSUPPORTED? and loop ;

: SPELLING ( MODEL:local-record -- str )
   RECORD-PATH MODEL:PATH>STR ;

\ Logs Rust's LocalCaseCollision text for the two spellings, then
\ throws E-CASE-COLLISION.
: COLLISION ( MODEL:local-record MODEL:local-record -- )
   {: a b :}
   LOG:ERROR s" reconcile" LOG:LINE
   s" local paths `" LOG:TEXT+ a SPELLING LOG:TEXT+
   s" ` and `" LOG:TEXT+ b SPELLING LOG:TEXT+
   s" ` have the same Dropbox path identity" LOG:TEXT+ LOG:;LINE
   E-CASE-COLLISION throw ;

\ Rust's observed_unknown, one word for each side's observation.
: LOCAL-OBSERVED-UNKNOWN
   ( MODEL:observation<MODEL:local> -- option<MODEL:unknown-reason> )
   MATCH MODEL:observation
      present OF drop OPTION:NONE ENDOF
      directory OF OPTION:NONE ENDOF
      absent OF OPTION:NONE ENDOF
      unknown OF OPTION:SOME ENDOF
   ;MATCH ;

: REMOTE-OBSERVED-UNKNOWN
   ( MODEL:observation<MODEL:remote> -- option<MODEL:unknown-reason> )
   MATCH MODEL:observation
      present OF drop OPTION:NONE ENDOF
      directory OF OPTION:NONE ENDOF
      absent OF OPTION:NONE ENDOF
      unknown OF OPTION:SOME ENDOF
   ;MATCH ;

\ Rust's unobserved, one word for each side: a path one side holds no
\ record for proves absence only when no ancestor was observed
\ unknown; beneath one it inherits the reason.
: UNOBSERVED-LOCAL
   ( option<MODEL:unknown-reason> -- MODEL:observation<MODEL:local> )
   MATCH option
      none OF MODEL-OBSERVATION:ABSENT ENDOF
      some OF MODEL-OBSERVATION:UNKNOWN ENDOF
   ;MATCH ;

: UNOBSERVED-REMOTE
   ( option<MODEL:unknown-reason> -- MODEL:observation<MODEL:remote> )
   MATCH option
      none OF MODEL-OBSERVATION:ABSENT ENDOF
      some OF MODEL-OBSERVATION:UNKNOWN ENDOF
   ;MATCH ;

\ The index of the last separator in the bytes.
: LAST-SEPARATOR ( str -- option<n> )
   str> {: p:^ u:n :}
   u begin dup 0 > while
      1- dup p + c@ SEPARATOR = if OPTION:SOME exit then
   repeat
   drop OPTION:NONE ;

\ Rust's parent_bytes: the bytes before the last separator.
: PARENT-BYTES ( str -- option<str> )
   {: p:str :}
   p LAST-SEPARATOR MATCH option
      none OF OPTION:NONE ENDOF
      some OF {: k:n :} p 0 k PART OPTION:SOME ENDOF
   ;MATCH ;

\ The index of the record of n, sorted by key, that key reads as
\ these bytes, or n when none does.
: FIND-BYTES ( str n [ n -- MODEL:key ] -- n )
   {: p:str count:n key :}
   0 count [: key execute KEY-BYTES p STR:< ;]
   SORT:PARTITION-POINT {: at:n :}
   at count >= if count exit then
   at key execute KEY-BYTES p STR:= if at exit then
   count ;

\ For ANCESTOR-UNKNOWN: the reason at the ancestor or the next one up.
: CLIMB
   ( option<str> [ str -- option<MODEL:unknown-reason> ]
     -- option<MODEL:unknown-reason> )
   {: ancestor reason :}
   ancestor MATCH option
      none OF OPTION:NONE ENDOF
      some OF {: s:str :}
         s reason execute
         MATCH option
            none OF s PARENT-BYTES reason RECURSE ENDOF
            some OF OPTION:SOME ENDOF
         ;MATCH
      ENDOF
   ;MATCH ;

\ The reason of the nearest ancestor recorded unknown. The climb goes to
\ the root: a record below an unknown directory confirms no absence.
: ANCESTOR-UNKNOWN
   ( MODEL:key [ str -- option<MODEL:unknown-reason> ]
     -- option<MODEL:unknown-reason> )
   {: k reason :}
   k MODEL:KEY>STR PARENT-BYTES reason CLIMB ;

: UNEXCLUDED ( MODEL:local-record -- option<MODEL:local-record> )
   {: r :}
   r RECORD-PATH MODEL:EXCLUDED? if OPTION:NONE exit then
   r OPTION:SOME ;

\ The local record at these key bytes; one at an excluded path, outside
\ synchronization, counts as none.
: LOCAL-BYTES-AT
   ( JOURNAL:journal str ^ARENA:arena -- option<MODEL:local-record> )
   {: j p:str ar :}
   j p MODEL:>KEY ar JOURNAL:LOCAL-AT MATCH option
      none OF OPTION:NONE ENDOF
      some OF UNEXCLUDED ENDOF
   ;MATCH ;

: LOCAL-REASON
   ( option<MODEL:local-record> -- option<MODEL:unknown-reason> )
   MATCH option
      none OF OPTION:NONE ENDOF
      some OF
         MODEL-LOCAL--RECORD:UNMAKE {: p o :} o LOCAL-OBSERVED-UNKNOWN
      ENDOF
   ;MATCH ;

: REMOTE-REASON
   ( option<MODEL:remote-record> -- option<MODEL:unknown-reason> )
   MATCH option
      none OF OPTION:NONE ENDOF
      some OF REMOTE-OBSERVATION REMOTE-OBSERVED-UNKNOWN ENDOF
   ;MATCH ;

: LOCAL-REASON-AT
   ( str JOURNAL:journal ^ARENA:arena
     -- option<MODEL:unknown-reason> )
   {: p:str j ar :}
   j p ar LOCAL-BYTES-AT LOCAL-REASON ;

: REMOTE-REASON-AT
   ( str JOURNAL:journal ^ARENA:arena
     -- option<MODEL:unknown-reason> )
   {: p:str j ar :}
   j p MODEL:>KEY ar JOURNAL:REMOTE-AT REMOTE-REASON ;

: LOCAL-UNOBSERVED
   ( JOURNAL:journal MODEL:key ^ARENA:arena
     -- MODEL:observation<MODEL:local> )
   {: j k ar :}
   k [: j ar LOCAL-REASON-AT ;] ANCESTOR-UNKNOWN UNOBSERVED-LOCAL ;

: REMOTE-UNOBSERVED
   ( JOURNAL:journal MODEL:key ^ARENA:arena
     -- MODEL:observation<MODEL:remote> )
   {: j k ar :}
   k [: j ar REMOTE-REASON-AT ;] ANCESTOR-UNKNOWN UNOBSERVED-REMOTE ;

\ Rust's Path::file_name: the last component, unless a root, "." or
\ "..".
: FILE-NAME ( MODEL:path ^ARENA:arena -- option<str> )
   {: path ar :}
   path MODEL:PATH>STR ar COMPONENTS {: parts :}
   parts VEC:COUNT 0= if OPTION:NONE exit then
   parts parts VEC:COUNT 1- VEC:AT @ {: last:str :}
   last s" /" STR:= last s" ." STR:= or last s" .." STR:= or
   if OPTION:NONE exit then
   last OPTION:SOME ;

\ The component at idx: an ancestor's spelling from the local record at
\ the key's bytes up to it, else the candidate's.
: SPELLED
   ( JOURNAL:journal MODEL:key ^VEC:vector<str> ^VEC:vector<str> n
     ^ARENA:arena -- str )
   {: j k canon shown at:n ar :}
   shown at VEC:AT @ {: own:str :}
   at 1+ canon VEC:COUNT = if own exit then
   k KEY-BYTES {: ks:str :}
   ks str> drop {: base:^ :}
   canon at VEC:AT @ str> + base - {: end:n :}
   j ks 0 end PART ar LOCAL-BYTES-AT MATCH option
      none OF own ENDOF
      some OF
         RECORD-PATH ar FILE-NAME MATCH option
            none OF own ENDOF
            some OF ENDOF
         ;MATCH
      ENDOF
   ;MATCH ;

\ PathBuf::push puts a separator after a part but a root.
: SEPARATED? ( str -- bool ) s" /" STR:= 0= ;

: JOINED-SIZE ( ^VEC:vector<str> -- n )
   {: parts :}
   0 parts VEC:COUNT 0 ?do
      parts i VEC:AT @ str> nip +
      i 0 > if parts i 1- VEC:AT @ SEPARATED? if 1+ then then
   loop ;

: APPEND-PART ( n ^VEC:vector<str> n ^u8 -- n )
   {: len:n parts at:n dst:^ :}
   len at 0 > if
      parts at 1- VEC:AT @ SEPARATED? if
         SEPARATOR dst len + c! 1+
      then
   then
   {: from:n :}
   parts at VEC:AT @ str> {: p:^ u:n :}
   p dst from + u BYTE-COPY
   from u + ;

\ PathBuf::push of every part in turn.
: JOINED ( ^VEC:vector<str> ^ARENA:arena -- str )
   {: parts ar :}
   parts JOINED-SIZE {: size:n :}
   size 0= if s" " exit then
   ar size ARENA:ALLOC drop {: dst:^ :}
   0 parts VEC:COUNT 0 ?do parts i dst APPEND-PART loop drop
   dst size >str ;

\ Spells a path the scan did not observe with the local spelling of
\ each ancestor it did, so an effect there joins the directories the
\ filesystem holds instead of building a sibling tree in other case;
\ the last component keeps the candidate's spelling.
: SPELL-WITH-LOCAL-ANCESTORS
   ( JOURNAL:journal MODEL:key MODEL:path ^ARENA:arena -- MODEL:path )
   {: j k candidate ar :}
   k MODEL:KEY>STR ar COMPONENTS {: canon :}
   candidate MODEL:PATH>STR ar COMPONENTS {: shown :}
   canon VEC:COUNT shown VEC:COUNT <> if candidate exit then
   ar ARENA:ALLOCATOR 0 [type] str VEC:NEW {: parts :}
   canon VEC:COUNT 0 ?do
      j k canon shown i ar SPELLED parts VEC:PUSH !
   loop
   parts ar JOINED MODEL:>PATH ;


\ ---- case collisions ------------------------------------------------

\ Rust's CaseCollisionResolution; root-changed is its LocalRootChanged:
\ the configured path no longer names the journal's active root.
ENUM case-collision-resolution
   VARIANT none ;VARIANT
   VARIANT renamed FIELD path MODEL:path ;VARIANT
   VARIANT changed FIELD path MODEL:path ;VARIANT
   VARIANT root-changed ;VARIANT
;ENUM

\ A local spelling, its Dropbox identity and whether a rename may move
\ it.
STRUCTURE spelling
   FIELD key MODEL:key
   FIELD path MODEL:path
   FIELD renamable bool
;STRUCTURE

STRUCTURE case-variant-move
   FIELD source MODEL:path
   FIELD destination MODEL:path
;STRUCTURE

: NO-PATH ( -- option<MODEL:path> ) OPTION:NONE ;
: NO-NAME ( -- option<str> ) OPTION:NONE ;

: PATH$ ( MODEL:path -- str ) MODEL:PATH>STR ;

: PATH= ( MODEL:path MODEL:path -- bool )
   {: a:MODEL:path b:MODEL:path :}
   a PATH$ b PATH$ STR:= ;

: SPELLING-KEY ( spelling -- MODEL:key )
   SPELLING-UNMAKE {: k p r :} k ;

: SPELLING-PATH ( spelling -- MODEL:path )
   SPELLING-UNMAKE {: k p r :} p ;

: RENAMABLE ( spelling -- bool )
   SPELLING-UNMAKE {: k p r :} r ;

: SPELLING-AT ( ^VEC:vector<spelling> n -- spelling ) VEC:AT @ ;

\ The rename moves only a regular file or a directory, never what the
\ scan published as unsupported.
: RENAMABLE? ( MODEL:observation<MODEL:local> -- bool )
   MATCH MODEL:observation
      present OF drop true ENDOF
      directory OF true ENDOF
      absent OF true ENDOF
      unknown OF UNSUPPORTED-REASON? 0= ENDOF
   ;MATCH ;

: PUSH-SPELLING
   ( ^VEC:vector<spelling> MODEL:local-record ^ARENA:arena -- )
   {: out r ar :}
   r MODEL-LOCAL--RECORD:UNMAKE {: p o :}
   p MODEL:EXCLUDED? if exit then
   p ar MODEL:FOLD p o RENAMABLE? SPELLING-MAKE out VEC:PUSH ! ;

\ The records' spellings, in their order, excluded paths left out.
: SPELLINGS
   ( ^VEC:vector<MODEL:local-record> ^ARENA:arena
     -- ^VEC:vector<spelling> )
   {: v ar :}
   ar ARENA:ALLOCATOR 0 [type] spelling VEC:NEW {: out :}
   v VEC:COUNT 0 ?do out v i VEC:AT @ ar PUSH-SPELLING loop
   out ;

\ Spelling a against b by key bytes, then path bytes.
: SPELLING-CMP ( n n ^VEC:vector<spelling> -- n )
   {: a b v :}
   v a SPELLING-AT {: x:spelling :}
   v b SPELLING-AT {: y:spelling :}
   x SPELLING-KEY y SPELLING-KEY MODEL:KEY-CMP {: c :}
   c 0<> if c exit then
   x SPELLING-PATH y SPELLING-PATH PATH= if 0 exit then
   x SPELLING-PATH PATH$ y SPELLING-PATH PATH$ STR:<
   if -1 else 1 then ;

: SAME-AS-LAST? ( ^VEC:vector<spelling> spelling -- bool )
   {: out s :}
   out VEC:COUNT 0= if false exit then
   out out VEC:COUNT 1- SPELLING-AT SPELLING-PATH
   s SPELLING-PATH PATH= ;

\ A repeated path keeps its last record's spelling, as a map would.
: ADD-DISTINCT ( ^VEC:vector<spelling> spelling -- )
   {: out s :}
   out s SAME-AS-LAST? if s out out VEC:COUNT 1- VEC:AT ! exit then
   s out VEC:PUSH ! ;

\ The distinct spellings, in key order, each key's in path order.
: ORDERED
   ( ^VEC:vector<spelling> ^ARENA:arena -- ^VEC:vector<spelling> )
   {: v ar :}
   v VEC:COUNT [: v SPELLING-CMP ;] ar STABLE-ORDER {: idx :}
   ar ARENA:ALLOCATOR 0 [type] spelling VEC:NEW {: out :}
   idx VEC:COUNT 0 ?do out v idx i VEC:AT @ SPELLING-AT ADD-DISTINCT loop
   out ;

\ The index past the run of spellings from `from` that share its key.
: SPELLING-RUN-END ( ^VEC:vector<spelling> n -- n )
   {: v from :}
   v from SPELLING-AT SPELLING-KEY {: k :}
   from 1+
   begin
      dup v VEC:COUNT < if
         v over SPELLING-AT SPELLING-KEY k MODEL:KEY=
      else false then
   while 1+ repeat ;

: ANY-RENAMABLE? ( ^VEC:vector<spelling> n n -- bool )
   {: v from to :}
   to from ?do
      v i SPELLING-AT RENAMABLE if true unloop exit then
   loop
   false ;

\ The run from `from`, and whether two spellings collide in it.
: SPELLING-RUN-AT ( ^VEC:vector<spelling> n -- n n bool )
   {: v from :}
   v from SPELLING-RUN-END {: to :}
   from to
   to from - 1 > if v from to ANY-RENAMABLE? exit then
   false ;

\ The first colliding run with a renamable spelling; an empty run when
\ none.
: FIRST-COLLISION ( ^VEC:vector<spelling> -- n n )
   {: v :}
   0 begin dup v VEC:COUNT < while
      v swap SPELLING-RUN-AT if exit then nip
   repeat
   dup ;

: KEPT? ( MODEL:path option<MODEL:path> -- bool )
   MATCH option
      none OF drop false ENDOF
      some OF PATH= ENDOF
   ;MATCH ;

: OTHER? ( spelling option<MODEL:path> -- bool )
   {: s kept :}
   s RENAMABLE 0= if false exit then
   s SPELLING-PATH kept KEPT? 0= ;

\ The run's greatest renamable spelling other than kept.
: PREFERRED
   ( ^VEC:vector<spelling> n n option<MODEL:path>
     -- option<MODEL:path> )
   {: v from to kept :}
   to from - 0 ?do
      v to 1- i - SPELLING-AT kept OTHER? if
         v to 1- i - SPELLING-AT SPELLING-PATH OPTION:SOME
         unloop exit
      then
   loop
   NO-PATH ;

\ Rust's case_variant_source: the greatest renamable spelling of the
\ first collision in key order other than the one recorded keeps a
\ baseline under, so the history stays with its file; the recorded one
\ itself when it is the only candidate. A collision of unsupported
\ spellings only is left as it is.
: CASE-VARIANT-SOURCE
   ( ^VEC:vector<MODEL:local-record> [ MODEL:key -- option<MODEL:path> ]
     ^ARENA:arena -- option<MODEL:path> )
   {: records recorded ar :}
   records ar SPELLINGS ar ORDERED {: v :}
   v FIRST-COLLISION {: from:n to:n :}
   from to = if NO-PATH exit then
   v from SPELLING-AT SPELLING-KEY recorded execute {: kept :}
   v from to kept PREFERRED MATCH option
      none OF v from to NO-PATH PREFERRED ENDOF
      some OF OPTION:SOME ENDOF
   ;MATCH ;

\ For EACH-LOCAL-COLLISION: true, the records copied into found, when
\ their spellings collide with a renamable one.
: COLLISION-FOUND?
   ( ^VEC:vector<MODEL:local-record> ^VEC:vector<MODEL:local-record>
     ^ARENA:arena -- bool )
   {: records found ar :}
   records ar SPELLINGS ar ORDERED FIRST-COLLISION = if false exit then
   records VEC:COUNT 0 ?do records i VEC:AT @ found VEC:PUSH ! loop
   true ;

\ The records of the first key, in the journal's order, whose spellings
\ collide with a renamable one; empty when no key's do.
: COLLIDING
   ( JOURNAL:journal ^ARENA:arena -- ^VEC:vector<MODEL:local-record> )
   {: j ar :}
   ar ARENA:ALLOCATOR 0 [type] MODEL:local-record VEC:NEW {: found :}
   j ar [: found ar COLLISION-FOUND? ;] JOURNAL:EACH-LOCAL-COLLISION
   found ;

\ Rust's truncate_component: the name cut to limit bytes, at a character
\ boundary when the name is UTF-8.
: TRUNCATE-COMPONENT ( str n -- str )
   {: p:str limit:n :}
   p str> nip limit <= if p exit then
   p UTF8:VALID? if p 0 p limit UTF8:FIT PART exit then
   p 0 limit PART ;

: JOIN-BYTES ( str str ^ARENA:arena -- str )
   {: as:str bs:str ar :}
   as str> {: a:^ au:n :}
   bs str> {: b:^ bu:n :}
   ar au bu + ARENA:ALLOC drop {: dst:^ :}
   a dst au BYTE-COPY
   b dst au + bu BYTE-COPY
   dst au bu + >str ;

: SUFFIX ( n ^ARENA:arena -- str )
   {: attempt:n ar :}
   attempt 0= if s"  (case variant)" exit then
   s"  (case variant " attempt 1+ FMT:INT$ ar JOIN-BYTES
   s" )" ar JOIN-BYTES ;

\ Rust's case_variant_name; none when the suffix alone passes name-max.
: CASE-VARIANT-NAME ( str n n ^ARENA:arena -- option<str> )
   {: name:str attempt:n max:n ar :}
   attempt ar SUFFIX {: s:str :}
   s str> nip {: su:n :}
   max su < if NO-NAME exit then
   name max su - TRUNCATE-COMPONENT s ar JOIN-BYTES OPTION:SOME ;

\ The bytes before and after the "/" at k.
: SPLIT-AT ( str n -- str str )
   {: p:str k:n :}
   p 0 k PART p k 1+ p str> nip PART ;

\ The path's parent, empty at the top, and its last name.
: SPLIT-NAME ( str -- str str )
   {: p:str :}
   p LAST-SEPARATOR MATCH option
      none OF p 0 0 PART p ENDOF
      some OF p swap SPLIT-AT ENDOF
   ;MATCH ;

: FINAL? ( str -- bool )
   {: p:str :}
   p str> nip 0= if false exit then
   p s" ." STR:= if false exit then
   p s" .." STR:= 0= ;

: UNDER ( str str ^ARENA:arena -- MODEL:path )
   {: dir:str name:str ar :}
   dir str> nip 0= if name MODEL:>PATH exit then
   dir s" /" ar JOIN-BYTES name ar JOIN-BYTES MODEL:>PATH ;

: HELD? ( option<MODEL:local-record> -- bool )
   MATCH option
      none OF false ENDOF
      some OF drop true ENDOF
   ;MATCH ;

\ The attempt's destination, unless no name fits or a local row holds
\ its identity.
: DESTINATION
   ( JOURNAL:journal str str n n ^ARENA:arena
     -- option<MODEL:path> bool )
   {: j dir:str name:str attempt:n max:n ar :}
   name attempt max ar CASE-VARIANT-NAME MATCH option
      none OF NO-PATH true ENDOF
      some OF dir swap ar UNDER {: d :}
         j d ar MODEL:FOLD ar JOURNAL:LOCAL-AT HELD? if
            NO-PATH false exit
         then
         d OPTION:SOME true
      ENDOF
   ;MATCH ;

: NO-UNIQUE ( MODEL:path -- )
   s" could not select a unique local case-variant path" INVALID ;

\ Rust's case_variant_move: the source's first case-variant name whose
\ identity no local row holds, trying one more name than there are rows.
: CASE-VARIANT-MOVE
   ( JOURNAL:journal MODEL:path n ^ARENA:arena -- case-variant-move )
   {: j source max:n ar :}
   source PATH$ SPLIT-NAME {: dir:str name:str :}
   name FINAL? 0= if
      source s" local case collision has no final path component"
      INVALID
   then
   j JOURNAL:LOCAL-COUNT 1+ 0 ?do
      j dir name i max ar DESTINATION if
         MATCH option
            none OF source NO-UNIQUE ENDOF
            some OF source swap CASE-VARIANT-MOVE-MAKE unloop exit ENDOF
         ;MATCH
      else drop then
   loop
   source NO-UNIQUE ;

\ Rust's supersede_pending_plan: retires a stale live plan; one that
\ already completed needs nothing.
: SUPERSEDE-PENDING-PLAN
   ( JOURNAL:journal JOURNAL:plan-record ^ARENA:arena -- )
   {: j plan ar :}
   plan JOURNAL-PLAN--RECORD:UNMAKE {: id p o s :}
   j id ar JOURNAL:SUPERSEDE-PLAN
   MATCH JOURNAL:plan-supersede
      superseded OF ENDOF
      already-completed OF ENDOF
      not-found OF p s" stale pending plan disappeared" INVALID ENDOF
   ;MATCH ;

: SUPERSEDE-IF-UNDER
   ( JOURNAL:journal JOURNAL:plan-record MODEL:key ^ARENA:arena -- )
   {: j plan k ar :}
   plan JOURNAL-PLAN--RECORD:UNMAKE {: id p o s :}
   p ar MODEL:FOLD {: pk :}
   pk k MODEL:KEY= pk k MODEL:BENEATH? or 0= if exit then
   j plan ar SUPERSEDE-PENDING-PLAN ;

: SUPERSEDE-ALL-UNDER
   ( JOURNAL:journal ^VEC:vector<JOURNAL:plan-record> MODEL:key
     ^ARENA:arena -- )
   {: j plans k ar :}
   plans VEC:COUNT 0 ?do j plans i VEC:AT @ k ar SUPERSEDE-IF-UNDER loop ;

\ A batch's plans at key k or beneath it retired.
: SUPERSEDE-BATCH
   ( ^VEC:vector<JOURNAL:plan-record> ^ARENA:arena JOURNAL:journal
     MODEL:key -- bool )
   {: plans ar j k :}
   j plans k ar SUPERSEDE-ALL-UNDER true ;

\ Retires every live plan, pending or blocked, at the source's identity
\ or beneath it, a batch at a time.
: SUPERSEDE-BENEATH ( JOURNAL:journal MODEL:path ^ARENA:arena -- )
   {: j source ar :}
   source ar MODEL:FOLD {: k :}
   j [: JOURNAL:PENDING-BATCH ;] [: j k SUPERSEDE-BATCH ;] ar
   EACH-BATCH drop
   j [: JOURNAL:BLOCKED-BATCH ;] [: j k SUPERSEDE-BATCH ;] ar
   EACH-BATCH drop ;

: RENAMED ( MODEL:path -- case-collision-resolution )
   construct case-collision-resolution renamed ;

: CHANGED ( MODEL:path -- case-collision-resolution )
   construct case-collision-resolution changed ;

\ Whether an entry is at the path below root.
: ENTRY-AT? ( MODEL:path fd -- bool )
   {: p:MODEL:path root:fd :}
   root p PATH$ LOCAL:ENTRY-EXISTS-AT ;

: MOVE-VARIANT
   ( fd JOURNAL:journal case-variant-move ^ARENA:arena
     -- case-collision-resolution )
   {: root:fd j mv ar :}
   mv CASE-VARIANT-MOVE-UNMAKE {: src dst :}
   j src ar SUPERSEDE-BENEATH
   j src [: root ENTRY-AT? ;] ar

   JOURNAL:INVALIDATE-CASE-COLLISION-BASELINES
   root src PATH$ dst PATH$ LOCAL:RENAME-CASE-VARIANT
   MATCH LOCAL:rename-outcome
      renamed OF src RENAMED ENDOF
      retry OF src CHANGED ENDOF
   ;MATCH ;

: RESOLVE-BELOW
   ( fd MODEL:path JOURNAL:journal ^ARENA:arena
     -- case-collision-resolution )
   {: root:fd source j ar :}
   root source PATH$ LOCAL:PARENT-NAME-MAX MATCH option
      none OF source CHANGED ENDOF
      some OF {: max:n :}
         root j j source max ar CASE-VARIANT-MOVE ar MOVE-VARIANT
      ENDOF
   ;MATCH ;

: RESOLVE-AT
   ( MODEL:path JOURNAL:journal str ^ARENA:arena
     -- case-collision-resolution )
   {: source j p:str ar :}
   j p LOCAL:OPEN-ACTIVE-ROOT MATCH option
      none OF construct case-collision-resolution root-changed ENDOF
      some OF {: root:fd :}
         [: root source j ar RESOLVE-BELOW ;]
         [: root FS:CLOSE-DIR ;] finally
      ENDOF
   ;MATCH ;

: RECORDED-SPELLING
   ( MODEL:key JOURNAL:journal ^ARENA:arena -- option<MODEL:path> )
   {: k j ar :}
   j k ar JOURNAL:BASELINE-SPELLING ;

\ Rust's resolve_case_collision: renames a spelling of the journal's first
\ local collision under p apart, retiring its plans and stale baselines.
: RESOLVE-CASE-COLLISION
   ( JOURNAL:journal str ^ARENA:arena -- case-collision-resolution )
   {: j p:str ar :}
   j ar COLLIDING [: j ar RECORDED-SPELLING ;] ar
   CASE-VARIANT-SOURCE MATCH option
      none OF construct case-collision-resolution none ENDOF
      some OF j p ar RESOLVE-AT ENDOF
   ;MATCH ;

\ ---- file-copy names ----------------------------------------------

\ Rust's FileCopyOrigin with what its callers pass beside it: a Dropbox
\ copy reuses a name holding its content and skips the excluded paths.
ENUM file-copy-origin
   VARIANT local ;VARIANT
   VARIANT dropbox FIELD excluded ^VEC:vector<MODEL:path> ;VARIANT
;ENUM

\ The k kept bytes, c appended while k is below 12 and c alphanumeric.
: KEEP-ALNUM ( n ^u8 u8 -- n )
   {: k:n dst:^ c:u8 :}
   k 12 < c STR:ALNUM? and 0= if k exit then
   c dst k + c!
   k 1+ ;

\ The hash's first 12 ASCII letters and digits, else "content".
: COPY-IDENTITY ( DROPBOX:hash ^ARENA:arena -- str )
   {: h ar :}
   h DROPBOX:HASH>STR str> {: p:^ u:n :}
   ar 12 ARENA:ALLOC drop {: dst:^ :}
   0 u 0 ?do dst p i + c@ KEEP-ALNUM loop {: k:n :}
   k 0= if s" content" exit then
   dst k >str ;

: ORIGIN$ ( file-copy-origin -- str )
   MATCH file-copy-origin
      local OF s" local file" ENDOF
      dropbox OF drop s" Dropbox file" ENDOF
   ;MATCH ;

: COPY-SUFFIX
   ( file-copy-origin DROPBOX:hash n ^ARENA:arena -- str )
   {: o h attempt:n ar :}
   s"  (" o ORIGIN$ ar JOIN-BYTES s"  " ar JOIN-BYTES
   h ar COPY-IDENTITY ar JOIN-BYTES
   attempt 0<> if
      s"  " ar JOIN-BYTES attempt 1+ FMT:INT$ ar JOIN-BYTES
   then
   s" )" ar JOIN-BYTES ;

\ Rust's file_copy_name; none when the suffix alone passes name-max.
: FILE-COPY-NAME
   ( str DROPBOX:hash file-copy-origin n n ^ARENA:arena -- option<str> )
   {: name:str h o attempt:n max:n ar :}
   o h attempt ar COPY-SUFFIX {: s:str :}
   s str> nip {: su:n :}
   max su < if NO-NAME exit then
   name max su - TRUNCATE-COMPONENT s ar JOIN-BYTES OPTION:SOME ;

: LISTED? ( ^VEC:vector<MODEL:path> MODEL:path -- bool )
   {: v p :}
   v VEC:COUNT 0 ?do
      v i VEC:AT @ p PATH= if true unloop exit then
   loop
   false ;

: EXCLUDED-COPY? ( file-copy-origin MODEL:path -- bool )
   {: o p :}
   o MATCH file-copy-origin
      local OF false ENDOF
      dropbox OF p LISTED? ENDOF
   ;MATCH ;

: REUSES? ( file-copy-origin -- bool )
   MATCH file-copy-origin
      local OF false ENDOF
      dropbox OF drop true ENDOF
   ;MATCH ;

: LOCAL-HOLDS? ( MODEL:observation<MODEL:local> DROPBOX:hash -- bool )
   {: o h :}
   o MATCH MODEL:observation
      present OF MODEL-LOCAL:UNMAKE h DROPBOX:HASH= ENDOF
      directory OF false ENDOF
      absent OF false ENDOF
      unknown OF drop false ENDOF
   ;MATCH ;

: REMOTE-HOLDS? ( MODEL:observation<MODEL:remote> DROPBOX:hash -- bool )
   {: o h :}
   o MATCH MODEL:observation
      present OF MODEL-REMOTE:UNMAKE drop h DROPBOX:HASH= ENDOF
      directory OF false ENDOF
      absent OF false ENDOF
      unknown OF drop false ENDOF
   ;MATCH ;

: LOCAL-MATCHES? ( option<MODEL:local-record> DROPBOX:hash -- bool )
   {: found h :}
   found MATCH option
      none OF true ENDOF
      some OF MODEL-LOCAL--RECORD:UNMAKE nip h LOCAL-HOLDS? ENDOF
   ;MATCH ;

: REMOTE-MATCHES? ( option<MODEL:remote-record> DROPBOX:hash -- bool )
   {: found h :}
   found MATCH option
      none OF true ENDOF
      some OF REMOTE-OBSERVATION h REMOTE-HOLDS? ENDOF
   ;MATCH ;

: NO-REMOTE? ( option<MODEL:remote-record> -- bool )
   MATCH option
      none OF true ENDOF
      some OF drop false ENDOF
   ;MATCH ;

\ Whether neither side holds a record at the key.
: FREE?
   ( option<MODEL:local-record> option<MODEL:remote-record> -- bool )
   {: l r :}
   l MATCH option
      none OF r NO-REMOTE? ENDOF
      some OF drop false ENDOF
   ;MATCH ;

\ Whether the copy may take candidate c: no record holds its identity,
\ or a Dropbox copy finds this content in each record that does.
: USABLE?
   ( JOURNAL:journal MODEL:path DROPBOX:hash file-copy-origin
     ^ARENA:arena -- bool )
   {: j c h o ar :}
   o c EXCLUDED-COPY? if false exit then
   c ar MODEL:FOLD {: k :}
   j k ar JOURNAL:LOCAL-AT {: l :}
   j k ar JOURNAL:REMOTE-AT {: r :}
   l r FREE? if true exit then
   o REUSES? 0= if false exit then
   l h LOCAL-MATCHES? r h REMOTE-MATCHES? and ;

: COPY-NAME ( MODEL:path ^ARENA:arena -- str )
   {: source ar :}
   source ar FILE-NAME MATCH option
      none OF
         source s" directory collision has no final path component"
         INVALID
      ENDOF
      some OF ENDOF
   ;MATCH ;

\ Rust's file_copy_path: the source's first file-copy name under its
\ parent the copy may take; the names grow until one no longer fits.
: FILE-COPY-PATH
   ( JOURNAL:journal MODEL:path DROPBOX:hash file-copy-origin n
     ^ARENA:arena -- MODEL:path )
   {: j source h o max:n ar :}
   source ar COPY-NAME {: name:str :}
   source PATH$ SPLIT-NAME {: dir:str x:str :}
   0 begin
      dup >r name h o r> max ar FILE-COPY-NAME MATCH option
         none OF
            source
            s" could not select a unique synchronized file-copy path"
            INVALID
         ENDOF
         some OF
            dir swap ar UNDER
            j over h o ar USABLE? if nip exit then drop
         ENDOF
      ;MATCH
      1+
   again ;

\ ---- listing changes -----------------------------------------------

\ Rust's DropboxRoot: the configured root, its fold, and its count of
\ components.
STRUCTURE listing-root
   FIELD path str
   FIELD fold str
   FIELD depth n
;STRUCTURE

\ A directory's key and the spelling of its last component.
STRUCTURE casing
   FIELD key MODEL:key
   FIELD name str
;STRUCTURE

: LISTING-FAILED ( str -- )
   {: t:str :}
   LOG:ERROR s" reconcile" LOG:LINE t LOG:TEXT+ LOG:;LINE
   E-LISTING throw ;

\ Rust's InvalidEntryPath, naming the display path when there is one.
: BAD-PATH ( str -- )
   {: d:str :}
   LOG:ERROR s" reconcile" LOG:LINE
   s" Dropbox listing contained an invalid or out-of-root path"
   LOG:TEXT+
   d str> nip 0<> if s"  `" LOG:TEXT+ d LOG:TEXT+ s" `" LOG:TEXT+ then
   LOG:;LINE E-LISTING throw ;

\ The bytes folded as a path, in the arena.
: FOLDED ( str ^ARENA:arena -- str )
   {: s:str ar :}
   s MODEL:>PATH ar MODEL:FOLD KEY-BYTES ;

\ Rust's DropboxRoot::new over the binding's remote root.
: NEW-LISTING-ROOT ( str ^ARENA:arena -- listing-root )
   {: s:str ar :}
   s DROPBOX:ROOT-PATH? 0= if
      DROPBOX:E-ROOT-PATH ERROR:TEXT$ LISTING-FAILED
   then
   s s ar FOLDED s SEPARATOR STR:COUNT-CHAR LISTING-ROOT-MAKE ;

: ROOT-FOLD ( listing-root -- str )
   LISTING-ROOT-UNMAKE {: p:str f:str depth:n :} f ;

: ROOT-DEPTH ( listing-root -- n )
   LISTING-ROOT-UNMAKE {: p:str f:str depth:n :} depth ;

\ The index of the key in the folded lower path: past the root's fold
\ and a separator, or -1.
: KEY-START ( str str -- n )
   {: ls:str rf:str :}
   ls str> {: l:^ lu:n :}
   rf str> nip {: ru:n :}
   ls rf STR:STARTS-WITH? 0= if -1 exit then
   lu ru <= if -1 exit then
   l ru + c@ SEPARATOR <> if -1 exit then
   ru 1+ ;

\ The index after the k-th separator, k above 0, or -1 when fewer.
: PAST-SEPARATORS ( str n -- n )
   {: s:str k:n :}
   s str> {: p:^ u:n :}
   0 u 0 ?do
      p i + c@ SEPARATOR = if
         1+ dup k = if drop i 1+ unloop exit then
      then
   loop drop -1 ;

\ The key, the fold of the lower path l beneath the root, in the arena;
\ d names the entry if l is outside the root or has an invalid part.
: LOWER-KEY ( str str listing-root ^ARENA:arena -- MODEL:key )
   {: l:str d:str root ar :}
   l DROPBOX:ROOT-PATH? 0= if d BAD-PATH then
   l ar FOLDED {: f:str :}
   f root ROOT-FOLD KEY-START {: ks:n :}
   ks 0 < if d BAD-PATH then
   f ks f str> nip PART MODEL:>KEY ;

\ The path past the root's depth, empty when it has no part there.
: ROOT-PART ( str listing-root -- str )
   {: p:str root :}
   p root ROOT-DEPTH 1+ PAST-SEPARATORS {: ps:n :}
   ps 0 < if s" " exit then
   p ps p str> nip PART ;

\ Whether the display part p spells the key k; an empty one never does.
: FITTING? ( MODEL:key str ^ARENA:arena -- bool )
   {: k p:str ar :}
   k KEY-BYTES SEPARATOR STR:COUNT-CHAR p SEPARATOR STR:COUNT-CHAR <>
   if false exit then
   p DROPBOX:INVALID-PARTS? if false exit then
   p MODEL:>PATH ar MODEL:FOLD k MODEL:KEY= ;

\ Whether the key k is the lower path l's own part beneath the root; an
\ empty part never is.
: OWN-KEY? ( MODEL:key str listing-root -- bool )
   {: k l:str root :}
   l root ROOT-PART {: lp:str :}
   lp STR:len 0= if false exit then
   k KEY-BYTES lp STR:= ;

\ Whether the entry is the root's own: its lower path, valid, folds to
\ the root's fold.
: OWN-ENTRY? ( ^DROPBOX:entry listing-root ^ARENA:arena -- bool )
   {: e root ar :}
   root ROOT-FOLD {: r:str :}
   r str> nip 0= if false exit then
   e DROPBOX-ENTRY:LOWER @ SPAN:$ {: l:str :}
   l SEPARATOR STR:COUNT-CHAR root ROOT-DEPTH <> if false exit then
   l DROPBOX:ROOT-PATH? 0= if false exit then
   l ar FOLDED r STR:= ;


: RESTRICTED-ROOT ( ^DROPBOX:entry -- )
   DROPBOX-ENTRY:RESTRICTED @ if
      s" configured Dropbox root cannot be traversed completely"
      LISTING-FAILED
   then ;

\ A listing of a folder holds the folder; only an unrestricted one
\ keeps the root usable.
: ROOT-ENTRY ( ^DROPBOX:entry -- )
   {: e :}
   e DROPBOX-ENTRY:KIND @ MATCH DROPBOX:kind
      file OF s" configured Dropbox root is not a folder" LISTING-FAILED
      ENDOF
      folder OF e RESTRICTED-ROOT ENDOF
      deleted OF s" configured Dropbox root is unavailable" LISTING-FAILED
      ENDOF
   ;MATCH ;

: DELETE+
   ( MODEL:key ^VEC:vector<JOURNAL:remote-inventory-change> -- )
   {: k v :}
   k JOURNAL-REMOTE--INVENTORY--CHANGE:DELETE-SUBTREE v VEC:PUSH ! ;

\ The index of the next separator from at, or the length.
: NEXT-SEPARATOR ( str n -- n )
   {: s:str at:n :}
   s str> {: p:^ u:n :}
   at begin dup u < while
      dup p + c@ SEPARATOR = if exit then
      1+
   repeat ;

: REMOTE-FOLDER ( -- MODEL:observation<MODEL:remote> )
   MODEL-OBSERVATION:DIRECTORY ;

\ Pushes the ancestor ending at the separators next from ki and pi;
\ the indices past them, or -1 at the last component.
: PARENT+
   ( n n MODEL:key MODEL:path
     ^VEC:vector<JOURNAL:remote-inventory-change> -- n n )
   {: ki:n pi:n k p v :}
   k KEY-BYTES {: ks:str :}
   p PATH$ {: ps:str :}
   ks ki NEXT-SEPARATOR {: ke:n :}
   ke ks str> nip >= if -1 -1 exit then
   ps pi NEXT-SEPARATOR {: pe:n :}
   ks 0 ke PART MODEL:>KEY ps 0 pe PART MODEL:>PATH REMOTE-FOLDER
   MODEL-REMOTE--RECORD:MAKE
   JOURNAL-REMOTE--INVENTORY--CHANGE:ENSURE-DIRECTORY v VEC:PUSH !
   ke 1+ pe 1+ ;

\ Rust's append_parent_folders: an ensure-directory for each ancestor,
\ outermost first.
: APPEND-PARENT-FOLDERS
   ( MODEL:key MODEL:path
     ^VEC:vector<JOURNAL:remote-inventory-change> -- )
   {: k p v :}
   0 0 begin dup 0 >= while k p v PARENT+ repeat 2drop ;

: UPSERT+
   ( MODEL:observation<MODEL:remote> MODEL:key MODEL:path
     ^VEC:vector<JOURNAL:remote-inventory-change> -- )
   {: o k p v :}
   k p v APPEND-PARENT-FOLDERS
   k p o MODEL-REMOTE--RECORD:MAKE
   JOURNAL-REMOTE--INVENTORY--CHANGE:UPSERT v VEC:PUSH ! ;

: UNSUPPORTED-REMOTE ( -- MODEL:observation<MODEL:remote> )
   MODEL-UNKNOWN--REASON:UNSUPPORTED MODEL-OBSERVATION:UNKNOWN ;

: FILE-OBSERVATION
   ( ^DROPBOX:entry ^ARENA:arena -- MODEL:observation<MODEL:remote> )
   {: e ar :}
   e DROPBOX-ENTRY:DOWNLOADABLE @ 0= if UNSUPPORTED-REMOTE exit then
   e DROPBOX:COMPLETE? 0= if
      MODEL-UNKNOWN--REASON:INCOMPLETE MODEL-OBSERVATION:UNKNOWN exit
   then
   e ar REPLAY:REMOTE-OF MODEL-OBSERVATION:PRESENT ;

\ A restricted folder's subtree is unknown: its listed contents go.
: FOLDER-OBSERVATION
   ( ^DROPBOX:entry MODEL:key
     ^VEC:vector<JOURNAL:remote-inventory-change>
     -- MODEL:observation<MODEL:remote> )
   {: e k v :}
   e DROPBOX-ENTRY:RESTRICTED @ 0= if
      MODEL-OBSERVATION:DIRECTORY exit
   then
   k v DELETE+
   MODEL-UNKNOWN--REASON:INACCESSIBLE MODEL-OBSERVATION:UNKNOWN ;

: APPEND-OBSERVED
   ( ^DROPBOX:entry MODEL:key MODEL:path
     ^VEC:vector<JOURNAL:remote-inventory-change> ^ARENA:arena -- )
   {: e k p v ar :}
   e DROPBOX-ENTRY:KIND @ MATCH DROPBOX:kind
      file OF k v DELETE+ e ar FILE-OBSERVATION k p v UPSERT+ ENDOF
      folder OF e k v FOLDER-OBSERVATION k p v UPSERT+ ENDOF
      deleted OF k v DELETE+ ENDOF
   ;MATCH ;

: UNSUPPORTED-KEY+
   ( ^DROPBOX:entry MODEL:key
     ^VEC:vector<JOURNAL:remote-inventory-change>
     [ ^DROPBOX:entry MODEL:key -- ] -- )
   {: e k v mismatched :}
   UNSUPPORTED-REMOTE k k KEY-BYTES MODEL:>PATH v UPSERT+
   e k mismatched execute ;

\ An entry at its own key whose display does not spell it: its record
\ there is unsupported, so a later upsert of the key replaces it.
: OWN-MISMATCHED
   ( ^DROPBOX:entry MODEL:key
     ^VEC:vector<JOURNAL:remote-inventory-change>
     [ ^DROPBOX:entry MODEL:key -- ] -- )
   {: e k v mismatched :}
   e DROPBOX-ENTRY:KIND @ MATCH DROPBOX:kind
      file OF k v DELETE+ e k v mismatched UNSUPPORTED-KEY+ ENDOF
      folder OF
         e DROPBOX-ENTRY:RESTRICTED @ if k v DELETE+ then
         e k v mismatched UNSUPPORTED-KEY+
      ENDOF
      deleted OF k v DELETE+ ENDOF
   ;MATCH ;

\ The end of the first component of the key bytes ks that is not the
\ path bytes ls's, or ks's length when every one is.
: DIFFERING-END ( str str -- n )
   {: ks:str ls:str :}
   0 begin
      ks swap NEXT-SEPARATOR >r
      r@ ks str> nip < if ls ks 0 r@ 1+ PART STR:STARTS-WITH?
      else false then
   while r> 1+ repeat r> ;

\ The folders at the ancestors of k whose bytes l shares, spelled as k,
\ and the entry at lower l's hold on k, its record spelled as k; then
\ mismatched runs on the entry and k. An ancestor past the first
\ component l does not share is another entry's hold, not a folder of
\ its own, so it gets no record here.
: HOLD+
   ( ^DROPBOX:entry MODEL:path MODEL:key
     ^VEC:vector<JOURNAL:remote-inventory-change>
     [ ^DROPBOX:entry MODEL:key -- ] -- )
   {: e l k v mismatched :}
   k KEY-BYTES {: ks:str :}
   ks 0 ks l PATH$ DIFFERING-END PART {: as:str :}
   as MODEL:>KEY as MODEL:>PATH v APPEND-PARENT-FOLDERS
   l k ks MODEL:>PATH JOURNAL-REMOTE--INVENTORY--CHANGE:HOLD
   v VEC:PUSH !
   e k mismatched execute ;

\ The holds of the entry at lower l and of every entry beneath it go.
: UNHOLD+
   ( MODEL:path MODEL:key
     ^VEC:vector<JOURNAL:remote-inventory-change> -- )
   {: l k v :}
   l k JOURNAL-REMOTE--INVENTORY--CHANGE:UNHOLD v VEC:PUSH ! ;

\ An entry at lower l whose key k is not l's own fold: it holds k
\ unsupported rather than writing a record there, so the record of k's
\ own entry, if any, outlives it, and k stays unsupported while any
\ entry holds it. A deleted entry holds nothing and is not handed on.
: SHARED-MISMATCHED
   ( ^DROPBOX:entry MODEL:path MODEL:key
     ^VEC:vector<JOURNAL:remote-inventory-change>
     [ ^DROPBOX:entry MODEL:key -- ] -- )
   {: e l k v mismatched :}
   e DROPBOX-ENTRY:KIND @ MATCH DROPBOX:kind
      file OF l k v UNHOLD+ e l k v mismatched HOLD+ ENDOF
      folder OF
         e DROPBOX-ENTRY:RESTRICTED @ if l k v UNHOLD+ then
         e l k v mismatched HOLD+
      ENDOF
      deleted OF l k v UNHOLD+ ENDOF
   ;MATCH ;

\ Rust's append_entry_changes for one entry, paths UTF-8 as Rust's are;
\ an entry is observed at its key only when the key is its lower part's
\ own and its display spells it. Else it is unsupported at its own key
\ or holds a key that is not its own, and mismatched runs on it unless
\ it is deleted.
: APPEND-ENTRY-CHANGES
   ( ^DROPBOX:entry listing-root
     ^VEC:vector<JOURNAL:remote-inventory-change> ^ARENA:arena
     [ ^DROPBOX:entry MODEL:key -- ] -- )
   {: e root v ar mismatched :}
   e DROPBOX-ENTRY:LOWER @ SPAN:$ {: l:str :}
   e DROPBOX-ENTRY:DISPLAY @ SPAN:$ {: d:str :}
   l str> nip 0= if d BAD-PATH then
   e root ar OWN-ENTRY? if e ROOT-ENTRY exit then
   l d root ar LOWER-KEY {: k :}
   d root ROOT-PART {: p:str :}
   k l root OWN-KEY? {: own:bool :}
   own k p ar FITTING? and 0= if
      own if e k v mismatched OWN-MISMATCHED exit then
      e l root ROOT-PART ar ARENA:COPY MODEL:>PATH k v mismatched
      SHARED-MISMATCHED exit
   then
   e k p ar ARENA:COPY MODEL:>PATH v ar APPEND-OBSERVED ;

: CHANGE-KEY ( JOURNAL:remote-inventory-change -- MODEL:key )
   MATCH JOURNAL:remote-inventory-change
      upsert OF REMOTE-KEY ENDOF
      ensure-directory OF REMOTE-KEY ENDOF
      delete-subtree OF ENDOF
      hold OF drop nip ENDOF
      unhold OF nip ENDOF
   ;MATCH ;

: CHANGE-RECORD
   ( JOURNAL:remote-inventory-change -- option<MODEL:remote-record> )
   MATCH JOURNAL:remote-inventory-change
      upsert OF OPTION:SOME ENDOF
      ensure-directory OF OPTION:SOME ENDOF
      delete-subtree OF drop OPTION:NONE ENDOF
      hold OF drop drop drop OPTION:NONE ENDOF
      unhold OF drop drop OPTION:NONE ENDOF
   ;MATCH ;

: DELETE? ( JOURNAL:remote-inventory-change -- bool )
   MATCH JOURNAL:remote-inventory-change
      upsert OF drop false ENDOF
      ensure-directory OF drop false ENDOF
      delete-subtree OF drop true ENDOF
      hold OF drop drop drop false ENDOF
      unhold OF drop drop false ENDOF
   ;MATCH ;

: WRITE? ( JOURNAL:remote-inventory-change -- bool )
   CHANGE-RECORD MATCH option
      none OF false ENDOF
      some OF drop true ENDOF
   ;MATCH ;

\ Rust's spells_folder: a folder's or a restricted folder's spelling
\ is authoritative for its descendants.
: SPELLS-FOLDER? ( MODEL:observation<MODEL:remote> -- bool )
   MATCH MODEL:observation
      present OF drop false ENDOF
      directory OF true ENDOF
      absent OF false ENDOF
      unknown OF
         MATCH MODEL:unknown-reason
            incomplete OF false ENDOF
            inaccessible OF true ENDOF
            unavailable OF false ENDOF
            stale OF false ENDOF
            cursor-reset OF false ENDOF
            unsupported OF false ENDOF
         ;MATCH
      ENDOF
   ;MATCH ;

: FOLDER-RECORD? ( option<MODEL:remote-record> -- bool )
   MATCH option
      none OF false ENDOF
      some OF REMOTE-OBSERVATION SPELLS-FOLDER? ENDOF
   ;MATCH ;

: FOLDER-WRITE? ( JOURNAL:remote-inventory-change -- bool )
   CHANGE-RECORD FOLDER-RECORD? ;

\ Change x against y by key.
: CHANGE-CMP ( n n ^VEC:vector<JOURNAL:remote-inventory-change> -- n )
   {: x:n y:n cs :}
   cs x VEC:AT @ CHANGE-KEY cs y VEC:AT @ CHANGE-KEY MODEL:KEY-CMP ;

\ The numbers of the changes q accepts, by key, then number.
: KEYED-NUMBERS
   ( ^VEC:vector<JOURNAL:remote-inventory-change>
     [ JOURNAL:remote-inventory-change -- bool ] ^ARENA:arena
     -- ^VEC:vector<n> )
   {: cs q ar :}
   ar ARENA:ALLOCATOR 0 [type] n VEC:NEW {: v :}
   cs VEC:COUNT 0 ?do
      cs i VEC:AT @ q execute if i v VEC:PUSH ! then
   loop
   v VEC:COUNT 1 > if
      v 0 VEC:AT v VEC:COUNT [: 2dup cs CHANGE-CMP STABLE< ;] SORT:SORT!
   then
   v ;

\ The key of the change whose number is at i.
: NTH-KEY
   ( ^VEC:vector<n> n ^VEC:vector<JOURNAL:remote-inventory-change>
     -- MODEL:key )
   {: v at:n cs :}
   cs v at VEC:AT @ VEC:AT @ CHANGE-KEY ;

\ The index after the run of numbers from i whose changes share a key.
: KEY-RUN-END
   ( ^VEC:vector<n> n ^VEC:vector<JOURNAL:remote-inventory-change>
     -- n )
   {: v from:n cs :}
   v from cs NTH-KEY {: k :}
   from 1+ begin dup v VEC:COUNT < while
      v over cs NTH-KEY k MODEL:KEY= 0= if exit then
      1+
   repeat ;

\ The deletes' numbers by key, only the last at each key.
: LATEST-DELETES
   ( ^VEC:vector<JOURNAL:remote-inventory-change> ^ARENA:arena
     -- ^VEC:vector<n> )
   {: cs ar :}
   cs [: DELETE? ;] ar KEYED-NUMBERS {: sorted :}
   ar ARENA:ALLOCATOR 0 [type] n VEC:NEW {: v :}
   0 begin dup sorted VEC:COUNT < while
      sorted over cs KEY-RUN-END nip
      dup 1- sorted swap VEC:AT @ v VEC:PUSH !
   repeat drop
   v ;

\ The number of the delete at these key bytes, or -1.
: DELETE-AT
   ( str ^VEC:vector<n> ^VEC:vector<JOURNAL:remote-inventory-change>
     -- n )
   {: p:str ds cs :}
   p ds VEC:COUNT [: ds swap cs NTH-KEY ;] FIND-BYTES {: at:n :}
   at ds VEC:COUNT = if -1 exit then
   ds at VEC:AT @ ;

\ The number of the last delete over the key: at it or an ancestor.
: LAST-DELETE
   ( MODEL:key ^VEC:vector<n>
     ^VEC:vector<JOURNAL:remote-inventory-change> -- n )
   {: k ds cs :}
   k KEY-BYTES {: s:str :}
   s str> {: p:^ u:n :}
   s ds cs DELETE-AT
   u 0 ?do
      p i + c@ SEPARATOR = if s 0 i PART ds cs DELETE-AT max then
   loop ;

: NO-RECORD ( -- option<MODEL:remote-record> ) OPTION:NONE ;

\ An ancestor seen through a listed child never hides an unknown
\ folder.
: DIRECTORY-UNLESS-UNKNOWN
   ( MODEL:observation<MODEL:remote>
     -- MODEL:observation<MODEL:remote> )
   MATCH MODEL:observation
      present OF drop MODEL-OBSERVATION:DIRECTORY ENDOF
      directory OF MODEL-OBSERVATION:DIRECTORY ENDOF
      absent OF MODEL-OBSERVATION:DIRECTORY ENDOF
      unknown OF MODEL-OBSERVATION:UNKNOWN ENDOF
   ;MATCH ;

: ENSURED
   ( MODEL:remote-record option<MODEL:remote-record>
     -- option<MODEL:remote-record> )
   {: r held :}
   held MATCH option
      none OF r OPTION:SOME ENDOF
      some OF MODEL-REMOTE--RECORD:UNMAKE DIRECTORY-UNLESS-UNKNOWN
         MODEL-REMOTE--RECORD:MAKE OPTION:SOME
      ENDOF
   ;MATCH ;

\ Rust's apply_entries for one write over what its key holds.
: APPLIED
   ( option<MODEL:remote-record> JOURNAL:remote-inventory-change
     -- option<MODEL:remote-record> )
   {: held c :}
   c MATCH JOURNAL:remote-inventory-change
      upsert OF OPTION:SOME ENDOF
      ensure-directory OF held ENSURED ENDOF
      delete-subtree OF drop held ENDOF
      hold OF drop drop drop held ENDOF
      unhold OF drop drop held ENDOF
   ;MATCH ;

: RUN-APPLIED
   ( option<MODEL:remote-record> n n n ^VEC:vector<n>
     ^VEC:vector<JOURNAL:remote-inventory-change>
     -- option<MODEL:remote-record> )
   {: held from:n end:n last:n ws cs :}
   held end from ?do
      ws i VEC:AT @ dup last > if cs swap VEC:AT @ APPLIED else drop then
   loop ;

: CASING-KEY ( casing -- MODEL:key ) CASING-UNMAKE {: k s:str :} k ;

: NO-CASINGS ( ^ARENA:arena -- ^VEC:vector<casing> )
   ARENA:ALLOCATOR 0 [type] casing VEC:NEW ;

\ Rust's insert_directory_casing: the path's last component.
: INSERT-DIRECTORY-CASING
   ( MODEL:key MODEL:path ^VEC:vector<casing> ^ARENA:arena -- )
   {: k p cv ar :}
   p ar FILE-NAME MATCH option
      none OF p PATH$ BAD-PATH ENDOF
      some OF {: name:str :} k name CASING-MAKE cv VEC:PUSH ! ENDOF
   ;MATCH ;

: RECORD-CASING
   ( MODEL:remote-record ^VEC:vector<casing> ^ARENA:arena -- )
   {: r cv ar :}
   r MODEL-REMOTE--RECORD:UNMAKE {: k p o :}
   o SPELLS-FOLDER? if k p cv ar INSERT-DIRECTORY-CASING then ;

\ The casing at these key bytes among casings sorted by key, if any.
: CASING-AT ( str ^VEC:vector<casing> -- option<str> )
   {: p:str cv :}
   p cv VEC:COUNT [: cv swap VEC:AT @ CASING-KEY ;] FIND-BYTES
   {: at:n :}
   at cv VEC:COUNT = if OPTION:NONE exit then
   cv at VEC:AT @ CASING-UNMAKE {: k s:str :} s OPTION:SOME ;

\ Runs q on the component at ki and pi, spelled by the casing of the
\ key up to it, else its own; the indices after them, or -1 past the
\ last.
: SPELL-PART
   ( n n n MODEL:key MODEL:path ^VEC:vector<casing> [ n str -- n ]
     -- n n n )
   {: acc:n ki:n pi:n k p cv q :}
   k KEY-BYTES {: ks:str :}
   p PATH$ {: ps:str :}
   ks ki NEXT-SEPARATOR {: ke:n :}
   ps pi NEXT-SEPARATOR {: pe:n :}
   ks 0 ke PART cv CASING-AT MATCH option
      none OF ps pi pe PART ENDOF
      some OF ENDOF
   ;MATCH {: s:str :}
   acc s q execute
   ke ks str> nip >= if -1 -1 exit then
   ke 1+ pe 1+ ;

: EACH-SPELLED
   ( n MODEL:key MODEL:path ^VEC:vector<casing> [ n str -- n ]
     -- n )
   {: k p cv q :}
   0 0 begin dup 0 >= while k p cv q SPELL-PART repeat 2drop ;

\ Writes the part at offset at of dst, after a separator unless
\ first; the offset after it.
: PUT-PART ( n str ^u8 -- n )
   {: at:n ss:str dst:^ :}
   ss str> {: s:^ su:n :}
   at at 0 > if SEPARATOR dst at + c! 1+ then {: from:n :}
   s dst from + su BYTE-COPY
   from su + ;

\ The size at grown by the part, after a separator unless first.
: SIZED ( n str -- n )
   {: at:n s:str :}
   s str> nip at 0 > if 1+ then at + ;

\ Rust's normalized_remote_path: each component takes the casing of
\ its prefix's key, when there is one.
: NORMALIZED-REMOTE-PATH
   ( MODEL:key MODEL:path ^VEC:vector<casing> ^ARENA:arena
     -- MODEL:path )
   {: k p cv ar :}
   k KEY-BYTES SEPARATOR STR:COUNT-CHAR p PATH$ SEPARATOR STR:COUNT-CHAR <>
   if p PATH$ BAD-PATH then
   0 k p cv [: SIZED ;] EACH-SPELLED

   {: size:n :}
   ar size ARENA:ALLOC drop {: dst:^ :}
   0 k p cv [: dst PUT-PART ;] EACH-SPELLED drop
   dst size >str MODEL:>PATH ;

: RESPELL-RECORD
   ( MODEL:remote-record ^VEC:vector<casing> ^ARENA:arena
     -- MODEL:remote-record )
   {: r cv ar :}
   r MODEL-REMOTE--RECORD:UNMAKE {: k p o :}
   k k p cv ar NORMALIZED-REMOTE-PATH o MODEL-REMOTE--RECORD:MAKE ;

\ Pushes the key of each of k's ancestors, outermost first, then k.
: LINEAGE+ ( MODEL:key ^VEC:vector<MODEL:key> -- )
   {: k v :}
   k KEY-BYTES {: s:str :}
   s str> {: p:^ u:n :}
   u 0 ?do
      p i + c@ SEPARATOR = if s 0 i PART MODEL:>KEY v VEC:PUSH ! then
   loop
   k v VEC:PUSH ! ;

\ The keys the changes spell and each hold's ancestors' keys, repeats
\ kept; a write's ancestors are writes too (APPEND-PARENT-FOLDERS).
: SPELLED-KEYS
   ( ^VEC:vector<JOURNAL:remote-inventory-change> ^ARENA:arena
     -- ^VEC:vector<MODEL:key> )
   {: cs ar :}
   ar ARENA:ALLOCATOR 0 [type] MODEL:key VEC:NEW {: v :}
   cs VEC:COUNT 0 ?do
      cs i VEC:AT @ MATCH JOURNAL:remote-inventory-change
         upsert OF REMOTE-KEY v VEC:PUSH ! ENDOF
         ensure-directory OF REMOTE-KEY v VEC:PUSH ! ENDOF
         delete-subtree OF drop ENDOF
         hold OF drop nip v LINEAGE+ ENDOF
         unhold OF drop drop ENDOF
      ;MATCH
   loop
   v ;

\ Key x against y.
: KEY-NTH-CMP ( n n ^VEC:vector<MODEL:key> -- n )
   {: x:n y:n v :}
   v x VEC:AT @ v y VEC:AT @ MODEL:KEY-CMP ;

\ Whether the key at i in the order idx is not the one before it.
: FIRST-OF-KEY? ( n ^VEC:vector<n> ^VEC:vector<MODEL:key> -- bool )
   {: at:n idx v :}
   at 0= if true exit then
   v idx at 1- VEC:AT @ VEC:AT @ v idx at VEC:AT @ VEC:AT @
   MODEL:KEY= 0= ;

\ The record whose spelling the folder at k takes. A folder the journal
\ lists keeps its spelling until a delete is over it, as the stored
\ paths beneath it are spelled so; otherwise the writes at k after the
\ last delete over k apply to what the journal lists there, as they
\ will when the journal applies them.
: SPELLING-RECORD
   ( MODEL:key JOURNAL:journal ^VEC:vector<n> ^VEC:vector<n>
     ^VEC:vector<JOURNAL:remote-inventory-change> ^ARENA:arena
     -- option<MODEL:remote-record> )
   {: k j ws ds cs ar :}
   k ds cs LAST-DELETE {: last:n :}
   last 0 >= if NO-RECORD else j k ar JOURNAL:REMOTE-LISTED-AT then
   {: held :}
   held FOLDER-RECORD? if held exit then
   k KEY-BYTES ws VEC:COUNT [: ws swap cs NTH-KEY ;] FIND-BYTES
   {: from:n :}
   from ws VEC:COUNT = if held exit then
   held from ws from cs KEY-RUN-END last ws cs RUN-APPLIED ;

: DELTA-CASINGS
   ( JOURNAL:journal ^VEC:vector<n>
     ^VEC:vector<JOURNAL:remote-inventory-change> ^ARENA:arena
     -- ^VEC:vector<casing> )
   {: j ds cs ar :}
   cs [: WRITE? ;] ar KEYED-NUMBERS {: ws :}
   cs ar SPELLED-KEYS {: ks :}
   ks VEC:COUNT [: ks KEY-NTH-CMP ;] ar STABLE-ORDER {: idx :}
   ar NO-CASINGS {: cv :}
   idx VEC:COUNT 0 ?do
      i idx ks FIRST-OF-KEY? if
         ks idx i VEC:AT @ VEC:AT @ j ws ds cs ar SPELLING-RECORD
         MATCH option
            none OF ENDOF
            some OF cv ar RECORD-CASING ENDOF
         ;MATCH
      then
   loop
   cv ;

\ A hold respelled by the casings; any other change as it is.
: RESPELL-HOLD
   ( JOURNAL:remote-inventory-change ^VEC:vector<casing> ^ARENA:arena
     -- JOURNAL:remote-inventory-change )
   {: c cv ar :}
   c MATCH JOURNAL:remote-inventory-change
      upsert OF drop c ENDOF
      ensure-directory OF drop c ENDOF
      delete-subtree OF drop c ENDOF
      hold OF {: l k p :}
         l k k p cv ar NORMALIZED-REMOTE-PATH
         JOURNAL-REMOTE--INVENTORY--CHANGE:HOLD
      ENDOF
      unhold OF drop drop c ENDOF
   ;MATCH ;

: RESPELL-CHANGE
   ( JOURNAL:remote-inventory-change ^VEC:vector<casing> ^ARENA:arena
     -- JOURNAL:remote-inventory-change )
   {: c cv ar :}
   c MATCH JOURNAL:remote-inventory-change
      upsert OF cv ar RESPELL-RECORD
         JOURNAL-REMOTE--INVENTORY--CHANGE:UPSERT
      ENDOF
      ensure-directory OF cv ar RESPELL-RECORD
         JOURNAL-REMOTE--INVENTORY--CHANGE:ENSURE-DIRECTORY
      ENDOF
      delete-subtree OF drop c ENDOF
      hold OF drop drop drop c cv ar RESPELL-HOLD ENDOF
      unhold OF drop drop c ENDOF
   ;MATCH ;

\ Whether the lower path l is at the bytes s or beneath them, as the
\ journal drops a hold under a delete or an unhold there.
: LOWER-AT? ( MODEL:path str -- bool )
   {: l s:str :}
   l PATH$ MODEL:>KEY {: lk :}
   s MODEL:>KEY {: sk :}
   lk sk MODEL:KEY= lk sk MODEL:BENEATH? or ;

\ Whether the change leaves the hold of the entry at lower l as it
\ was: it holds nothing at l and unholds or deletes nothing over l.
: KEEPS-HOLD? ( JOURNAL:remote-inventory-change MODEL:path -- bool )
   {: c l :}
   c MATCH JOURNAL:remote-inventory-change
      upsert OF drop true ENDOF
      ensure-directory OF drop true ENDOF
      delete-subtree OF KEY-BYTES {: s:str :} l s LOWER-AT? 0= ENDOF
      hold OF drop drop PATH$ l PATH$ STR:= 0= ENDOF
      unhold OF drop PATH$ {: s:str :} l s LOWER-AT? 0= ENDOF
   ;MATCH ;

\ Whether the changes up to the one numbered at, it included, leave
\ the hold of the entry at lower l as the journal stores it.
: HOLD-LEFT?
   ( n MODEL:path ^VEC:vector<JOURNAL:remote-inventory-change> -- bool )
   {: at:n l cs :}
   at 1+ 0 ?do
      cs i VEC:AT @ l KEEPS-HOLD? 0= if false unloop exit then
   loop
   true ;

\ The stored hold h, when the changes up to the one numbered at leave
\ it, as its entry's listing writes it (HOLD+): its record spelled as
\ its key, for the casings to respell.
: RELISTED+
   ( JOURNAL:remote-inventory-change n
     ^VEC:vector<JOURNAL:remote-inventory-change>
     ^VEC:vector<JOURNAL:remote-inventory-change> -- )
   {: h at:n cs out :}
   h MATCH JOURNAL:remote-inventory-change
      upsert OF drop ENDOF
      ensure-directory OF drop ENDOF
      delete-subtree OF drop ENDOF
      hold OF drop {: l k :}
         at l cs HOLD-LEFT? if
            l k k KEY-BYTES MODEL:>PATH
            JOURNAL-REMOTE--INVENTORY--CHANGE:HOLD out VEC:PUSH !
         then
      ENDOF
      unhold OF drop drop ENDOF
   ;MATCH ;

\ A delete or a folder write can change the spelling of the folders
\ above the stored holds at or beneath its key.
: RESPELLS-HOLDS? ( JOURNAL:remote-inventory-change -- bool )
   {: c :}
   c DELETE? c FOLDER-WRITE? or ;

\ Whether a key in v, sorted by key, is above k.
: UNDER-ANY? ( MODEL:key ^VEC:vector<MODEL:key> -- bool )
   {: k v :}
   k KEY-BYTES {: s:str :}
   s str> {: p:^ u:n :}
   u 0 ?do
      p i + c@ SEPARATOR = if
         s 0 i PART v VEC:COUNT [: v swap VEC:AT @ ;] FIND-BYTES
         v VEC:COUNT < if true unloop exit then
      then
   loop
   false ;

: ROOT+
   ( n ^VEC:vector<n> ^VEC:vector<JOURNAL:remote-inventory-change>
     ^VEC:vector<MODEL:key> -- n )
   {: at:n ns cs v :}
   ns at cs NTH-KEY {: k :}
   k v UNDER-ANY? 0= if k v VEC:PUSH ! then
   ns at cs KEY-RUN-END ;

\ The keys of the changes that respell holds, none beneath another. A
\ key's ancestor need not be the key before it (a, a-, a/x), so
\ UNDER-ANY? searches every root.
: RESPELLING-ROOTS
   ( ^VEC:vector<JOURNAL:remote-inventory-change> ^ARENA:arena
     -- ^VEC:vector<MODEL:key> )
   {: cs ar :}
   cs [: RESPELLS-HOLDS? ;] ar KEYED-NUMBERS {: ns :}
   ar ARENA:ALLOCATOR 0 [type] MODEL:key VEC:NEW {: v :}
   0 begin dup ns VEC:COUNT < while ns cs v ROOT+ repeat drop
   v ;

: KEPT-HOLDS+
   ( MODEL:key n ^VEC:vector<JOURNAL:remote-inventory-change>
     JOURNAL:journal ^VEC:vector<JOURNAL:remote-inventory-change>
     ^ARENA:arena -- )
   {: k last:n cs j out ar :}
   j k ar JOURNAL:SUBTREE-HOLDS {: hs :}
   hs VEC:COUNT 0 ?do hs i VEC:AT @ last cs out RELISTED+ loop ;

\ The changes, then each stored hold at or beneath their roots that no
\ change replaces or removes, once, to be respelled. Last is a safe
\ place: hold changes touch only the holds, the journal settles after
\ the whole delta, and every hold takes the delta's final casings.
: WITH-KEPT-HOLDS
   ( ^VEC:vector<JOURNAL:remote-inventory-change> JOURNAL:journal
     ^ARENA:arena -- ^VEC:vector<JOURNAL:remote-inventory-change> )
   {: cs j ar :}
   ar ARENA:ALLOCATOR 0 [type] JOURNAL:remote-inventory-change VEC:NEW
   {: out :}
   cs VEC:COUNT 0 ?do cs i VEC:AT @ out VEC:PUSH ! loop
   cs ar RESPELLING-ROOTS {: roots :}
   roots VEC:COUNT 0 ?do
      roots i VEC:AT @ cs VEC:COUNT 1- cs j out ar KEPT-HOLDS+
   loop
   out ;

: NORMALIZE-INVENTORY-CHANGES
   ( ^VEC:vector<JOURNAL:remote-inventory-change> JOURNAL:journal
     ^ARENA:arena -- ^VEC:vector<JOURNAL:remote-inventory-change> )
   {: listed j ar :}
   listed j ar WITH-KEPT-HOLDS {: cs :}
   j cs ar LATEST-DELETES cs ar DELTA-CASINGS {: cv :}
   ar ARENA:ALLOCATOR cs VEC:COUNT
   [type] JOURNAL:remote-inventory-change VEC:NEW {: out :}
   cs VEC:COUNT 0 ?do
      cs i VEC:AT @ cv ar RESPELL-CHANGE out i VEC:AT !
   loop
   out ;


\ ---- the listing ---------------------------------------------------

\ A mismatched entry's display and lower paths and its key, in the
\ refresh's arena.
STRUCTURE mismatch
   FIELD display str
   FIELD lower str
   FIELD key MODEL:key
;STRUCTURE

\ One refresh: cursor is the journal's, mismatches the listing's, changes
\ a delta's entries or a full listing's current batch.
STRUCTURE refresh DERIVE addr
   FIELD journal JOURNAL:journal
   FIELD link ^REPLAY:link
   FIELD root listing-root
   FIELD arena ^ARENA:arena
   FIELD cursor DROPBOX:cursor
   FIELD changes ^VEC:vector<JOURNAL:remote-inventory-change>
   FIELD mismatches ^VEC:vector<mismatch>
;STRUCTURE

ARENA REFRESHES refresh

ENUM listing-state starting delta full published ;ENUM
ENUM listing-event done reset ;ENUM
ENUM stored-cursor some none ;ENUM
ENUM listed done ;ENUM

: NEW-REFRESH
   ( JOURNAL:journal ^REPLAY:link listing-root ^ARENA:arena
     -- ^refresh )
   {: j l root ar :}
   ar REFRESHES-NEW {: r :}
   j r REFRESH-JOURNAL ! l r REFRESH-LINK !
   root r REFRESH-ROOT ! ar r REFRESH-ARENA !
   r ;

: CLIENT ( ^refresh -- ^DROPBOX:client )
   REFRESH-LINK @ REPLAY-LINK:CLIENT @ ;

: LISTING-PATH ( listing-root -- str )
   LISTING-ROOT-UNMAKE {: p:str f:str depth:n :} p ;

\ The cursor of the listing the client finished last.
: LISTED-CURSOR ( ^refresh -- DROPBOX:cursor )
   CLIENT DROPBOX:CURSOR DROPBOX:>CURSOR ;

\ Every listing starts with no changes or mismatches, so a reset drops
\ the delta's.
: FRESH ( ^refresh -- )
   {: r :}
   r REFRESH-ARENA @ ARENA:ALLOCATOR {: a :}
   a 0 [type] JOURNAL:remote-inventory-change VEC:NEW
   r REFRESH-CHANGES !
   a 0 [type] mismatch VEC:NEW r REFRESH-MISMATCHES ! ;

\ The entry's paths and key, kept past its page.
: MISMATCH+ ( ^DROPBOX:entry MODEL:key ^refresh -- )
   {: e k r :}
   r REFRESH-ARENA @ {: ar :}
   e DROPBOX-ENTRY:DISPLAY @ SPAN:$ ar ARENA:COPY
   e DROPBOX-ENTRY:LOWER @ SPAN:$ ar ARENA:COPY
   k KEY-BYTES ar ARENA:COPY MODEL:>KEY
   MISMATCH-MAKE r REFRESH-MISMATCHES @ VEC:PUSH ! ;

: MISMATCH-LOG ( mismatch -- )
   MISMATCH-UNMAKE {: d:str l:str k :}
   LOG:WARN s" reconcile" LOG:LINE s" Dropbox path `" LOG:TEXT+
   d l STR:= if
      l LOG:TEXT+ s" ` is not its own lowercase" LOG:TEXT+
   else
      d LOG:TEXT+ s" ` does not fold to `" LOG:TEXT+
      l LOG:TEXT+ s" `" LOG:TEXT+
   then
   s" ; it is kept unsupported" LOG:TEXT+ LOG:;LINE ;

: UNSUPPORTED-HELD? ( MODEL:key ^refresh -- bool )
   {: k r :}
   k KEY-BYTES r REFRESH-JOURNAL @ r REFRESH-ARENA @ REMOTE-REASON-AT
   MATCH option
      none OF false ENDOF
      some OF UNSUPPORTED-REASON? ENDOF
   ;MATCH ;

\ Logs a mismatched entry unless its key is unsupported already: an earlier
\ pass logged it, or the journal when its upload ended.
: MISMATCHED ( mismatch ^refresh -- )
   {: m r :}
   m MISMATCH-UNMAKE {: d:str l:str k :}
   k r UNSUPPORTED-HELD? if exit then
   m MISMATCH-LOG ;

\ Logs the listing's mismatched entries, before the journal holds them.
: MISMATCHES-LOG ( ^refresh -- )
   {: r :}
   r REFRESH-MISMATCHES @ {: ms :}
   ms VEC:COUNT 0 ?do ms i VEC:AT @ r MISMATCHED loop ;

: ENTRY+ ( ^DROPBOX:entry ^refresh -- )
   {: e r :}
   e r REFRESH-ROOT @ r REFRESH-CHANGES @ r REFRESH-ARENA @
   [: r MISMATCH+ ;] APPEND-ENTRY-CHANGES ;

: STORED ( ^refresh -- stored-cursor )
   {: r :}
   r REFRESH-JOURNAL @ r REFRESH-ARENA @ JOURNAL:REMOTE-CURSOR
   MATCH option
      none OF construct stored-cursor none ENDOF
      some OF r REFRESH-CURSOR ! construct stored-cursor some ENDOF
   ;MATCH ;

: DELTA-REPLY ( DROPBOX:reply ^refresh -- listing-event )
   {: y:DROPBOX:reply r :}
   y MATCH DROPBOX:reply
      done OF construct listing-event done ENDOF
      refused OF
         DROPBOX-ERROR:RESET DROPBOX-ERROR:EQ 0=
         if y r REFRESH-LINK @ REPLAY:STOP-PASS then
         construct listing-event reset
      ENDOF
      retry OF drop y r REFRESH-LINK @ REPLAY:STOP-PASS ENDOF
      unlinked OF y r REFRESH-LINK @ REPLAY:STOP-PASS ENDOF
   ;MATCH ;

\ A reset here is another reply: the full listing cannot restart.
: FULL-REPLY ( DROPBOX:reply ^refresh -- )
   {: y:DROPBOX:reply r :}
   y MATCH DROPBOX:reply
      done OF ENDOF
      refused OF drop y r REFRESH-LINK @ REPLAY:STOP-PASS ENDOF
      retry OF drop y r REFRESH-LINK @ REPLAY:STOP-PASS ENDOF
      unlinked OF y r REFRESH-LINK @ REPLAY:STOP-PASS ENDOF
   ;MATCH ;

: CONTINUED ( ^refresh -- listing-event )
   {: r :}
   r FRESH
   r REFRESH-CURSOR @ DROPBOX:CURSOR>STR r CLIENT
   [: r ENTRY+ ;] DROPBOX:CHANGES r DELTA-REPLY ;

\ A full listing's changes go to the journal's staging this many at a
\ time.
512 constant LISTING-BATCH

: NEW-BATCH ( ^refresh ^ARENA:arena -- )
   {: r b :}
   b ARENA:ALLOCATOR 0 [type] JOURNAL:remote-inventory-change VEC:NEW
   r REFRESH-CHANGES ! ;

: STAGE-BATCH ( ^refresh ^ARENA:arena -- )
   {: r b :}
   r REFRESH-JOURNAL @ r REFRESH-CHANGES @ JOURNAL:STAGE-LISTING
   b ARENA:RESET
   r b NEW-BATCH ;

\ The entry's changes and their bytes go in the batch's arena b.
: BATCH-ENTRY+ ( ^DROPBOX:entry ^refresh ^ARENA:arena -- )
   {: e r b :}
   e r REFRESH-ROOT @ r REFRESH-CHANGES @ b
   [: r MISMATCH+ ;] APPEND-ENTRY-CHANGES
   r REFRESH-CHANGES @ VEC:COUNT LISTING-BATCH >= if r b STAGE-BATCH then ;

\ FULL-REPLY returns only on done; its throw out of the staging leaves
\ the inventory and its cursor as they were.
: LISTING-STAGED ( ^refresh ^ARENA:arena -- )
   {: r b :}
   r b NEW-BATCH
   r REFRESH-JOURNAL @
   [: r REFRESH-ROOT @ LISTING-PATH r CLIENT
      [: r b BATCH-ENTRY+ ;] DROPBOX:LIST r FULL-REPLY
      r b STAGE-BATCH
      r MISMATCHES-LOG
      r LISTED-CURSOR ;]
   JOURNAL:WITH-REMOTE-LISTING ;

: LISTED ( ^refresh -- listed )
   {: r :}
   r FRESH
   r [: LISTING-STAGED ;] ARENA:WITH
   construct listed done ;

: APPLY-DELTA ( ^refresh -- )
   {: r :}
   r REFRESH-CHANGES @ r REFRESH-JOURNAL @ r REFRESH-ARENA @
   NORMALIZE-INVENTORY-CHANGES {: cs :}
   r MISMATCHES-LOG
   r REFRESH-JOURNAL @ r LISTED-CURSOR cs
   JOURNAL:APPLY-REMOTE-INVENTORY-DELTA ;

\ Rust's refresh_inventory, after formal/InventoryPublication.tla: a
\ stored cursor's changes apply as one delta, else a full listing
\ replaces the inventory; the journal changes only on the way to
\ published.
FSM:DEFINE INVENTORY-PUBLICATION ( ^refresh ) listing-state listing-event
   IN starting  STORED ( stored-cursor )
      some  -  >delta
      none  -  >full
   IN delta  CONTINUED
      done   APPLY-DELTA  >published
      reset  -            >full
   IN full  LISTED ( listed )
      done  -  >published
   FINAL published  -
;DEFINE

\ Brings the journal's remote inventory up to date with the link's
\ client; a reply that ends it is in the link.
: REFRESH-INVENTORY
   ( JOURNAL:journal ^REPLAY:link listing-root ^ARENA:arena -- )
   NEW-REFRESH construct listing-state starting
   INVENTORY-PUBLICATION ;


\ ---- prepare words -------------------------------------------------

\ The pass's context; a prepare word reads what it needs.
STRUCTURE run DERIVE addr
   FIELD journal JOURNAL:journal
   FIELD link ^REPLAY:link
   FIELD watch ^LOCAL:watch
   FIELD root str
   FIELD staging str
   FIELD arena ^ARENA:arena
;STRUCTURE

ARENA RUNS run

: ROOT$ ( ^run -- str ) RUN-ROOT @ ;
: STAGING$ ( ^run -- str ) RUN-STAGING @ ;

\ Rust's Prepared<StagedUpload>; occupied is its
\ StageDestinationOccupied error, which every caller acts on at once.
ENUM prepared-upload
   VARIANT ready FIELD stage ^LOCAL:staged-upload ;VARIANT
   VARIANT fresh ;VARIANT
   VARIANT occupied ;VARIANT
;ENUM

\ Rust's Prepared<()>; root-changed is its LocalRootChanged error.
ENUM prepared ready fresh root-changed ;ENUM

: NO-STAGE ( -- LOCAL:stage-outcome<^LOCAL:staged-upload> )
   s" " LOCAL-STAGE--OUTCOME:DESTINATION-OCCUPIED ;
: DROP-STAGE ( LOCAL:stage-outcome<^LOCAL:staged-upload> -- ) drop ;
: NO-HASH ( -- DROPBOX:hash ) s" " DROPBOX:>HASH ;

: DROP-HASH ( DROPBOX:hash -- ) drop ;

: STAGE-CONVERTS? ( n n -- bool )
   drop dup LOCAL:E-OCCUPIED = swap LOCAL:E-SOURCE-CHANGED = or ;
: SOURCE-CHANGED? ( n n -- bool ) drop LOCAL:E-SOURCE-CHANGED = ;

\ LOCAL:STAGE-UPLOAD-AT of path's content c below the open root and 0,
\ or NO-STAGE and the code it threw.
: STAGE-LOCAL
   ( ^run fd MODEL:path DROPBOX:hash
     -- LOCAL:stage-outcome<^LOCAL:staged-upload> n )
   {: r root:fd path c :}
   NO-STAGE [: DROP-STAGE [: root path PATH$ r STAGING$ c
         r RUN-ARENA @ LOCAL:STAGE-UPLOAD-AT ;]
      ['] STAGE-CONVERTS? LOCAL:WITH-CONVERTS ;] catch {: code:n :}
   code 0<> if drop NO-STAGE then code ;

\ The upload source's content now, below the open root, and 0, or
\ NO-HASH and the code it threw.
: OBSERVE-SOURCE ( ^run fd MODEL:path -- DROPBOX:hash n )
   {: r root:fd path :}
   NO-HASH [: DROP-HASH [: root path PATH$ r RUN-ARENA @
         LOCAL:OBSERVE-UPLOAD-SOURCE-AT ;]
      ['] SOURCE-CHANGED? LOCAL:WITH-CONVERTS ;] catch {: code:n :}
   code 0<> if drop NO-HASH then code ;

\ An already staged upload is ready while its source still holds c.
: RECHECK
   ( ^LOCAL:staged-upload ^run fd MODEL:path DROPBOX:hash
     -- prepared-upload )
   {: stage r root:fd path c :}
   r root path OBSERVE-SOURCE {: code:n :}
   code 0= if
      c DROPBOX:HASH= 0= if construct prepared-upload fresh exit then
      stage construct prepared-upload ready exit
   then
   drop code LOCAL:E-SOURCE-CHANGED = if
      construct prepared-upload fresh exit
   then
   code throw ;

\ Rust's prepare_local: path's content below the open root staged for
\ upload.
: PREPARE-LOCAL
   ( ^run fd MODEL:path DROPBOX:hash -- prepared-upload )
   {: r root:fd path c :}
   r root path c STAGE-LOCAL {: code:n :}
   code 0= if
      MATCH LOCAL:stage-outcome
         staged OF construct prepared-upload ready ENDOF
         already-staged OF r root path c RECHECK ENDOF
         content-changed OF drop construct prepared-upload fresh ENDOF
         destination-occupied OF
            drop construct prepared-upload occupied
         ENDOF
      ;MATCH exit
   then
   DROP-STAGE
   code LOCAL:E-OCCUPIED = if
      construct prepared-upload occupied exit
   then
   code LOCAL:E-SOURCE-CHANGED = if
      construct prepared-upload fresh exit
   then
   code throw ;

\ An occupied stage path still records the plan.
: UPLOAD-BELOW ( ^run fd MODEL:path DROPBOX:hash -- prepared )
   PREPARE-LOCAL MATCH prepared-upload
      ready OF drop construct prepared ready ENDOF
      fresh OF construct prepared fresh ENDOF
      occupied OF construct prepared ready ENDOF
   ;MATCH ;

\ The upload staged below the active root; root-changed if it is not.
: PREPARE-UPLOAD ( ^run MODEL:path DROPBOX:hash -- prepared )
   {: r path c :}
   r RUN-JOURNAL @ r ROOT$ LOCAL:OPEN-ACTIVE-ROOT MATCH option
      none OF construct prepared root-changed ENDOF
      some OF {: root:fd :}
         [: r root path c UPLOAD-BELOW ;]
         [: root FS:CLOSE-DIR ;] finally
      ENDOF
   ;MATCH ;

\ Rust's prepare_plan for a decision's one operation.
: PREPARE-OPERATION ( ^run MODEL:path MODEL:operation -- prepared )
   {: r path op :}
   op MATCH MODEL:operation
      create-local-directory OF construct prepared ready ENDOF
      create-remote-directory OF construct prepared ready ENDOF
      delete-local-directory OF construct prepared ready ENDOF
      delete-remote-directory OF construct prepared ready ENDOF
      create-remote OF
         {: c :} r path c PREPARE-UPLOAD
      ENDOF
      \ A download is fetched only after its plan is durable: the
      \ replay step runs it.
      install-local OF drop construct prepared ready ENDOF
      replace-local OF drop drop construct prepared ready ENDOF
      preserve-local OF drop construct prepared ready ENDOF
      preserve-remote OF drop construct prepared ready ENDOF
      delete-local OF drop construct prepared ready ENDOF
      delete-remote OF drop construct prepared ready ENDOF
      replace-remote OF
         drop {: c :} r path c PREPARE-UPLOAD
      ENDOF
   ;MATCH ;

\ Rust's Conflict::local.
: CONFLICT-LOCAL ( MODEL:conflict -- option<MODEL:local> )
   MATCH MODEL:conflict
      initial OF drop OPTION:SOME ENDOF
      divergent OF drop OPTION:SOME ENDOF
      local-deleted OF drop OPTION:NONE ENDOF
      remote-deleted OF OPTION:SOME ENDOF
   ;MATCH ;

\ Rust's Conflict::remote.
: CONFLICT-REMOTE ( MODEL:conflict -- option<MODEL:remote> )
   MATCH MODEL:conflict
      initial OF {: l r :} r OPTION:SOME ENDOF
      divergent OF {: l r :} r OPTION:SOME ENDOF
      local-deleted OF OPTION:SOME ENDOF
      remote-deleted OF drop OPTION:NONE ENDOF
   ;MATCH ;

\ The local copy from the prepared stage; another entry at the stage
\ path blocks it.
: STAGED-COPY
   ( prepared-upload ^run fd MODEL:path -- REPLAY:copy-outcome )
   {: r root:fd path :}
   MATCH prepared-upload
      ready OF
         {: stage :} root r ROOT$ path stage r RUN-ARENA @
         REPLAY:MATERIALIZE-LOCAL-CONFLICT-AT
      ENDOF
      fresh OF REPLAY-COPY--OUTCOME:SOURCE-CHANGED ENDOF
      occupied OF
         MODEL-BLOCKAGE:STAGE-OCCUPIED REPLAY-COPY--OUTCOME:BLOCKED
      ENDOF
   ;MATCH ;

\ The conflict's local copy, ready when it has no local side.
: LOCAL-SIDE
   ( ^run fd MODEL:path MODEL:conflict -- REPLAY:copy-outcome )
   {: r root:fd path c :}
   c CONFLICT-LOCAL MATCH option
      none OF REPLAY-COPY--OUTCOME:READY ENDOF
      some OF
         MODEL-LOCAL:UNMAKE {: want :}
         r root path want PREPARE-LOCAL r root path STAGED-COPY
      ENDOF
   ;MATCH ;

\ The conflict's remote copy, ready when it has no remote side.
: REMOTE-SIDE
   ( ^run fd MODEL:path MODEL:conflict -- REPLAY:copy-outcome )
   {: r root:fd path c :}
   c CONFLICT-REMOTE MATCH option
      none OF REPLAY-COPY--OUTCOME:READY ENDOF
      some OF
         {: rem :} r RUN-JOURNAL @ r RUN-LINK @ root r ROOT$ path rem
         r RUN-ARENA @ REPLAY:MATERIALIZE-REMOTE-CONFLICT-AT
      ENDOF
   ;MATCH ;

: CONFLICT-BELOW
   ( ^run fd MODEL:path MODEL:conflict -- REPLAY:copy-outcome )
   {: r root:fd path c :}
   r root path c LOCAL-SIDE MATCH REPLAY:copy-outcome
      ready OF r root path c REMOTE-SIDE ENDOF
      blocked OF REPLAY-COPY--OUTCOME:BLOCKED ENDOF
      source-changed OF REPLAY-COPY--OUTCOME:SOURCE-CHANGED ENDOF
   ;MATCH ;

\ Rust's prepare_conflict: the local copy first, then the remote one,
\ below the active root; none if the root changed.
: PREPARE-CONFLICT
   ( ^run MODEL:path MODEL:conflict -- option<REPLAY:copy-outcome> )
   {: r path c :}
   r RUN-JOURNAL @ r ROOT$ LOCAL:OPEN-ACTIVE-ROOT MATCH option
      none OF OPTION:NONE ENDOF
      some OF {: root:fd :}
         [: r root path c CONFLICT-BELOW OPTION:SOME ;]
         [: root FS:CLOSE-DIR ;] finally
      ENDOF
   ;MATCH ;

\ Rust's PreparedDirectoryCollision; root-changed is its
\ LocalRootChanged error, an answer here as in
\ case-collision-resolution.
ENUM prepared-collision
   VARIANT root-changed ;VARIANT
   VARIANT fresh ;VARIANT
   VARIANT blocked FIELD reason MODEL:blockage ;VARIANT
   VARIANT plan FIELD plan JOURNAL:operation-plan ;VARIANT
;ENUM

: FRESH-COLLISION ( -- prepared-collision )
   construct prepared-collision fresh ;

\ prepare_directory_collision's local file, renamed aside to its
\ file-copy name, or blocked where it is when the system refuses that for
\ its path, as LOCAL has logged. Renamed or not, the path is observed
\ again; any other failure passes up.
: RENAME-ASIDE
   ( fd ^run MODEL:path MODEL:local n -- prepared-collision )
   {: root:fd r path file max:n :}
   file MODEL-LOCAL:UNMAKE {: c :}
   r RUN-JOURNAL @ path c construct file-copy-origin local max
   r RUN-ARENA @ FILE-COPY-PATH {: dst :}
   [: root path PATH$ dst PATH$ LOCAL:RENAME-FILE-COPY drop ;] catch
   {: code:n :}
   code 0= if FRESH-COLLISION exit then
   root code FS:ERRNO REPLAY:REFUSED? 0= if code throw then
   MODEL-BLOCKAGE:LOCAL-REJECTED construct prepared-collision blocked ;

\ prepare_directory_collision's plan once Dropbox's file is copied: its
\ delete on Dropbox, then the directory there.
: DIRECTORY-PLAN
   ( MODEL:remote ^ARENA:arena -- prepared-collision )
   {: rem ar :}
   rem MODEL-REMOTE:UNMAKE {: c v :}
   ar ARENA:ALLOCATOR 0 [type] MODEL:operation VEC:NEW {: ops :}
   v MODEL-OPERATION:DELETE-REMOTE ops VEC:PUSH !
   MODEL-OPERATION:CREATE-REMOTE-DIRECTORY ops VEC:PUSH !
   \ Rust's prepare_plan stages nothing for these two operations.
   ops JOURNAL-OPERATION--PLAN:MAKE
   construct prepared-collision plan ;

: NO-COLLISION ( -- option<prepared-collision> ) OPTION:NONE ;
: SOME-COLLISION ( prepared-collision -- option<prepared-collision> )
   OPTION:SOME ;

\ The collision at path, its copy blocked b, logged once.
: COPY-BLOCKED
   ( MODEL:blockage MODEL:path -- option<prepared-collision> )
   {: b path :}
   b path REPLAY:WARN-BLOCKED
   b construct prepared-collision blocked SOME-COLLISION ;

\ The answer to path's copy; none: other bytes hold its stage.
: COPY-ANSWER
   ( REPLAY:exact-copy-outcome MODEL:path MODEL:remote ^ARENA:arena
     -- option<prepared-collision> )
   {: path rem ar :}
   MATCH REPLAY:exact-copy-outcome
      ready OF rem ar DIRECTORY-PLAN SOME-COLLISION ENDOF
      destination-changed OF FRESH-COLLISION SOME-COLLISION ENDOF
      stage-occupied OF NO-COLLISION ENDOF
      content-changed OF
         MODEL-BLOCKAGE:DOWNLOAD-VERIFICATION-FAILED
         path COPY-BLOCKED
      ENDOF
      blocked OF path COPY-BLOCKED ENDOF
   ;MATCH ;

\ One try at Dropbox's file copied to dst; none: excluded now
\ holds dst.
: COPY-TRY
   ( fd ^run MODEL:path MODEL:remote ^VEC:vector<MODEL:path>
     MODEL:path -- option<prepared-collision> )
   {: root:fd r path rem ex dst :}
   r RUN-JOURNAL @ r RUN-LINK @ root r ROOT$ dst path rem r RUN-ARENA @
   REPLAY:MATERIALIZE-REMOTE-COPY-AT
   path rem r RUN-ARENA @ COPY-ANSWER MATCH option
      none OF dst ex VEC:PUSH ! NO-COLLISION ENDOF
      some OF SOME-COLLISION ENDOF
   ;MATCH ;

\ prepare_directory_collision's Dropbox file copy path, skipping the
\ excluded paths.
: DROPBOX-COPY-PATH
   ( MODEL:path MODEL:remote ^VEC:vector<MODEL:path> n ^run
     -- MODEL:path )
   {: path rem ex max:n r :}
   rem MODEL-REMOTE:UNMAKE {: c v :}
   r RUN-JOURNAL @ path c ex construct file-copy-origin dropbox max
   r RUN-ARENA @ FILE-COPY-PATH ;

\ prepare_directory_collision's Dropbox file, placed locally under its
\ file-copy name, a name whose stage other bytes hold skipped.
: PLACE-COPY
   ( fd ^run MODEL:path MODEL:remote n -- prepared-collision )
   {: root:fd r path rem max:n :}
   r RUN-ARENA @ ARENA:ALLOCATOR 0 [type] MODEL:path VEC:NEW {: ex :}
   begin
      root r path rem ex path rem ex max r DROPBOX-COPY-PATH
      COPY-TRY MATCH option
         none OF ENDOF
         some OF exit ENDOF
      ;MATCH
   again ;

: BY-SIDE
   ( fd ^run MODEL:path MODEL:collision n -- prepared-collision )
   {: root:fd r path col max:n :}
   col MATCH MODEL:collision
      local-file OF
         {: file :} root r path file max RENAME-ASIDE
      ENDOF
      local-dir OF {: rem :} root r path rem max PLACE-COPY ENDOF
   ;MATCH ;

: COLLIDE-BELOW
   ( fd ^run MODEL:path MODEL:collision -- prepared-collision )
   {: root:fd r path col :}
   root path PATH$ LOCAL:PARENT-NAME-MAX MATCH option
      none OF FRESH-COLLISION ENDOF
      some OF {: max:n :} root r path col max BY-SIDE ENDOF
   ;MATCH ;

\ Rust's prepare_directory_collision: the directory wins, the file
\ kept under its file-copy name.
: PREPARE-DIRECTORY-COLLISION
   ( ^run MODEL:path MODEL:collision -- prepared-collision )
   {: r path col :}
   r RUN-JOURNAL @ r ROOT$ LOCAL:OPEN-ACTIVE-ROOT MATCH option
      none OF construct prepared-collision root-changed ENDOF
      some OF {: root:fd :}
         [: root r path col COLLIDE-BELOW ;]
         [: root FS:CLOSE-DIR ;] finally
      ENDOF
   ;MATCH ;


\ ---- replay step ---------------------------------------------------

\ A plan's download: its operation and the Dropbox file it installs.
STRUCTURE download-operation
   FIELD id JOURNAL:operation-id
   FIELD source MODEL:remote
;STRUCTURE

: NO-DOWNLOAD ( -- option<download-operation> ) OPTION:NONE ;
: SOME-DOWNLOAD
   ( JOURNAL:operation-id MODEL:remote -- option<download-operation> )
   DOWNLOAD-OPERATION-MAKE OPTION:SOME ;

\ The operation's download, while it is pending.
: DOWNLOAD-OF
   ( JOURNAL:planned-operation -- option<download-operation> )
   JOURNAL-PLANNED--OPERATION:UNMAKE {: id at o s :}
   s PENDING? 0= if NO-DOWNLOAD exit then
   o MATCH MODEL:operation
      create-local-directory OF NO-DOWNLOAD ENDOF
      create-remote-directory OF NO-DOWNLOAD ENDOF
      delete-local-directory OF NO-DOWNLOAD ENDOF
      delete-remote-directory OF NO-DOWNLOAD ENDOF
      create-remote OF drop NO-DOWNLOAD ENDOF
      install-local OF {: src :} id src SOME-DOWNLOAD ENDOF
      preserve-local OF drop NO-DOWNLOAD ENDOF
      replace-local OF drop {: src :} id src SOME-DOWNLOAD ENDOF
      delete-local OF drop NO-DOWNLOAD ENDOF
      preserve-remote OF drop NO-DOWNLOAD ENDOF
      replace-remote OF drop drop NO-DOWNLOAD ENDOF
      delete-remote OF drop NO-DOWNLOAD ENDOF
   ;MATCH ;

\ Rust's pending_download_operation: the plan's first operation not
\ completed that installs a Dropbox file.
: PENDING-DOWNLOAD
   ( JOURNAL:plan-record -- option<download-operation> )
   JOURNAL-PLAN--RECORD:UNMAKE {: id p ops s :}
   ops VEC:COUNT 0 ?do
      ops i VEC:AT @ DOWNLOAD-OF MATCH option
         none OF ENDOF
         some OF OPTION:SOME unloop exit ENDOF
      ;MATCH
   loop
   NO-DOWNLOAD ;

: DOWNLOADS? ( JOURNAL:plan-record -- bool )
   PENDING-DOWNLOAD MATCH option
      none OF false ENDOF
      some OF drop true ENDOF
   ;MATCH ;

: ID-OF ( JOURNAL:plan-record -- JOURNAL:plan-id )
   JOURNAL-PLAN--RECORD:UNMAKE {: id p ops s :} id ;
: PLAN-PATH ( JOURNAL:plan-record -- MODEL:path )
   JOURNAL-PLAN--RECORD:UNMAKE {: id p ops s :} p ;

: PATH-PLAN? ( JOURNAL:plan-record MODEL:path -- bool )
   {: p path :}
   p PLAN-PATH path PATH= ;

: DOWNLOAD-PLAN? ( JOURNAL:plan-record JOURNAL:plan-id -- bool )
   {: p id :}
   p ID-OF JOURNAL:PLAN-ID>N id JOURNAL:PLAN-ID>N =
   p DOWNLOADS? and ;

\ Plan x against plan y by path.
: PLAN-PATH-CMP ( n n ^VEC:vector<JOURNAL:plan-record> -- n )
   {: x:n y:n plans :}
   plans x VEC:AT @ PLAN-PATH plans y VEC:AT @ PLAN-PATH MODEL:PATH-CMP ;

\ The plans' indices sorted by path, which FIND-PATH-PLAN searches.
: PATH-ORDER
   ( ^VEC:vector<JOURNAL:plan-record> ^ARENA:arena -- ^VEC:vector<n> )
   {: plans ar :}
   plans VEC:COUNT [: plans PLAN-PATH-CMP ;] ar STABLE-ORDER ;

: SOME-PLAN
   ( JOURNAL:plan-record bool -- option<JOURNAL:plan-record> )
   {: p ok:bool :}
   ok if p OPTION:SOME exit then
   OPTION:NONE ;

\ The plan by-path's at-th index names.
: PLAN-AT
   ( ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n> n
     -- JOURNAL:plan-record )
   {: plans by-path at:n :}
   plans by-path at VEC:AT @ VEC:AT @ ;

\ The plan at path, by-path ordering the plans as PATH-ORDER does.
: FIND-PATH-PLAN
   ( ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n> MODEL:path
     -- option<JOURNAL:plan-record> )
   {: plans by-path path :}
   0 by-path VEC:COUNT
   [: plans by-path rot PLAN-AT PLAN-PATH path MODEL:PATH-CMP 0 < ;]
   SORT:PARTITION-POINT {: at:n :}
   at by-path VEC:COUNT >= if OPTION:NONE exit then
   plans by-path at PLAN-AT {: p :}
   p p path PATH-PLAN? SOME-PLAN ;

\ The plan of this id if it downloads, among plans sorted by id.
: FIND-DOWNLOAD-PLAN
   ( ^VEC:vector<JOURNAL:plan-record> JOURNAL:plan-id
     -- option<JOURNAL:plan-record> )
   {: plans id :}
   0 plans VEC:COUNT
   [: plans swap VEC:AT @ ID-OF JOURNAL:PLAN-ID>N
      id JOURNAL:PLAN-ID>N < ;]
   SORT:PARTITION-POINT {: at:n :}
   at plans VEC:COUNT >= if OPTION:NONE exit then
   plans at VEC:AT @ {: p :}
   p p id DOWNLOAD-PLAN? SOME-PLAN ;

\ Rust's pending_download_slot_identity, for a root of generation gen
\ and the download's plan.
: SLOT-IDENTITY
   ( n MODEL:path download-operation JOURNAL:plan-id
     -- LOCAL:download-slot-identity )
   {: gen:n path d plan :}
   d DOWNLOAD-OPERATION-UNMAKE {: id src :}
   gen plan JOURNAL:PLAN-ID>N id JOURNAL:OPERATION-ID>N path PATH$ src
   LOCAL:NEW-SLOT-IDENTITY ;

\ Holds the plan until its retry time; Rust accepts every answer.
: BLOCK-UNTIL-RETRY
   ( ^run JOURNAL:plan-id MODEL:blockage ^ARENA:arena -- )
   {: r id why ar :}
   r RUN-JOURNAL @ id why epoch-seconds JOURNAL:BLOCK-RETRY-SECONDS +
   ar JOURNAL:BLOCK-PLAN MATCH JOURNAL:plan-block
      not-found OF ENDOF
      already-completed OF ENDOF
      blocked OF ENDOF
   ;MATCH ;

: BLOCK-FOUND
   ( ^run option<JOURNAL:plan-record> MODEL:blockage ^ARENA:arena -- )
   {: r found why ar :}
   found MATCH option
      none OF ENDOF
      some OF {: p :} r p ID-OF why ar BLOCK-UNTIL-RETRY ENDOF
   ;MATCH ;

\ The plans are sorted by id; by-path is their PATH-ORDER.
: RECORD-BLOCK
   ( ^run ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n>
     REPLAY:replay-blocked ^ARENA:arena -- )
   {: r plans by-path b ar :}
   b MATCH REPLAY:replay-blocked
      stage-destination-occupied OF drop {: id :}
         r plans id FIND-DOWNLOAD-PLAN
         MODEL-BLOCKAGE:STAGE-OCCUPIED ar BLOCK-FOUND
      ENDOF
      local-object OF {: path :}
         r plans by-path path FIND-PATH-PLAN
         MODEL-BLOCKAGE:LOCAL-OBJECT-IN-WAY ar BLOCK-FOUND
      ENDOF
      durable-plan OF drop drop ENDOF
      fresh-observation-required OF drop ENDOF
      download-required OF drop drop ENDOF
      precondition-changed OF drop drop ENDOF
      remote-operation OF drop ENDOF
      remote-pending OF drop ENDOF
      remote-object OF drop ENDOF
      sync-error OF drop drop ENDOF
   ;MATCH ;

: BLOCKS
   ( ^REPLAY:replay-report -- ^VEC:vector<REPLAY:replay-blocked> )
   REPLAY-REPLAY--REPORT:BLOCKED @ ;

\ Rust's record_local_replay_blocks: the plans an occupied stage or a
\ local object blocked are held durably.
: RECORD-LOCAL-BLOCKS
   ( ^run ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n>
     ^REPLAY:replay-report ^ARENA:arena -- )
   {: r plans by-path rep ar :}
   rep BLOCKS {: bs :}
   bs VEC:COUNT 0 ?do
      r plans by-path bs i VEC:AT @ ar RECORD-BLOCK
   loop ;

: FRESH-REQUIRED? ( REPLAY:replay-blocked -- bool )
   MATCH REPLAY:replay-blocked
      durable-plan OF drop drop false ENDOF
      local-object OF drop false ENDOF
      fresh-observation-required OF drop true ENDOF
      download-required OF drop drop false ENDOF
      stage-destination-occupied OF drop drop false ENDOF
      precondition-changed OF drop drop false ENDOF
      remote-operation OF drop false ENDOF
      remote-pending OF drop false ENDOF
      remote-object OF drop false ENDOF
      sync-error OF drop drop false ENDOF
   ;MATCH ;

: ASKS-FRESH? ( ^REPLAY:replay-report -- bool )
   BLOCKS {: bs :}
   bs VEC:COUNT 0 ?do
      bs i VEC:AT @ FRESH-REQUIRED? if true unloop exit then
   loop
   false ;

\ The step's running count: the operations its replays completed, and
\ whether an entry asked for a fresh observation.
STRUCTURE tally DERIVE addr
   FIELD completed n
   FIELD fresh bool
;STRUCTURE

ARENA TALLIES tally

: ADD-COUNT ( ^REPLAY:replay-report ^tally -- )
   {: rep t :}
   rep REPLAY-REPLAY--REPORT:COMPLETED-OPERATIONS @ t TALLY-COMPLETED +!
   rep ASKS-FRESH? if true t TALLY-FRESH ! then ;

\ The step's download, read one at a time; reason is why its fetch blocked;
\ arena holds what one download allocates, reset when it ends.
STRUCTURE download DERIVE addr
   FIELD run ^run
   FIELD root fd
   FIELD generation n
   FIELD plan JOURNAL:plan-record
   FIELD wanted download-operation
   FIELD tally ^tally
   FIELD reason MODEL:blockage
   FIELD arena ^ARENA:arena
;STRUCTURE

ARENA DOWNLOADS download

ENUM download-state DERIVE eq
   asked queued staged blocked installed unrooted ;ENUM
ENUM fetched staged blocked ;ENUM
ENUM answered staged blocked lost ;ENUM
ENUM root-check active changed ;ENUM

: NEW-DOWNLOAD ( ^run fd n ^tally -- ^download )
   {: r root:fd gen:n t :}
   r RUN-ARENA @ DOWNLOADS-NEW {: x :}
   r x DOWNLOAD-RUN ! root x DOWNLOAD-ROOT !
   gen x DOWNLOAD-GENERATION !
   t x DOWNLOAD-TALLY ! r RUN-ARENA @ ARENA:NEW-IN x DOWNLOAD-ARENA !
   x ;

: WANTED-SOURCE ( ^download -- MODEL:remote )
   DOWNLOAD-WANTED @ DOWNLOAD-OPERATION-UNMAKE {: id src :} src ;

\ Whether plan p, pending or blocked, still has a download whose slot
\ binding, for the download's generation, is b.
: LIVE-PLAN-SLOT? ( ^download LOCAL:binding JOURNAL:plan-record -- bool )
   {: x b p :}
   p JOURNAL-PLAN--RECORD:UNMAKE {: id path ops s :}
   s MATCH JOURNAL:plan-status
      pending OF true ENDOF
      blocked OF {: why at:n :} true ENDOF
      completed OF false ENDOF
   ;MATCH 0= if false exit then
   p PENDING-DOWNLOAD MATCH option
      none OF false ENDOF
      some OF {: d :}
         x DOWNLOAD-GENERATION @ path d id SLOT-IDENTITY
         LOCAL:SLOT-BINDING b LOCAL:BINDING=
      ENDOF
   ;MATCH ;

\ Whether the slot of binding b and plan id holds a live plan's
\ download, which no other download's lease may take (replay_pending_at).
: LIVE-SLOT? ( LOCAL:binding n ^download -- bool )
   {: b id:n x :}
   x DOWNLOAD-RUN @ RUN-JOURNAL @ id JOURNAL:>PLAN-ID
   x DOWNLOAD-ARENA @ JOURNAL:PLAN-OF MATCH option
      none OF false ENDOF
      some OF {: p :} x b p LIVE-PLAN-SLOT? ENDOF
   ;MATCH ;

\ The slot the download's partial is kept in, if one can be leased.
: LEASE ( ^download -- option<LOCAL:download-slot-lease> )
   {: x :}
   x DOWNLOAD-PLAN @ {: p :}
   x DOWNLOAD-GENERATION @ p PLAN-PATH x DOWNLOAD-WANTED @ p ID-OF
   SLOT-IDENTITY {: id :}
   x DOWNLOAD-RUN @ STAGING$ id
   [: x LIVE-SLOT? ;] LOCAL:LEASE-DOWNLOAD-SLOT ;

: NO-FETCH ( -- LOCAL:stage-outcome<n> )
   s" " LOCAL-STAGE--OUTCOME:DESTINATION-OCCUPIED ;
: DROP-FETCH ( LOCAL:stage-outcome<n> -- ) drop ;

\ The codes FETCH blocks on, other than DOWNLOAD-BLOCKAGE's.
: FETCH-CONVERTS? ( n n -- bool )
   {: code:n e:n :}
   code LOCAL:E-OCCUPIED = code e REPLAY:LOCAL-OBJECT? or ;

\ The download staged through the lease and 0, or NO-FETCH and the code
\ it threw.
: STAGE
   ( ^download option<LOCAL:download-slot-lease>
     -- LOCAL:stage-outcome<n> n )
   {: x lease :}
   x DOWNLOAD-RUN @ {: r :}
   NO-FETCH [: DROP-FETCH [: r RUN-LINK @ x DOWNLOAD-ROOT @ r ROOT$
         x DOWNLOAD-PLAN @ PLAN-PATH x WANTED-SOURCE lease r STAGING$
         x DOWNLOAD-ARENA @ REPLAY:STAGE-EXACT-DOWNLOAD-AT ;]
      ['] FETCH-CONVERTS? LOCAL:WITH-CONVERTS ;] catch {: code:n :}
   code 0<> if drop NO-FETCH then code ;

: BLOCKED-AS ( MODEL:blockage ^download -- fetched )
   DOWNLOAD-REASON ! construct fetched blocked ;

: STAGED-AS ( LOCAL:stage-outcome<n> ^download -- fetched )
   {: x :}
   MATCH LOCAL:stage-outcome
      staged OF drop construct fetched staged ENDOF
      already-staged OF drop construct fetched staged ENDOF
      content-changed OF drop
         MODEL-BLOCKAGE:DOWNLOAD-VERIFICATION-FAILED x BLOCKED-AS
      ENDOF
      destination-occupied OF drop
         MODEL-BLOCKAGE:STAGE-OCCUPIED x BLOCKED-AS
      ENDOF
   ;MATCH ;

\ Rust's download_block_reason: a code that blocks the path, else
\ rethrown.
: THROWN-AS ( n ^download -- fetched )
   {: code:n x :}
   code LOCAL:E-OCCUPIED = if
      MODEL-BLOCKAGE:STAGE-OCCUPIED x BLOCKED-AS exit
   then
   code FS:ERRNO REPLAY:LOCAL-OBJECT? if
      MODEL-BLOCKAGE:LOCAL-OBJECT-IN-WAY x BLOCKED-AS exit
   then
   code x DOWNLOAD-RUN @ RUN-LINK @ REPLAY:DOWNLOAD-BLOCKAGE
   MATCH option
      none OF code throw ENDOF
      some OF x BLOCKED-AS ENDOF
   ;MATCH ;

\ What STAGE's answer comes to.
: FETCHED-AS ( LOCAL:stage-outcome<n> n ^download -- fetched )
   {: code:n x :}
   code 0= if x STAGED-AS exit then
   DROP-FETCH code x THROWN-AS ;

\ Rust's run_download_job: the download staged, or why it blocks.
: FETCH ( ^download -- fetched )
   {: x :}
   x x LEASE STAGE x FETCHED-AS ;

\ Whether code says the connection was lost before the whole answer came.
: LOST? ( n ^download -- bool )
   {: code:n x :}
   code REPLAY:E-DROPBOX <> if false exit then
   x DOWNLOAD-RUN @ RUN-LINK @ REPLAY-LINK:CLIENT @ DROPBOX:ANSWERED? 0= ;

\ FETCH for a download asked for ahead, whose connection Dropbox may have
\ closed while the answer waited.
: FETCH-ASKED ( ^download -- answered )
   {: x :}
   x x LEASE STAGE {: code:n :}
   code x LOST? if DROP-FETCH construct answered lost exit then
   code x FETCHED-AS MATCH fetched
      staged OF construct answered staged ENDOF
      blocked OF construct answered blocked ENDOF
   ;MATCH ;

\ The download's plan as the journal holds it now: the step's earlier
\ replay may have completed some of its operations.
: CURRENT-PLAN ( ^download -- JOURNAL:plan-record )
   {: x :}
   x DOWNLOAD-RUN @ {: r :}
   x DOWNLOAD-PLAN @ {: p :}
   r RUN-JOURNAL @ p ID-OF x DOWNLOAD-ARENA @ JOURNAL:PLAN-OF
   MATCH option
      none OF
         p PLAN-PATH s" installing download has no journal plan" INVALID
      ENDOF
      some OF ENDOF
   ;MATCH ;

\ A retry ends only once the install completed an operation.
: INSTALL-DONE ( ^REPLAY:replay-report ^run -- )
   {: rep r :}
   rep REPLAY-REPLAY--REPORT:COMPLETED-OPERATIONS @ 0= if exit then
   r RUN-LINK @ REPLAY-LINK:STATUS @ STATUS:COMPLETED ;

\ The staged download installed at once.
: INSTALL ( ^download -- )
   {: x :}
   x DOWNLOAD-RUN @ {: r :}
   x DOWNLOAD-ARENA @ {: ar :}
   ar ARENA:ALLOCATOR 0 [type] JOURNAL:plan-record VEC:NEW {: one :}
   x CURRENT-PLAN one VEC:PUSH !
   r RUN-JOURNAL @ x DOWNLOAD-ROOT @ r ROOT$ one ar
   REPLAY:REPLAY-LOCAL-PLANS-AT {: rep :}
   rep r INSTALL-DONE
   r one one ar PATH-ORDER rep ar RECORD-LOCAL-BLOCKS
   rep x DOWNLOAD-TALLY @ ADD-COUNT ;

: BLOCK ( ^download -- )
   {: x :}
   x DOWNLOAD-RUN @ x DOWNLOAD-PLAN @ ID-OF x DOWNLOAD-REASON @
   x DOWNLOAD-ARENA @ BLOCK-UNTIL-RETRY ;

: ROOT-ACTIVE? ( ^run -- bool )
   {: r :}
   r RUN-JOURNAL @ r ROOT$ LOCAL:CONFIGURED-ROOT-IS-ACTIVE? ;

: ROOT-NOW ( ^download -- root-check )
   DOWNLOAD-RUN @ ROOT-ACTIVE? if
      construct root-check active
   else
      construct root-check changed
   then ;

\ One download, after formal/DownloadExecutor.tla: one asked for ahead
\ whose answer is lost is asked for once more; a staged download is
\ installed only while its root is still the active one; otherwise it
\ stays staged and its plan pending. A blocked one is held; any other
\ failure passes up.
FSM:DEFINE DOWNLOAD-EXECUTOR ( ^download ) download-state fetched
   IN asked  FETCH-ASKED ( answered )
      staged   -  >staged
      blocked  -  >blocked
      lost     -  >queued
   IN queued  FETCH
      staged   -  >staged
      blocked  -  >blocked
   IN staged  ROOT-NOW ( root-check )
      active   -  >installed
      changed  -  >unrooted
   FINAL installed  INSTALL
   FINAL blocked    BLOCK
   FINAL unrooted   -
;DEFINE

\ The step's answer; root-changed is Rust's LocalRootChanged error.
ENUM replay-step
   VARIANT root-changed ;VARIANT
   VARIANT report FIELD completed n FIELD fresh bool ;VARIANT
;ENUM

: UNROOTED ( -- replay-step ) construct replay-step root-changed ;

\ The plans' excluded ones retired and taken out of them.
: RETIRED
   ( ^run ^VEC:vector<JOURNAL:plan-record> ^ARENA:arena -- )
   {: r plans ar :}
   r RUN-JOURNAL @ plans ar REPLAY:RETIRE-EXCLUDED-PLANS ;

: RETIRED-BATCH
   ( ^VEC:vector<JOURNAL:plan-record> ^ARENA:arena ^run -- bool )
   {: plans ar r :}
   r plans ar RETIRED true ;

\ Each excluded blocked plan retired.
: RETIRE-BLOCKED ( ^run -- )
   {: r :}
   r RUN-JOURNAL @ [: JOURNAL:BLOCKED-BATCH ;] [: r RETIRED-BATCH ;]
   r RUN-ARENA @ EACH-BATCH drop ;

: DOWNLOAD-PATH ( REPLAY:replay-blocked -- option<MODEL:path> )
   MATCH REPLAY:replay-blocked
      download-required OF drop OPTION:SOME ENDOF
      durable-plan OF drop drop NO-PATH ENDOF
      local-object OF drop NO-PATH ENDOF
      fresh-observation-required OF drop NO-PATH ENDOF
      stage-destination-occupied OF drop drop NO-PATH ENDOF
      precondition-changed OF drop drop NO-PATH ENDOF
      remote-operation OF drop NO-PATH ENDOF
      remote-pending OF drop NO-PATH ENDOF
      remote-object OF drop NO-PATH ENDOF
      sync-error OF drop drop NO-PATH ENDOF
   ;MATCH ;

\ The entry at index at kept at index w, or its download's path taken
\ to paths; the next free index.
: SET-ASIDE
   ( n ^VEC:vector<REPLAY:replay-blocked> n ^VEC:vector<MODEL:path>
     -- n )
   {: w bs at paths :}
   bs at VEC:AT @ {: b :}
   b DOWNLOAD-PATH MATCH option
      none OF b bs w VEC:AT ! w 1+ ENDOF
      some OF paths VEC:PUSH ! w ENDOF
   ;MATCH ;

\ The paths of the report's download-required entries, taken out of
\ it; the rest keep their order.
: TAKE-DOWNLOADS
   ( ^REPLAY:replay-report ^ARENA:arena -- ^VEC:vector<MODEL:path> )
   {: rep ar :}
   rep BLOCKS {: bs :}
   ar ARENA:ALLOCATOR 0 [type] MODEL:path VEC:NEW {: paths :}
   0 bs VEC:COUNT 0 ?do bs i paths SET-ASIDE loop
   bs swap VEC:RESIZE
   paths ;

: NO-LOCAL-OPERATION ( MODEL:path -- )
   s" pending download blocker has no matching local operation"
   INVALID ;

\ Runs plan p's download d from the state start, asked or queued, until it
\ is installed, blocked or left staged by a changed root; answers its
\ final state.
: EXECUTE-DOWNLOAD
   ( ^download JOURNAL:plan-record download-operation download-state
     -- download-state )
   {: x p d start:download-state :}
   p x DOWNLOAD-PLAN ! d x DOWNLOAD-WANTED !
   start begin x swap DOWNLOAD-EXECUTOR-STEP until ;

: UNROOTED? ( download-state -- bool )
   construct download-state unrooted DOWNLOAD-STATE-EQ ;

: EXECUTE-AT
   ( ^download ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n>
     MODEL:path download-state -- download-state )
   {: x pending by-path path start:download-state :}
   pending by-path path FIND-PATH-PLAN MATCH option
      none OF
         path s" pending download blocker has no matching plan" INVALID
      ENDOF
      some OF {: p :}
         p PENDING-DOWNLOAD MATCH option
            none OF path NO-LOCAL-OPERATION ENDOF
            some OF {: d :} x p d start EXECUTE-DOWNLOAD ENDOF
         ;MATCH
      ENDOF
   ;MATCH ;

\ The download of the pending plan at path, which a download-required
\ entry names, from the state start; answers its final state. by-path is
\ PATH-ORDER's.
: RUN-DOWNLOAD
   ( ^download ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n>
     MODEL:path download-state -- download-state )
   {: x pending by-path path start:download-state :}
   [: x pending by-path path start EXECUTE-AT ;]
   [: x DOWNLOAD-ARENA @ ARENA:RESET ;] finally ;

\ The rev the download at path wants, a string of its plan's; none when
\ EXECUTE-AT will find no such download.
: REV-AT
   ( ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n> MODEL:path
     -- option<DROPBOX:rev> )
   FIND-PATH-PLAN MATCH option
      none OF OPTION:NONE ENDOF
      some OF PENDING-DOWNLOAD MATCH option
         none OF OPTION:NONE ENDOF
         some OF DOWNLOAD-OPERATION-UNMAKE {: id src :}
            src MODEL-REMOTE:UNMAKE {: c v :} v OPTION:SOME
         ENDOF
      ;MATCH ENDOF
   ;MATCH ;

\ Whether there is a download at index at and the client asked for it, the
\ one at index done having just ended.
: ASKED-AHEAD?
   ( n n ^download ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n>
     ^VEC:vector<MODEL:path> -- bool )
   {: at:n done:n x pending by-path paths :}
   at paths VEC:COUNT >= if false exit then
   pending by-path paths at VEC:AT @ REV-AT MATCH option
      none OF false ENDOF
      some OF
         at done - x DOWNLOAD-RUN @ RUN-LINK @ REPLAY-LINK:CLIENT @
         DROPBOX:PREFETCH
      ENDOF
   ;MATCH ;

\ Once the download at index done ended, asks ahead for those after it, in
\ order, from index next, the first not asked for, until the client asks
\ for no more; the first then not asked for.
: ASK-NEXT
   ( n n ^download ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n>
     ^VEC:vector<MODEL:path> -- n )
   {: next:n done:n x pending by-path paths :}
   next done 1+ max
   begin dup done x pending by-path paths ASKED-AHEAD? while 1+ repeat ;

: START-STATE ( bool -- download-state )
   if construct download-state asked else construct download-state queued then ;

\ The downloads in order, the root checked first and again before
\ each install; false: the root changed, and no later download ran. The
\ first is asked for at its turn, so one download meets a dead network.
: RUN-DOWNLOADS
   ( ^download ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n>
     ^VEC:vector<MODEL:path> -- bool )
   {: x pending by-path paths :}
   paths VEC:COUNT 0= if true exit then
   x DOWNLOAD-RUN @ ROOT-ACTIVE? 0= if false exit then
   0 paths VEC:COUNT 0 ?do {: next:n :}
      x pending by-path paths i VEC:AT @ i next < START-STATE RUN-DOWNLOAD
      UNROOTED? if false unloop exit then
      next i x pending by-path paths ASK-NEXT
   loop
   drop true ;

\ The pending plans' local replay with its blocks recorded.
: LOCAL-REPORT
   ( ^run fd ^VEC:vector<JOURNAL:plan-record> ^VEC:vector<n>
     ^ARENA:arena -- ^REPLAY:replay-report )
   {: r root:fd pending by-path ar :}
   r RUN-JOURNAL @ root r ROOT$ pending ar
   REPLAY:REPLAY-LOCAL-PLANS-AT {: rep :}
   r pending by-path rep ar RECORD-LOCAL-BLOCKS
   rep ;

\ A batch of pending plans replayed locally, then its downloads run;
\ false: the root changed.
: LOCAL-BATCH
   ( ^VEC:vector<JOURNAL:plan-record> ^ARENA:arena ^download -- bool )
   {: pending ar x :}
   x DOWNLOAD-RUN @ {: r :}
   r pending ar RETIRED
   pending ar PATH-ORDER {: by-path :}
   r x DOWNLOAD-ROOT @ pending by-path ar LOCAL-REPORT {: rep :}
   rep ar TAKE-DOWNLOADS {: paths :}
   rep x DOWNLOAD-TALLY @ ADD-COUNT
   x pending by-path paths RUN-DOWNLOADS ;

: REMOTE-BATCH
   ( ^VEC:vector<JOURNAL:plan-record> ^ARENA:arena ^run fd ^tally
     -- bool )
   {: pending ar r root:fd t :}
   r RUN-JOURNAL @ r RUN-LINK @ root r ROOT$ r STAGING$ pending ar
   REPLAY:REPLAY-REMOTE-OPERATIONS-AT t ADD-COUNT true ;

\ The pending plans' Dropbox operations, once the root is checked,
\ read afresh: they follow the local replay's completions.
: REMOTE-REPORT ( ^run fd ^tally -- replay-step )
   {: r root:fd t :}
   r ROOT-ACTIVE? 0= if UNROOTED exit then
   r RUN-JOURNAL @ [: JOURNAL:PENDING-BATCH ;]
   [: r root t REMOTE-BATCH ;] r RUN-ARENA @ EACH-BATCH drop
   t TALLY-COMPLETED @ t TALLY-FRESH @ construct replay-step report ;

\ The step below the root's descriptor, of generation gen.
: STEP-AT ( ^run fd n -- replay-step )
   {: r root:fd gen:n :}
   r RUN-ARENA @ TALLIES-NEW {: t :}
   r root gen t NEW-DOWNLOAD {: x :}
   r RUN-JOURNAL @ [: JOURNAL:PENDING-BATCH ;] [: x LOCAL-BATCH ;]
   r RUN-ARENA @ EACH-BATCH 0= if UNROOTED exit then
   r root t REMOTE-REPORT ;

: STEP-BELOW ( ^run fd -- replay-step )
   {: r root:fd :}
   r RUN-JOURNAL @ r RUN-ARENA @ JOURNAL:LOCAL-ROOT-BINDING
   MATCH option
      none OF UNROOTED ENDOF
      some OF JOURNAL-LOCAL--ROOT--RECORD:UNMAKE {: b gen:n :}
         r root gen STEP-AT
      ENDOF
   ;MATCH ;

\ Earlier passes' plans replayed locally, their downloads run in order,
\ then their Dropbox operations; excluded blocked plans are retired first.
: REPLAY-STEP ( ^run -- replay-step )
   {: r :}
   r RETIRE-BLOCKED
   r RUN-JOURNAL @ r ROOT$ LOCAL:OPEN-ACTIVE-ROOT MATCH option
      none OF UNROOTED ENDOF
      some OF {: root:fd :}
         [: r root STEP-BELOW ;]
         [: root FS:CLOSE-DIR ;] finally
      ENDOF
   ;MATCH ;


\ ---- planning ------------------------------------------------------

\ Planning's answer: fresh is Rust's FreshObservationRequired,
\ root-changed its LocalRootChanged.
ENUM pass-event ok fresh root-changed ;ENUM

\ A recorded conflict and its path's key.
STRUCTURE known-conflict
   FIELD key MODEL:key
   FIELD conflict MODEL:conflict
;STRUCTURE

\ batch holds the no-ops and plans not yet recorded; deferred, the keys end to
\ end (starts, each one's offset) of directory deletes awaiting their subtree.
STRUCTURE planning DERIVE addr
   FIELD run ^run
   FIELD pass ^ARENA:arena
   FIELD batch ^ARENA:arena
   FIELD conflicts ^VEC:vector<known-conflict>
   FIELD now n
   FIELD noop-count n
   FIELD planned n
   FIELD conflict-count n
   FIELD held-copies n
   FIELD held n
   FIELD collisions ^VEC:vector<MODEL:key>
   FIELD waiting ^VEC:vector<MODEL:key>
   FIELD noops ^VEC:vector<JOURNAL:path-baseline>
   FIELD plans ^VEC:vector<JOURNAL:path-plan>
   FIELD deferred ^VEC:vector<u8>
   FIELD starts ^VEC:vector<n>
   FIELD answer pass-event
;STRUCTURE

ARENA PLANNINGS planning

: NEW-VECTOR ( ^ARENA:arena width<t> -- ^VEC:vector<t> )
   {: ar w :}
   ar ARENA:ALLOCATOR 0 w VEC:NEW ;

\ Planning records its no-ops and plans this many at a time.
512 constant PLAN-BATCH

: EMPTY-BATCH ( ^planning -- )
   {: pl :}
   pl PLANNING-BATCH @ {: ar :}
   ar [type] JOURNAL:path-baseline NEW-VECTOR pl PLANNING-NOOPS !
   ar [type] JOURNAL:path-plan NEW-VECTOR pl PLANNING-PLANS ! ;

\ Runs q on each index in turn.
: GATHER ( ^VEC:vector<n> [ n -- ] -- )
   {: idx q :}
   idx VEC:COUNT 0 ?do idx i VEC:AT @ q execute loop ;

: CONFLICT-KEY ( known-conflict -- MODEL:key )
   KNOWN-CONFLICT-UNMAKE {: k c :} k ;

: CONFLICT-OF ( known-conflict -- MODEL:conflict )
   KNOWN-CONFLICT-UNMAKE {: k c :} c ;

: KEY-CONFLICT
   ( JOURNAL:conflict-record ^VEC:vector<known-conflict>
     ^ARENA:arena -- )
   {: rec v ar :}
   rec JOURNAL-CONFLICT--RECORD:UNMAKE {: id path c :}
   path ar MODEL:FOLD c KNOWN-CONFLICT-MAKE v VEC:PUSH ! ;

: CONFLICT-CMP ( n n ^VEC:vector<known-conflict> -- n )
   {: x:n y:n v :}
   v x VEC:AT @ CONFLICT-KEY v y VEC:AT @ CONFLICT-KEY MODEL:KEY-CMP ;

\ Rust's conflicts, keyed by path.
: KNOWN-CONFLICTS ( ^run -- ^VEC:vector<known-conflict> )
   {: r :}
   r RUN-ARENA @ {: ar :}
   r RUN-JOURNAL @ ar JOURNAL:CONFLICTS {: recs :}
   ar [type] known-conflict NEW-VECTOR {: v :}
   recs VEC:COUNT 0 ?do recs i VEC:AT @ v ar KEY-CONFLICT loop
   ar [type] known-conflict NEW-VECTOR {: out :}
   v VEC:COUNT [: v CONFLICT-CMP ;] ar STABLE-ORDER
   [: v swap VEC:AT @ out VEC:PUSH ! ;] GATHER
   out ;

\ The run with a child of its arena as its own: the item arena, reset
\ after each known path and released when PLAN-PATHS returns.
: ITEM-RUN ( ^run -- ^run )
   {: r :}
   r RUN-ARENA @ {: ar :}
   ar RUNS-NEW {: v :}
   r @ v !
   ar ARENA:NEW-IN v RUN-ARENA !
   v ;

\ A pass's planning over the known conflicts.
: NEW-PLANNING ( ^run -- ^planning )
   {: r :}
   r RUN-ARENA @ {: ar :}
   ar PLANNINGS-NEW {: pl :}
   ar pl PLANNING-PASS !
   r KNOWN-CONFLICTS pl PLANNING-CONFLICTS !
   ar ARENA:NEW-IN pl PLANNING-BATCH !
   ar [type] MODEL:key NEW-VECTOR pl PLANNING-COLLISIONS !
   ar [type] MODEL:key NEW-VECTOR pl PLANNING-WAITING !
   pl EMPTY-BATCH
   ar [type] u8 NEW-VECTOR pl PLANNING-DEFERRED !
   ar [type] n NEW-VECTOR pl PLANNING-STARTS !
   construct pass-event ok pl PLANNING-ANSWER !
   r ITEM-RUN pl PLANNING-RUN !
   pl ;

: ARENA-OF ( ^planning -- ^ARENA:arena ) PLANNING-RUN @ RUN-ARENA @ ;
\ The arena of all the planning keeps.
: PASS-ARENA ( ^planning -- ^ARENA:arena ) PLANNING-PASS @ ;

\ ---- copies into an arena -----------------------------------------

: COPY-KEY ( MODEL:key ^ARENA:arena -- MODEL:key )
   swap MODEL:KEY>STR swap ARENA:COPY MODEL:>KEY ;

: COPY-PATH ( MODEL:path ^ARENA:arena -- MODEL:path )
   swap MODEL:PATH>STR swap ARENA:COPY MODEL:>PATH ;

: COPY-HASH ( DROPBOX:hash ^ARENA:arena -- DROPBOX:hash )
   swap DROPBOX:HASH>STR swap ARENA:COPY DROPBOX:>HASH ;

: COPY-REV ( DROPBOX:rev ^ARENA:arena -- DROPBOX:rev )
   swap DROPBOX:REV>STR swap ARENA:COPY DROPBOX:>REV ;

: COPY-LOCAL ( MODEL:local ^ARENA:arena -- MODEL:local )
   swap MODEL-LOCAL:UNMAKE swap COPY-HASH MODEL-LOCAL:MAKE ;

: COPY-REMOTE ( MODEL:remote ^ARENA:arena -- MODEL:remote )
   {: rem ar :}
   rem MODEL-REMOTE:UNMAKE {: c v :}
   c ar COPY-HASH v ar COPY-REV MODEL-REMOTE:MAKE ;

: COPY-BASELINE ( MODEL:baseline ^ARENA:arena -- MODEL:baseline )
   {: b ar :}
   b MATCH MODEL:baseline
      absent OF MODEL-BASELINE:ABSENT ENDOF
      present OF ar COPY-REMOTE MODEL-BASELINE:PRESENT ENDOF
      directory OF MODEL-BASELINE:DIRECTORY ENDOF
   ;MATCH ;

: COPY-OPERATION ( MODEL:operation ^ARENA:arena -- MODEL:operation )
   {: op ar :}
   op MATCH MODEL:operation
      create-local-directory OF
         MODEL-OPERATION:CREATE-LOCAL-DIRECTORY
      ENDOF
      create-remote-directory OF
         MODEL-OPERATION:CREATE-REMOTE-DIRECTORY
      ENDOF
      delete-local-directory OF
         MODEL-OPERATION:DELETE-LOCAL-DIRECTORY
      ENDOF
      delete-remote-directory OF
         MODEL-OPERATION:DELETE-REMOTE-DIRECTORY
      ENDOF
      create-remote OF
         ar COPY-HASH MODEL-OPERATION:CREATE-REMOTE
      ENDOF
      install-local OF
         ar COPY-REMOTE MODEL-OPERATION:INSTALL-LOCAL
      ENDOF
      preserve-local OF
         ar COPY-LOCAL MODEL-OPERATION:PRESERVE-LOCAL
      ENDOF
      replace-local OF
         {: rem c :} rem ar COPY-REMOTE c ar COPY-HASH
         MODEL-OPERATION:REPLACE-LOCAL
      ENDOF
      delete-local OF
         ar COPY-HASH MODEL-OPERATION:DELETE-LOCAL
      ENDOF
      preserve-remote OF
         ar COPY-REMOTE MODEL-OPERATION:PRESERVE-REMOTE
      ENDOF
      replace-remote OF
         {: c v :} c ar COPY-HASH v ar COPY-REV
         MODEL-OPERATION:REPLACE-REMOTE
      ENDOF
      delete-remote OF
         ar COPY-REV MODEL-OPERATION:DELETE-REMOTE
      ENDOF
   ;MATCH ;

: COPY-PLAN
   ( JOURNAL:operation-plan ^ARENA:arena -- JOURNAL:operation-plan )
   {: plan ar :}
   plan JOURNAL-OPERATION--PLAN:UNMAKE {: ops :}
   ar [type] MODEL:operation NEW-VECTOR {: out :}
   ops VEC:COUNT 0 ?do
      ops i VEC:AT @ ar COPY-OPERATION out VEC:PUSH !
   loop
   out JOURNAL-OPERATION--PLAN:MAKE ;
: JOURNAL-OF ( ^planning -- JOURNAL:journal )
   PLANNING-RUN @ RUN-JOURNAL @ ;

: FIND-LIVE
   ( ^planning MODEL:key ^ARENA:arena -- option<JOURNAL:plan-record> )
   {: pl k ar :}
   pl JOURNAL-OF k ar JOURNAL:LIVE-PLAN-AT ;

\ The index of the first known conflict at or past the key.
: CONFLICT-FROM ( ^VEC:vector<known-conflict> MODEL:key -- n )
   {: v k :}
   0 v VEC:COUNT
   [: v swap VEC:AT @ CONFLICT-KEY k MODEL:KEY-CMP 0 < ;]
   SORT:PARTITION-POINT ;

\ Whether q accepts a known conflict at the key.
: ANY-AT? ( ^planning MODEL:key [ MODEL:conflict -- bool ] -- bool )
   {: pl k q :}
   pl PLANNING-CONFLICTS @ {: v :}
   v VEC:COUNT v k CONFLICT-FROM ?do
      v i VEC:AT @ CONFLICT-KEY k MODEL:KEY= 0= if
         false unloop exit
      then
      v i VEC:AT @ CONFLICT-OF q execute if true unloop exit then
   loop
   false ;

: ANY-CONFLICT ( MODEL:conflict -- bool ) drop true ;

\ Rust's conflict_paths.contains.
: CONFLICT-AT? ( ^planning MODEL:key -- bool )
   [: ANY-CONFLICT ;] ANY-AT? ;

\ The conflict is recorded at the key.
: CONFLICT-RECORDED? ( ^planning MODEL:key MODEL:conflict -- bool )
   {: pl k c :}
   pl k [: c MODEL:CONFLICT= ;] ANY-AT? ;

\ Whether the key names one of LOCAL's own files: held, never counted.
: OWN-ARTIFACT? ( MODEL:key -- bool )
   MODEL:KEY>STR SPLIT-NAME nip LOCAL:RESERVED-ARTIFACT? ;

\ Rust's blocked_paths.insert.
: HELD+ ( ^planning MODEL:key -- )
   {: pl k :}
   k OWN-ARTIFACT? 0= if 1 pl PLANNING-HELD +! then ;

\ Holds a collision's path and, for the rest of the walk, its subtree.
: HOLD-TREE ( ^planning MODEL:key -- )
   {: pl k :}
   k pl PASS-ARENA COPY-KEY pl PLANNING-COLLISIONS @ VEC:PUSH !
   pl k HELD+ ;

\ Records the batch's no-ops and plans; a path whose live plan was kept is held.
: RECORD-BATCH ( ^planning -- )
   {: pl :}
   pl PLANNING-BATCH @ {: ar :}
   pl JOURNAL-OF pl PLANNING-NOOPS @ pl PLANNING-PLANS @ ar
   JOURNAL:RECORD-RECONCILIATION
   JOURNAL-RECONCILIATION--WRITE:UNMAKE {: noops:n plans:n live :}
   noops pl PLANNING-NOOP-COUNT +!
   plans pl PLANNING-PLANNED +!
   live VEC:COUNT 0 ?do pl live i VEC:AT @ ar MODEL:FOLD HELD+ loop
   ar ARENA:RESET
   pl EMPTY-BATCH ;

: BATCH+ ( ^planning -- )
   {: pl :}
   pl PLANNING-NOOPS @ VEC:COUNT pl PLANNING-PLANS @ VEC:COUNT +
   PLAN-BATCH >= if pl RECORD-BATCH then ;

\ Rust's no-op rule: one that keeps the baseline at a path with no
\ conflict is only counted; any other is recorded.
: ONLY-COUNTED? ( bool ^planning MODEL:key -- bool )
   {: same:bool pl k :}
   same pl k CONFLICT-AT? 0= and ;

: NOOP ( ^planning MODEL:key MODEL:path MODEL:baseline bool -- )
   {: pl k path base same:bool :}
   same pl k ONLY-COUNTED? if
      1 pl PLANNING-NOOP-COUNT +! exit
   then
   pl PLANNING-BATCH @ {: ar :}
   path ar COPY-PATH base ar COPY-BASELINE JOURNAL-PATH--BASELINE:MAKE
   pl PLANNING-NOOPS @ VEC:PUSH !
   pl BATCH+ ;

: BASELINE-OF ( option<JOURNAL:path-baseline> -- MODEL:baseline )
   MATCH option
      none OF MODEL-BASELINE:ABSENT ENDOF
      some OF JOURNAL-PATH--BASELINE:UNMAKE {: p b :} b ENDOF
   ;MATCH ;

: LOCAL-SEEN
   ( option<MODEL:local-record> ^planning MODEL:key ^ARENA:arena
     -- MODEL:observation<MODEL:local> )
   {: lr pl k ar :}
   lr MATCH option
      none OF pl JOURNAL-OF k ar LOCAL-UNOBSERVED ENDOF
      some OF MODEL-LOCAL--RECORD:UNMAKE {: p o :} o ENDOF
   ;MATCH ;

: REMOTE-SEEN
   ( option<MODEL:remote-record> ^planning MODEL:key ^ARENA:arena
     -- MODEL:observation<MODEL:remote> )
   {: rr pl k ar :}
   rr MATCH option
      none OF pl JOURNAL-OF k ar REMOTE-UNOBSERVED ENDOF
      some OF REMOTE-OBSERVATION ENDOF
   ;MATCH ;

: LIVE-PATH ( ^planning MODEL:key ^ARENA:arena -- MODEL:path )
   {: pl k ar :}
   pl k ar FIND-LIVE MATCH option
      none OF
         k MODEL:KEY>STR MODEL:>PATH
         s" canonical path has no display spelling" INVALID
      ENDOF
      some OF PLAN-PATH ENDOF
   ;MATCH ;

: REMOTE-PATH
   ( option<MODEL:remote-record> ^planning MODEL:key ^ARENA:arena
     -- MODEL:path )
   {: rr pl k ar :}
   rr MATCH option
      none OF pl k ar LIVE-PATH ENDOF
      some OF MODEL-REMOTE--RECORD:UNMAKE {: rk p o :} p ENDOF
   ;MATCH ;

\ The baseline's path, else the listing's, else the live plan's.
: CANDIDATE
   ( option<JOURNAL:path-baseline> option<MODEL:remote-record>
     ^planning MODEL:key ^ARENA:arena -- MODEL:path )
   {: br rr pl k ar :}
   br MATCH option
      none OF rr pl k ar REMOTE-PATH ENDOF
      some OF JOURNAL-PATH--BASELINE:UNMAKE {: p b :} p ENDOF
   ;MATCH ;

\ The scan's spelling, else the candidate's with the local spelling of
\ each ancestor the scan observed.
: SHOWN-PATH
   ( MODEL:key option<JOURNAL:path-baseline>
     option<MODEL:local-record> option<MODEL:remote-record>
     ^planning ^ARENA:arena -- MODEL:path )
   {: k br lr rr pl ar :}
   lr MATCH option
      none OF
         pl JOURNAL-OF k br rr pl k ar CANDIDATE ar
         SPELL-WITH-LOCAL-ANCESTORS
      ENDOF
      some OF RECORD-PATH ENDOF
   ;MATCH ;

: DECISION-AT
   ( MODEL:baseline option<MODEL:local-record>
     option<MODEL:remote-record> MODEL:subtree ^planning MODEL:key
     ^ARENA:arena -- MODEL:decision )
   {: base lr rr t pl k ar :}
   base lr pl k ar LOCAL-SEEN rr pl k ar REMOTE-SEEN t
   PLANNER:PLAN ;

\ Rust's baseline_matches_noop.
: KEEPS-BASELINE? ( MODEL:decision MODEL:baseline -- bool )
   {: d base :}
   d MATCH MODEL:decision
      noop OF base MODEL:BASELINE= ENDOF
      operate OF drop false ENDOF
      blocked OF drop false ENDOF
      conflicted OF drop false ENDOF
      collided OF drop false ENDOF
   ;MATCH ;

: NOOP-OF ( MODEL:decision -- option<MODEL:baseline> )
   MATCH MODEL:decision
      noop OF OPTION:SOME ENDOF
      operate OF drop OPTION:NONE ENDOF
      blocked OF drop OPTION:NONE ENDOF
      conflicted OF drop OPTION:NONE ENDOF
      collided OF drop OPTION:NONE ENDOF
   ;MATCH ;

\ More than one local spelling of a key is a collision unless all are
\ unsupported, which infer nothing: the known path's least stands for them.
: CHECK-LOCALS ( MODEL:key n ^planning ^ARENA:arena -- )
   {: k n:n pl ar :}
   n 1 > 0= if exit then
   pl JOURNAL-OF k ar JOURNAL:LOCALS-AT {: v :}
   v UNSUPPORTED-ONLY? if exit then
   v 0 VEC:AT @ v 1 VEC:AT @ COLLISION ;

\ An excluded path is outside synchronization, whatever an older journal
\ holds for it: its omission from the local scan is never a deletion.
: EXCLUDED-KEY? ( MODEL:key -- bool )
   MODEL:KEY>STR MODEL:>PATH MODEL:EXCLUDED? ;

: KNOWN-KEY ( JOURNAL:known-path -- MODEL:key )
   JOURNAL-KNOWN--PATH:UNMAKE {: k br lr n:n rr t live:bool :} k ;

\ The decision at a known path, in ar, once its local rows keep the
\ run rule.
: KNOWN-DECISION
   ( JOURNAL:known-path ^planning ^ARENA:arena -- MODEL:decision )
   {: kp pl ar :}
   kp JOURNAL-KNOWN--PATH:UNMAKE {: k br lr n:n rr t live:bool :}
   k n pl ar CHECK-LOCALS
   br BASELINE-OF lr rr t pl k ar DECISION-AT ;

\ Whether NOOP would only count the decision at the known path: a
\ no-op that keeps the baseline at a key no live plan or conflict holds.
: COUNTED? ( JOURNAL:known-path MODEL:decision ^planning -- bool )
   {: kp d pl :}
   kp JOURNAL-KNOWN--PATH:UNMAKE {: k br lr n:n rr t live:bool :}
   live if false exit then
   d br BASELINE-OF KEEPS-BASELINE? pl k ONLY-COUNTED? ;

\ The decision d at a known path, with the path's spelling, in ar.
: PATH-DECISION-OF
   ( JOURNAL:known-path MODEL:decision ^planning ^ARENA:arena
     -- path-decision )
   {: kp d pl ar :}
   kp JOURNAL-KNOWN--PATH:UNMAKE {: k br lr n:n rr t live:bool :}
   d br BASELINE-OF KEEPS-BASELINE? {: same:bool :}
   k br lr rr pl ar SHOWN-PATH {: path :}
   k path same d PATH-DECISION-MAKE ;

\ Rust's Operations(plan): a decision's operate carries one operation.
: ONE-OPERATION
   ( MODEL:operation ^ARENA:arena -- JOURNAL:operation-plan )
   {: op ar :}
   ar [type] MODEL:operation NEW-VECTOR {: ops :}
   op ops VEC:PUSH !
   ops JOURNAL-OPERATION--PLAN:MAKE ;

\ What a live plan leaves its path's decision: held, settled this pass;
\ superseded, decided afresh; fresh and root-changed, as pass-event's.
ENUM live-step held superseded fresh root-changed ;ENUM

: STATUS-OF ( JOURNAL:plan-record -- JOURNAL:plan-status )
   JOURNAL-PLAN--RECORD:UNMAKE {: id p ops s :} s ;

\ Whether the blockage leaves a conflict's or a collision's copy no place
\ until its retry time: its name or its stage's is taken, or the system
\ refuses it there.
: NO-PLACE? ( MODEL:blockage -- bool )
   MATCH MODEL:blockage
      unsupported-file-size OF false ENDOF
      remote-rejected OF drop false ENDOF
      download-unavailable OF drop false ENDOF
      download-verification-failed OF false ENDOF
      stage-occupied OF true ENDOF
      local-object-in-way OF false ENDOF
      remote-object OF false ENDOF
      conflict-copy-occupied OF true ENDOF
      local-rejected OF true ENDOF
   ;MATCH ;

\ A plan blocked, before its retry time, for want of a copy's place, or by
\ a download or delete the system refused, whose conflict waits as long.
: COPY-WAITS? ( JOURNAL:plan-record n -- bool )
   {: plan now:n :}
   plan STATUS-OF MATCH JOURNAL:plan-status
      pending OF false ENDOF
      blocked OF {: why at:n :} why NO-PLACE? at now > and ENDOF
      completed OF false ENDOF
   ;MATCH ;

\ A blocked plan whose retry time has come.
: DUE? ( JOURNAL:plan-record n -- bool )
   {: plan now:n :}
   plan STATUS-OF MATCH JOURNAL:plan-status
      pending OF false ENDOF
      blocked OF {: why at:n :} at now <= ENDOF
      completed OF false ENDOF
   ;MATCH ;

: SUPERSEDE ( ^planning JOURNAL:plan-record -- )
   {: pl plan :}
   pl JOURNAL-OF plan pl ARENA-OF SUPERSEDE-PENDING-PLAN ;

\ Rust's finish_pending_conflict.
: FINISH-PENDING-CONFLICT
   ( ^planning JOURNAL:plan-record MODEL:conflict -- )
   {: pl plan c :}
   pl JOURNAL-OF plan ID-OF c pl ARENA-OF
   JOURNAL:FINISH-PLAN-WITH-CONFLICT
   MATCH JOURNAL:plan-conflict-completion
      not-found OF
         plan PLAN-PATH
         s" pending plan disappeared before conflict completion" INVALID
      ENDOF
      already-completed OF ENDOF
      recorded OF ENDOF
   ;MATCH ;

: CONFLICT-LOST ( JOURNAL:plan-record -- )
   PLAN-PATH s" blocked conflict lost its pending plan" INVALID ;

: BLOCK-CONFLICT
   ( ^planning JOURNAL:plan-record MODEL:blockage -- )
   {: pl plan why :}
   pl PLANNING-NOW @ JOURNAL:BLOCK-RETRY-SECONDS + {: at:n :}
   pl JOURNAL-OF plan ID-OF why at pl ARENA-OF JOURNAL:BLOCK-PLAN
   MATCH JOURNAL:plan-block
      not-found OF plan CONFLICT-LOST ENDOF
      already-completed OF plan CONFLICT-LOST ENDOF
      blocked OF ENDOF
   ;MATCH ;

: LIVE-COPIES
   ( REPLAY:copy-outcome ^planning MODEL:key JOURNAL:plan-record
     MODEL:conflict -- live-step )
   {: pl k plan c :}
   MATCH REPLAY:copy-outcome
      ready OF
         pl plan c FINISH-PENDING-CONFLICT
         1 pl PLANNING-CONFLICT-COUNT +! construct live-step held
      ENDOF
      blocked OF
         {: why :} pl plan why BLOCK-CONFLICT
         pl k HELD+ construct live-step held
      ENDOF
      source-changed OF construct live-step fresh ENDOF
   ;MATCH ;

\ A live plan's conflict: one whose copy waits is held; a prepared one
\ completes the plan, which settles the path without holding it.
: LIVE-CONFLICT
   ( ^planning MODEL:key MODEL:path JOURNAL:plan-record
     MODEL:conflict -- live-step )
   {: pl k path plan c :}
   plan pl PLANNING-NOW @ COPY-WAITS? if
      pl k HELD+ construct live-step held exit
   then
   pl PLANNING-RUN @ path c PREPARE-CONFLICT MATCH option
      none OF construct live-step root-changed ENDOF
      some OF pl k plan c LIVE-COPIES ENDOF
   ;MATCH ;

\ A recorded remote directory delete rests on an inventory that showed
\ nothing beneath the path; entries there now retire it. Every other
\ block keeps its plan, whose own precondition still guards the replay.
: LIVE-BLOCKED
   ( ^planning MODEL:key JOURNAL:plan-record MODEL:blocked-reason
     -- live-step )
   {: pl k plan why :}
   why MATCH MODEL:blocked-reason
      unknown OF ENDOF
      occupied OF pl plan SUPERSEDE ENDOF
   ;MATCH
   pl k HELD+ construct live-step held ;

: UNBLOCK ( ^planning JOURNAL:plan-record -- )
   {: pl plan :}
   pl JOURNAL-OF plan ID-OF pl ARENA-OF JOURNAL:UNBLOCK-PLAN
   MATCH JOURNAL:plan-unblock
      not-found OF
         plan PLAN-PATH s" due blocked plan disappeared" INVALID
      ENDOF
      not-blocked OF ENDOF
      unblocked OF ENDOF
   ;MATCH ;

\ Whether the operation changes an entry the scan found, which it looks
\ for at its plan's spelling.
: FINDS-LOCAL? ( MODEL:operation -- bool )
   MATCH MODEL:operation
      create-local-directory OF false ENDOF
      create-remote-directory OF false ENDOF
      delete-local-directory OF true ENDOF
      delete-remote-directory OF false ENDOF
      create-remote OF drop false ENDOF
      install-local OF drop false ENDOF
      preserve-local OF drop false ENDOF
      replace-local OF 2drop true ENDOF
      delete-local OF drop true ENDOF
      preserve-remote OF drop false ENDOF
      replace-remote OF 2drop false ENDOF
      delete-remote OF drop false ENDOF
   ;MATCH ;

\ Whether the plan changes a local entry at another spelling than the
\ scan's, where it would find nothing.
: RESPELLED? ( JOURNAL:plan-record MODEL:path MODEL:operation -- bool )
   {: plan path op :}
   op FINDS-LOCAL? 0= if false exit then
   plan path PATH-PLAN? 0= ;

\ A live plan whose remaining operations are the decision's is kept,
\ and pending again once its retry time has come; a respelled one is
\ superseded.
: LIVE-OPERATE
   ( ^planning MODEL:key MODEL:path JOURNAL:plan-record MODEL:operation
     -- live-step )
   {: pl k path plan op :}
   plan op pl ARENA-OF ONE-OPERATION REMAINING-OPERATIONS-MATCH?
   plan path op RESPELLED? 0= and
   0= if pl plan SUPERSEDE construct live-step superseded exit then
   plan pl PLANNING-NOW @ DUE? if pl plan UNBLOCK then
   pl k HELD+ construct live-step held ;

\ reconcile_published's decision at a path a live plan holds.
: LIVE-DECISION
   ( ^planning path-decision JOURNAL:plan-record -- live-step )
   {: pl pd plan :}
   pd PATH-DECISION-UNMAKE {: k path same d :}
   d MATCH MODEL:decision
      noop OF
         drop pl plan SUPERSEDE construct live-step superseded
      ENDOF
      operate OF {: op :} pl k path plan op LIVE-OPERATE ENDOF
      blocked OF {: why :} pl k plan why LIVE-BLOCKED ENDOF
      conflicted OF {: c :} pl k path plan c LIVE-CONFLICT ENDOF
      collided OF
         drop pl plan SUPERSEDE pl k HOLD-TREE construct live-step fresh
      ENDOF
   ;MATCH ;

\ Rust's require_active_local_root, then the plan for recording.
: PUSH-PLAN
   ( ^planning MODEL:path JOURNAL:operation-plan -- pass-event )
   {: pl path plan :}
   pl PLANNING-RUN @ ROOT-ACTIVE? 0= if
      construct pass-event root-changed exit
   then
   pl PLANNING-BATCH @ {: ar :}
   path ar COPY-PATH plan ar COPY-PLAN JOURNAL-PATH--PLAN:MAKE
   pl PLANNING-PLANS @ VEC:PUSH !
   pl BATCH+
   construct pass-event ok ;

: NEW-OPERATE
   ( ^planning MODEL:path MODEL:operation -- pass-event )
   {: pl path op :}
   pl PLANNING-RUN @ path op PREPARE-OPERATION MATCH prepared
      ready OF pl path op pl ARENA-OF ONE-OPERATION PUSH-PLAN ENDOF
      fresh OF construct pass-event fresh ENDOF
      root-changed OF construct pass-event root-changed ENDOF
   ;MATCH ;

\ What is placed: a new conflict's copies, or, of the two sides of a folder
\ collision, the file under its file-copy name.
ENUM subject
   VARIANT conflict FIELD conflict MODEL:conflict ;VARIANT
   VARIANT collision FIELD collision MODEL:collision ;VARIANT
;ENUM

\ A subject being placed, and the planning's answer once it ends.
STRUCTURE placement DERIVE addr
   FIELD planning ^planning
   FIELD key MODEL:key
   FIELD path MODEL:path
   FIELD subject subject
   FIELD reason MODEL:blockage
   FIELD answer pass-event
;STRUCTURE

ARENA PLACEMENTS placement

ENUM placement-state deciding preparing ended ;ENUM
ENUM placement-start recorded early open ;ENUM
ENUM placement-copies placed taken refused changed unrooted ;ENUM

: PLANNING-OF ( ^placement -- ^planning ) PLACEMENT-PLANNING @ ;

\ A block at the key whose retry time has not come.
: EARLY? ( ^planning MODEL:key -- bool )
   {: pl k :}
   pl JOURNAL-OF k pl ARENA-OF JOURNAL:CONFLICT-BLOCK-AT MATCH option
      none OF false ENDOF
      some OF
         JOURNAL-CONFLICT--BLOCK:UNMAKE {: path why at:n :}
         at pl PLANNING-NOW @ >
      ENDOF
   ;MATCH ;

\ A collision is never recorded: its plan settles it.
: RECORDED? ( ^placement -- bool )
   {: x :}
   x PLACEMENT-SUBJECT @ MATCH subject
      conflict OF
         {: c :} x PLANNING-OF x PLACEMENT-KEY @ c CONFLICT-RECORDED?
      ENDOF
      collision OF drop false ENDOF
   ;MATCH ;

: PLACE-START ( ^placement -- placement-start )
   {: x :}
   x RECORDED? if construct placement-start recorded exit then
   x PLANNING-OF x PLACEMENT-KEY @ EARLY? if
      construct placement-start early exit
   then
   construct placement-start open ;

\ A copy without a place waits for its retry time, as taken; any other
\ blockage is refused.
: PLACE-BLOCKED ( MODEL:blockage ^placement -- placement-copies )
   {: why x :}
   why x PLACEMENT-REASON !
   why NO-PLACE? if construct placement-copies taken exit then
   construct placement-copies refused ;

: COPIES-OF
   ( REPLAY:copy-outcome ^placement -- placement-copies )
   {: x :}
   MATCH REPLAY:copy-outcome
      ready OF construct placement-copies placed ENDOF
      blocked OF x PLACE-BLOCKED ENDOF
      source-changed OF construct placement-copies changed ENDOF
   ;MATCH ;

: PLACE-CONFLICT ( MODEL:conflict ^placement -- placement-copies )
   {: c x :}
   x PLANNING-OF PLANNING-RUN @ x PLACEMENT-PATH @ c PREPARE-CONFLICT
   MATCH option
      none OF construct placement-copies unrooted ENDOF
      some OF x COPIES-OF ENDOF
   ;MATCH ;

\ A collision's plan queued places it, unless the root changed.
: PLACE-PLAN ( JOURNAL:operation-plan ^placement -- placement-copies )
   {: plan x :}
   x PLANNING-OF x PLACEMENT-PATH @ plan PUSH-PLAN MATCH pass-event
      ok OF construct placement-copies placed ENDOF
      fresh OF construct placement-copies changed ENDOF
      root-changed OF construct placement-copies unrooted ENDOF
   ;MATCH ;

\ A local file renamed aside leaves its path changed, to be observed again.
: PLACE-COLLISION ( MODEL:collision ^placement -- placement-copies )
   {: col x :}
   x PLANNING-OF PLANNING-RUN @ x PLACEMENT-PATH @ col
   PREPARE-DIRECTORY-COLLISION MATCH prepared-collision
      root-changed OF construct placement-copies unrooted ENDOF
      fresh OF construct placement-copies changed ENDOF
      blocked OF x PLACE-BLOCKED ENDOF
      plan OF x PLACE-PLAN ENDOF
   ;MATCH ;

: PLACE-COPIES ( ^placement -- placement-copies )
   {: x :}
   x PLACEMENT-SUBJECT @ MATCH subject
      conflict OF x PLACE-CONFLICT ENDOF
      collision OF x PLACE-COLLISION ENDOF
   ;MATCH ;

: RECORD-PLACED ( MODEL:conflict ^placement -- )
   {: c x :}
   x PLANNING-OF {: pl :}
   pl JOURNAL-OF x PLACEMENT-PATH @ c pl ARENA-OF
   JOURNAL:RECORD-CONFLICT drop
   1 pl PLANNING-CONFLICT-COUNT +! ;

\ A placed collision is settled by the plan PLACE-PLAN queued.
: RECORD-NEW ( ^placement -- )
   {: x :}
   x PLACEMENT-SUBJECT @ MATCH subject
      conflict OF x RECORD-PLACED ENDOF
      collision OF drop ENDOF
   ;MATCH ;

\ Held for this pass, a collision with its subtree.
: HOLD-NEW ( ^placement -- )
   {: x :}
   x PLANNING-OF {: pl :}
   x PLACEMENT-KEY @ {: k :}
   x PLACEMENT-SUBJECT @ MATCH subject
      conflict OF drop pl k HELD+ 1 pl PLANNING-HELD-COPIES +! ENDOF
      collision OF drop pl k HOLD-TREE ENDOF
   ;MATCH ;

\ Held, and its block left for STALE-BLOCKS to keep.
: WAIT-NEW ( ^placement -- )
   {: x :}
   x HOLD-NEW
   x PLANNING-OF {: pl :}
   x PLACEMENT-KEY @ pl PASS-ARENA COPY-KEY
   pl PLANNING-WAITING @ VEC:PUSH ! ;

\ Held and waiting until an hour from now.
: BLOCK-NEW ( ^placement -- )
   {: x :}
   x PLANNING-OF {: pl :}
   pl PLANNING-NOW @ JOURNAL:BLOCK-RETRY-SECONDS + {: at:n :}
   pl JOURNAL-OF x PLACEMENT-PATH @ x PLACEMENT-REASON @ at pl ARENA-OF
   JOURNAL:BLOCK-NEW-CONFLICT
   x WAIT-NEW ;

\ Held, and left out of the pass.
: STALE-NEW ( ^placement -- )
   {: x :}
   x HOLD-NEW
   construct pass-event fresh x PLACEMENT-ANSWER ! ;

: UNROOT-NEW ( ^placement -- )
   construct pass-event root-changed swap PLACEMENT-ANSWER ! ;

\ One new conflict or folder collision placed, after
\ formal/ConflictPlacement.tla; once STALE-BLOCKS has run, a block is left
\ exactly when the step waited.
FSM:DEFINE CONFLICT-PLACEMENT ( ^placement ) placement-state placement-start
   IN deciding  PLACE-START
      recorded  -         >ended
      early     WAIT-NEW  >ended
      open      -         >preparing
   IN preparing  PLACE-COPIES ( placement-copies )
      placed    RECORD-NEW  >ended
      taken     BLOCK-NEW   >ended
      refused   HOLD-NEW    >ended
      changed   STALE-NEW   >ended
      unrooted  UNROOT-NEW  >ended
   FINAL ended  -
;DEFINE

\ One that waits out a block is held, nothing staged, hashed or renamed.
: PLACE
   ( ^planning MODEL:key MODEL:path subject -- pass-event )
   {: pl k path s :}
   pl ARENA-OF PLACEMENTS-NEW {: x :}
   pl x PLACEMENT-PLANNING !  k x PLACEMENT-KEY !
   path x PLACEMENT-PATH !  s x PLACEMENT-SUBJECT !
   construct pass-event ok x PLACEMENT-ANSWER !
   x construct placement-state deciding CONFLICT-PLACEMENT
   x PLACEMENT-ANSWER @ ;

\ A recorded conflict's copies are the user's to edit, move or delete.
: NEW-CONFLICT
   ( ^planning MODEL:key MODEL:path MODEL:conflict -- pass-event )
   construct subject conflict PLACE ;

: NEW-COLLISION
   ( ^planning MODEL:key MODEL:path MODEL:collision -- pass-event )
   construct subject collision PLACE ;

\ reconcile_published's decision at a path no live plan holds.
: NEW-DECISION ( ^planning path-decision -- pass-event )
   {: pl pd :}
   pd PATH-DECISION-UNMAKE {: k path same d :}
   d MATCH MODEL:decision
      noop OF
         {: base :} pl k path base same NOOP construct pass-event ok
      ENDOF
      operate OF {: op :} pl path op NEW-OPERATE ENDOF
      blocked OF drop pl k HELD+ construct pass-event ok ENDOF
      conflicted OF {: c :} pl k path c NEW-CONFLICT ENDOF
      collided OF {: col :} pl k path col NEW-COLLISION ENDOF
   ;MATCH ;

: AFTER-LIVE ( ^planning path-decision live-step -- pass-event )
   {: pl pd step :}
   step MATCH live-step
      held OF construct pass-event ok ENDOF
      superseded OF pl pd NEW-DECISION ENDOF
      fresh OF construct pass-event fresh ENDOF
      root-changed OF construct pass-event root-changed ENDOF
   ;MATCH ;

: DECISION-KEY ( path-decision -- MODEL:key )
   PATH-DECISION-UNMAKE {: k path same d :} k ;

\ Whether the key is beneath a collision held this pass.
: UNDER-HELD? ( ^planning MODEL:key -- bool )
   {: pl k :}
   pl PLANNING-COLLISIONS @ {: v :}
   v VEC:COUNT 0 ?do
      k v i VEC:AT @ MODEL:BENEATH? if true unloop exit then
   loop
   false ;

\ A path that changed since the scan is left out and the walk goes on, as
\ every path is decided on its own and a collision's subtree is held. fresh
\ is kept as planning's answer, which APPLY gives once the rest is applied.
: LEFT-OUT ( pass-event ^planning -- pass-event )
   {: pl :}
   MATCH pass-event
      ok OF construct pass-event ok ENDOF
      fresh OF
         construct pass-event fresh pl PLANNING-ANSWER !
         construct pass-event ok
      ENDOF
      root-changed OF construct pass-event root-changed ENDOF
   ;MATCH ;

\ A path beneath a held collision is held, its live plan kept; any other
\ decision is acted on: its live plan's step, else a new one.
: DECIDE ( ^planning path-decision -- pass-event )
   {: pl pd :}
   pl pd DECISION-KEY UNDER-HELD? if
      pl pd DECISION-KEY HELD+ construct pass-event ok exit
   then
   pl pd DECISION-KEY pl ARENA-OF FIND-LIVE MATCH option
      none OF pl pd NEW-DECISION ENDOF
      some OF {: plan :} pl pd pl pd plan LIVE-DECISION AFTER-LIVE ENDOF
   ;MATCH pl LEFT-OUT ;

: OK? ( pass-event -- bool )
   MATCH pass-event
      ok OF true ENDOF
      fresh OF false ENDOF
      root-changed OF false ENDOF
   ;MATCH ;

\ ---- the walk ------------------------------------------------------

: DEFER-KEY ( ^planning MODEL:key -- )
   {: pl k :}
   pl PLANNING-DEFERRED @ {: bytes :}
   bytes VEC:COUNT pl PLANNING-STARTS @ VEC:PUSH !
   k MODEL:KEY>STR bytes VEC:APPEND ;

: DEFERRED? ( ^planning -- bool ) PLANNING-STARTS @ VEC:COUNT 0<> ;

\ The key last deferred, a view of deferred's bytes.
: DEFERRED-TOP ( ^planning -- MODEL:key )
   {: pl :}
   pl PLANNING-STARTS @ {: starts :}
   starts starts VEC:COUNT 1- VEC:AT @ {: at:n :}
   pl PLANNING-DEFERRED @ VEC:BYTES str> {: p:^ u:n :}
   p at + u at - >str MODEL:>KEY ;

: DEFERRED-POP ( ^planning -- )
   {: pl :}
   pl PLANNING-STARTS @ {: starts :}
   starts VEC:COUNT 1- {: top:n :}
   pl PLANNING-DEFERRED @ starts top VEC:AT @ VEC:RESIZE
   starts top VEC:RESIZE ;

\ Whether the walk at k is past d's subtree: d is no proper prefix of k followed
\ by a byte up to "/", as is each key beneath d or between d and its subtree.
: PASSED? ( MODEL:key MODEL:key -- bool )
   {: d k :}
   d MODEL:KEY>STR str> {: p:^ u:n :}
   k MODEL:KEY>STR str> {: q:^ v:n :}
   v u <= if true exit then
   p u >str q u >str STR:= 0= if true exit then
   q u + c@ SEPARATOR > ;

\ The deferred key last pushed, read again, popped and decided.
: DECIDE-TOP ( ^planning -- pass-event )
   {: pl :}
   pl ARENA-OF {: ar :}
   pl JOURNAL-OF pl DEFERRED-TOP ar JOURNAL:KNOWN-PATH-AT {: kp :}
   pl DEFERRED-POP
   kp pl ar KNOWN-DECISION {: d :}
   pl kp d pl ar PATH-DECISION-OF DECIDE ;

\ The deferred deletes whose subtrees the walk at k has passed, deepest
\ first; the first answer but ok ends them.
: DECIDE-PASSED ( ^planning MODEL:key -- pass-event )
   {: pl k :}
   begin pl DEFERRED? if pl DEFERRED-TOP k PASSED? else false then while
      pl DECIDE-TOP dup OK? 0= if exit then drop
   repeat
   construct pass-event ok ;

\ The deletes still deferred when the walk ends, deepest first, the item
\ arena reset after each; the first answer but ok ends them.
: DECIDE-REST ( ^planning -- pass-event )
   {: pl :}
   begin pl DEFERRED? while
      pl DECIDE-TOP pl ARENA-OF ARENA:RESET
      dup OK? 0= if exit then drop
   repeat
   construct pass-event ok ;

\ A local directory delete waits on deferred until the walk passes its subtree;
\ a no-op at a key no live plan holds settles now; any other goes to DECIDE.
: FILE-DECISION ( ^planning path-decision bool -- pass-event )
   {: pl pd live:bool :}
   pd PATH-DECISION-UNMAKE {: k path same d :}
   d LOCAL-DIRECTORY-DELETE? if
      pl k DEFER-KEY construct pass-event ok exit
   then
   live if pl pd DECIDE exit then
   d NOOP-OF MATCH option
      none OF pl pd DECIDE ENDOF
      some OF
         {: base :} pl k path base same NOOP construct pass-event ok
      ENDOF
   ;MATCH ;

\ Rust's closure over each known path in reconcile_published, acted on
\ at once: a no-op NOOP would only count is counted.
: DECIDE-KNOWN ( JOURNAL:known-path ^planning -- pass-event )
   {: kp pl :}
   kp JOURNAL-KNOWN--PATH:UNMAKE {: k br lr n:n rr t live:bool :}
   k EXCLUDED-KEY? if construct pass-event ok exit then
   pl ARENA-OF {: ar :}
   kp pl ar KNOWN-DECISION {: d :}
   kp d pl COUNTED? if
      1 pl PLANNING-NOOP-COUNT +! construct pass-event ok exit
   then
   pl kp d pl ar PATH-DECISION-OF live FILE-DECISION ;

\ The walk's visitor at a key: the deferred deletes it has passed, then
\ the key; false once the root changed, that answer kept.
: KNOWN-STEP ( JOURNAL:known-path ^planning -- bool )
   {: kp pl :}
   pl kp KNOWN-KEY DECIDE-PASSED
   dup OK? if drop kp pl DECIDE-KNOWN then
   dup OK? if drop true exit then
   pl PLANNING-ANSWER ! false ;

\ Decides each unsettled key once, in key order, then the deferred deletes; the
\ skipped settled keys are no-ops, as no published scan keeps an excluded one.
: DECIDE-WALK ( ^planning -- pass-event )
   {: pl :}
   pl JOURNAL-OF pl ARENA-OF [: pl KNOWN-STEP ;]
   JOURNAL:EACH-UNSETTLED-PATH pl PLANNING-NOOP-COUNT +!
   pl PLANNING-ANSWER @ MATCH pass-event
      ok OF pl DECIDE-REST ENDOF
      fresh OF pl DECIDE-REST ENDOF
      root-changed OF construct pass-event root-changed ENDOF
   ;MATCH ;

\ Whether this pass left the key waiting.
: WAITING? ( ^planning MODEL:key -- bool )
   {: pl k :}
   pl PLANNING-WAITING @ {: v :}
   v VEC:COUNT 0 ?do
      k v i VEC:AT @ MODEL:KEY= if true unloop exit then
   loop
   false ;

\ A conflict block goes unless this pass left its path waiting; a path
\ placed, refused, held otherwise or no longer in conflict or collision
\ loses it.
: STALE-BLOCKS ( ^planning -- )
   {: pl :}
   pl JOURNAL-OF pl ARENA-OF JOURNAL:CONFLICT-BLOCK-KEYS {: v :}
   v VEC:COUNT 0 ?do
      v i VEC:AT @ {: k :}
      pl k WAITING? 0= if pl JOURNAL-OF k JOURNAL:UNBLOCK-CONFLICT then
   loop ;

\ Whether planning left a path out, so that the pass asks a new scan.
: LEFT? ( ^planning -- bool ) PLANNING-ANSWER @ OK? 0= ;

\ The last batch recorded, then the conflict blocks this pass left. With a
\ path left out they all stay: STALE-BLOCKS would take that path's too.
: RECORD-PLANNING ( ^planning -- )
   {: pl :}
   pl RECORD-BATCH
   pl LEFT? 0= if pl STALE-BLOCKS then ;

\ Every known path decided and prepared, the no-ops and plans recorded a batch
\ at a time; ok though paths were left out, root-changed with the last batch
\ unrecorded.
: PLAN-IN ( ^planning -- pass-event )
   {: pl :}
   epoch-seconds pl PLANNING-NOW !
   pl DECIDE-WALK dup OK? 0= if exit then
   drop pl RECORD-PLANNING construct pass-event ok ;

: PLAN-PATHS ( ^run -- ^planning pass-event )
   NEW-PLANNING {: pl :}
   [: pl PLAN-IN ;] [: pl ARENA-OF ARENA:RELEASE ;] finally {: ev :}
   pl ev ;


\ ---- the pass ------------------------------------------------------

public

\ Rust's ReconcileReport: blocked counts planning's holds, sync-errors
\ the blocked plans of JOURNAL:LIVE-TALLY, which leaves out a folder kept
\ here for the entries it holds.
STRUCTURE report
   FIELD replayed n
   FIELD noops n
   FIELD planned n
   FIELD blocked n
   FIELD sync-errors n
   FIELD conflicts n
   FIELD rested bool
;STRUCTURE

\ Rust's ReconcileOutcome: fresh asks for a new scan at once,
\ root-changed says the configured root is not the journal's.
ENUM outcome
   VARIANT complete FIELD report report ;VARIANT
   VARIANT fresh ;VARIANT
   VARIANT root-changed ;VARIANT
;ENUM

private

\ One pass; each field is set by the state that makes it.
STRUCTURE pass DERIVE addr
   FIELD run ^run
   FIELD recovery str
   FIELD recovered n
   FIELD planning ^planning
   FIELD applied n
   FIELD report report
;STRUCTURE

ARENA PASSES pass

\ The answers of RECOVER and LIST-REMOTE, which never ask a new scan.
ENUM step-event ok root-changed ;ENUM

ENUM pass-state DERIVE eq
   settling recovering observing listing deciding applying
   complete stale unrooted ;ENUM

: JOURNAL@ ( ^pass -- JOURNAL:journal ) PASS-RUN @ RUN-JOURNAL @ ;
: ARENA@ ( ^pass -- ^ARENA:arena ) PASS-RUN @ RUN-ARENA @ ;

\ A case collision's answer before the scan: changed only names a
\ path the scan observes again.
: PUBLISHED-SETTLED ( case-collision-resolution -- pass-event )
   MATCH case-collision-resolution
      none OF construct pass-event ok ENDOF
      renamed OF drop construct pass-event fresh ENDOF
      changed OF drop construct pass-event ok ENDOF
      root-changed OF construct pass-event root-changed ENDOF
   ;MATCH ;

: SCAN-SETTLED ( case-collision-resolution -- pass-event )
   MATCH case-collision-resolution
      none OF construct pass-event ok ENDOF
      renamed OF drop construct pass-event fresh ENDOF
      changed OF drop construct pass-event fresh ENDOF
      root-changed OF construct pass-event root-changed ENDOF
   ;MATCH ;

: RESOLVED ( ^pass -- case-collision-resolution )
   {: x :}
   x JOURNAL@ x PASS-RUN @ ROOT$ x ARENA@ RESOLVE-CASE-COLLISION ;

: SETTLE-PUBLISHED ( ^pass -- pass-event ) RESOLVED PUBLISHED-SETTLED ;

: RECOVER ( ^pass -- step-event )
   {: x :}
   x PASS-RUN @ REPLAY-STEP MATCH replay-step
      root-changed OF construct step-event root-changed ENDOF
      report OF drop x PASS-RECOVERED ! construct step-event ok ENDOF
   ;MATCH ;

: NO-SCAN ( -- LOCAL:scan-publication )
   LOCAL-SCAN--PUBLICATION:ROOT-CHANGED ;
: DROP-SCAN ( LOCAL:scan-publication -- ) drop ;
: SCAN-CONVERTS? ( n n -- bool ) drop LOCAL:E-CHANGED = ;

\ LOCAL:SCAN-AND-PUBLISH of the root under the run's watch and 0, or
\ NO-SCAN and the code it threw.
: SCANNED ( ^pass -- LOCAL:scan-publication n )
   {: x :}
   x PASS-RUN @ {: r :}
   NO-SCAN [: DROP-SCAN [: r RUN-JOURNAL @ r ROOT$ r RUN-WATCH @
         r RUN-ARENA @ LOCAL:SCAN-AND-PUBLISH ;]
      ['] SCAN-CONVERTS? LOCAL:WITH-CONVERTS ;] catch {: code:n :}
   code 0<> if drop NO-SCAN then code ;

: SCAN-OBSERVED ( LOCAL:scan-publication ^pass -- pass-event )
   {: x :}
   MATCH LOCAL:scan-publication
      published OF x RESOLVED SCAN-SETTLED ENDOF
      root-changed OF construct pass-event root-changed ENDOF
   ;MATCH ;

\ A file that changes while it is read asks for a new scan.
: OBSERVE ( ^pass -- pass-event )
   {: x :}
   x SCANNED {: code:n :}
   code 0= if x SCAN-OBSERVED exit then
   DROP-SCAN
   code LOCAL:E-CHANGED = if construct pass-event fresh exit then
   code throw ;

: LIST-REMOTE ( ^pass -- step-event )
   {: x :}
   x PASS-RUN @ {: r :}
   r RUN-LINK @ REPLAY-LINK:ROOT @ r RUN-ARENA @ NEW-LISTING-ROOT
   {: root :}
   r RUN-JOURNAL @ r RUN-LINK @ root r RUN-ARENA @ REFRESH-INVENTORY
   r ROOT-ACTIVE? if construct step-event ok exit then
   construct step-event root-changed ;

: PLAN ( ^pass -- pass-event )
   {: x :}
   x PASS-RUN @ PLAN-PATHS {: pl ev :}
   pl x PASS-PLANNING ! ev ;

\ The keys held, LOCAL's own files not counted.
: HELD-COUNT ( ^pass -- n ) PASS-PLANNING @ PLANNING-HELD @ ;

: REPLAYED ( ^pass -- n )
   {: x :}
   x PASS-RECOVERED @ x PASS-APPLIED @ + ;

\ True with no replay, plan, conflict, held copy, collision or live plan that
\ LIVE-TALLY counts.
: RESTED? ( bool ^pass -- bool )
   {: live:bool x :}
   x PASS-PLANNING @ {: pl :}
   x REPLAYED 0= pl PLANNING-PLANNED @ 0= and
   pl PLANNING-CONFLICT-COUNT @ 0= and
   pl PLANNING-HELD-COPIES @ 0= and
   pl PLANNING-COLLISIONS @ VEC:COUNT 0= and live 0= and ;

\ Sync errors are the plans the pass leaves blocked, as LIVE-TALLY counts.
: FILL-REPORT ( ^pass -- )
   {: x :}
   x PASS-PLANNING @ {: pl :}
   x JOURNAL@ JOURNAL:LIVE-TALLY {: live:n stuck:n :}
   x REPLAYED pl PLANNING-NOOP-COUNT @ pl PLANNING-PLANNED @
   x HELD-COUNT stuck pl PLANNING-CONFLICT-COUNT @
   live 0<> x RESTED? RECONCILE-REPORT:MAKE x PASS-REPORT ! ;

: RETAINED? ( DROPBOX:hash ^VEC:vector<DROPBOX:hash> -- bool )
   {: h:DROPBOX:hash kept :}
   kept VEC:COUNT 0 ?do
      kept i VEC:AT @ h DROPBOX:HASH= if true unloop exit then
   loop
   false ;

\ ---- stage retirement

: NO-SOURCE ( -- option<MODEL:remote> ) OPTION:NONE ;

\ The Dropbox file the operation installs or installed, whatever its
\ status: its verified stage may lie beside its target.
: INSTALLED-SOURCE ( JOURNAL:planned-operation -- option<MODEL:remote> )
   JOURNAL-PLANNED--OPERATION:UNMAKE {: id at o s :}
   o MATCH MODEL:operation
      create-local-directory OF NO-SOURCE ENDOF
      create-remote-directory OF NO-SOURCE ENDOF
      delete-local-directory OF NO-SOURCE ENDOF
      delete-remote-directory OF NO-SOURCE ENDOF
      create-remote OF drop NO-SOURCE ENDOF
      install-local OF OPTION:SOME ENDOF
      preserve-local OF drop NO-SOURCE ENDOF
      replace-local OF drop OPTION:SOME ENDOF
      delete-local OF drop NO-SOURCE ENDOF
      preserve-remote OF drop NO-SOURCE ENDOF
      replace-remote OF drop drop NO-SOURCE ENDOF
      delete-remote OF drop NO-SOURCE ENDOF
   ;MATCH ;

: SOURCE-CONTENT ( MODEL:remote -- DROPBOX:hash )
   MODEL-REMOTE:UNMAKE {: c v :} c ;

\ Whether one of the plan's operations installs content c.
: INSTALLS? ( JOURNAL:plan-record DROPBOX:hash -- bool )
   {: p c :}
   p JOURNAL-PLAN--RECORD:UNMAKE {: id path ops s :}
   ops VEC:COUNT 0 ?do
      ops i VEC:AT @ INSTALLED-SOURCE MATCH option
         none OF ENDOF
         some OF
            SOURCE-CONTENT c DROPBOX:HASH= if true unloop exit then
         ENDOF
      ;MATCH
   loop
   false ;

\ Whether the live plan at path, spelled as path is, installs content
\ c: the stage of both is one file, that plan's now.
: LIVE-HOLDS? ( ^run MODEL:path DROPBOX:hash ^ARENA:arena -- bool )
   {: r path c ar :}
   r RUN-JOURNAL @ path ar MODEL:FOLD ar JOURNAL:LIVE-PLAN-AT
   MATCH option
      none OF false ENDOF
      some OF {: p :} p path PATH-PLAN? p c INSTALLS? and ENDOF
   ;MATCH ;

\ The first failed retirement at path this pass is logged, with errno
\ e; logged, in arena ar, holds the paths logged.
: RETIRE-FAILED ( ^VEC:vector<str> MODEL:path n ^ARENA:arena -- )
   {: logged path e:n ar :}
   path MODEL:PATH>STR {: t:str :}
   logged VEC:COUNT 0 ?do
      logged i VEC:AT @ t STR:= if unloop exit then
   loop
   t ar ARENA:COPY logged VEC:PUSH !
   LOG:WARN s" reconcile" LOG:LINE
   s" could not retire the verified download stage of `" LOG:TEXT+
   t LOG:TEXT+ s" `, errno " LOG:TEXT+ e LOG:INT+ LOG:;LINE ;

\ Whether path's stage of content c is settled: held by the live plan
\ at path, or absent. A conflict copy's record of it whose key is held
\ keeps it unsettled, and so does a failure, for the next pass.
: STAGE-SETTLED?
   ( fd ^run ^VEC:vector<str> MODEL:path DROPBOX:hash ^ARENA:arena
     -- bool )
   {: root:fd r logged path c:DROPBOX:hash ar :}
   r path c ar LIVE-HOLDS? if true exit then
   r RUN-JOURNAL @ path c JOURNAL:COPY-STAGE-HELD? if false exit then
   root r ROOT$ path MODEL:PATH>STR c ar
   LOCAL:RETIRE-DOWNLOAD-STAGE MATCH LOCAL:stage-retirement
      absent OF true ENDOF
      failed OF {: e:n :}
         logged path e r RUN-ARENA @ RETIRE-FAILED false
      ENDOF
   ;MATCH ;

\ The completed plan's stages retired; its id joins settled, the plans
\ to forget, once each of them is settled.
: RETIRE-STAGES-OF
   ( fd ^run ^VEC:vector<str> ^VEC:vector<JOURNAL:plan-id>
     JOURNAL:plan-record ^ARENA:arena -- )
   {: root:fd r logged settled p ar :}
   p JOURNAL-PLAN--RECORD:UNMAKE {: id path ops s :}
   true ops VEC:COUNT 0 ?do
      ops i VEC:AT @ INSTALLED-SOURCE MATCH option
         none OF ENDOF
         some OF {: src :}
            root r logged path src SOURCE-CONTENT ar STAGE-SETTLED? and
         ENDOF
      ;MATCH
   loop
   if id settled VEC:PUSH ! then ;

\ A conflict copy's recorded stage that nothing may install any more,
\ removed, then forgotten once settled.
: COPY-STAGE-RETIRED
   ( fd ^run ^VEC:vector<str> JOURNAL:copy-stage ^ARENA:arena -- )
   {: root:fd r logged s ar :}
   s JOURNAL-COPY--STAGE:UNMAKE {: target c:DROPBOX:hash k :}
   root r logged target c ar STAGE-SETTLED?
   if r RUN-JOURNAL @ target c JOURNAL:FORGET-COPY-STAGE then ;

\ The batch's plans whose stages are settled are forgotten together,
\ after the last stage: a stop before then leaves plans whose stages the
\ next pass finds absent, so it forgets them.
: RETIRE-BATCH
   ( ^VEC:vector<JOURNAL:plan-record> ^ARENA:arena fd ^run
     ^VEC:vector<str> ^ARENA:arena -- bool )
   {: done ar root:fd r logged each :}
   ar [type] JOURNAL:plan-id NEW-VECTOR {: settled :}
   done VEC:COUNT 0 ?do
      root r logged settled done i VEC:AT @ each RETIRE-STAGES-OF
      each ARENA:RESET
   loop
   r RUN-JOURNAL @ settled JOURNAL:FORGET-COMPLETED
   true ;

: RETIRE-ROOTED ( fd ^run -- )
   {: root:fd r :}
   r RUN-ARENA @ [type] str NEW-VECTOR {: logged :}
   r RUN-ARENA @ ARENA:NEW-IN {: each :}
   r RUN-JOURNAL @ [: JOURNAL:DOWNLOADED-BATCH ;]
   [: root r logged each RETIRE-BATCH ;] r RUN-ARENA @ EACH-BATCH drop
   r RUN-JOURNAL @ r RUN-ARENA @ JOURNAL:UNHELD-COPY-STAGES {: copies :}
   copies VEC:COUNT 0 ?do
      root r logged copies i VEC:AT @ each COPY-STAGE-RETIRED
      each ARENA:RESET
   loop
   each ARENA:RELEASE ;

\ Each completed download plan's verified stages removed, unless a live
\ plan holds the same path and content, then the plan forgotten with its
\ batch; a stage a held conflict copy's record names stays, and its plan
\ with it; so too each conflict copy's recorded stage that nothing may
\ install any more, then its record. A plan or stage whose retirement
\ failed stays for the next pass, as all do while the configured root is
\ not the active one.
: RETIRE-STAGES ( ^run -- )
   {: r :}
   r RUN-JOURNAL @ r ROOT$ LOCAL:OPEN-ACTIVE-ROOT MATCH option
      none OF ENDOF
      some OF {: root:fd :}
         [: root r RETIRE-ROOTED ;] [: root FS:CLOSE-DIR ;] finally
      ENDOF
   ;MATCH ;

\ The ended downloads' stages and the uploads' copies that no live plan
\ needs. It runs only once planning has recorded its plans and every
\ transfer of the pass has ended: RECOVER and APPLY run each to its end,
\ one at a time, so no download holds a stage now. An upload's end is
\ committed before its copy goes, so a stop between the two leaves only a
\ copy for a later pass to remove. The journal is pruned of ended plans last.
: REMOVE-COPIES ( ^pass -- )
   {: x :}
   x PASS-RUN @ RETIRE-STAGES
   x JOURNAL@ x ARENA@ JOURNAL:PENDING-UPLOAD-CONTENT {: kept :}
   x PASS-RUN @ STAGING$ [: kept RETAINED? ;] x ARENA@
   LOCAL:REMOVE-UNREFERENCED-UPLOAD-STAGES drop
   x JOURNAL@ JOURNAL:PRUNE-COMPLETED-WORK drop ;

\ fresh when a replayed plan went stale or planning left a path out. The
\ copies go either way: while a file is written during every pass none
\ completes, and even a pass that replays and records nothing may leave
\ one, of a file that changed as it was staged or of a plan it dropped.
: APPLY ( ^pass -- pass-event )
   {: x :}
   x PASS-RUN @ REPLAY-STEP MATCH replay-step
      root-changed OF construct pass-event root-changed ENDOF
      report OF {: n fresh:bool :}
         n x PASS-APPLIED !
         x REMOVE-COPIES
         fresh x PASS-PLANNING @ LEFT? or if
            construct pass-event fresh
         else
            construct pass-event ok
         then
      ENDOF
   ;MATCH ;

\ Rust's reconcile_published after its last replay, APPLY having removed
\ the copies and pruned the journal: the expired recovery payloads
\ removed, the report filled.
: FINISH ( ^pass -- )
   {: x :}
   x JOURNAL@ x PASS-RECOVERY @ REPLAY:PRUNE-COMPLETED-RECOVERIES drop
   x FILL-REPORT ;

\ One pass, after formal/SyncPass.tla. A pass that ends early leaves the
\ journal's plans for the next pass to replay.
FSM:DEFINE SYNC-PASS ( ^pass ) pass-state pass-event
   IN settling  SETTLE-PUBLISHED
      ok            -  >recovering
      fresh         -  >stale
      root-changed  -  >unrooted
   IN recovering  RECOVER ( step-event )
      ok            -  >observing
      root-changed  -  >unrooted
   IN observing  OBSERVE
      ok            -  >listing
      fresh         -  >stale
      root-changed  -  >unrooted
   IN listing  LIST-REMOTE ( step-event )
      ok            -  >deciding
      root-changed  -  >unrooted
   IN deciding  PLAN
      ok            -  >applying
      fresh         -  >stale
      root-changed  -  >unrooted
   IN applying  APPLY
      ok            -  >complete
      fresh         -  >stale
      root-changed  -  >unrooted
   FINAL complete  FINISH
   FINAL stale     -
   FINAL unrooted  -
;DEFINE

: NEW-RUN
   ( JOURNAL:journal ^REPLAY:link ^LOCAL:watch str str ^ARENA:arena
     -- ^run )
   {: j l w root:str staging:str ar :}
   ar RUNS-NEW {: r :}
   j r RUN-JOURNAL ! l r RUN-LINK ! w r RUN-WATCH !
   root r RUN-ROOT ! staging r RUN-STAGING ! ar r RUN-ARENA !
   r ;

\ SYNC-PASS stops only in a final state.
: ANSWER ( pass-state ^pass -- outcome )
   {: s x :}
   s construct pass-state complete PASS-STATE-EQ if
      x PASS-REPORT @ construct outcome complete exit
   then
   s construct pass-state stale PASS-STATE-EQ if
      construct outcome fresh exit
   then
   construct outcome root-changed ;

public

\ Rust's reconcile_once: replays the plans of earlier passes,
\ publishes both complete inventories and plans every known path once;
\ the local scan runs under the watch, which outlives the pass.
: PASS
   ( JOURNAL:journal ^REPLAY:link ^LOCAL:watch str str str ^ARENA:arena
     -- outcome )
   {: j l w root:str staging:str recovery:str ar :}
   j l w root staging ar NEW-RUN {: r :}
   ar PASSES-NEW {: x :}
   r x PASS-RUN ! recovery x PASS-RECOVERY !
   construct pass-state settling
   begin x swap SYNC-PASS-STEP until
   x ANSWER ;

;package
