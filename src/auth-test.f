\ auth-test.f - AUTH's store and load on a recording store SECRET:STORE!
\ binds before any SECRET call, so no case reaches the keyring or the
\ session bus. Five cases BIND the store that runs a program, with
\ PROGRAM a path in the suite's scratch directory, then bind the
\ recording store again: Rust's exact arguments and the exact record
\ STORE writes to a `#!/bin/sh` fake's stdin; Rust's arguments for a
\ lookup, the record LOAD decodes from a fake's stdout on exit 0, and a
\ miss on exit 1 and on SIGKILL; a program that does not exist, which
\ STORE and LOAD cannot start; a lookup's output of 8192 bytes or more,
\ and of more than a pipe holds; and a store's exit 3, and its exit 1
\ before reading a value larger than a pipe holds, each logged once. On
\ the recording store: a refused access and an unanswered service
\ answering unavailable, and a configuration failure passed up;
\ a store SECRET:WRITE fails with each code it throws, passed up;
\ a malformed record, one cut off, and one not UTF-8; a wrongly typed
\ version, a repeated one, and one out of u8's range; a token STORE
\ cannot write as UTF-8; a record of 8191 bytes read back, one of 8192
\ bytes or more, written or read; and version 2. Each refusal's log
\ line is captured in TMPDIR, checked to be one line with its text and
\ not the word sentinel, and removed. The credential file and the
\ directory store BIND-FOR binds, which BIND calls with
\ CREDENTIALS_DIRECTORY's value, as the test cannot set it: a record
\ WRITE-FILE writes to a new owner-only file that LOAD reads back
\ from the file dropbox-credentials-v1 of the bound directory; a
\ WRITE-FILE onto an existing file, refused and logged, leaving its
\ bytes; a directory without the file loaded as unavailable; a file of
\ 8192 bytes or more refused; unset or empty, the store that runs a
\ program; and a path where no directory is, logged, binding a store
\ whose LOAD answers unavailable and whose STORE throws SECRET:E-ACCESS.
\ SECRET binds the directory store at a process's first directory bind
\ only, so the no-directory case runs before it and the directory cases
\ then share that store, binding no other until the last.
\ A login's URL for RFC 7636's example verifier, written out by
\ dropbox-sdk 0.20.3's rules, and two STARTs' verifiers.
\ Run from the repository root: hb --load src/auth-test.f </dev/null
require src/lib/arena.f
require src/lib/span.f
require src/lib/string.f
require src/lib/fmt.f
require src/lib/test/assert.f
require src/lib/test/stderr.f
require src/lib/fs.f
require src/lib/fs-mutate.f
require src/lib/secret.f
require src/lib/vector.f
require src/journal.f
require src/auth.f

\ AUTH reopened: a case reads CAP and the lookup's variants, sets
\ PROGRAM and calls AUTHORIZE-URL.
package AUTH
private

16384 constant ROOM
ROOM BUFFER: HELD          \ the record READ answers, or WRITE took
variable HELD-U
TYPED-VARIABLE PRESENT bool
false PRESENT !
variable READ-CODE         \ READ throws it when nonzero
variable WRITE-CODE        \ WRITE throws it when nonzero
variable WRITES

9000 constant FILLER-U
FILLER-U BUFFER: FILLER
variable TOKEN-U           \ the bytes of FILLER a too-large token takes
\ The bytes a default pipe holds at most: 16 pages of 64 KiB.
1048576 constant PIPE-MOST

PATH-CAP BUFFER: DIR       variable DIR-U
PATH-CAP BUFFER: LOG-PATH  variable LOG-PATH-U
TYPED-VARIABLE AR ^ARENA:arena    \ captured logs, scratch paths and their bytes

TYPED-VARIABLE ACTION [ -- ]


\ ---- the recording store ------------------------------------------

: REC-READ ( str str ^VEC:vector<u8> -- bool )
   {: s:str a:str dest :}
   READ-CODE @ 0<> if READ-CODE @ throw then
   PRESENT @ 0= if false exit then
   HELD HELD-U @ >str dest VEC:APPEND
   true ;

