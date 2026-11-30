#!/bin/bash
# Each test runs in a fresh bash 3.2 process; fixture bundles are clone-only inputs.
# T19: shipped scripts never invoke CLT shims (static, no external fixtures).
# T20: a missing user --dmg reports "not found" and exits 3.
# T21: the exit-75 rerun command resolves a relative --dmg for another cwd.
set -eu
set -o pipefail
TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PACKAGE_DIR=$(cd "$TEST_DIR/.." && pwd)
CMUX_TEST_OLD_APP=${CMUX_TEST_OLD_APP:-/Users/max/cmux-investigation/baseline/cmux-nightly-4407414398301.app}
CMUX_TEST_DMG=${CMUX_TEST_DMG:-/Users/max/cmux-next-extensions-update/artifacts/cmux-nightly-next-macos-arm64-4633054079301.dmg}
CMUX_TEST_ICNS=${CMUX_TEST_ICNS:-/Users/max/cmux-update-inputs/20261130/cmux-spike.icns}
CMUX_TEST_HOOK=${CMUX_TEST_HOOK:-/Users/max/cmux-update-inputs/20261130/reapply.sh}
export CMUX_TEST_OLD_APP CMUX_TEST_DMG CMUX_TEST_ICNS CMUX_TEST_HOOK
# Retain only for the pure prefs_mode selector test; no real domain operations.
export CMUX_TEST_REAL_HOME=${CMUX_TEST_REAL_HOME:-$HOME}

