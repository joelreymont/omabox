# Omabox

Omabox is a local-first Dropbox client for Omarchy, written in Habu. A headless
daemon syncs ordinary files and directories through Dropbox's documented API; a
CLI and an optional QuickShell widget provide setup, control, and status.

It supports one Dropbox account, one remote root, and one local root. It does
not implement a virtual filesystem, selective sync, or Dropbox Paper documents.

Omabox leaves Dropbox's [known excluded files](https://help.dropbox.com/en-en/sync/files-not-syncing)
untouched locally and skips syncing them: names ending in `.DS_Store`,
`desktop.ini`, `thumbs.db`, `Icon` followed by a carriage return, `.dropbox`, or
`.dropbox.attr` (case-insensitive), and temporary names beginning with `~$` or
`.~`. An excluded directory's contents are excluded too. A folder deleted on
Dropbox stays here while it holds files Omabox ignores.

## Install

Omabox runs on Linux and installs for one user, without root, from a build of
this repository. It needs mbedTLS 4, SQLite and libsecret's `secret-tool` (on
Arch, `pacman -S --needed mbedtls sqlite libsecret`) and a checkout of
[Habu](https://github.com/joelreymont/habu) at the commit `habu-revision`
names, with its `bin/hb` built from Habu's published seed as the "Recovery"
section of Habu's `docs/bootstrap.md` says. From this repository's root, with
`HABU` naming that checkout:

```bash
mkdir -p bin ~/.local/bin ~/.config/systemd/user \
  ~/.config/omarchy/plugins/local.omabox
$HABU/bin/hb --load $HABU/tools/hb-build.f -- src/omaboxd.f -o bin/omaboxd
$HABU/bin/hb --load $HABU/tools/hb-build.f -- src/omabox.f -o bin/omabox
install -m 755 bin/omabox bin/omaboxd ~/.local/bin/
install -m 644 packaging/systemd/omabox.service ~/.config/systemd/user/
install -m 644 packaging/omarchy/plugins/local.omabox/{manifest.json,Panel.qml,Status.qml} \
  ~/.config/omarchy/plugins/local.omabox/
systemctl --user daemon-reload
```

This installs `omabox` and `omaboxd` in `~/.local/bin`, the systemd user unit
`omabox.service` and the Omarchy widget `local.omabox`. `~/.local/bin` must be
on `PATH`, because the widget runs `omabox`.

Create a Dropbox API app and copy its public app key. Omabox neither needs nor
accepts the app secret. Then:

```bash
omabox setup --app-key YOUR_APP_KEY
omabox service enable
omabox service start
```

Setup runs the browser login. It syncs `~/Dropbox`, creating it if missing;
pass `--sync-root PATH` to sync another existing directory instead.

Setup prints a Dropbox authorization URL, asks for the code Dropbox shows once
you approve, and stores the refresh token in Secret Service, never in the
configuration or SQLite journal.

Headless hosts: where the login keyring stays locked, Secret Service can
neither store nor give back the credential. Run setup with
`--credential-file PATH`, which writes the credential to `PATH`, a new
owner-only file, instead. Seal `PATH` for the user service with the
credential ID `dropbox-credentials-v1`:
`systemd-creds encrypt --user --name=dropbox-credentials-v1 PATH SEALED`,
delete `PATH`, and pass the sealed file to the unit with a drop-in
(`systemctl --user edit omabox.service`):

```ini
[Service]
LoadCredentialEncrypted=dropbox-credentials-v1:SEALED
```

`LoadCredential=` passes a file's bytes unchanged, so it takes only the
plain file, as in `LoadCredential=dropbox-credentials-v1:/path/to/plain-file`;
a sealed file goes only with `LoadCredentialEncrypted=`.
`omaboxd` then reads the credential from `$CREDENTIALS_DIRECTORY` and never
asks Secret Service. To log in again, run
`omabox setup --credential-file PATH [--remote-root ROOT]`, which keeps the
stored configuration and writes the new credential to `PATH`, a new file;
seal it and replace the unit's credential the same way.

Enable the widget if wanted:

```bash
omarchy plugin enable local.omabox --section right --after omarchy.tray
omarchy plugin disable omarchy.dropbox
```

## Use

```bash
omabox status
omabox pause
omabox resume
omabox settings
omabox settings set-root /absolute/new/root
omabox service status  # also: start, stop, restart, enable, disable
omabox logs
```

Changing to a new empty sync root does not imply that remote files were
deleted; Omabox records a new root generation and downloads the remote tree.

Deleting a file or directory under the sync root deletes it on Dropbox. A file
is deleted only while its last synchronized revision is still current. A
Dropbox folder is deleted only after the inventory shows nothing beneath it and
a listing taken immediately before the delete still finds it empty, because
Dropbox removes a folder together with its contents. A deleted local directory
whose Dropbox folder still holds entries Omabox never synchronized, such as
Dropbox Paper documents, stays on Dropbox and counts as blocked; it is not
re-created locally.

## Upgrade or remove

To upgrade, update the checkout; where `habu-revision` changed, check Habu out
at the new commit and build its `bin/hb` again. Then build and install as
above and run `systemctl --user restart omabox.service`; if the service fails,
`omabox status` and `omabox logs` show why. The widget runs its new code after
`omarchy restart shell`. An upgrade cannot roll back: an earlier revision
refuses a journal a later one has migrated.

To remove Omabox:

```bash
omarchy plugin disable local.omabox
systemctl --user disable --now omabox.service
rm ~/.local/bin/omabox ~/.local/bin/omaboxd \
  ~/.config/systemd/user/omabox.service
rm -r ~/.config/omarchy/plugins/local.omabox
systemctl --user daemon-reload
```

This keeps configuration, credentials, journal state, recovery data, local
files, and Dropbox content.

## Develop

Install's two `hb-build.f` commands build the daemon as `bin/omaboxd` and the
CLI as `bin/omabox`; `bin/omaboxd --self-check` then prints its version.

Run a package's tests from the repository root with
`$HABU/bin/hb --load src/<package>-test.f </dev/null`. Their formal cases run
`tlc`, the TLA+ tools' model checker, which must be on `PATH`.

The Omarchy plugin's QML tests need Qt 6's `qmltestrunner`, from
`qt6-declarative`. Find it through `qmake6 -query QT_INSTALL_BINS` rather than
`PATH`, because Qt 5 ships a `qmltestrunner` of its own that `PATH` may well
find first and that cannot run these tests at all: it rejects the plugin's
versionless imports with `Library import requires a version` and exits before
a single case runs.

See [`formal/README.md`](formal/README.md) for TLC checks. Omabox is MIT
licensed.