: REC-WRITE ( str str str -- )
   {: s:str a:str vs:str :}
   vs str> {: v:^ vu:n :}
   WRITE-CODE @ 0<> if WRITE-CODE @ throw then
   v HELD vu BYTE-COPY vu HELD-U !
   1 WRITES +! ;

: REC-ERASE ( str str -- bool ) {: s:str a:str :} false ;

\ Binds the recording store, in place of the one BIND binds.
: RECORDING ( -- )
   [: REC-READ ;] [: REC-WRITE ;] [: REC-ERASE ;] SECRET:STORE! ;
RECORDING

: FILL-FILLER ( -- ) FILLER-U 0 ?do [char] x FILLER i + c! loop ;
FILL-FILLER


\ ---- helpers ------------------------------------------------------

\ The store holds the record, and READ finds it.
: HOLD ( str -- )
   str> {: r:^ ru:n :}
   r HELD ru BYTE-COPY ru HELD-U !
   true PRESENT ! 0 READ-CODE ! ;

: BINDING ( -- JOURNAL:dropbox-binding )
   s" account-id" s" namespace-id" s" /Root"
   JOURNAL-DROPBOX--BINDING:MAKE ;

: STORE-TOKEN ( str -- ) {: t:str :} BINDING t STORE ;

: DROP-LOOKUP ( lookup -- ) drop ;

: LOADS ( -- ) [: LOAD DROP-LOOKUP ;] ARENA:WITH ;

: TOO-LONG ( -- ) FILLER TOKEN-U @ >str STORE-TOKEN ;

: UNAVAILABLE ( lookup -- bool )
   MATCH lookup
      found OF drop drop false ENDOF
      unavailable OF true ENDOF
   ;MATCH ;

: CHECK-FOUND ( JOURNAL:dropbox-binding str -- )
   {: b token:str :}
   b JOURNAL-DROPBOX--BINDING:UNMAKE {: a:str n:str r:str :}
   s" account" a T$=
   s" namespace" n T$=
   s" /Root" r T$=
   s" lookup-token" token T$= ;

: FOUND ( lookup -- )
   MATCH lookup
      found OF CHECK-FOUND ENDOF
      unavailable OF false TTRUE ENDOF
   ;MATCH ;


\ The action throws want with fd 2 sent to LOG-PATH, which then holds
\ one line with the text and no sentinel, and is removed.
: LOGGED ( [ -- ] n str -- )
   {: want t:str :}
   ACTION !
   ACTION @ LOG-PATH LOG-PATH-U @ >str AR @ STDERR:CAPTURING
   {: code:n e:str :}
   code want T=
   e 10 STR:COUNT-CHAR 1 T=
   e t STR:CONTAINS? TTRUE
   e s" sentinel" STR:CONTAINS? TFALSE ;

: SCRATCH-OPEN ( -- )
   s" auth-test" FS:MKTEMP-DIR str> {: d:^ du :}
   d DIR du BYTE-COPY du DIR-U !
   d LOG-PATH du BYTE-COPY
   s" /stderr.txt" str> {: f:^ fu :}
   f LOG-PATH du + fu BYTE-COPY
   du fu + LOG-PATH-U ! ;

: SCRATCH-CLOSE ( -- ) DIR DIR-U @ >str FS:REMOVE-TREE ;


\ ---- the program ----------------------------------------------------

\ DIR/name, in AR.
: UNDER ( str -- str )
   str> {: n:^ nu:n :}
   DIR-U @ 1+ nu + {: pu:n :}
   AR @ pu ARENA:ALLOC drop {: p:^ :}
   DIR p DIR-U @ BYTE-COPY
   [char] / p DIR-U @ + c!
   n p DIR-U @ 1+ + nu BYTE-COPY
   p pu >str ;

\ DIR/name now holds the text.
: HOLDS ( str str -- )
   {: n:str t:str :}
   n UNDER t FS:WRITE-ALL ;

\ DIR/name's bytes, in the arena.
: TAKEN ( str -- str )
   UNDER {: p:str :}
   AR @ ROOM ARENA:ALLOC {: d:^ du:n :}
   p d du FS:READ-ALL {: got:n :}
   d got >str ;