assert() { if ! "$@"; then echo "ASSERTION FAILED: $*" >&2; return 1; fi; }
expect() {
    local expected=$1 actual=0; shift
    "$@" > "$CASE_DIR/command.out" 2>&1 || actual=$?
    cat "$CASE_DIR/command.out"
    [ "$actual" = "$expected" ] || { echo "Expected exit $expected, got $actual: $*" >&2; return 1; }
}
inspect() { python3 -I "$TEST_DIR/inspect.py" "$@"; }
clone_app() { /bin/cp -cR "$1" "$2"; }
inventory_test_roots() {
    # Independent expectation, including one root found only by discovery.
    printf '%s\n' '.config/cmux-next' 'Library/Application Support/cmux-next' \
        'Library/Application Support/cmux-tui' '.cmux' '.acpmux' \
        '.local/state/cmux' '.local/state/cmux-next' 'Library/Caches/cmux-next' \
        'Library/Logs/cmux-next' 'Library/Logs/com.cmuxterm.app.nightly' \
        '.local/state/cmux-discovered'
}
inspect_inventory_roots() {
    local rel
    while IFS= read -r rel; do
        printf '%s\n' "$rel"
        inspect "$HOME/$rel"
    done < <(inventory_test_roots)
}
assert_inventory_report() {
    local rel bytes
    while IFS= read -r rel; do
        bytes=$(stat -f %z "$HOME/$rel/marker")
        assert grep -Fxq "ROOT: $rel bytes=$bytes policy=inventory" "$CASE_DIR/command.out"
    done < <(inventory_test_roots)
}
assert_inventory_snapshot() {
    local rel bytes
    while IFS= read -r rel; do
        bytes=$(stat -f %z "$CASE_DIR/profile-before/$rel/marker")
        # Dollar fields belong to awk, not the shell.
        # shellcheck disable=SC2016
        assert awk -F '\t' -v path="$HOME/$rel" -v bytes="$bytes" \
            '$1==path && $2=="directory" && $3==bytes && $4=="n" {found=1} END {exit !found}' "$SNAP/inventory.tsv"
        # Dollar fields belong to awk, not the shell.
        # shellcheck disable=SC2016
        assert awk -F '\t' -v rel="$rel" '$3==rel {found=1} END {exit found ? 1 : 0}' "$SNAP/roots.tsv"
        cmp "$CASE_DIR/profile-before/$rel/marker" "$HOME/$rel/marker"
    done < <(inventory_test_roots)
}
start_dummy() {
    /bin/bash -c 'exec -a "$1" /bin/sleep 600' _ "$1" </dev/null >/dev/null 2>&1 &
    DUMMY_PID=$!
    wait_for_argv "$1"
}
stop_dummy() {
    kill "$DUMMY_PID"
    wait "$DUMMY_PID" 2>/dev/null || :
    DUMMY_PID=
}
cleanup_case() {
    local rc=$? pid pids directory
    trap - EXIT
    trap '' INT TERM HUP
    # Restore permissions before any wait so a stuck child cannot prevent the
    # outer supervisor from deleting T49's protected fixtures after timeout.
    for directory in "${UNREADABLE_DIRS[@]:-}"; do
        [ -z "$directory" ] || chmod u+rwx "$directory" 2>/dev/null || :
    done
    if [ -n "${NONWRITABLE_DIR:-}" ]; then chmod u+w "$NONWRITABLE_DIR" 2>/dev/null || :; fi
    # Use this shell's job table, not process-name matching or reset/stale PID
    # variables. This includes DUMMY_PID, SERVER_PID and JOB_PID across setups.
    pids=$(jobs -p)
    for pid in $pids; do kill -TERM "$pid" 2>/dev/null || :; done
    # The outer supervisor bounds this wait and kills stubborn descendants.
    for pid in $pids; do wait "$pid" 2>/dev/null || :; done
    if [ -n "${TEST_MOUNT:-}" ]; then /usr/bin/hdiutil detach "$TEST_MOUNT" </dev/null >/dev/null 2>&1 || :; fi
    if [ -n "${APPS_DIR:-}" ]; then chmod u+w "$APPS_DIR" 2>/dev/null || :; fi
    exit "$rc"
}
setup_unit_case() {
    CASE_DIR=$CMUX_TEST_WORK/$1
    mkdir -p "$CASE_DIR/sandbox"
    SB=$CASE_DIR/sandbox
    export HOME=$SB/home CMUX_UPD_HOME=$SB/home CMUX_UPD_APPS_DIR=$SB/Applications
    export CMUX_UPD_STATE_DIR=$SB/state CMUX_UPD_ICON_DIR=$SB/home/Library/Application\ Support/cmux-spike-icon
    export CMUX_UPD_NO_LSREGISTER=1
    export TMPDIR=$CASE_DIR/tmp CFFIXED_USER_HOME=$HOME
    mkdir -p "$HOME" "$CMUX_UPD_APPS_DIR" "$CMUX_UPD_STATE_DIR" "$CMUX_UPD_ICON_DIR" "$TMPDIR"
    unset CMUX_UPD_TEST_FAIL_AFTER_BACKUP CMUX_UPD_DMG_URL CMUX_UPD_DOCK_CACHE CMUX_UPD_KILLALL_DOCK_CMD
    unset CMUX_UPD_TEST_FAIL_HOOK_UPGRADE CMUX_UPD_TEST_FAIL_DISCOVERY
    unset CMUX_UPD_TEST_FAIL_AFTER_APP_RESTORE CMUX_UPD_TEST_HOLD_AFTER_SNAPSHOT CMUX_UPD_LSREGISTER
    UPD_PACKAGE_DIR=$PACKAGE_DIR
    # shellcheck source=../lib/common.sh
    . "$PACKAGE_DIR/lib/common.sh"
    UNREADABLE_DIRS=()
    DUMMY_PID=; SERVER_PID=; TEST_MOUNT=; JOB_PID=; NONWRITABLE_DIR=
}
setup_case() {
    setup_unit_case "$1"
    clone_app "$CMUX_TEST_OLD_APP" "$APP"
    cp -p "$CMUX_TEST_ICNS" "$ICNS"
    cp -p "$CMUX_TEST_HOOK" "$ICON_DIR/reapply.sh"
    chmod 755 "$ICON_DIR/reapply.sh"
    # The hook line intentionally retains the shell variable.
    # shellcheck disable=SC2016
    printf 'export TEST_MARKER=original\n"$HOME/Library/Application Support/cmux-spike-icon/reapply.sh"\n' > "$HOME/.bashrc"
    while IFS= read -r REL; do
        # WebKit is intentionally absent to test removal of a newly-created root.
        [ "$REL" != Library/WebKit/com.cmuxterm.app.nightly ] || continue
        if [ "$REL" = Library/HTTPStorages/com.cmuxterm.app.nightly.binarycookies ]; then
            mkdir -p "$(dirname "$HOME/$REL")"; printf 'old cookies\n' > "$HOME/$REL"
        else mkdir -p "$HOME/$REL"; printf 'old profile %s\n' "$REL" > "$HOME/$REL/marker"; fi
    done < <(known_roots)
    while IFS= read -r REL; do
        mkdir -p "$HOME/$REL"
        printf 'NEXT-only marker %s\n' "$REL" > "$HOME/$REL/marker"
    done < <(inventory_test_roots)
    mkdir -p "$HOME/Library/Application Support/cmux/sessions"
    printf 'old session data\n' > "$HOME/Library/Application Support/cmux/sessions/marker"
    # Snapshot existing links as links too, including a dangling link.
    ln -s "$HOME/.config/cmux-next/marker" "$HOME/.config/cmux/existing-link"
    ln -s "$HOME/.config/cmux-next/not-created" "$HOME/.config/cmux/dangling-link"
    mkdir -p "$HOME/Library/Preferences" "$HOME/Library/Containers/extra.cmux.nightly" "$HOME/Library/Application Support/com.cmuxterm.app"
    printf 'extra nightly\n' > "$HOME/Library/Containers/extra.cmux.nightly/marker"
    printf 'stable never touched\n' > "$HOME/Library/Application Support/com.cmuxterm.app/marker"
    ln -s "$HOME/.config/cmux-next" "$HOME/Library/Containers/link.cmux.nightly"
    python3 -I - "$PREF_DOMAIN" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as f:
    plistlib.dump({'fontSize': 15, 'theme': 'spike', 'enabled': True}, f)
PY
    # Keep an independent pre-install profile oracle outside the sandbox.
    inspect "$HOME" > "$CASE_DIR/home.before"
    inspect "$APP" > "$CASE_DIR/app.before"
    mkdir -p "$CASE_DIR/profile-before"
    cp -cRp "$HOME/." "$CASE_DIR/profile-before/"
}
install() { /bin/bash "$PACKAGE_DIR/install-next.sh" --dmg "$CMUX_TEST_DMG" "$@"; }
rollback() { /bin/bash "$PACKAGE_DIR/rollback-next.sh" "$@"; }
reapply() { /bin/bash "$PACKAGE_DIR/reapply-icon.sh" "$@"; }
assert_icon_state() {
    local expected_applied=$1 expected_launch=$2 result=1
    if [ "$expected_applied" = yes ]; then result=0; fi
    expect "$result" reapply --check
    assert grep -Fq "applied=$expected_applied launch_approved=$expected_launch" "$CASE_DIR/command.out"
}
assert_deferred() {
    local lines=0 after_lines
    if [ -f "$ICON_DIR/reapply.log" ]; then lines=$(wc -l < "$ICON_DIR/reapply.log"); fi
    inspect "$APP" > "$CASE_DIR/deferred.app.before"
    inspect "$ICON_DIR/.last-check" > "$CASE_DIR/deferred.stamp.before"
    expect 0 reapply "$@"
    assert test ! -s "$CASE_DIR/command.out"
    inspect "$APP" > "$CASE_DIR/deferred.app.after"
    inspect "$ICON_DIR/.last-check" > "$CASE_DIR/deferred.stamp.after"
    cmp "$CASE_DIR/deferred.app.before" "$CASE_DIR/deferred.app.after"
    cmp "$CASE_DIR/deferred.stamp.before" "$CASE_DIR/deferred.stamp.after"
    after_lines=$(wc -l < "$ICON_DIR/reapply.log")
    # T26 proves consecutive deferrals are rate limited; callers need not log again.
    assert test "$after_lines" -ge 1
    assert test "$after_lines" -ge "$lines"
    assert test "$after_lines" -le "$((lines + 1))"
    tail -1 "$ICON_DIR/reapply.log" | grep -Fq "deferred: $APP main process not running from the current bundle (Gatekeeper first-launch safety)"
}
assert_patched_signature() {
    local receipt=$CASE_DIR/patched-signature.env
    record_signature "${1:-$APP}" patched_ > "$receipt"
    assert test "$(field "$receipt" patched_strict_codesign_status)" != 0
    assert test "$(field "$receipt" patched_codesign_status)" != 0
    assert grep -Eiq 'patched_strict_codesign_text=.*(sealed resource|modified|invalid)' "$receipt"
    assert grep -Eiq 'patched_codesign_text=.*(sealed resource|modified|invalid)' "$receipt"
    if ! field "$receipt" patched_spctl_text | grep -qi 'assessments disabled'; then
        assert test "$(field "$receipt" patched_spctl_status)" != 0
    fi
}
assert_pristine_install() {
    local receipt=$STATE/staged/$CMUX_NEXT_BUILD/staged.ok
    fingerprint "$APP" full > "$CASE_DIR/installed.fp"
    cmp "$STATE/staged/$CMUX_NEXT_BUILD/pristine.fingerprint" "$CASE_DIR/installed.fp"
    /usr/bin/codesign --verify --deep --strict "$APP"
    assert test "$(field "$receipt" receipt_format)" = 3
    assert test "$(field "$receipt" pristine_verified)" = yes
    assert test "$(field "$receipt" pristine_strict_codesign_status)" = 0
    assert test "$(field "$receipt" pristine_codesign_status)" = 0
    assert test "$(field "$receipt" pristine_team_identifier)" = "$CMUX_TEAM_ID"
    assert test "$(field "$receipt" icon_method)" = stock
    assert test "$(field "$receipt" icon_applied)" = no
    assert test -z "$(field "$receipt" changed_files)"
    if grep -q '^after_icon_' "$receipt"; then echo 'Unexpected after-icon receipt fields'; return 1; fi
    if ! field "$receipt" pristine_spctl_text | grep -qi 'assessments disabled'; then
        assert test "$(field "$receipt" pristine_spctl_status)" = 0
        assert grep -q 'pristine_spctl_text=.*accepted' "$receipt"
        assert grep -q 'pristine_spctl_text=.*Notarized Developer ID' "$receipt"
    fi
    assert_icon_state no no
}
load_state() {
    SNAP=$(field "$STATE/state.env" snapshot_dir)
    BACK=$(field "$STATE/state.env" backup_app)
}
assert_old() { inspect "$APP" > "$CASE_DIR/app.after"; cmp "$CASE_DIR/app.before" "$CASE_DIR/app.after"; }
assert_profile_snapshot() {
    local id state rel
    while IFS=$'\t' read -r id _state rel; do
        fingerprint "$CASE_DIR/profile-before/$rel" > "$CASE_DIR/expected.fp"
        cmp "$CASE_DIR/expected.fp" "$SNAP/fingerprints/$id"
        inspect "$CASE_DIR/profile-before/$rel" > "$CASE_DIR/expected.json"
        inspect "$SNAP/roots/$id" > "$CASE_DIR/actual.json"
        cmp "$CASE_DIR/expected.json" "$CASE_DIR/actual.json"
    done < "$SNAP/roots.tsv"
}
pristine_next() {
    TEST_MOUNT=$(mktemp -d "$CASE_DIR/dmg.XXXXXX")
    /usr/bin/hdiutil attach "$CMUX_TEST_DMG" -nobrowse -readonly -noautoopen -mountpoint "$TEST_MOUNT" >/dev/null
    clone_app "$TEST_MOUNT/$CMUX_APP_NAME" "$CASE_DIR/pristine.app"
    /usr/bin/hdiutil detach "$TEST_MOUNT" >/dev/null
    rmdir "$TEST_MOUNT"; TEST_MOUNT=
}
T1() {
    inspect "$SB" > "$CASE_DIR/before"
    expect 0 install --dry-run
    assert grep -q 'PLAN: generation=legacy' "$CASE_DIR/command.out"
    assert grep -q 'bytes=' "$CASE_DIR/command.out"
    assert_inventory_report
    inspect "$SB" > "$CASE_DIR/after"; cmp "$CASE_DIR/before" "$CASE_DIR/after"
    expect 0 install --status
    assert_inventory_report
    inspect "$SB" > "$CASE_DIR/after"; cmp "$CASE_DIR/before" "$CASE_DIR/after"
}
T2() {
    start_server range
    mkdir -p "$STATE/downloads"
    dd if="$CMUX_TEST_DMG" of="$STATE/downloads/$CMUX_NEXT_DMG_NAME.part" bs=1048576 count=40 2>/dev/null
    expect 0 /bin/bash "$PACKAGE_DIR/install-next.sh"
    assert verify_artifact "$STATE/downloads/$CMUX_NEXT_DMG_NAME"
    assert test ! -f "$STATE/downloads/$CMUX_NEXT_DMG_NAME.part"
    assert test "$(generation "$APP")" = next
    assert grep -q 'Downloading/resuming' "$CASE_DIR/command.out"
    assert_download_receipt range
}
T3() {
    cp -c "$CMUX_TEST_DMG" "$CASE_DIR/bad.dmg"
    printf corrupt | dd of="$CASE_DIR/bad.dmg" bs=1 conv=notrunc 2>/dev/null
    cp -c "$CASE_DIR/bad.dmg" "$CASE_DIR/bad.before.dmg"
    expect 3 /bin/bash "$PACKAGE_DIR/install-next.sh" --dmg "$CASE_DIR/bad.dmg"
    assert test -f "$CASE_DIR/bad.dmg"
    cmp "$CASE_DIR/bad.before.dmg" "$CASE_DIR/bad.dmg"
    assert grep -Fq "$CMUX_NEXT_DMG_SHA256" "$CASE_DIR/command.out"
    assert grep -Fq "$(sha256 "$CASE_DIR/bad.before.dmg")" "$CASE_DIR/command.out"
    assert grep -Eiq 'expected' "$CASE_DIR/command.out"
    assert grep -Eiq 'actual' "$CASE_DIR/command.out"
    assert_old
    inspect "$HOME" > "$CASE_DIR/home.after"; cmp "$CASE_DIR/home.before" "$CASE_DIR/home.after"
    # Size rejection must preserve user input too, before hashing or mounting it.
    printf 'short user DMG\n' > "$CASE_DIR/short.dmg"
    cp -c "$CASE_DIR/short.dmg" "$CASE_DIR/short.before.dmg"
    expect 3 /bin/bash "$PACKAGE_DIR/install-next.sh" --dmg "$CASE_DIR/short.dmg"
    assert test -f "$CASE_DIR/short.dmg"
    cmp "$CASE_DIR/short.before.dmg" "$CASE_DIR/short.dmg"
    assert grep -Fq "$CMUX_NEXT_DMG_SIZE" "$CASE_DIR/command.out"
    assert grep -Fq "$(stat -f %z "$CASE_DIR/short.before.dmg")" "$CASE_DIR/command.out"
    assert grep -Eiq 'expected' "$CASE_DIR/command.out"
    assert grep -Eiq 'actual' "$CASE_DIR/command.out"
    assert_old
    inspect "$HOME" > "$CASE_DIR/home.after"; cmp "$CASE_DIR/home.before" "$CASE_DIR/home.after"
    # A full-length corrupt partial exercises final hash checking without Range support.
    mkdir -p "$STATE/downloads"
    cp -c "$CMUX_TEST_DMG" "$STATE/downloads/$CMUX_NEXT_DMG_NAME.part"
    printf corrupt | dd of="$STATE/downloads/$CMUX_NEXT_DMG_NAME.part" bs=1 conv=notrunc 2>/dev/null
    export CMUX_UPD_DMG_URL=file://$CMUX_TEST_DMG
    expect 3 /bin/bash "$PACKAGE_DIR/install-next.sh"
    assert test ! -e "$STATE/downloads/$CMUX_NEXT_DMG_NAME.part"
    assert_old
    inspect "$HOME" > "$CASE_DIR/home.after"; cmp "$CASE_DIR/home.before" "$CASE_DIR/home.after"
}
T4() {
    start_dummy "$APP/Contents/MacOS/cmux"
    expect 75 install
    assert grep -q 'Cmd-Q' "$CASE_DIR/command.out"
    assert test -f "$STATE/staged/$CMUX_NEXT_BUILD/staged.ok"
    assert test ! -d "$STATE/snapshots"
    assert_old
    stop_dummy
    expect 0 install
}
T5() {
    pristine_next
    # --no-icon is a no-op; an ordinary install must reuse this pristine stage.
    expect 0 install --stage-only --no-icon
    expect 1 reapply --app "$STATE/staged/$CMUX_NEXT_BUILD/$CMUX_APP_NAME" --check
    expect 0 install
    assert grep -Fq "Icon: the Spike icon is applied after cmux NIGHTLY's first launch" "$CASE_DIR/command.out"
    load_state
    assert test "$(plist "$APP" CFBundleShortVersionString)" = "$CMUX_NEXT_VERSION"
    # Independently compare every Contents byte, and reject any bundle-root additions.
    inspect --expect-pristine "$CASE_DIR/pristine.app" "$APP"
    assert_pristine_install
    assert test ! -e "$ICON_DIR/.last-check"
    inspect "$BACK" > "$CASE_DIR/backup"; cmp "$CASE_DIR/app.before" "$CASE_DIR/backup"
    assert_profile_snapshot
    assert_inventory_snapshot
    cmp "$CMUX_TEST_HOOK" "$SNAP/hook/script"
    cmp "$PACKAGE_DIR/reapply-icon.sh" "$ICON_DIR/reapply.sh"
    cmp "$CASE_DIR/profile-before/.bashrc" "$HOME/.bashrc"
    assert test -z "$(running_pids)"
    # Execute the installed hook from another cwd to prove it is self-contained.
    (cd "$CASE_DIR"; expect 1 /bin/bash "$ICON_DIR/reapply.sh" --check)
    assert grep -Fq 'applied=no launch_approved=no' "$CASE_DIR/command.out"
    approval_app "$APP"
    start_bundle_process
    (cd "$CASE_DIR"; expect 0 /bin/bash "$ICON_DIR/reapply.sh" --force)
    assert_icon_state yes yes
    inspect --expect-next-patch "$APPROVAL_BASELINE" "$APP" "$ICNS"
    stop_dummy
}
T6() {
    expect 0 install
    inspect "$SB" --ignore-logs > "$CASE_DIR/before"
    expect 0 install
    assert grep -q 'already on cmux NEXT NIGHTLY' "$CASE_DIR/command.out"
    inspect "$SB" --ignore-logs > "$CASE_DIR/after"
    cmp "$CASE_DIR/before" "$CASE_DIR/after"
    assert_pristine_install
    # The already-installed path still calls reapply, even with the no-op alias.
    approval_app "$APP"
    start_bundle_process
    expect 0 install --no-icon
    assert_icon_state yes yes
    inspect "$SB" --ignore-logs > "$CASE_DIR/before"
    expect 0 install
    inspect "$SB" --ignore-logs > "$CASE_DIR/after"
    cmp "$CASE_DIR/before" "$CASE_DIR/after"
    stop_dummy
}
T7() {
    expect 0 install
    assert_pristine_install
    load_state
    assert_profile_snapshot
    assert_inventory_snapshot
    # A same-version backup with an unrelated identity must be rejected up front.
    clone_app "$CMUX_TEST_OLD_APP" "$CASE_DIR/wrong-backup.app"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.example.wrong' "$CASE_DIR/wrong-backup.app/Contents/Info.plist"
    mv "$BACK" "$CASE_DIR/preserved-backup.app"
    inspect "$APP" > "$CASE_DIR/installed.before"
    expect 4 rollback --from-backup "$CASE_DIR/wrong-backup.app"
    inspect "$APP" > "$CASE_DIR/installed.after"
    cmp "$CASE_DIR/installed.before" "$CASE_DIR/installed.after"
    mv "$CASE_DIR/preserved-backup.app" "$BACK"
    # NEXT moves legacy content and leaves links; preserve those target bytes.
    mv "$HOME/.config/cmux/marker" "$HOME/.config/cmux-next/migrated-marker"
    printf 'NEXT data\n' > "$HOME/.config/cmux-next/migrated-marker"
    ln -s "$HOME/.config/cmux-next/migrated-marker" "$HOME/.config/cmux/marker"
    mv "$HOME/Library/Application Support/cmux/sessions" "$HOME/Library/Application Support/cmux-next/migrated-sessions"
    printf 'NEXT session data\n' > "$HOME/Library/Application Support/cmux-next/migrated-sessions/marker"
    ln -s "$HOME/Library/Application Support/cmux-next/migrated-sessions" "$HOME/Library/Application Support/cmux/sessions"
    printf 'NEXT changed its own config\n' > "$HOME/.config/cmux-next/marker"
    printf 'NEXT terminal state\n' > "$HOME/Library/Application Support/cmux-tui/marker"
    printf 'NEXT log data\n' > "$HOME/Library/Logs/com.cmuxterm.app.nightly/marker"
    inspect_inventory_roots > "$CASE_DIR/inventory.before-rollback"
    mkdir -p "$HOME/Library/WebKit/com.cmuxterm.app.nightly" "$HOME/Library/Containers/new.cmux.nightly"
    echo created > "$HOME/Library/WebKit/com.cmuxterm.app.nightly/marker"
    echo discovered > "$HOME/Library/Containers/new.cmux.nightly/marker"
    python3 -I - "$PREF_DOMAIN" <<'PY'
import plistlib, sys
from pathlib import Path
path = Path(sys.argv[1])
prefs = plistlib.loads(path.read_bytes())
prefs['theme'] = 'changed'
path.write_bytes(plistlib.dumps(prefs, fmt=plistlib.FMT_BINARY))
PY
    cp -p "$PREF_DOMAIN" "$CASE_DIR/prefs.changed"
    echo '# user added a line' >> "$HOME/.bashrc"
    cp -p "$HOME/.bashrc" "$CASE_DIR/bashrc.changed"
    expect 0 rollback
    assert grep -q 'Inventory-only NEXT roots left in place' "$CASE_DIR/command.out"
    while IFS= read -r REL; do
        # The discovered-only state root is covered by the inventory comparison.
        [ "$REL" != .local/state/cmux-discovered ] || continue
        assert grep -Fxq "  $HOME/$REL" "$CASE_DIR/command.out"
    done < <(inventory_test_roots)
    assert_old
    while IFS=$'\t' read -r ID _ROOT_STATE REL; do
        assert same_fingerprint "$HOME/$REL" "$SNAP/fingerprints/$ID"
    done < "$SNAP/roots.tsv"
    assert test -f "$HOME/.config/cmux/marker"
    assert test ! -L "$HOME/.config/cmux/marker"
    assert test -d "$HOME/Library/Application Support/cmux/sessions"
    assert test ! -L "$HOME/Library/Application Support/cmux/sessions"
    cmp "$CASE_DIR/profile-before/.config/cmux/marker" "$HOME/.config/cmux/marker"
    cmp "$CASE_DIR/profile-before/Library/Application Support/cmux/sessions/marker" "$HOME/Library/Application Support/cmux/sessions/marker"
    inspect_inventory_roots > "$CASE_DIR/inventory.after-rollback"
    cmp "$CASE_DIR/inventory.before-rollback" "$CASE_DIR/inventory.after-rollback"
    cmp "$CMUX_TEST_HOOK" "$ICON_DIR/reapply.sh"
    cmp "$CASE_DIR/bashrc.changed" "$HOME/.bashrc"
    inspect --equal-plists "$CASE_DIR/profile-before/$PREF_REL" "$SNAP/prefs/$CMUX_BUNDLE_ID.plist"
    inspect --equal-plists "$SNAP/prefs/$CMUX_BUNDLE_ID.plist" "$PREF_DOMAIN"
    assert test -f "$HOME/Library/Containers/new.cmux.nightly/marker"
    DIS=$(find "$STATE/rollback-displaced" -mindepth 1 -maxdepth 1 -type d)
    assert grep -q 'NEXT data' "$DIS/profile/.config/cmux/marker"
    assert test -L "$DIS/profile/.config/cmux/marker"
    assert test "$(readlink "$DIS/profile/.config/cmux/marker")" = "$HOME/.config/cmux-next/migrated-marker"
    assert test -L "$DIS/profile/Library/Application Support/cmux/sessions"
    assert test "$(readlink "$DIS/profile/Library/Application Support/cmux/sessions")" = "$HOME/Library/Application Support/cmux-next/migrated-sessions"
    assert test -f "$DIS/profile/Library/WebKit/com.cmuxterm.app.nightly/marker"
    assert test ! -e "$DIS/profile/Library/Containers"
    assert test -f "$DIS/prefs/$CMUX_BUNDLE_ID.plist"
    inspect --equal-plists "$CASE_DIR/prefs.changed" "$DIS/prefs/$CMUX_BUNDLE_ID.plist"
    assert test -d "$DIS/$CMUX_APP_NAME"
    inspect "$SB" > "$CASE_DIR/before"
    expect 0 rollback
    assert grep -q 'already rolled back' "$CASE_DIR/command.out"
    inspect "$SB" > "$CASE_DIR/after"; cmp "$CASE_DIR/before" "$CASE_DIR/after"
}
T8() {
    mkdir -p "$STATE/downloads"
    cp -c "$CMUX_TEST_DMG" "$STATE/downloads/$CMUX_NEXT_DMG_NAME"
    expect 0 /bin/bash "$PACKAGE_DIR/install-next.sh"
    load_state; FIRST_SNAP=$SNAP
    # Restoring saved preferences must also work when NEXT removed the file.
    rm -f "$PREF_DOMAIN"
    assert test ! -e "$PREF_DOMAIN"
    expect 0 rollback
    inspect --equal-plists "$FIRST_SNAP/prefs/$CMUX_BUNDLE_ID.plist" "$PREF_DOMAIN"
    expect 0 /bin/bash "$PACKAGE_DIR/install-next.sh"
    load_state
    assert test "$FIRST_SNAP" != "$SNAP"
    assert test -f "$FIRST_SNAP/snapshot.ok"
    assert test -f "$SNAP/snapshot.ok"
    assert test "$(generation "$APP")" = next
    assert_pristine_install
}
T9() {
    pristine_next
    approval_app "$CASE_DIR/pristine.app"
    assert_icon_state no no
    assert_deferred
    assert_deferred --force
    assert test ! -e "$ICON_DIR/.last-check"
    printf 'existing stamp\n' > "$ICON_DIR/.last-check"
    touch -t 202001020304 "$ICON_DIR/.last-check"
    assert_deferred --force
    start_dummy "$APP/Contents/Resources/bin/cmux-tui"
    assert_icon_state no no
    assert_deferred --force
    stop_dummy
    start_dummy "$APP/Contents/MacOS/cmux-helper"
    assert_icon_state no no
    assert_deferred --force
    stop_dummy
    # A spoofed argv[0] is not proof that this bundle passed first launch.
    start_dummy "$APP/Contents/MacOS/cmux"
    assert_icon_state no no
    assert_deferred --force
    stop_dummy
    start_bundle_process
    assert_icon_state no yes
    expect 0 reapply --force
    assert_icon_state yes yes
    inspect --expect-next-patch "$APPROVAL_BASELINE" "$APP" "$ICNS"
    # The approval fixture has a test executable; verify the actual resource
    # patch on a separate pristine clone with its original signed main binary.
    clone_app "$CASE_DIR/pristine.app" "$CASE_DIR/signature-patched.app"
    cp -p "$APP/Contents/Resources/Assets.car" "$CASE_DIR/signature-patched.app/Contents/Resources/Assets.car"
    cp -p "$APP/Contents/Resources/AppIcon-Nightly.icns" "$CASE_DIR/signature-patched.app/Contents/Resources/AppIcon-Nightly.icns"
    assert_patched_signature "$CASE_DIR/signature-patched.app"
    inspect "$SB" > "$CASE_DIR/before"
    expect 0 reapply
    expect 0 reapply --force
    inspect "$SB" > "$CASE_DIR/after"; cmp "$CASE_DIR/before" "$CASE_DIR/after"
    local old_inode
    old_inode=$(stat -f %i "$APP/Contents/MacOS/cmux")
    mv "$APP" "$CASE_DIR/icon-patched.app"; clone_app "$APPROVAL_BASELINE" "$APP"
    assert test "$(stat -f %i "$APP/Contents/MacOS/cmux")" != "$old_inode"
    assert_icon_state no no
    # An ordinary invocation is debounced; a forced invocation still defers.
    expect 0 reapply
    assert_deferred --force
    stop_dummy
    start_bundle_process
    assert_icon_state no yes
    expect 0 reapply
    assert_icon_state no yes
    # Holding old resource descriptors tests replacement instead of truncation.
    exec 8< "$APP/Contents/Resources/Assets.car"
    exec 9< "$APP/Contents/Resources/AppIcon-Nightly.icns"
    expect 0 reapply --force
    cmp "$APPROVAL_BASELINE/Contents/Resources/Assets.car" /dev/fd/8
    cmp "$APPROVAL_BASELINE/Contents/Resources/AppIcon-Nightly.icns" /dev/fd/9
    exec 8<&- 9<&-
    assert_icon_state yes yes
    inspect --expect-next-patch "$APPROVAL_BASELINE" "$APP" "$ICNS"
    stop_dummy
    assert_icon_state yes no
    mv "$ICNS" "$CASE_DIR/icon.icns"
    expect 0 reapply --force
    assert test ! -s "$CASE_DIR/command.out"
    expect 1 reapply --check
    mv "$APP" "$CASE_DIR/second-patched.app"; clone_app "$APPROVAL_BASELINE" "$APP"
    echo wrong > "$ICNS"
    start_bundle_process
    inspect "$APP" > "$CASE_DIR/before"
    expect 1 reapply --force
    inspect "$APP" > "$CASE_DIR/after"; cmp "$CASE_DIR/before" "$CASE_DIR/after"
    stop_dummy
}
T10() {
    approval_app "$APP"
    assert_icon_state no no
    assert_deferred
    assert_deferred --force
    assert test ! -e "$ICON_DIR/.last-check"
    start_dummy "$APP/Contents/MacOS/cmux"
    assert_icon_state no no
    assert_deferred --force
    stop_dummy
    start_bundle_process
    assert_icon_state no yes
    expect 0 reapply --force
    assert_icon_state yes yes
    assert grep -q 'generation=legacy method=catalog-patch applied=yes' "$CASE_DIR/command.out"
    inspect "$SB" > "$CASE_DIR/before"
    expect 0 reapply --force
    inspect "$SB" > "$CASE_DIR/after"; cmp "$CASE_DIR/before" "$CASE_DIR/after"
    local old_inode
    old_inode=$(stat -f %i "$APP/Contents/MacOS/cmux")
    mv "$APP" "$CASE_DIR/patched-legacy.app"
    clone_app "$APPROVAL_BASELINE" "$APP"
    assert test "$(stat -f %i "$APP/Contents/MacOS/cmux")" != "$old_inode"
    assert_icon_state no no
    assert_deferred --force
    stop_dummy
    start_bundle_process
    exec 6< "$APP/Contents/Resources/Assets.car"
    exec 7< "$APP/Contents/Resources/AppIcon-Nightly.icns"
    expect 0 reapply --force
    cmp "$APPROVAL_BASELINE/Contents/Resources/Assets.car" /dev/fd/6
    cmp "$APPROVAL_BASELINE/Contents/Resources/AppIcon-Nightly.icns" /dev/fd/7
    exec 6<&- 7<&-
    assert_icon_state yes yes
    stop_dummy
}
T11() {
    export CMUX_UPD_TEST_FAIL_AFTER_BACKUP=1
    expect 5 install
    assert_old
    inspect "$HOME" > "$CASE_DIR/home.after"
    cmp "$CASE_DIR/home.before" "$CASE_DIR/home.after"
    unset CMUX_UPD_TEST_FAIL_AFTER_BACKUP
    # A cached pristine stage must reject every changed resource.
    local extra=$STATE/staged/$CMUX_NEXT_BUILD/$CMUX_APP_NAME/Contents/unexpected-resource
    printf unexpected > "$extra"
    expect 4 install
    assert_old
    assert grep -q 'Cached staged app differs' "$CASE_DIR/command.out"
    rm "$extra"
    # Even exactly the former two-resource exception is forbidden in a cache.
    local resources=$STATE/staged/$CMUX_NEXT_BUILD/$CMUX_APP_NAME/Contents/Resources
    cp -p "$resources/Assets.car" "$CASE_DIR/stock.car"
    cp -p "$resources/AppIcon-Nightly.icns" "$CASE_DIR/stock.icns"
    /usr/bin/perl -pi -e 's/AppIcon-Nightly/AppIcon-Xightly/g' "$resources/Assets.car"
    cp "$ICNS" "$resources/AppIcon-Nightly.icns"
    expect 4 install
    assert_old
    assert grep -q 'Cached staged app differs' "$CASE_DIR/command.out"
    cp -p "$CASE_DIR/stock.car" "$resources/Assets.car"
    cp -p "$CASE_DIR/stock.icns" "$resources/AppIcon-Nightly.icns"
    expect 0 install
    assert grep -q 'Reusing verified staged app' "$CASE_DIR/command.out"
    assert test "$(generation "$APP")" = next
    assert_pristine_install
}
T12() {
    mkdir "$STATE/.lock"; echo "$$" > "$STATE/.lock/pid"
    expect 6 install
    assert grep -q 'Another update' "$CASE_DIR/command.out"
    # macOS pid_max is below this value; ensure it really has no owner.
    if kill -0 999999 2>/dev/null; then echo 'Unexpected live sentinel pid'; return 1; fi
    echo 999999 > "$STATE/.lock/pid"
    expect 0 install --stage-only
    assert test ! -d "$STATE/.lock"
}
T13() {
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.example.wrong' "$APP/Contents/Info.plist"
    inspect "$SB" > "$CASE_DIR/before"
    expect 6 install
    inspect "$SB" > "$CASE_DIR/after"; cmp "$CASE_DIR/before" "$CASE_DIR/after"
}
T14() {
    chmod a-w "$APPS_DIR"
    expect 5 install
    assert_old
    assert grep -q 'Privacy & Security > App Management' "$CASE_DIR/command.out"
    chmod u+w "$APPS_DIR"
    expect 0 install
    assert grep -q 'Reusing verified staged app' "$CASE_DIR/command.out"
    assert_pristine_install
}

