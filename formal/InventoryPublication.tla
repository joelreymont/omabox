------------------------ MODULE InventoryPublication ------------------------

EXTENDS FiniteSets, TLC

Scenarios == {
    "DeltaSuccess", "DeltaFailure",
    "ResetSuccess", "ResetFailure",
    "FreshSuccess", "FreshFailure", "FreshReset"
}
FreshScenarios == {"FreshSuccess", "FreshFailure", "FreshReset"}
SuccessScenarios == {"DeltaSuccess", "ResetSuccess", "FreshSuccess"}
Modes == {"None", "Delta", "Full"}
Phases == {
    "Waiting", "DeltaFirst", "DeltaSecond",
    "FullFirst", "FullSecond", "Ready",
    "Done", "Failed", "Crashed"
}
Paths == {"A", "B", "C"}
\* The path no delta or listing here names.
Omitted == "C"
NoCursor == "NoCursor"
Cursors == {NoCursor, "C0", "C1"}

\* base is the durable inventory the finished operations left, before the
\* publication.
VARIABLES
    scenario, mode, phase, buffered, durable, cursor, validated, committed,
    base

vars ==
    <<scenario, mode, phase, buffered, durable, cursor, validated, committed,
      base>>

InitialInventory == IF scenario \in FreshScenarios THEN {} ELSE {"A"}
InitialCursor == IF scenario \in FreshScenarios THEN NoCursor ELSE "C0"

FinalInventory ==
    CASE scenario = "FreshSuccess" -> {"A", "B"}
      [] scenario \in {"DeltaSuccess", "ResetSuccess"} -> {"B"}
      [] OTHER -> InitialInventory

\* A delta changes only what it names; a full listing replaces every entry.
Published(inventory, held) ==
    IF mode = "Delta"
    THEN inventory \cup (held \cap {Omitted})
    ELSE inventory

Init ==
    /\ scenario \in Scenarios
    /\ mode = "None"
    /\ phase = "Waiting"
    /\ buffered = {}
    /\ durable = InitialInventory
    /\ cursor = InitialCursor
    /\ validated = FALSE
    /\ committed = FALSE
    /\ base = InitialInventory

\* Between listings, a finished operation on Dropbox enters or removes its
\* path.
Finish(p) ==
    /\ phase = "Waiting"
    /\ durable' \in {durable \cup {p}, durable \ {p}}
    /\ base' = durable'
    /\ UNCHANGED
        <<scenario, mode, phase, buffered, cursor, validated, committed>>

Start ==
    /\ phase = "Waiting"
    /\ ~ committed
    /\ buffered' = {}
    /\ validated' = FALSE
    /\ IF scenario \in FreshScenarios
       THEN /\ mode' = "Full"
            /\ phase' = "FullFirst"
       ELSE /\ mode' = "Delta"
            /\ phase' = "DeltaFirst"
    /\ UNCHANGED <<scenario, durable, cursor, committed, base>>

ReadDeltaFirst ==
    /\ phase = "DeltaFirst"
    /\ scenario \in {"DeltaSuccess", "DeltaFailure"}
    /\ buffered' = {}
    /\ phase' = "DeltaSecond"
    /\ UNCHANGED
        <<scenario, mode, durable, cursor, validated, committed, base>>

ReadDeltaLast ==
    /\ phase = "DeltaSecond"
    /\ scenario = "DeltaSuccess"
    /\ buffered' = {"B"}
    /\ validated' = TRUE
    /\ phase' = "Ready"
    /\ UNCHANGED <<scenario, mode, durable, cursor, committed, base>>

FailDelta ==
    /\ phase = "DeltaSecond"
    /\ scenario = "DeltaFailure"
    /\ phase' = "Failed"
    /\ UNCHANGED
        <<scenario, mode, buffered, durable, cursor, validated, committed,
          base>>