\ An executable script DIR/name holding the body, which STORE and LOAD
\ then run.
: RUNS ( str str -- )
   {: n:str b:str :}
   n UNDER {: p:str :}
   p b FS:WRITE-ALL
   p FS:CHMOD-X
   p PROGRAM ! BIND ;

\ Rust's store fake: its arguments to $0.args, its stdin to $0.stdin.
: STORE-FAKE ( -- str )
   s\" #!/bin/sh\nprintf '%s\\n' \"$@\" > \"$0.args\"\ncat > \"$0.stdin\"\n" ;

\ Rust's lookup fake, whose output and status the case holds in
\ $0.out and $0.status.
: LOOKUP-FAKE ( -- str )
   s\" #!/bin/sh\nprintf '%s\\n' \"$@\" > \"$0.args\"\ncat \"$0.out\"\nexit \"$(cat \"$0.status\")\"\n" ;

: ATTRIBUTES ( -- str )
   s\" application\norg.omarchy.omabox\nkind\ndropbox-credentials-v1\n" ;

\ The verb's lines, then the attributes', in the arena.
: ARGUMENTS ( str -- str )
   str> {: v:^ vu:n :}
   ATTRIBUTES str> {: t:^ tu:n :}
   AR @ vu tu + ARENA:ALLOC {: d:^ du:n :}
   v d vu BYTE-COPY
   t d vu + tu BYTE-COPY
   d du >str ;


\ ---- the cases ----------------------------------------------------

: SECRET-TOOL-STORE-USES-FIXED-ARGUMENTS-AND-EXACT-JSON-STDIN ( -- )
   s" secret_tool_store_uses_fixed_arguments_and_exact_json_stdin" T-LABEL
   s" store-fake" STORE-FAKE RUNS
   s" credential-stdin-sentinel" STORE-TOKEN
   s" store-fake.args" TAKEN
   s\" store\n--label=Omabox Dropbox credentials\n" ARGUMENTS T$=
   s" store-fake.stdin" TAKEN
   s\" {\"version\":1,\"refresh_token\":\"credential-stdin-sentinel\",\"account_id\":\"account-id\",\"root_namespace_id\":\"namespace-id\",\"remote_root\":\"/Root\"}"
   T$=
   RECORDING ;

: SECRET-TOOL-LOOKUP-DECODES-RECORD-AND-PRESERVES-NONZERO-STATUS
   ( ^ARENA:arena -- )
   {: ar :}
   s" secret_tool_lookup_decodes_record_and_preserves_nonzero_status"
   T-LABEL
   s" lookup-fake.out"
   s\" {\"version\":1,\"refresh_token\":\"lookup-token\",\"account_id\":\"account\",\"root_namespace_id\":\"namespace\",\"remote_root\":\"/Root\"}"
   HOLDS
   s" lookup-fake.status" s" 0" HOLDS
   s" lookup-fake" LOOKUP-FAKE RUNS
   ar LOAD FOUND
   s" lookup-fake.args" TAKEN s\" lookup\n" ARGUMENTS T$=
   s" lookup-fake.status" s" 1" HOLDS
   ar LOAD UNAVAILABLE TTRUE
   s" killed-fake" s\" #!/bin/sh\nkill -9 $$\n" RUNS
   ar LOAD UNAVAILABLE TTRUE
   RECORDING
   SECRET:E-ACCESS READ-CODE !
   ar LOAD UNAVAILABLE TTRUE
   SECRET:E-UNAVAILABLE READ-CODE !
   ar LOAD UNAVAILABLE TTRUE
   SECRET:E-CONFIG READ-CODE !
   [: LOADS ;] SECRET:E-CONFIG TTHROWSQ
   0 READ-CODE ! ;