T15() {
    # Rollback needs a completed install record before the terminal host starts.
    expect 0 install
    assert test -f "$STATE/state.env"
    start_dummy "$HOME/Library/Application Support/cmux-tui/host-exe/abc/cmux-tui-host"
    inspect "$SB" > "$CASE_DIR/before"
    expect 75 rollback
    assert grep -Fxq "  pid $DUMMY_PID: /bin/sleep" "$CASE_DIR/command.out"
    assert grep -Fq 'Quit cmux NIGHTLY and end its terminal sessions: press Shift-Cmd-P (command palette), run "Quit and End Sessions, Keep Layout", wait ~40 s, then run:' "$CASE_DIR/command.out"
    inspect "$SB" > "$CASE_DIR/after"; cmp "$CASE_DIR/before" "$CASE_DIR/after"
    assert test ! -d "$STATE/rollback-displaced"
    stop_dummy
    rm -f "$PREF_DOMAIN"
    assert test ! -e "$PREF_DOMAIN"
    expect 0 rollback
    assert_old
    inspect --equal-plists "$CASE_DIR/profile-before/$PREF_REL" "$PREF_DOMAIN"
}
T16() {
    # A process merely mentioning either path in its arguments must not block.
    python3 -I -c 'import pathlib, sys, time; pathlib.Path(sys.argv[1]).touch(); time.sleep(600)' \
        "$CASE_DIR/mention.ready" "$APP/Contents/Resources/bin/cmux-tui" \
        "$HOME/Library/Application Support/cmux-tui/host-exe/abc/cmux-tui-host" </dev/null >/dev/null 2>&1 &
    DUMMY_PID=$!
    local attempt=0
    while [ ! -f "$CASE_DIR/mention.ready" ] && [ "$attempt" -lt 100 ]; do
        sleep 0.1; attempt=$((attempt + 1))
    done
    assert test -f "$CASE_DIR/mention.ready"
    assert test -z "$(running_pids)"
    assert_icon_state no no
    assert_deferred --force
    rm -f "$ICON_DIR/reapply.log" "$ICON_DIR/.last-deferred"
    stop_dummy
    start_dummy "$APP/Contents/Resources/bin/cmux-tui"
    expect 75 install
    assert grep -Fxq "  pid $DUMMY_PID: /bin/sleep" "$CASE_DIR/command.out"
    assert test -f "$STATE/staged/$CMUX_NEXT_BUILD/staged.ok"
    assert test ! -d "$STATE/snapshots"
    assert_old
    inspect "$HOME" > "$CASE_DIR/home.after"; cmp "$CASE_DIR/home.before" "$CASE_DIR/home.after"
    stop_dummy
    expect 0 install
}

