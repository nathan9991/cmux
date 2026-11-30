# cmux NEXT NIGHTLY updater

This Bash 3.2 package installs the pinned official arm64 NEXT NIGHTLY build
`1.0.0-nightly.4633054079301` over `cmux NIGHTLY.app`, preserves profile data and
the Spike icon, and restores the previous app, profile, preferences and hook on
rollback. The bundle id remains `com.cmuxterm.app.nightly`. Versions are read
from Info.plist; the executable is never run.

## Build and transfer a package

From this checkout, choose a new output directory:

```bash
/bin/bash scripts/next-nightly-update/build-package.sh \
  "$PWD/scripts/next-nightly-update/laptop-package" \
  --dmg /Users/max/cmux-next-extensions-update/artifacts/cmux-nightly-next-macos-arm64-4633054079301.dmg \
  --icns /Users/max/cmux-update-inputs/20261130/cmux-spike.icns
```

The builder checks the supplied DMG and icon against `manifest.env`. It copies
three tools, the library, manifest, README, optional DMG and icon, and writes
`PACKAGE.txt` and `SHA256SUMS`. The checksum list covers every other package file
(including PACKAGE.txt); it cannot include its own checksum. Existing output
directories are refused. Neither optional input is changed on an error.

Copy that directory to `~/Downloads/cmux-next-update` on the laptop. Exact
commands, run from Terminal.app, are:

```bash
cd "$HOME/Downloads/cmux-next-update"
/usr/bin/shasum -a 256 -c SHA256SUMS
/bin/bash ./install-next.sh --status
/bin/bash ./install-next.sh --dry-run
/bin/bash ./install-next.sh \
  --dmg "$PWD/cmux-nightly-next-macos-arm64-4633054079301.dmg" --stage-only
/bin/bash ./install-next.sh \
  --dmg "$PWD/cmux-nightly-next-macos-arm64-4633054079301.dmg"
```

If the last command exits 75, follow the generation-specific instruction and
rerun the exact command printed underneath it from Terminal.app. For an installed
NEXT app, both install and rollback say:

> Quit cmux NIGHTLY and end its terminal sessions: press Shift-Cmd-P (command palette), run "Quit and End Sessions, Keep Layout", wait ~40 s, then run:

For a legacy app, Cmd-Q is enough. Both tools report blocking pids without killing
them. Detection matches only the start of argv[0], preserving spaces in paths,
anywhere under `APPS_DIR/cmux NIGHTLY.app/` (including `Contents/Resources/bin/`
helpers such as cmux-tui, acpmux and optchat-chief), or under
`HOME/Library/Application Support/cmux-tui/host-exe/` (terminal hosts).
Arguments merely mentioning those paths do not count. The shared exit-75
guidance is editable as `RUNNING_QUIT_MESSAGE` and `LEGACY_RUNNING_QUIT_MESSAGE`
in `lib/common.sh`.
Staging is safe while it is running; snapshots and swaps wait until it has quit.
The user chooses when to launch the installed app. Installation, rollback and
the default hook invocation never restart the Dock. The icon tool has an
explicit, optional `--refresh-dock` step described below.

Omit `--dmg` to download to the state directory. Downloads first attempt resume
with `curl -C -`; a server that explicitly rejects ranges triggers a fresh
transfer. Incomplete transfers remain resumable. Completed files, including
cached ones, must match both size and SHA-256. A mismatching supplied `--dmg`
file is removed, as are corrupt cached or completed partial files: only pass a
copy if the source must be retained. Three GB free space is required.
If DMG attachment reports `Resource busy`, the installer exits 4 and explains
that the image is already attached elsewhere: detach it yourself or use a copy.
It never detaches another mount to resolve this error.

`--no-icon` skips staged and already-installed icon application. Hook upgrade
and recovery data are still prepared during installation. If no icon exists in
the icon directory or package, installation warns and keeps the stock icon.
A differing existing icon is preserved; reapply refuses to use it.

## Rollback

```bash
cd "$HOME/Downloads/cmux-next-update"
/bin/bash ./rollback-next.sh --dry-run
/bin/bash ./rollback-next.sh
```