: SECRET-TOOL-PARSER-DIAGNOSTICS-DO-NOT-ECHO-OUTPUT ( -- )
   s" secret_tool_parser_diagnostics_do_not_echo_output" T-LABEL
   s\" {\"refresh_token\":\"parser-output-secret-sentinel\",BROKEN" HOLD
   [: LOADS ;] E-JSON
   s" invalid Omabox Dropbox credential record: credential JSON syntax error"
   LOGGED
   \ Cut after a key: one cut inside a string logs syntax (see REFUSED).
   s\" {\"version\":1,\"refresh_token\":\"cut-sentinel\",\"account_id\":" HOLD
   [: LOADS ;] E-JSON s" credential JSON end-of-input error" LOGGED
   s\" {\"version\":1,\"refresh_token\":\"utf8-sentinel\xFF\",\"account_id\":\"account\",\"root_namespace_id\":\"namespace\",\"remote_root\":\"\"}"
   HOLD
   [: LOADS ;] E-UTF8
   s" the credential store returned an invalid Omabox Dropbox credential encoding"
   LOGGED ;

: SECRET-TOOL-DATA-ERROR-DIAGNOSTICS-DO-NOT-ECHO-OUTPUT ( -- )
   s" secret_tool_data_error_diagnostics_do_not_echo_output" T-LABEL
   s\" {\"version\":\"typed-field-secret-sentinel\",\"refresh_token\":\"token\",\"account_id\":\"account\",\"root_namespace_id\":\"namespace\",\"remote_root\":\"\"}"
   HOLD
   [: LOADS ;] E-JSON s" credential JSON data error" LOGGED
   s\" {\"version\":1,\"refresh_token\":\"repeat-sentinel\",\"account_id\":\"account\",\"root_namespace_id\":\"namespace\",\"remote_root\":\"\",\"version\":1}"
   HOLD
   [: LOADS ;] E-JSON s" credential JSON data error" LOGGED
   s\" {\"version\":256,\"refresh_token\":\"range-sentinel\",\"account_id\":\"account\",\"root_namespace_id\":\"namespace\",\"remote_root\":\"\"}"
   HOLD
   [: LOADS ;] E-JSON s" credential JSON data error" LOGGED
   s\" {\"version\":-1,\"refresh_token\":\"sign-sentinel\",\"account_id\":\"account\",\"root_namespace_id\":\"namespace\",\"remote_root\":\"\"}"
   HOLD
   [: LOADS ;] E-JSON s" credential JSON data error" LOGGED
   [: s\" token-sentinel\xFF" STORE-TOKEN ;] E-JSON
   s" invalid Omabox Dropbox credential record: credential JSON data error"
   LOGGED ;

\ STORE's bound, where an empty token gives the record's other bytes,
\ and the CAP - 1 bytes it wrote LOAD finds; then LOAD's bound, at CAP
\ bytes and at CAP + 1.
: CREDENTIAL-OF-8192-BYTES-OR-MORE-IS-TOO-LARGE ( -- )
   s" credential_of_8192_bytes_or_more_is_too_large" T-LABEL
   s" " STORE-TOKEN HELD-U @ {: other:n :}
   0 WRITES !
   FILLER CAP 1- other - >str STORE-TOKEN
   WRITES @ 1 T=
   HELD-U @ CAP 1- T=
   true PRESENT ! 0 READ-CODE !
   [: LOAD UNAVAILABLE ;] ARENA:WITH TFALSE
   CAP other - TOKEN-U !
   [: TOO-LONG ;] E-TOO-LARGE s" exceeds the supported size" LOGGED
   FILLER-U TOKEN-U !
   [: TOO-LONG ;] E-TOO-LARGE s" exceeds the supported size" LOGGED
   WRITES @ 1 T=
   FILLER CAP >str HOLD
   [: LOADS ;] E-TOO-LARGE s" exceeds the supported size" LOGGED
   FILLER CAP 1+ >str HOLD
   [: LOADS ;] E-TOO-LARGE s" exceeds the supported size" LOGGED ;

: MISSING-SECRET-TOOL-COULD-NOT-START ( -- )
   s" missing_secret_tool_could_not_start" T-LABEL
   s" absent" UNDER PROGRAM ! BIND
   [: s" absent-sentinel" STORE-TOKEN ;] SECRET:E-CONFIG
   s" credential operation `store Dropbox credential` could not start" LOGGED
   [: LOADS ;] SECRET:E-CONFIG
   s" credential operation `load Dropbox credential` could not start" LOGGED
   RECORDING ;

