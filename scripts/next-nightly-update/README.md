# cmux NEXT NIGHTLY updater

This Bash 3.2 package installs the pinned official arm64 NEXT NIGHTLY build
`1.0.0-nightly.4633054079301` over `cmux NIGHTLY.app`, preserves profile data and
the Spike icon, and restores the previous app, profile, preferences and hook on
rollback. The bundle id remains `com.cmuxterm.app.nightly`. Versions are read
from Info.plist; the executable is never run. Architecture checks use the
base-system `file` tool; the shipped scripts require no Command Line Tools.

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
cached ones, must match both size and SHA-256. A supplied `--dmg` file is never
deleted or modified, even if it is inside `STATE/downloads`. A missing supplied
file reports `not found` and exits 3; a mismatch reports expected and actual
SHA-256 and size, leaves the file untouched, and exits 3. Only corrupt managed
downloads and their `.part` files under `STATE/downloads` are removed. Relative
`--dmg` paths are made absolute when parsing arguments, so the exit-75 rerun
command works from any directory with the same environment. Three GB free space
is required.
If DMG attachment reports `Resource busy`, the installer exits 4 and explains
that the image is already attached elsewhere: detach it yourself or use a copy.
It never detaches another mount to resolve this error.

`--no-icon` is a compatibility no-op: installation always leaves the staged and
installed bundle pristine. The already-installed NEXT path still calls the icon
tool, which defers until the current main process is running. Hook upgrade and
recovery data are prepared during installation. If no icon exists in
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

The order is **pristine install → first launch → hook patches the icon**.
The supplied macOS 26.1 VM evidence, with Gatekeeper enabled, showed that
Gatekeeper scans the first launch of every not-yet-approved app even without a
quarantine attribute. A never-launched bundle whose catalog was already patched
was refused with “cmux NIGHTLY is damaged and can't be opened”. Launching the
pristine bundle first, then patching it, worked. The installer therefore never
patches a staged bundle or launches the app.

After installation, launch cmux NIGHTLY normally. The existing `~/.bashrc` hook
applies Spike the next time a shell starts while cmux NIGHTLY is running. To
apply it immediately while the app is running, use these laptop commands:

```bash
cd "$HOME/Downloads/cmux-next-update"
/bin/bash ./reapply-icon.sh --force
/bin/bash ./reapply-icon.sh --check
# Optional, if the Dock still shows the stock icon; this restarts the Dock:
/bin/bash ./reapply-icon.sh --refresh-dock
```

For either app generation, patching requires a process whose argv[0] is exactly
`APP/Contents/MacOS/cmux`, followed by a space or end of line in
`ps -axww -o pid=,command=`. Its `LC_ALL=C ps -o lstart= -p PID` start time must
be at least the executable's `stat -f %c` ctime. Paths merely mentioned as
arguments, similarly named executables and `Contents/Resources/bin` helpers do
not count. Helpers can outlive a Sparkle bundle swap; an old main process also
cannot authorize patching a replacement with a newer executable ctime. There
is no environment override for this check.

Without that proof, the tool exits 0 and appends one line to
`ICON_DIR/reapply.log`:

```text
deferred: <app> main process not running from the current bundle (Gatekeeper first-launch safety)
```

Deferral changes neither the bundle nor the debounce stamp, even with `--force`
or `--refresh-dock`, and never refreshes the Dock. `--check` writes nothing and
prints `generation=… method=… applied=yes|no launch_approved=yes|no`; it exits 0
only if the icon is applied. `launch_approved` describes the current process
proof, not a persistent Gatekeeper approval record. A patched app that has quit
can report `applied=yes launch_approved=no`. Use `--app '/path/to/cmux NIGHTLY.app'`
to inspect or target another bundle; the same process requirement applies.

NEXT is identified by `Contents/Frameworks/CmuxNextApp.framework` and uses
`catalog-patch-next`. The hook performs a same-length Perl replacement of
`AppIcon-Nightly` with `AppIcon-Xightly` in `Contents/Resources/Assets.car`, and
replaces `Contents/Resources/AppIcon-Nightly.icns` with the pinned Spike icon.
These are the only two sealed files changed. NEXT keeps the catalog names
`AppIconDark` and `AppIconLight` and adds no loose dark/light icons. Verification
re-reads the catalog to require no `AppIcon-Nightly` bytes and verifies the
nightly icns hash. The catalog and each icns are prepared in temporary files
inside `Contents/Resources`, then renamed over their destinations, so a running
app never sees a partially written resource. Temporary files are cleaned up.