Use `--run-id ID` to select a previous transaction. Every successful install
prints its exact rollback command. If its app backup is missing, supply a copy
source explicitly:

```bash
/bin/bash ./rollback-next.sh --run-id 20261130T120000Z-12345 \
  --from-backup "$HOME/Library/Application Support/cmux-update-backups/EXISTING_BACKUP/cmux NIGHTLY.app"
```

Replace the example run id and backup directory with the values reported by
`--status`. The external source must have the recorded old bundle id/version;
it is copied with ditto, never moved or modified. Pre-existing backups are only
listed in the install summary and state file. A rollback displaces the current
app and changed data into `STATE/rollback-displaced/<runid>/`. Snapshot copies
remain intact. Data created since the snapshot is preserved in that displaced
directory, rather than discarded. Repeated rollback with a matching app,
profile, preferences and hook reports `already rolled back`.

If App Management prevents a rename, allow the terminal under **System Settings
> Privacy & Security > App Management**, or run from a terminal hosted by cmux.
The tools never change this permission. State and applications must reside on
the same volume so each app move is a rename. A failed second rename restores
the old app. Keep the state directory: it contains the app backups and recovery
records.

## Profile and hook records

Each install transaction has `snapshots/<runid>/snapshot.ok`, written last.
`roots.tsv` maps root ids to relative home paths and present/absent state;
`fingerprints/` contains sorted relative paths, modes, types and file sizes,
plus SHA-256 for files smaller than 50 MiB. Larger files use size only.
Symlinks are fingerprinted by their target strings without following them,
including dangling links. Copies use `cp -cRp` without `-L`, preserving symlinks,
xattrs and modes. The fallback uses ditto for files/directories and `cp -PRp`
for a root symlink, because ditto follows symlinks supplied as source arguments.
If NEXT moves a legacy file or directory into a cmux-next root and leaves a
symlink behind, rollback displaces the link and restores the original real
file/directory. The NEXT target data stays in place.
`inventory.tsv` records paths, kinds, bytes and snapshot status.

Known roots, relative to the selected home:

- `Library/Application Support/com.cmuxterm.app.nightly`
- `Library/Application Support/cmux`
- `.config/cmux`
- `Library/Saved Application State/com.cmuxterm.app.nightly.savedState`
- `Library/HTTPStorages/com.cmuxterm.app.nightly`
- `Library/HTTPStorages/com.cmuxterm.app.nightly.binarycookies`
- `Library/WebKit/com.cmuxterm.app.nightly`
- `Library/Caches/com.cmuxterm.app.nightly` (inventory only)

These NEXT roots are always inventory only, even when their name contains
`nightly`. They appear with sizes in `--dry-run`, `--status` and `inventory.tsv`,
are never snapshotted or restored, and rollback lists those left in place:

- `.config/cmux-next`
- `Library/Application Support/cmux-next`
- `Library/Application Support/cmux-tui`
- `.cmux`
- `.acpmux`
- `.local/state/cmux`
- `.local/state/cmux-next`
- `Library/Caches/cmux-next`
- `Library/Logs/cmux-next`
- `Library/Logs/com.cmuxterm.app.nightly`

Preferences use the file at
`HOME/Library/Preferences/com.cmuxterm.app.nightly.plist` directly. The snapshot
copies it with `cp -p`, preserving its bytes and metadata. When preferences
differ, rollback copies the current plist with `cp -p` into the displaced
directory, unlinks the current plist, then restores the snapshot with `cp -p`.
An absent snapshot leaves the current path absent; an absent current file needs
no displacement. Comparison uses `plutil -convert xml1 -o -` on each file,
so binary and XML encodings of the same values compare equally. This is an
accepted deviation from the original spec's `defaults export/delete/import`:
no operation depends on defaults exit status or cfprefsd's cached domains,
including with a synthetic HOME. Discovery inventories directly named cmux entries (case
insensitive) under Application Support, Preferences, Caches, HTTPStorages,
WebKit, Saved Application State, Containers, Group Containers, Logs and
LaunchAgents, plus `~/.cmux*`, `~/.config/cmux` and names starting with `cmux`
(case insensitive) under `~/.local/state/`. Extra entries are snapshotted
only when their name contains `nightly`; caches and the explicit NEXT roots
remain inventory only. Stable
`com.cmuxterm.app` data is inventoried and never changed. The shared `cmux` and
`.config/cmux` roots are explicitly included by the migration contract.