\ At CAP bytes LOAD refuses the output, past CAP the store does, and
\ past any pipe's capacity the lookup still ends.
: SECRET-TOOL-OUTPUT-OF-8192-BYTES-OR-MORE-IS-TOO-LARGE ( -- )
   s" secret_tool_output_of_8192_bytes_or_more_is_too_large" T-LABEL
   s" large-fake.status" s" 0" HOLDS
   s" large-fake" LOOKUP-FAKE RUNS
   s" large-fake.out" FILLER CAP >str HOLDS
   [: LOADS ;] E-TOO-LARGE s" exceeds the supported size" LOGGED
   s" large-fake.out" FILLER CAP 1+ >str HOLDS
   [: LOADS ;] E-TOO-LARGE s" exceeds the supported size" LOGGED
   s" large-fake.out" UNDER {: o:str :}
   PIPE-MOST FILLER-U / 1+ 0 ?do o FILLER FILLER-U >str FS:APPEND-FILE loop
   [: LOADS ;] E-TOO-LARGE s" exceeds the supported size" LOGGED
   RECORDING ;

: STORED-CREDENTIAL-VERSION-2-IS-UNSUPPORTED ( -- )
   s" stored_credential_version_2_is_unsupported" T-LABEL
   s\" {\"version\":2,\"refresh_token\":\"version-sentinel\",\"account_id\":\"account\",\"root_namespace_id\":\"namespace\",\"remote_root\":\"/Root\"}"
   HOLD
   [: LOADS ;] E-VERSION
   s" the credential store returned unsupported Omabox credential version 2"
   LOGGED ;

\ A store's exit 3, and its exit 1 before reading a value no pipe holds,
\ are logged once as failed. Each code the recording store's WRITE throws
\ is rethrown unlogged, and the store keeps no record.
: STORE-FAILURE-NAMES-THE-CREDENTIAL-OPERATION ( -- )
   s" store_failure_names_the_credential_operation" T-LABEL
   s" failing-fake" s\" #!/bin/sh\ncat >/dev/null\nexit 3\n" RUNS
   [: s" exit-sentinel" STORE-TOKEN ;] SECRET:E-ACCESS
   s" credential operation `store Dropbox credential` failed" LOGGED
   s" unread-fake" s\" #!/bin/sh\nexit 1\n" RUNS
   [: SERVICE ACCOUNT AR @ PIPE-MOST 1+ ARENA:ALLOC >str SECRET:WRITE ;]
   SECRET:E-ACCESS
   s" credential operation `store Dropbox credential` failed" LOGGED
   RECORDING
   0 WRITES !
   SECRET:E-CONFIG WRITE-CODE !
   [: s" config-sentinel" STORE-TOKEN ;] SECRET:E-CONFIG TTHROWSQ
   SECRET:E-ACCESS WRITE-CODE !
   [: s" access-sentinel" STORE-TOKEN ;] SECRET:E-ACCESS TTHROWSQ
   SECRET:E-UNAVAILABLE WRITE-CODE !
   [: s" unavailable-sentinel" STORE-TOKEN ;] SECRET:E-UNAVAILABLE TTHROWSQ
   0 WRITE-CODE !
   WRITES @ 0 T= ;


\ ---- the credential file and the directory store --------------------

: ITEM$ ( -- str ) s" dropbox-credentials-v1" ;

TYPED-VARIABLE TARGET str    \ the path a LOGGED action takes

\ DIR/name, a new directory.
: SUBDIR ( str -- str ) UNDER {: d:str :} d FS:MAKE-DIR d ;

\ DIR/name/dropbox-credentials-v1, in AR.
: ITEM-IN ( str -- str )
   str> {: n:^ nu:n :}
   ITEM$ str> {: i:^ iu:n :}
   nu 1+ iu + {: u:n :}
   AR @ u ARENA:ALLOC drop {: p:^ :}
   n p nu BYTE-COPY
   [char] / p nu + c!
   i p nu 1+ + iu BYTE-COPY
   p u >str UNDER ;