T20() {
    local missing=$CASE_DIR/missing.dmg
    assert test ! -e "$missing"
    expect 3 /bin/bash "$PACKAGE_DIR/install-next.sh" --dmg "$missing"
    assert grep -Fiq 'not found' "$CASE_DIR/command.out"
    assert grep -Fq "$missing" "$CASE_DIR/command.out"
    assert_old
    inspect "$HOME" > "$CASE_DIR/home.after"; cmp "$CASE_DIR/home.before" "$CASE_DIR/home.after"
}

T21() {
    # Include a space to exercise the shell quoting in the printed command too.
    local input_dir=$CASE_DIR/input rerun
    mkdir -p "$input_dir" "$CASE_DIR/other-cwd"
    cp -c "$CMUX_TEST_DMG" "$input_dir/relative input.dmg"
    start_dummy "$APP/Contents/MacOS/cmux"
    (cd "$input_dir"; expect 75 /bin/bash "$PACKAGE_DIR/install-next.sh" --dmg './relative input.dmg')
    assert test -f "$STATE/staged/$CMUX_NEXT_BUILD/staged.ok"
    assert test ! -d "$STATE/snapshots"
    assert_old
    inspect "$HOME" > "$CASE_DIR/home.after"; cmp "$CASE_DIR/home.before" "$CASE_DIR/home.after"
    # Read, but do not execute, the command while checking its argument boundaries.
    rerun=$(python3 -I - "$CASE_DIR/command.out" "$PACKAGE_DIR/install-next.sh" "$input_dir/relative input.dmg" <<'PY'
from pathlib import Path
import shlex
import sys

lines = [line for line in Path(sys.argv[1]).read_text().splitlines() if line.startswith('/bin/bash ')]
assert len(lines) == 1, f'Expected one rerun command, got {lines!r}'
args = shlex.split(lines[0])
assert len(args) == 4 and args[:3] == ['/bin/bash', sys.argv[2], '--dmg'], args
assert Path(args[3]).is_absolute(), f'Rerun --dmg must be absolute: {args[3]!r}'
assert Path(args[3]).resolve() == Path(sys.argv[3]).resolve(), args
print(lines[0])
PY
    )
    stop_dummy
    # Execute the exact printed command with the same sandbox environment.
    (cd "$CASE_DIR/other-cwd"; expect 0 /bin/bash -c "$rerun")
    assert test "$(generation "$APP")" = next
    assert_pristine_install
}