ObserveReset ==
    /\ phase = "DeltaFirst"
    /\ scenario \in {"ResetSuccess", "ResetFailure"}
    /\ mode' = "Full"
    /\ phase' = "FullFirst"
    /\ buffered' = {}
    /\ validated' = FALSE
    /\ UNCHANGED <<scenario, durable, cursor, committed, base>>

ReadFullFirst ==
    /\ phase = "FullFirst"
    /\ buffered' = {"B"}
    /\ phase' = "FullSecond"
    /\ UNCHANGED
        <<scenario, mode, durable, cursor, validated, committed, base>>

ReadFullLast ==
    /\ phase = "FullSecond"
    /\ scenario \in {"ResetSuccess", "FreshSuccess"}
    /\ buffered' = FinalInventory
    /\ validated' = TRUE
    /\ phase' = "Ready"
    /\ UNCHANGED <<scenario, mode, durable, cursor, committed, base>>

FailFull ==
    /\ phase = "FullSecond"
    /\ scenario \in {"ResetFailure", "FreshFailure"}
    /\ phase' = "Failed"
    /\ UNCHANGED
        <<scenario, mode, buffered, durable, cursor, validated, committed,
          base>>

RejectFreshReset ==
    /\ phase = "FullSecond"
    /\ scenario = "FreshReset"
    /\ phase' = "Failed"
    /\ UNCHANGED
        <<scenario, mode, buffered, durable, cursor, validated, committed,
          base>>

Publish ==
    /\ phase = "Ready"
    /\ scenario \in SuccessScenarios
    /\ validated
    /\ durable' = Published(buffered, durable)
    /\ cursor' = "C1"
    /\ committed' = TRUE
    /\ phase' = "Done"
    /\ UNCHANGED <<scenario, mode, buffered, validated, base>>

Crash ==
    /\ phase \in {
        "DeltaFirst", "DeltaSecond", "FullFirst", "FullSecond", "Ready"
       }
    /\ phase' = "Crashed"
    /\ UNCHANGED
        <<scenario, mode, buffered, durable, cursor, validated, committed,
          base>>

Retry ==
    /\ phase \in {"Failed", "Crashed"}
    /\ mode' = "None"
    /\ phase' = "Waiting"
    /\ buffered' = {}
    /\ validated' = FALSE
    /\ UNCHANGED <<scenario, durable, cursor, committed, base>>

\* The steps INVENTORY-PUBLICATION's lines take. The listing's reads and
\* failures, a crash, a retry and a finished operation happen outside them.
Run == Start \/ ObserveReset \/ Publish

Next ==
    \/ Run
    \/ \E p \in Paths : Finish(p)
    \/ ReadDeltaFirst
    \/ ReadDeltaLast
    \/ FailDelta
    \/ ReadFullFirst
    \/ ReadFullLast
    \/ FailFull
    \/ RejectFreshReset
    \/ Crash
    \/ Retry

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ scenario \in Scenarios
    /\ mode \in Modes
    /\ phase \in Phases
    /\ buffered \in SUBSET Paths
    /\ durable \in SUBSET Paths
    /\ cursor \in Cursors
    /\ validated \in BOOLEAN
    /\ committed \in BOOLEAN
    /\ base \in SUBSET Paths

DurablePairIsAtomic ==
    \/ /\ durable = base
       /\ cursor = InitialCursor
    \/ /\ scenario \in SuccessScenarios
       /\ committed
       /\ durable = Published(FinalInventory, base)
       /\ cursor = "C1"

IncompleteAttemptIsInvisible ==
    ~ committed =>
        /\ durable = base
        /\ cursor = InitialCursor

PublicationRequiresValidation ==
    committed =>
        /\ validated
        /\ phase = "Done"
        /\ scenario \in SuccessScenarios

FailureAndCrashPreserveSnapshot ==
    phase \in {"Failed", "Crashed"} =>
        /\ durable = base
        /\ cursor = InitialCursor

DeletionRequiresCompletePublication ==
    base \ durable # {} => committed

DeltaKeepsWhatItOmits ==
    committed /\ mode = "Delta" => (Omitted \in base <=> Omitted \in durable)

=============================================================================