\ The binding BINDING makes and the token.
: CHECK-STORED ( JOURNAL:dropbox-binding str -- )
   {: b token:str :}
   b JOURNAL-DROPBOX--BINDING:UNMAKE {: a:str n:str r:str :}
   s" account-id" a T$=
   s" namespace-id" n T$=
   s" /Root" r T$=
   s" file-token" token T$= ;

: STORED-FOUND ( lookup -- )
   MATCH lookup
      found OF CHECK-STORED ENDOF
      unavailable OF false TTRUE ENDOF
   ;MATCH ;

: WRITE-FILE-WRITES-WHAT-THE-DIRECTORY-STORE-LOADS ( ^ARENA:arena -- )
   {: ar :}
   s" write_file_writes_what_the_directory_store_loads" T-LABEL
   s" creds" SUBDIR {: d:str :}
   s" creds" ITEM-IN {: p:str :}
   BINDING s" file-token" p WRITE-FILE
   \ The umask applies: no group or other bits, the owner's read and write.
   p FS:STAT-MODE {: m:n :}
   m $3F and 0 T=
   m $180 and $180 T=
   d BIND-FOR
   ar LOAD STORED-FOUND ;

: WRITE-FILE-REFUSES-AN-EXISTING-FILE ( -- )
   s" write_file_refuses_an_existing_file" T-LABEL
   s" existing" UNDER TARGET !
   s" existing" s" existing-bytes" HOLDS
   [: BINDING s" overwrite-sentinel" TARGET @ WRITE-FILE ;] SECRET:E-ACCESS
   s" credential operation `store Dropbox credential` failed on" LOGGED
   s" existing" TAKEN s" existing-bytes" T$= ;

: A-DIRECTORY-WITHOUT-THE-FILE-LOADS-UNAVAILABLE ( ^ARENA:arena -- )
   {: ar :}
   s" a_directory_without_the_file_loads_unavailable" T-LABEL
   s" creds" ITEM-IN FS:REMOVE-FILE
   ar LOAD UNAVAILABLE TTRUE ;

: A-CREDENTIAL-FILE-OF-8192-BYTES-OR-MORE-IS-TOO-LARGE ( -- )
   s" a_credential_file_of_8192_bytes_or_more_is_too_large" T-LABEL
   s" creds" ITEM-IN {: p:str :}
   p FILLER CAP >str FS:WRITE-ALL
   [: LOADS ;] E-TOO-LARGE s" exceeds the supported size" LOGGED
   p FILLER CAP 1+ >str FS:WRITE-ALL
   [: LOADS ;] E-TOO-LARGE s" exceeds the supported size" LOGGED ;

\ The directory store bound, then unset or empty: BIND-FOR binds the
\ store that runs PROGRAM.
: CREDENTIALS-DIRECTORY-CHOOSES-THE-DIRECTORY-STORE ( ^ARENA:arena -- )
   {: ar :}
   s" credentials_directory_chooses_the_directory_store" T-LABEL
   s" creds" ITEM-IN {: p:str :}
   p FS:REMOVE-FILE
   BINDING s" file-token" p WRITE-FILE
   s" env-fake.out"
   s\" {\"version\":1,\"refresh_token\":\"lookup-token\",\"account_id\":\"account\",\"root_namespace_id\":\"namespace\",\"remote_root\":\"/Root\"}"
   HOLDS
   s" env-fake.status" s" 0" HOLDS
   s" env-fake" UNDER {: f:str :}
   f LOOKUP-FAKE FS:WRITE-ALL f FS:CHMOD-X f PROGRAM !
   ar LOAD STORED-FOUND
   NULL-PTR 0 >str BIND-FOR
   ar LOAD FOUND
   RECORDING
   s" " BIND-FOR
   ar LOAD FOUND
   RECORDING ;