# shellcheck source=regression-helpers.sh
. "$TEST_DIR/regression-helpers.sh"
# shellcheck source=regression-cases.sh
. "$TEST_DIR/regression-cases.sh"
# shellcheck source=unit-cases.sh
. "$TEST_DIR/unit-cases.sh"
if [ "${1:-}" = --case ]; then
    # Install before setup: setup errors must take the same cleanup path.
    trap cleanup_case EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    case "$2" in T17|T18|T19|T28|T35|T36|T43) setup_unit_case "$2" ;; *) setup_case "$2" ;; esac
    "$2"
    exit 0
fi
if [ "$#" = 0 ]; then set -- T1 T2 T3 T4 T5 T6 T7 T8 T9 T10 T11 T12 T13 T14 T15 T16 T17 T18 T19 T20 T21 T22 T23 T24 T25 T26 T27 T28 T29 T30 T31 T32 T33 T34 T35 T36 T37 T38 T39 T40 T41 T42 T43 T44 T45 T46 T47 T48 T49; fi
CMUX_TEST_CASE_TIMEOUT=${CMUX_TEST_CASE_TIMEOUT:-900}
case "$CMUX_TEST_CASE_TIMEOUT" in
    ''|*[!0-9]*|0*) echo 'CMUX_TEST_CASE_TIMEOUT must be a positive integer (seconds)' >&2; exit 2 ;;
