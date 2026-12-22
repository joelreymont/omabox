-------------------------- MODULE MutationLifecycle --------------------------

EXTENDS TLC

\* One path's replacement or delete, as src/local.f makes it. attempt is
\* where one run of INSTALL-REPLACEMENT is: Idle, outside it or before
\* PUT-BACK; Ready, past PUT-BACK; Moved, between its two renames. A crash
\* stands for a failure that ends the pass too.

Kinds == {"Replace", "Delete"}
JournalStates == {"None", "Pending", "Blocked", "Completed"}
Targets == {"Old", "Absent", "Desired", "Changed"}
Guards == {"Empty", "Old"}
Stages == {"Missing", "Verified"}
Baselines == {"Old", "Desired", "Absent"}
Runners == {"Stopped", "Running"}
Attempts == {"Idle", "Ready", "Moved"}
NoKind == "NoKind"

VARIABLES
    journal, kind, target, guard, stage, baseline, effectConfirmed,
    desiredFromVerifiedStage, runner, attempt

vars ==
    <<journal, kind, target, guard, stage, baseline, effectConfirmed,
      desiredFromVerifiedStage, runner, attempt>>

Init ==
    /\ journal = "None"
    /\ kind = NoKind
    /\ target = "Old"
    /\ guard = "Empty"
    /\ stage = "Missing"
    /\ baseline = "Old"
    /\ effectConfirmed = FALSE
    /\ desiredFromVerifiedStage = FALSE
    /\ runner = "Stopped"
    /\ attempt = "Idle"

Start ==
    /\ runner = "Stopped"
    /\ runner' = "Running"
    /\ UNCHANGED
        <<journal, kind, target, guard, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, attempt>>

\* A plan is made of a file a scan read as the baseline has it.
RecordPlan(nextKind) ==
    /\ runner = "Running"
    /\ journal = "None"
    /\ target = "Old"
    /\ nextKind \in Kinds
    /\ journal' = "Pending"
    /\ kind' = nextKind
    /\ UNCHANGED
        <<target, guard, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner, attempt>>

\* PUT-BACK, first of each run of INSTALL-REPLACEMENT: a file an earlier
\* one left at its guard goes back to its name, unless an entry is there.
PutBack ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Replace"
    /\ attempt = "Idle"
    /\ target # "Desired"
    /\ attempt' = "Ready"
    /\ IF target = "Absent" /\ guard = "Old"
          THEN /\ target' = "Old"
               /\ guard' = "Empty"
          ELSE UNCHANGED <<target, guard>>
    /\ UNCHANGED
        <<journal, kind, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner>>

\* The install answers that a download is required; the install runs again
\* once it is staged.
StageReplacement ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Replace"
    /\ attempt = "Ready"
    /\ stage = "Missing"
    /\ ~ effectConfirmed
    /\ target # "Desired"
    /\ stage' = "Verified"
    /\ attempt' = "Idle"
    /\ UNCHANGED
        <<journal, kind, target, guard, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner>>

\* The user, or a failing disk, removes the stage.
LoseStage ==
    /\ stage = "Verified"
    /\ stage' = "Missing"
    /\ UNCHANGED
        <<journal, kind, target, guard, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner, attempt>>

\* Dropbox refuses the download, its bytes do not verify, or the stage's
\* name is taken. The pass goes on to its scan, which reads the target.
Block ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Replace"
    /\ attempt = "Ready"
    /\ stage = "Missing"
    /\ ~ effectConfirmed
    /\ target # "Desired"
    /\ journal' = "Blocked"
    /\ attempt' = "Idle"
    /\ UNCHANGED
        <<kind, target, guard, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner>>

\* The system refuses a change for its path: src/replay.f NOT-APPLIED blocks
\* the plan, a delete's too, only while an entry is at the target.
Refuse ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ ~ effectConfirmed
    /\ target # "Absent"
    /\ journal' = "Blocked"
    /\ attempt' = "Idle"
    /\ UNCHANGED
        <<kind, target, guard, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner>>

\* The block's retry time has come.
Unblock ==
    /\ runner = "Running"
    /\ journal = "Blocked"
    /\ journal' = "Pending"
    /\ UNCHANGED
        <<kind, target, guard, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner, attempt>>

\* The scan's target or Dropbox's file is no longer the plan's: planning
\* retires it. Were the target Absent and Dropbox's file the baseline's
\* again, planning would delete that one. The pass then removes its stage.
Supersede ==
    /\ runner = "Running"
    /\ journal = "Blocked"
    /\ journal' = "None"
    /\ kind' = NoKind
    /\ stage' = "Missing"
    /\ UNCHANGED
        <<target, guard, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner, attempt>>

PrepareReplacement ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Replace"
    /\ attempt = "Ready"
    /\ stage = "Verified"
    /\ target = "Old"
    /\ guard = "Empty"
    /\ target' = "Absent"
    /\ guard' = "Old"
    /\ attempt' = "Moved"
    /\ UNCHANGED
        <<journal, kind, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner>>

InstallReplacement ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Replace"
    /\ attempt = "Moved"
    /\ stage = "Verified"
    /\ target = "Absent"
    /\ guard = "Old"
    /\ target' = "Desired"
    /\ stage' = "Missing"
    /\ desiredFromVerifiedStage' = TRUE
    /\ attempt' = "Idle"
    /\ UNCHANGED
        <<journal, kind, guard, baseline, effectConfirmed, runner>>