The snapshot preserves `.bashrc`, the referenced `reapply*.sh` script and the
whole icon directory. The rc parser accepts double-quoted `$HOME/...` and
`${HOME}/...` paths, leading `~/` with backslash-escaped spaces, and absolute
paths (including `/Users/NAME/...`) with quotes or backslash-escaped spaces.
Calls can use a test-and-run guard, `bash`, `source` or `.`, followed by arguments,
`&` or redirects to `/dev/null`. Commented-out lines are ignored. Only HOME and
a leading tilde expand, using `CMUX_UPD_HOME`; other variables and shell code
are never evaluated. With multiple candidates, the first existing file wins;
if none exists, the first candidate is recorded.
The installer does not edit `.bashrc`. If no hook is found, it installs
`ICON_DIR/reapply.sh` and prints an optional rc line. The replacement resolves
its library and manifest from `ICON_DIR/.next-nightly-update/`, so removing the
original package does not break it.

## Icon behavior and signatures

```bash
/bin/bash ./reapply-icon.sh --check
/bin/bash ./reapply-icon.sh --force
/bin/bash ./reapply-icon.sh --app '/path/to/cmux NIGHTLY.app' --check
```

NEXT is identified by `Contents/Frameworks/CmuxNextApp.framework` and uses
`catalog-patch-next`. The hook performs a same-length Perl replacement of
`AppIcon-Nightly` with `AppIcon-Xightly` in `Contents/Resources/Assets.car`, and
copies the pinned Spike icon over `Contents/Resources/AppIcon-Nightly.icns`.
These are the only two sealed files changed. NEXT keeps the catalog names
`AppIconDark` and `AppIconLight` and adds no loose dark/light icons. Verification
re-reads the catalog to require no `AppIcon-Nightly` bytes, and verifies that the
nightly icns is byte-identical to the pinned Spike icon. Other bundle files are
left alone.

**The NEXT patch invalidates the resource seal.** Both strict and non-strict
`codesign --verify --deep` fail because those resources changed, and spctl
rejects the patched app. Diagnostics may describe sealed, modified or invalid
resources without naming individual files. These failures are expected, recorded, and do not fail
installation or rollback. No signature is stripped or replaced, and no security
setting is changed.

Before applying the icon, the installer requires the pristine staged app to pass
`codesign --verify --deep --strict`, the pinned bundle identity/version/build,
arm64, TeamIdentifier `7WLXT3NR37`, and an accepted Notarized Developer ID spctl
assessment. If spctl explicitly reports assessments disabled, it warns and
continues using the codesign checks. Verification always precedes patching.

The staged receipt has `pristine_verified=yes`, `before_icon_*` and
`after_icon_*` signature status/text fields, `icon_method`, `icon_applied`, and
`changed_files`. Codesign records include the full verbose stdout/stderr output,
with line breaks replaced by `|` so each value stays on one receipt line.
A full SHA-256 fingerprint of every pristine DMG app file is
saved beside it, including files larger than 50 MiB. After patching, the entire
staged bundle must differ from that fingerprint in exactly
`Contents/Resources/Assets.car` and `Contents/Resources/AppIcon-Nightly.icns`,
or installation exits 4. A stock stage must have no differences. Cached stages
are rechecked against the saved pristine fingerprint and recorded icon state;
they do not need to pass codesign with the modified resource seal. Damaged cache
records or unexpected bundle changes exit 4 before a snapshot or swap. Receipts
from older updater versions are restaged from the verified artifact.
`--no-icon` skips application; it does not remove an already applied cached patch.

Legacy keeps `catalog-patch`: same-length renames of AppIcon-Nightly,
AppIconDark and AppIconLight in Assets.car, plus three loose Spike icns files.
This also changes signed Contents resources. Rollback records the restored
app's non-strict signature result without requiring it to pass.