**The patch invalidates the resource seal.** Both strict and non-strict
`codesign --verify --deep` fail with diagnostics such as “a sealed resource is
missing or invalid”, and spctl rejects the patched app. In the supplied VM
verification, an app launched pristine kept running after patching, relaunching
worked, and Sparkle updates over the patched host worked. NEXT's own updater
refused its kept-build rollback copy of a patched build with “its signature is
not this app's”. These consequences apply after the hook patches the bundle;
the installer receipt describes the pristine app before first launch. No
signature is stripped or replaced and no security setting is changed.

The installer requires the pristine staged app to pass
`codesign --verify --deep --strict`, the pinned bundle identity/version/build,
arm64, TeamIdentifier `7WLXT3NR37`, and an accepted Notarized Developer ID spctl
assessment. If spctl explicitly reports assessments disabled, it warns and
continues using the codesign checks. A format-3 receipt records
`pristine_verified=yes`, `pristine_strict_codesign_*`, `pristine_codesign_*`,
`pristine_team_identifier`, `pristine_spctl_*`, `icon_applied=no`,
`icon_method=stock`, and empty `changed_files`. There are no after-icon fields.
Diagnostics retain full stdout/stderr, with line breaks replaced by `|`.

A full SHA-256 fingerprint of every pristine DMG app file is saved beside the
receipt, including files larger than 50 MiB. The entire staged bundle must match
it with **zero differences**, including both icon resources and bundle-root
entries. Cached stages are checked against the bound fingerprint and must pass
strict signature, identity and Gatekeeper verification again. Damaged cache
records or any bundle changes exit 4 before a snapshot or swap. Older receipt
formats, including stages patched by earlier updater versions, are restaged
from the verified artifact. `--no-icon` does not change any of this behavior.

Legacy keeps `catalog-patch`: same-length renames of AppIcon-Nightly,
AppIconDark and AppIconLight in Assets.car, plus three loose Spike icns files.
The same first-launch guard and atomic resource writes apply. Rollback restores
the original old app and hook, recording the restored app's non-strict signature
result without requiring it to pass.

The hook checks the pinned icon hash and re-reads the applied icon state. Normal
invocations are silent when the app or icon is missing. Once the main-process
proof passes, attempts are debounced for 60 minutes; `--force` bypasses that
debounce. Ordinary already-applied checks refresh an expired stamp; forced
already-applied runs preserve it. Failed writes or icon-hash validation are
debounced too. Sparkle replaces the app with a pristine bundle, which must be
launched before the hook can reapply Spike.

The Dock keeps a sticky per-user icon cache that neither `lsregister -f` nor a
Dock restart alone refreshes. If it still shows the stock icon after patching,
`--refresh-dock` fixes it once by removing
`$(getconf DARWIN_USER_CACHE_DIR)com.apple.dock.iconcache` and restarting the Dock.
This explicit flag requires launch approval and a successfully applied/verified
icon, bypasses debounce, and cannot be combined with `--check`. Installation,
rollback and the default hook never request it.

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

| Exit | Icon tool |
| --- | --- |
| 0 | Applied/already applied; deferred for first-launch safety; or missing inputs outside check mode |
| 1 | Not applied in `--check` mode (including missing inputs), or application/hash validation failed after launch approval |
| 2 | Usage error, including `--check --refresh-dock` |

Logs are `STATE/logs/install-<runid>.log` and
`STATE/logs/rollback-<runid>.log`; icon changes/errors use `ICON_DIR/reapply.log`.

## Tests