esac
NEEDS_FIXTURES=0
for TEST in "$@"; do
    case "$TEST" in T17|T18|T19|T28|T35|T36|T43) ;; T[1-9]|T1[0-6]|T2[0-79]|T3[0-47-9]|T4[0124-9]) NEEDS_FIXTURES=1 ;; *) echo "Unknown test: $TEST"; exit 2 ;; esac
done
PARSE_FAILED=0
while IFS= read -r SCRIPT; do /bin/bash -n "$SCRIPT" || PARSE_FAILED=1; done < <(find "$PACKAGE_DIR" -path '*/.work.*' -prune -o -name '*.sh' -type f -print)
[ "$PARSE_FAILED" = 0 ] || exit 1
echo 'PASS bash 3.2 syntax'
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -P SCRIPTDIR -x "$PACKAGE_DIR"/*.sh "$PACKAGE_DIR/lib/common.sh" "$TEST_DIR"/*.sh
    echo 'PASS shellcheck'
else echo 'SKIP shellcheck: not installed (optional)'; fi
/bin/bash "$TEST_DIR/check-helpers.sh"
MISSING=0
if [ "$NEEDS_FIXTURES" = 1 ]; then
    for FIXTURE in "$CMUX_TEST_OLD_APP" "$CMUX_TEST_DMG" "$CMUX_TEST_ICNS" "$CMUX_TEST_HOOK"; do
        if [ ! -e "$FIXTURE" ]; then echo "FIXTURE MISSING: $FIXTURE"; MISSING=1; fi
    done
fi
CMUX_TEST_WORK=$(mktemp -d "$TEST_DIR/.work.XXXXXX")
export CMUX_TEST_WORK
# hdiutil refuses a second attach of the same file even at another mountpoint.
# Every child, server and partial-file seed uses this one private source clone.
# Never attach, modify or detach the caller's original fixture.
PRIVATE_DMG=$CMUX_TEST_WORK/fixture.dmg
cleanup_suite() {
    local rc=$? cleanup_rc=0
    trap - EXIT
    /usr/bin/perl "$TEST_DIR/case-timeout.pl" 30 /bin/rm -f "$PRIVATE_DMG" </dev/null || cleanup_rc=$?
    if [ "$rc" = 0 ]; then rc=$cleanup_rc; fi
    exit "$rc"
}
trap cleanup_suite EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
if [ "$NEEDS_FIXTURES" = 1 ] && [ "$MISSING" = 0 ]; then
    /bin/cp -c "$CMUX_TEST_DMG" "$PRIVATE_DMG"
    export CMUX_TEST_DMG=$PRIVATE_DMG
fi
PASS=0; FAIL=0; SKIP=0
RESULTS=()
for TEST in "$@"; do
    case "$TEST" in T17|T18|T19|T28|T35|T36|T43) ;; *)
        if [ "$MISSING" = 1 ]; then
            RESULTS+=("$TEST SKIP: REQUIRED FIXTURES ABSENT")
            echo "${RESULTS[${#RESULTS[@]}-1]}"; SKIP=$((SKIP + 1)); continue
        fi ;;
    esac
    echo "$TEST RUN"
    RESULT=0
    /usr/bin/perl "$TEST_DIR/case-timeout.pl" "$CMUX_TEST_CASE_TIMEOUT" \
        /bin/bash "$TEST_DIR/run.sh" --case "$TEST" </dev/null > "$CMUX_TEST_WORK/$TEST.log" 2>&1 || RESULT=$?
    # A killed shell cannot run its EXIT trap. Sweep only mounts below this
    # case's private directory, including nested setups and installer mounts.
    CLEANUP_RESULT=0
    /usr/bin/perl "$TEST_DIR/case-timeout.pl" 30 \
        python3 -I "$TEST_DIR/cleanup-case.py" "$CMUX_TEST_WORK/$TEST" \
        </dev/null >> "$CMUX_TEST_WORK/$TEST.log" 2>&1 || CLEANUP_RESULT=$?
    # Logs survive until the full run finishes; release clone/mount scratch promptly.
    # Preserve scratch if detach failed; never walk/remove a still-mounted DMG.
    if [ "$CLEANUP_RESULT" = 0 ] && [ -d "$CMUX_TEST_WORK/$TEST" ]; then
        /usr/bin/perl "$TEST_DIR/case-timeout.pl" 30 \
            /bin/rm -rf "${CMUX_TEST_WORK:?}/${TEST:?}" </dev/null >> "$CMUX_TEST_WORK/$TEST.log" 2>&1 || CLEANUP_RESULT=$?
    fi
    if { [ "$RESULT" = 0 ] || [ "$RESULT" = 77 ]; } && [ "$CLEANUP_RESULT" != 0 ]; then RESULT=$CLEANUP_RESULT; fi
    if [ "$RESULT" = 0 ]; then RESULTS+=("$TEST PASS"); PASS=$((PASS + 1))
    elif [ "$RESULT" = 77 ]; then RESULTS+=("$TEST SKIP: runtime prerequisite unavailable (see log)"); SKIP=$((SKIP + 1))
    else
        if [ "$RESULT" = 124 ]; then RESULTS+=("$TEST FAIL (timeout)")
        else RESULTS+=("$TEST FAIL (exit $RESULT)"); fi
        FAIL=$((FAIL + 1))
    fi
    echo "${RESULTS[${#RESULTS[@]}-1]}"
    if [ "$RESULT" != 0 ]; then tail -50 "$CMUX_TEST_WORK/$TEST.log"; fi
done
printf '%s\n' "${RESULTS[@]}"
echo "Final: $PASS PASS, $FAIL FAIL, $SKIP SKIP"
if [ "$FAIL" != 0 ]; then echo "Failure logs: $CMUX_TEST_WORK"; exit 1; fi
/usr/bin/perl "$TEST_DIR/case-timeout.pl" 30 /bin/rm -rf "$CMUX_TEST_WORK" </dev/null