The hook checks the pinned icon hash and re-reads the applied icon state. It is
silent when the app or icon is missing, debounces for 60 minutes, and does not
change the bundle on an already-applied run. Ordinary checks refresh an expired
stamp; forced already-applied runs preserve it. Failed attempts are debounced too.
`--force` bypasses debounce; `--check` bypasses debounce and writes nothing.
Sparkle replaces the app bundle during an update, so the hook must reapply the
icon afterward. A running app can keep its old Dock icon until relaunch.

If the Dock still shows the stock NIGHTLY icon after the first NEXT launch,
the user can run this optional one-time step from the package directory:

```bash
/bin/bash ./reapply-icon.sh --refresh-dock
```

**This restarts the Dock.** The Dock keeps a sticky per-user icon cache that
neither `lsregister -f` nor a Dock restart alone refreshes. After successfully
applying and verifying the icon, or verifying that it is already applied, this
flag removes `$(getconf DARWIN_USER_CACHE_DIR)com.apple.dock.iconcache` and
restarts the Dock. It bypasses debounce even on an already-applied run. It cannot
be combined with the read-only `--check` flag. Install, rollback and the default
hook never pass `--refresh-dock`.

## Paths and exit codes

| Environment variable | Default |
| --- | --- |
| `CMUX_UPD_HOME` | `$HOME` |
| `CMUX_UPD_APPS_DIR` | `/Applications` |
| `CMUX_UPD_STATE_DIR` | `$CMUX_UPD_HOME/Library/Application Support/cmux-next-update` |
| `CMUX_UPD_ICON_DIR` | `$CMUX_UPD_HOME/Library/Application Support/cmux-spike-icon` |
| `CMUX_UPD_DMG_URL` | Pinned manifest URL |
| `CMUX_UPD_NO_LSREGISTER=1` | Skip every LaunchServices registration |
| `CMUX_UPD_DOCK_CACHE` | `$(getconf DARWIN_USER_CACHE_DIR)com.apple.dock.iconcache`; used only with `--refresh-dock` |
| `CMUX_UPD_KILLALL_DOCK_CMD` | Unset; tests supply an executable path to replace the Dock restart (invoked without arguments) |

Paths must be absolute and cannot contain tabs/newlines. Quote paths containing
spaces. State must be outside snapshotted roots, and the icon directory must be
outside state, to prevent recursively snapshotting the updater itself. `install-next.sh --dry-run`, `--status`, `rollback-next.sh --dry-run` and
`reapply-icon.sh --check` do not create locks or logs. Mutating install/rollback
runs serialize through a pid-owned directory lock; dead owners are cleared and
live or ambiguous owners are refused. Failure to inspect processes fails closed.

| Exit | Installer / rollback |
| --- | --- |
| 0 | Success, dry run, status or already complete |
| 2 | Usage error |
| 3 | Artifact verification/download/free-space failure |
| 4 | App verification/staging failure |
| 5 | Swap/permission failure; previous app preserved |
| 6 | Unexpected state, incomplete snapshot or lock conflict |
| 75 | App/background host running; quit fully including terminal sessions and rerun |

The icon tool returns 0 when applied/already applied or inputs are missing, 1
when unapplied in check mode or application/hash validation fails, and 2 for
usage errors. Logs are `STATE/logs/install-<runid>.log` and
`STATE/logs/rollback-<runid>.log`; icon changes/errors use `ICON_DIR/reapply.log`.

## Tests

```bash
/bin/bash scripts/next-nightly-update/tests/run.sh
/bin/bash scripts/next-nightly-update/tests/run.sh T1 T7 T9
# Checks that need neither DMG mounts nor process listing:
/bin/bash scripts/next-nightly-update/tests/check-helpers.sh
/bin/bash scripts/next-nightly-update/tests/run.sh T17 T18
/bin/bash scripts/next-nightly-update/tests/run.sh T1 T3 T10 T13
```