```bash
/bin/bash scripts/next-nightly-update/tests/run.sh
/bin/bash scripts/next-nightly-update/tests/run.sh T1 T7 T9
# Checks that need neither DMG mounts nor process listing:
/bin/bash scripts/next-nightly-update/tests/check-helpers.sh
/bin/bash scripts/next-nightly-update/tests/run.sh T18
/bin/bash scripts/next-nightly-update/tests/run.sh T19
# No DMG mounts, but real process inspection is required:
/bin/bash scripts/next-nightly-update/tests/run.sh T17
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
whole installed bundle with the pristine DMG app, requires zero differences in
Contents and at the bundle root, checks strict codesign and the pristine receipt,
and requires `applied=no launch_approved=no`. It then starts a main-executable
dummy and exercises the installed hook. T6 verifies both deferred and running
already-installed paths, including the `--no-icon` alias. T9/T10 check both icon
generations with real `exec -a APP/Contents/MacOS/cmux /bin/sleep` dummies: no
process defers, a dummy started after placement permits patching, and a dummy
older than a simulated Sparkle replacement defers without touching the stamp.
T9 also excludes helpers and similarly named executables, checks debounce and
missing/invalid icons, compares the exact two NEXT resource changes, and checks
the expected codesign/spctl failures after patching. Open
resource descriptors retain their old complete bytes across patching, checking
atomic replacement rather than truncation.
T5/T7 check that
NEXT markers are inventoried but never snapshotted. T7 also exercises existing
and dangling symlinks, migration of a real file and whole directory into NEXT
roots, restoration of their original types/bytes, and preservation of NEXT data
and displaced links. It compares preferences by value and requires a second
rollback to make no changes and print `already rolled back`. T8/T15 remove the
current preferences before rollback to exercise restoring an absent file.
T11/T14 reuse a pristine stage after a failed swap; T11 rejects both an added
resource and exactly the former two-resource icon exception before retrying. Two additional cases run by default: T15 installs first,
then verifies that a terminal-host dummy blocks rollback with exit 75 and its
pid; T16 verifies that a Resources/bin/cmux-tui dummy blocks installation with
exit 75, while processes mentioning these paths only as arguments are ignored.
T17 uses a synthetic NEXT bundle, a fake cache file and a recording restart
script, with a real main-executable dummy started after bundle placement. It
verifies deferral without that process and after bundle replacement, explicit
refresh after application and on an already-applied run, bypassing debounce,
no refresh without the flag or after failed validation, and no restart commands in the automatic entrypoints. It never
touches the real Dock. T18 sources the common functions against synthetic rc
files covering path spellings, guards, command wrappers, arguments, redirects,
comments, candidate ordering and no match. T19 rejects Command Line Tools shims
throughout the shipped scripts and checks arm64 detection against a cloned
system executable, a shell script and a missing file. T17–T19 need no external
fixtures or DMG mounts and run even when the integration fixtures are missing.
T3 checks that corrupt supplied DMGs survive hash and size rejection, with
expected/actual diagnostics, while corrupt managed partial downloads are removed.
T20 checks the missing-file diagnostic and exit 3. T21 checks a relative `--dmg`
path containing a space and executes the printed exit-75 rerun command from a
different working directory.

Fixture overrides: `CMUX_TEST_OLD_APP`, `CMUX_TEST_DMG`, `CMUX_TEST_ICNS`,
`CMUX_TEST_HOOK`. Defaults are the paths supplied for this implementation.
Missing fixtures print a loud SKIP per selected integration case. Every run checks Bash
syntax and runs ShellCheck when available. A nonzero result means a failed
check, not permission to use the package on live data.

`CMUX_UPD_TEST_FAIL_AFTER_BACKUP=1` is **test-only**: it simulates failure between
the two app renames, exercises restoring the old app, and returns 5. Never set it
for a normal installation.

## Validation on this checkout

Round 5 DMG and process-dependent verification is delegated to the supervisor's
T1–T18 run; this execution sandbox cannot attach DMGs or inspect processes.
The focused helper regression failed before the repair with
`FAIL icon-patched stage accepted before first launch`, then passed with zero
permitted stage differences. No commits were made.

`/bin/bash scripts/next-nightly-update/tests/run.sh T18` passed: **1 PASS,
0 FAIL, 0 SKIP**, including Bash 3.2 syntax, ShellCheck and focused helper checks.
The helpers cover pristine-stage equality (rejecting icon patches, extra entries
and same-size corruption of large files), symlinks, preference snapshots and
exit-75 guidance. The localization audit found zero changed catalog keys and
zero parity errors across 11 catalogs. `python3 scripts/verify-local.py` passed
all 16 executed checks on the completed implementation; Swift parsing was
skipped because no Swift files changed. The earlier run was discarded because
source files changed during execution.

The macOS 26.1 Gatekeeper/launch/Sparkle observations above are the supplied VM
evidence, not live-app tests run by this editing agent.

Localization review covers the English CLI messages and this README; these
standalone shell tools have no translated catalogs. No app was launched and
no real Dock or preferences-service operation was performed during this round.