: NO-DIRECTORY-BINDS-A-REFUSING-STORE ( ^ARENA:arena -- )
   {: ar :}
   s" no_directory_binds_a_refusing_store" T-LABEL
   s" no-such-dir" UNDER TARGET !
   [: TARGET @ BIND-FOR ;] 0 s" no directory is there" LOGGED
   ar LOAD UNAVAILABLE TTRUE
   [: s" refused-sentinel" STORE-TOKEN ;] SECRET:E-ACCESS TTHROWSQ
   RECORDING ;


\ RFC 7636 appendix B's verifier and its challenge. The key holds a
\ space, a byte form_urlencoded encodes and one it keeps.
: FIXED-URL ( ^ARENA:arena -- )
   {: ar :}
   s" app-key 1~*" s" dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
   ar AUTHORIZE-URL
   s" https://www.dropbox.com/oauth2/authorize?response_type=code&client_id=app-key+1%7E*&token_access_type=offline&scope=account_info.read+files.metadata.read+files.content.read+files.content.write&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"
   T$= ;

: PKCE-AUTHORIZATION-USES-OFFLINE-CODE-FLOW ( ^ARENA:arena -- )
   {: ar :}
   s" pkce_authorization_uses_offline_code_flow" T-LABEL
   ar FIXED-URL
   s" app-key" ar START {: p :}
   p URL s" app-key" p VERIFIER ar AUTHORIZE-URL T$= ;

: URL-SAFE? ( n -- bool )
   {: b:n :}
   b STR:ALNUM? b [char] - = or b [char] _ = or ;

: PROOF-SHAPE ( str -- )
   str> {: v:^ u:n :}
   u 43 T=
   u 0 ?do v i + c@ URL-SAFE? TTRUE loop ;

: START-DRAWS-A-FRESH-VERIFIER ( ^ARENA:arena -- )
   {: ar :}
   s" start_draws_a_fresh_verifier" T-LABEL
   s" app-key" ar START {: a :}
   s" app-key" ar START {: b :}
   a VERIFIER PROOF-SHAPE
   b VERIFIER PROOF-SHAPE
   a VERIFIER b VERIFIER STR:= TFALSE ;


: CASES ( ^ARENA:arena -- )
   {: ar :}
   SECRET-TOOL-STORE-USES-FIXED-ARGUMENTS-AND-EXACT-JSON-STDIN
   ar SECRET-TOOL-LOOKUP-DECODES-RECORD-AND-PRESERVES-NONZERO-STATUS
   SECRET-TOOL-PARSER-DIAGNOSTICS-DO-NOT-ECHO-OUTPUT
   SECRET-TOOL-DATA-ERROR-DIAGNOSTICS-DO-NOT-ECHO-OUTPUT
   CREDENTIAL-OF-8192-BYTES-OR-MORE-IS-TOO-LARGE
   MISSING-SECRET-TOOL-COULD-NOT-START
   SECRET-TOOL-OUTPUT-OF-8192-BYTES-OR-MORE-IS-TOO-LARGE
   STORED-CREDENTIAL-VERSION-2-IS-UNSUPPORTED
   STORE-FAILURE-NAMES-THE-CREDENTIAL-OPERATION
   ar NO-DIRECTORY-BINDS-A-REFUSING-STORE
   ar WRITE-FILE-WRITES-WHAT-THE-DIRECTORY-STORE-LOADS
   WRITE-FILE-REFUSES-AN-EXISTING-FILE
   ar A-DIRECTORY-WITHOUT-THE-FILE-LOADS-UNAVAILABLE
   A-CREDENTIAL-FILE-OF-8192-BYTES-OR-MORE-IS-TOO-LARGE
   ar CREDENTIALS-DIRECTORY-CHOOSES-THE-DIRECTORY-STORE
   ar PKCE-AUTHORIZATION-USES-OFFLINE-CODE-FLOW
   ar START-DRAWS-A-FRESH-VERIFIER ;


: TESTS ( -- )
   T-RESET
   SCRATCH-OPEN
   ARENA:NEW {: ar :}
   ar AR !
   [: ar CASES ;] [: ar ARENA:RELEASE SCRATCH-CLOSE ;] finally
   s" auth-test: " type T-CASES FMT:.INT s"  checks" type cr
   T-REPORT ;

TESTS

;package
