---- MODULE DownloadExecutorTable ----
\* The lines of DOWNLOAD-EXECUTOR, src/reconcile.f, as <<state, input,
\* next state>>. A test fails unless this file is that table.
Lines == {
    <<"asked", "staged", "staged">>,
    <<"asked", "blocked", "blocked">>,
    <<"asked", "lost", "queued">>,
    <<"queued", "staged", "staged">>,
    <<"queued", "blocked", "blocked">>,
    <<"staged", "active", "installed">>,
    <<"staged", "changed", "unrooted">>
}
====