T1–T14 cover read-only plans, interrupted/corrupt artifacts, running-app blocks,
full install, idempotence, exact rollback and displaced data, reinstall, both
icon generations, swap compensation, locks, wrong bundle identity and permission
failure. Each uses a fresh temporary sandbox under `tests/`, synthetic HOME,
APPS_DIR and STATE, direct plist files and disabled LaunchServices. Bundles
are copied with `cp -cR`. At suite startup, one private APFS clone (`cp -c`) of
the DMG fixture is made inside the suite's temporary work directory. All test
mounts, `--dmg` arguments, download serving and partial-file seeds use that clone;
it is removed on exit even when tests fail. The original fixture is never
modified, mounted or detached, so an existing attachment does not conflict.
The download server is
`python3 -I -m http.server` bound to loopback. Only the test's own server/dummy
processes are stopped; no app is launched. Integration tests require macOS
services for mounting DMGs, Gatekeeper and process inspection. Preference
fixtures, mutations and comparisons use plistlib directly, without defaults.

T1 checks sizes and inventory policy in both read-only reports. T5 compares the
whole installed bundle with the pristine app, requires exactly the two icon
resource differences (including no extra bundle-root files), and checks the
pristine strict pass and post-icon failures in the receipt. T9 checks the NEXT
method, idempotence, debounce, stock replacement, and missing/invalid icons.
T5/T7 check that
NEXT markers are inventoried but never snapshotted. T7 also exercises existing
and dangling symlinks, migration of a real file and whole directory into NEXT
roots, restoration of their original types/bytes, and preservation of NEXT data
and displaced links. It compares preferences by value and requires a second
rollback to make no changes and print `already rolled back`. T8/T15 remove the
current preferences before rollback to exercise restoring an absent file.
T11/T14 reuse a patched stage after a failed swap; T11 also rejects a cached
stage with an unrelated added resource before retrying successfully. Two additional cases run by default: T15 installs first,
then verifies that a terminal-host dummy blocks rollback with exit 75 and its
pid; T16 verifies that a Resources/bin/cmux-tui dummy blocks installation with
exit 75, while processes mentioning these paths only as arguments are ignored.
T17 uses a synthetic NEXT bundle, a fake cache file and a recording restart
script. It verifies explicit refresh after application and on an already-applied
run, including bypassing debounce, no refresh without the flag or after failed
validation, and no restart commands in the automatic entrypoints. It never
touches the real Dock. T18 sources the common functions against synthetic rc
files covering path spellings, guards, command wrappers, arguments, redirects,
comments, candidate ordering and no match. T17/T18 need no external fixtures
or DMG mounts and run even when the integration fixtures are missing.

Fixture overrides: `CMUX_TEST_OLD_APP`, `CMUX_TEST_DMG`, `CMUX_TEST_ICNS`,
`CMUX_TEST_HOOK`. Defaults are the paths supplied for this implementation.
Missing fixtures print a loud SKIP per selected integration case. Every run checks Bash
syntax and runs ShellCheck when available. A nonzero result means a failed
check, not permission to use the package on live data.

`CMUX_UPD_TEST_FAIL_AFTER_BACKUP=1` is **test-only**: it simulates failure between
the two app renames, exercises restoring the old app, and returns 5. Never set it
for a normal installation.

## Validation on this checkout

Round 4 integration verification requires the supervisor's T1–T18 run: this
execution sandbox cannot attach DMGs or inspect processes. The supplied earlier
logs show T5 rejecting a diagnostic without the expected filenames, T7 comparing
saved values with an empty preferences dictionary, and T8/T15 stopping at a
`defaults delete` error before rollback could run. Preferences now operate on
files, and T5 checks nonzero deep signature status plus resource-failure text.

T17/T18 failed against the earlier implementation (unknown refresh flag and
misparsed escaped-space path), then passed with these changes: **2 PASS, 0 FAIL,
0 SKIP**. `/bin/bash -n` (Bash 3.2), ShellCheck and the focused helper checks
passed. Helpers cover binary/XML normalization, preference snapshot bytes,
metadata and absence, symlink targets, and exact allowed bundle changes including
large-file corruption. `python3 scripts/verify-local.py` passed all 16 executed
checks; Swift parsing was skipped because no Swift files changed.

Localization review covers the English CLI messages and this README; these
standalone shell tools have no translated catalogs. `localize-changes` found
zero changed catalog keys and zero parity errors across 11 catalogs. No DMG,
real Dock or preferences-service operation was performed during this round.