FinishReplacement ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Replace"
    /\ target = "Desired"
    /\ guard = "Old"
    /\ guard' = "Empty"
    /\ effectConfirmed' = TRUE
    /\ UNCHANGED
        <<journal, kind, target, stage, baseline,
          desiredFromVerifiedStage, runner, attempt>>

ObserveFinishedReplacement ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Replace"
    /\ target = "Desired"
    /\ guard = "Empty"
    /\ effectConfirmed' = TRUE
    /\ UNCHANGED
        <<journal, kind, target, guard, stage, baseline,
          desiredFromVerifiedStage, runner, attempt>>

PrepareDeletion ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Delete"
    /\ target = "Old"
    /\ guard = "Empty"
    /\ target' = "Absent"
    /\ guard' = "Old"
    /\ UNCHANGED
        <<journal, kind, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner, attempt>>

FinishDeletion ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Delete"
    /\ target = "Absent"
    /\ guard = "Old"
    /\ guard' = "Empty"
    /\ effectConfirmed' = TRUE
    /\ UNCHANGED
        <<journal, kind, target, stage, baseline,
          desiredFromVerifiedStage, runner, attempt>>

ObserveFinishedDeletion ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ kind = "Delete"
    /\ target = "Absent"
    /\ guard = "Empty"
    /\ effectConfirmed' = TRUE
    /\ UNCHANGED
        <<journal, kind, target, guard, stage, baseline,
          desiredFromVerifiedStage, runner, attempt>>

\* The user's own deletion is left out: a scan is to read that one.
UserEdit ==
    /\ runner = "Running"
    /\ journal \in {"Pending", "Blocked"}
    /\ target \in {"Old", "Absent", "Desired"}
    /\ target' = "Changed"
    /\ UNCHANGED
        <<journal, kind, guard, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner, attempt>>

CleanChangedGuard ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ target = "Changed"
    /\ guard = "Old"
    /\ guard' = "Empty"
    /\ UNCHANGED
        <<journal, kind, target, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage, runner, attempt>>

Complete ==
    /\ runner = "Running"
    /\ journal = "Pending"
    /\ effectConfirmed
    /\ guard = "Empty"
    /\ journal' = "Completed"
    /\ baseline' = IF kind = "Replace" THEN "Desired" ELSE "Absent"
    /\ UNCHANGED
        <<kind, target, guard, stage, effectConfirmed,
          desiredFromVerifiedStage, runner, attempt>>

Crash ==
    /\ runner = "Running"
    /\ runner' = "Stopped"
    /\ attempt' = "Idle"
    /\ UNCHANGED
        <<journal, kind, target, guard, stage, baseline, effectConfirmed,
          desiredFromVerifiedStage>>

Next ==
    \/ Start
    \/ Crash
    \/ PutBack
    \/ StageReplacement
    \/ LoseStage
    \/ Block
    \/ Refuse
    \/ Unblock
    \/ Supersede
    \/ PrepareReplacement
    \/ InstallReplacement
    \/ FinishReplacement
    \/ ObserveFinishedReplacement
    \/ PrepareDeletion
    \/ FinishDeletion
    \/ ObserveFinishedDeletion
    \/ UserEdit
    \/ CleanChangedGuard
    \/ Complete
    \/ \E nextKind \in Kinds: RecordPlan(nextKind)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ journal \in JournalStates
    /\ kind \in Kinds \cup {NoKind}
    /\ target \in Targets
    /\ guard \in Guards
    /\ stage \in Stages
    /\ baseline \in Baselines
    /\ effectConfirmed \in BOOLEAN
    /\ desiredFromVerifiedStage \in BOOLEAN
    /\ runner \in Runners
    /\ attempt \in Attempts

\* A plan blocked, then retired, while a file is at the target and its old one
\* at the guard leaves the guard: no step removes it.
JournalAuthorizesMutation ==
    /\ (guard = "Old") => journal = "Pending" \/ target # "Absent"
    /\ (stage = "Verified") => journal \in {"Pending", "Blocked"}
    /\ effectConfirmed => journal \in {"Pending", "Completed"}

PendingDoesNotAdvanceBaseline ==
    (journal # "Completed") => baseline = "Old"

CompletionFollowsTheDurableEffect ==
    (journal = "Completed") =>
        /\ effectConfirmed
        /\ guard = "Empty"
        /\ IF kind = "Replace"
              THEN baseline = "Desired"
              ELSE baseline = "Absent"

OnlyVerifiedBytesBecomeDesired ==
    (target = "Desired") => desiredFromVerifiedStage

DeleteNeverInstallsContent ==
    (kind = "Delete") => target # "Desired"

DisplacementNeverDuplicatesOldBytes ==
    /\ (guard = "Old") => target # "Old"
    /\ (target = "Old") => guard = "Empty"

\* The scan after a block reads what is at the target, so a file only moved
\* aside would be read as deleted here.
BlockedFileIsInPlace ==
    (journal = "Blocked") => target # "Absent"

NoRetainedGuardAfterCompletion ==
    (journal = "Completed") => guard = "Empty"

UserChangesArePreserved ==
    []((target = "Changed") => [](target = "Changed"))

=============================================================================
