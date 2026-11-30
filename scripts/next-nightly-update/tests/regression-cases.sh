#!/bin/bash
# T22-T49: installer, rollback and hook regressions.
# shellcheck disable=SC2154
T22() {
    local kind executable directory argv0
    # Separate transactions cover both launchd argv forms at both entrypoints.
    for kind in relative bare; do
        setup_case "T22/$kind"
        if [ "$kind" = relative ]; then
            process_test_bundle "$CASE_DIR/vendor-legacy.app"
            directory=$APP; argv0=Contents/Resources/bin/cmux
        else
            directory=$HOME/Library/Application\ Support/cmux-tui/host-exe/test
            argv0=cmux-tui-host
        fi
        executable=./$argv0
        prepare_sleep "$directory/$argv0"
        inspect "$APP" > "$CASE_DIR/app.before"
        start_relative_process "$directory" "$argv0" "$executable"
        expect 75 install
        assert grep -Fxq "  pid $DUMMY_PID: $directory/$argv0" "$CASE_DIR/command.out"
        assert_old
        stop_dummy
        expect 0 install
        load_state
        # The install replaced the app; seed the NEXT clone too for rollback.
        if [ "$kind" = relative ]; then
            process_test_bundle "$CASE_DIR/vendor-next.app"
            prepare_sleep "$directory/$argv0"
        fi
        inspect "$APP" > "$CASE_DIR/next.before"
        start_relative_process "$directory" "$argv0" "$executable"
        expect 75 rollback
        assert grep -Fxq "  pid $DUMMY_PID: $directory/$argv0" "$CASE_DIR/command.out"
        inspect "$APP" > "$CASE_DIR/next.after"
        cmp "$CASE_DIR/next.before" "$CASE_DIR/next.after"
        assert test ! -d "$STATE/rollback-displaced"
        stop_dummy
    done
}
T23() {
    local root=$HOME/Library/Application\ Support/com.cmuxterm.app.nightly id
    # Bind by a short relative name: macOS sockaddr_un has a short path limit.
    python3 -I - "$root" <<'PY'
import os, socket, sys
os.chdir(sys.argv[1])
with socket.socket(socket.AF_UNIX) as sock:
    sock.bind('test.socket')
PY
    mkfifo "$root/test.fifo"
    expect 0 install --stage-only
    expect 0 bounded 180 /bin/bash "$PACKAGE_DIR/install-next.sh" --dmg "$CMUX_TEST_DMG"
    load_state
    # shellcheck disable=SC2016
    id=$(awk -F '\t' '$3=="Library/Application Support/com.cmuxterm.app.nightly" {print $1}' "$SNAP/roots.tsv")
    assert test -n "$id"
    assert test ! -e "$SNAP/roots/$id/test.socket"
    assert test ! -e "$SNAP/roots/$id/test.fifo"
    if grep -Eq 'test\.(socket|fifo)' "$SNAP/fingerprints/$id"; then
        echo 'Fingerprint included a special file skipped by the snapshot'; return 1
    fi
    assert same_fingerprint "$SNAP/roots/$id" "$SNAP/fingerprints/$id"
    # Force an actual profile restore, preserving the live IPC nodes in displaced.
    printf changed > "$root/marker"
    expect 0 bounded 180 /bin/bash "$PACKAGE_DIR/rollback-next.sh"
    cmp "$CASE_DIR/profile-before/Library/Application Support/com.cmuxterm.app.nightly/marker" "$root/marker"
    assert same_fingerprint "$root" "$SNAP/fingerprints/$id"
    assert grep -Eiq 'profile.*(equal|match)|(equal|match).*profile' "$CASE_DIR/command.out"
}
T24() {
    local scenario unrelated other_rc
    for scenario in first only other_rc; do
        setup_case "T24/$scenario"
        unrelated=$HOME/bin/reapply-something.sh
        mkdir -p "$(dirname "$unrelated")"
        printf '#!/bin/bash\nprintf "unrelated maintenance\\n"\n' > "$unrelated"
        cp -p "$unrelated" "$CASE_DIR/unrelated.before"
        case "$scenario" in
            first)
                cp "$HOME/.bashrc" "$CASE_DIR/bashrc.real"
                { printf '"%s"\n' "$unrelated"; cat "$CASE_DIR/bashrc.real"; } > "$HOME/.bashrc" ;;
            only) printf '"%s"\n' "$unrelated" > "$HOME/.bashrc" ;;
            other_rc)
                other_rc=$HOME/.zshrc
                printf 'bash "%s"\n' "$unrelated" > "$other_rc"
                cp -p "$other_rc" "$CASE_DIR/other-rc.before" ;;
        esac
        expect 0 install
        cmp "$CASE_DIR/unrelated.before" "$unrelated"
        assert grep -Fq cmux-spike-icon "$ICON_DIR/reapply.sh"
        assert grep -Fq AppIcon-Xightly "$ICON_DIR/reapply.sh"
        if [ "$scenario" = other_rc ]; then
            cmp "$CASE_DIR/other-rc.before" "$other_rc"
            assert grep -Ei '(warn|notice|attention).*\.zshrc|\.zshrc.*(warn|notice|attention)' "$CASE_DIR/command.out"
            assert grep -Ei '(warn|notice|attention).*\.zshrc|\.zshrc.*(warn|notice|attention)' "$STATE"/logs/install-*.log
        fi
    done
}
T25() {
    local target=$HOME/dotfiles/cmux
    mkdir -p "$(dirname "$target")"
    mv "$HOME/.config/cmux" "$target"
    ln -s "$target" "$HOME/.config/cmux"
    inspect "$target" > "$CASE_DIR/target.before"
    expect 0 install
    printf 'symlink target changed by NEXT\n' > "$target/marker"
    printf 'new target content must survive\n' > "$target/new-file"
    cp "$target/marker" "$CASE_DIR/changed-marker"
    cp "$target/new-file" "$CASE_DIR/changed-new-file"
    expect 0 rollback
    assert test -L "$HOME/.config/cmux"
    assert test "$(readlink "$HOME/.config/cmux")" = "$target"
    inspect "$target" > "$CASE_DIR/target.after"
    cmp "$CASE_DIR/target.before" "$CASE_DIR/target.after"
    assert_preserved_file "$CASE_DIR/changed-marker"
    assert_preserved_file "$CASE_DIR/changed-new-file"
}
T26() {
    # Debounce must precede generation and process discovery, without any writes.
    touch "$ICON_DIR/.last-check"
    inspect "$ICON_DIR" > "$CASE_DIR/icon.before"
    stat -f '%m' "$ICON_DIR/.last-check" > "$CASE_DIR/stamp.before"
    expect 0 bounded 5 /bin/bash "$PACKAGE_DIR/reapply-icon.sh"
    assert test ! -s "$CASE_DIR/command.out"
    inspect "$ICON_DIR" > "$CASE_DIR/icon.after"
    stat -f '%m' "$ICON_DIR/.last-check" > "$CASE_DIR/stamp.after"
    cmp "$CASE_DIR/icon.before" "$CASE_DIR/icon.after"
    cmp "$CASE_DIR/stamp.before" "$CASE_DIR/stamp.after"
    python3 -I "$TEST_DIR/static-contracts.py" hook-order "$PACKAGE_DIR"
    rm "$ICON_DIR/.last-check"
    expect 0 reapply --force
    expect 0 reapply --force
    assert test "$(grep -c 'deferred:' "$ICON_DIR/reapply.log")" = 1
    # Upgrading the hook must invalidate an old hook's fresh debounce stamp.
    touch "$ICON_DIR/.last-check"
    expect 0 install
    assert test ! -e "$ICON_DIR/.last-check"
}
T27() {
    local scenario id completed
    for scenario in missing next; do
        setup_case "T27/$scenario"
        expect 0 install
        load_state
        id=$(field "$STATE/state.env" runid)
        completed=completed-$id
        # Preserve a distinct completed history record to test --status enumeration.
        sed "s/^runid=.*/runid=$completed/" "$STATE/state.env" > "$STATE/records/$completed.env"
        sed '/^completed_at=/d' "$STATE/state.env" > "$CASE_DIR/interrupted.env"
        cp "$CASE_DIR/interrupted.env" "$STATE/state.env"
        cp "$CASE_DIR/interrupted.env" "$STATE/records/$id.env"
        assert test -d "$BACK"
        if [ "$scenario" = missing ]; then mv "$APP" "$CASE_DIR/next.app"; fi
        inspect "$APP" > "$CASE_DIR/interrupted.before"
        expect 6 install
        python3 -I - "$CASE_DIR/command.out" "$PACKAGE_DIR/rollback-next.sh" "$id" <<'PY'
from pathlib import Path
import shlex, sys
expected = ['/bin/bash', sys.argv[2], '--run-id', sys.argv[3]]
for line in Path(sys.argv[1]).read_text().splitlines():
    start = line.find('/bin/bash ')
    if start >= 0 and shlex.split(line[start:]) == expected:
        break
else:
    raise AssertionError(f'Missing exact recovery command: {expected!r}')
PY
        inspect "$APP" > "$CASE_DIR/interrupted.after"
        cmp "$CASE_DIR/interrupted.before" "$CASE_DIR/interrupted.after"
        expect 0 install --status
        python3 -I - "$CASE_DIR/command.out" "$id" "$completed" <<'PY'
from pathlib import Path
import re, sys
lines = Path(sys.argv[1]).read_text().splitlines()
for runid, state in ((sys.argv[2], 'interrupted'), (sys.argv[3], 'completed')):
    assert any(runid in line and re.search(r'\b' + state + r'\b', line.replace(runid, ''), re.I)
               for line in lines), (runid, state, lines)
PY
    done
    python3 -I "$TEST_DIR/static-contracts.py" rollback-traps "$PACKAGE_DIR"
}
T28() {
    # A pure selector only: NEVER export, delete or import a real defaults domain.
    # The child shell expands these positional parameters.
    # shellcheck disable=SC2016
    expect 0 env HOME="$CMUX_TEST_REAL_HOME" CMUX_UPD_HOME="$CMUX_TEST_REAL_HOME" \
        /bin/bash -c 'UPD_PACKAGE_DIR=$1; . "$1/lib/common.sh"; prefs_mode' _ "$PACKAGE_DIR"
    assert grep -Fxq bundle "$CASE_DIR/command.out"
    # The child shell expands these positional parameters.
    # shellcheck disable=SC2016
    expect 0 env HOME="$CMUX_TEST_REAL_HOME" CMUX_UPD_HOME="$HOME" \
        /bin/bash -c 'UPD_PACKAGE_DIR=$1; . "$1/lib/common.sh"; prefs_mode' _ "$PACKAGE_DIR"
    assert grep -Fxq file "$CASE_DIR/command.out"
}
T29() {
    start_server ignore
    mkdir -p "$STATE/downloads"
    dd if="$CMUX_TEST_DMG" of="$STATE/downloads/$CMUX_NEXT_DMG_NAME.part" bs=1048576 count=40 2>/dev/null
    expect 0 /bin/bash "$PACKAGE_DIR/install-next.sh"
    assert verify_artifact "$STATE/downloads/$CMUX_NEXT_DMG_NAME"
    assert test ! -f "$STATE/downloads/$CMUX_NEXT_DMG_NAME.part"
    assert test "$(generation "$APP")" = next
    assert_download_receipt ignore
}
T30() {
    expect 0 install
    load_state
    clone_app "$BACK" "$CASE_DIR/user-backup.app"
    inspect "$CASE_DIR/user-backup.app" > "$CASE_DIR/source.before"
    rm -rf "$BACK"
    expect 0 rollback --from-backup "$CASE_DIR/user-backup.app"
    inspect "$CASE_DIR/user-backup.app" > "$CASE_DIR/source.after"
    inspect "$APP" > "$CASE_DIR/restored"
    cmp "$CASE_DIR/source.before" "$CASE_DIR/source.after"
    cmp "$CASE_DIR/source.before" "$CASE_DIR/restored"
    assert_restored_profile
}
T31() {
    local first second rolled_back
    expect 0 install
    first=$(field "$STATE/state.env" runid)
    expect 0 rollback
    rolled_back=$(field "$STATE/records/$first.env" rolled_back_at)
    printf 'second transaction profile\n' > "$HOME/.config/cmux/marker"
    expect 0 install
    second=$(field "$STATE/state.env" runid)
    assert test "$first" != "$second"
    inspect "$APP" > "$CASE_DIR/second.app"
    inspect "$HOME" > "$CASE_DIR/second.home"
    # The explicitly selected first record is complete under T39's contract;
    # the latest record would instead restore the app/profile from transaction 2.
    expect 0 rollback --run-id "$first"
    assert grep -Fq 'already rolled back at' "$CASE_DIR/command.out"
    assert test -n "$rolled_back"
    assert grep -Fq "$rolled_back" "$CASE_DIR/command.out"
    inspect "$APP" > "$CASE_DIR/selected.app"
    inspect "$HOME" > "$CASE_DIR/selected.home"
    cmp "$CASE_DIR/second.app" "$CASE_DIR/selected.app"
    cmp "$CASE_DIR/second.home" "$CASE_DIR/selected.home"
    assert test -z "$(field "$STATE/records/$second.env" rolled_back_at)"
}
T32() {
    expect 0 install
    load_state
    printf 'profile pending after interrupted rollback\n' > "$HOME/.config/cmux/marker"
    cp "$HOME/.config/cmux/marker" "$CASE_DIR/pending"
    export CMUX_UPD_TEST_FAIL_AFTER_APP_RESTORE=1
    expect 5 rollback
    unset CMUX_UPD_TEST_FAIL_AFTER_APP_RESTORE
    assert_old
    cmp "$CASE_DIR/pending" "$HOME/.config/cmux/marker"
    assert test -z "$(field "$STATE/state.env" rolled_back_at)"
    expect 0 rollback
    assert_old
    assert_restored_profile
    assert_preserved_file "$CASE_DIR/pending"
}
T33() {
    local attempt=0 ready=0 result=0 snapshot old_inode
    expect 0 install --stage-only
    old_inode=$(stat -f %i "$APP")
    export CMUX_UPD_TEST_HOLD_AFTER_SNAPSHOT=$CASE_DIR/continue-swap
    # The guard owns the installer process group, including any stuck copier.
    python3 -I "$TEST_DIR/bounded-command.py" 180 /bin/bash "$PACKAGE_DIR/install-next.sh" --dmg "$CMUX_TEST_DMG" </dev/null > "$CASE_DIR/install.out" 2>&1 &
    JOB_PID=$!
    while [ "$attempt" -lt 1200 ]; do
        for snapshot in "$STATE"/snapshots/*/snapshot.ok; do
            if [ -f "$snapshot" ]; then ready=1; break; fi
        done
        [ "$ready" = 0 ] || break
        kill -0 "$JOB_PID" 2>/dev/null || break
        sleep 0.1; attempt=$((attempt + 1))
    done
    assert test "$ready" = 1
    # A real hold must remain blocked until released. Without the new hook,
    # merely racing upgrade_hook could accidentally pass the existing recheck.
    sleep 2
    assert kill -0 "$JOB_PID"
    assert test "$(stat -f %i "$APP")" = "$old_inode"
    start_dummy "$APP/Contents/MacOS/cmux"
    touch "$CMUX_UPD_TEST_HOLD_AFTER_SNAPSHOT"
    wait "$JOB_PID" || result=$?
    JOB_PID=
    cat "$CASE_DIR/install.out"
    assert test "$result" = 75
    assert grep -Fxq "  pid $DUMMY_PID: /bin/sleep" "$CASE_DIR/install.out"
    assert_old
    assert test "$(generation "$APP")" = legacy
    assert test ! -f "$STATE/state.env"
    stop_dummy
}
T34() {
    expect 0 install
    printf '# user edited bashrc after install\nexport KEEP_ME=yes\n' > "$HOME/.bashrc"
    cp -p "$HOME/.bashrc" "$CASE_DIR/bashrc.changed"
    expect 0 rollback
    cmp "$CASE_DIR/bashrc.changed" "$HOME/.bashrc"
    assert grep -Eiq '\.bashrc.*(differ|chang)|(differ|chang).*\.bashrc' "$CASE_DIR/command.out"
}
T35() {
    # Deliberately cheap guard requested by the brief, not a full I/O fault test.
    python3 -I "$TEST_DIR/static-contracts.py" discovery "$PACKAGE_DIR"
}
T36() {
    local foreign=$CASE_DIR/foreign
    mkdir -p "$foreign/lib" "$ICON_DIR/.next-nightly-update/lib"
    cp "$PACKAGE_DIR/reapply-icon.sh" "$foreign/reapply-icon.sh"
    cp "$PACKAGE_DIR/lib/common.sh" "$ICON_DIR/.next-nightly-update/lib/"
    cp "$PACKAGE_DIR/manifest.env" "$ICON_DIR/.next-nightly-update/"
    export CMUX_TEST_CANARY=$CASE_DIR/foreign-library-sourced
    cat > "$foreign/lib/common.sh" <<'LIB'
#!/bin/bash
touch "$CMUX_TEST_CANARY"
exit 0
LIB
    expect 0 /bin/bash "$foreign/reapply-icon.sh" --help
    assert test ! -e "$CMUX_TEST_CANARY"
    assert grep -Fq 'Usage:' "$CASE_DIR/command.out"
}
T37() {
    local inode started failure
    pristine_next
    approval_app "$CASE_DIR/pristine.app"
    # Same argv[0], wrong mapped executable: absolutely no bundle/stamp write.
    start_dummy "$APP/Contents/MacOS/cmux"
    assert_icon_state no no
    assert_deferred --force
    stop_dummy
    start_bundle_process
    assert_icon_state no yes
    # Both a discovery error and an unavailable lsof must fail closed.
    for failure in 1 127; do
        rm -f "$CASE_DIR/lsof.calls"
        inspect "$APP" > "$CASE_DIR/lsof.app.before"
        inspect "$ICON_DIR/.last-check" > "$CASE_DIR/lsof.stamp.before"
        expect 0 reapply_with_lsof_error "$failure" --force
        assert test -s "$CASE_DIR/lsof.calls"
        assert test ! -s "$CASE_DIR/command.out"
        inspect "$APP" > "$CASE_DIR/lsof.app.after"
        inspect "$ICON_DIR/.last-check" > "$CASE_DIR/lsof.stamp.after"
        cmp "$CASE_DIR/lsof.app.before" "$CASE_DIR/lsof.app.after"
        cmp "$CASE_DIR/lsof.stamp.before" "$CASE_DIR/lsof.stamp.after"
    done
    inode=$(stat -f %i "$APP/Contents/MacOS/cmux")
    started=$(date +%s)
    sleep 2 # Ensure metadata ctime is strictly newer than this process's start.
    touch "$APP/Contents/MacOS/cmux"
    chmod 700 "$APP/Contents/MacOS/cmux"
    /usr/bin/xattr -w com.cmux.test-approval same-instance "$APP/Contents/MacOS/cmux"
    assert test "$(stat -f %i "$APP/Contents/MacOS/cmux")" = "$inode"
    assert test "$(stat -f %c "$APP/Contents/MacOS/cmux")" -gt "$started"
    assert_icon_state no yes
    expect 0 reapply --force
    assert_icon_state yes yes
    # Already-applied --force is read-only and must not query lsof at all.
    rm -f "$CASE_DIR/lsof.calls"
    inspect "$ICON_DIR" > "$CASE_DIR/already.icon.before"
    inspect "$APP" > "$CASE_DIR/already.app.before"
    expect 0 reapply_with_lsof_error 1 --force
    assert test ! -e "$CASE_DIR/lsof.calls"
    inspect "$ICON_DIR" > "$CASE_DIR/already.icon.after"
    inspect "$APP" > "$CASE_DIR/already.app.after"
    cmp "$CASE_DIR/already.icon.before" "$CASE_DIR/already.icon.after"
    cmp "$CASE_DIR/already.app.before" "$CASE_DIR/already.app.after"
    # Replace the entire bundle while its original inode remains mapped.
    mv "$APP" "$CASE_DIR/old-instance.app"
    clone_app "$APPROVAL_BASELINE" "$APP"
    assert test "$(stat -f %i "$APP/Contents/MacOS/cmux")" != "$inode"
    assert_icon_state no no
    assert_deferred --force
    stop_dummy
    start_bundle_process
    assert_icon_state no yes
    expect 0 reapply --force
    assert_icon_state yes yes
    inspect --expect-next-patch "$APPROVAL_BASELINE" "$APP" "$ICNS"
    stop_dummy
}
T38() {
    local rel id record
    for rel in 'Library/Containers/com.cmuxterm.app.nightly.share' \
        'Library/Group Containers/group.com.cmuxterm.app.nightly'; do
        mkdir -p "$HOME/$rel"
        printf 'container must stay outside snapshot: %s\n' "$rel" > "$HOME/$rel/marker"
    done
    expect 0 install
    load_state
    record=$STATE/records/$(field "$STATE/state.env" runid).env
    python3 -I - "$SNAP" "$HOME" <<'PY'
from pathlib import Path
import sys
snapshot, home = map(Path, sys.argv[1:])
prefixes = ('Library/Containers/', 'Library/Group Containers/')
roots = [line.split('\t')[2] for line in (snapshot / 'roots.tsv').read_text().splitlines()]
assert not any(root.startswith(prefixes) for root in roots), roots
rows = [line.split('\t') for line in (snapshot / 'inventory.tsv').read_text().splitlines()[1:]]
for rel in ('Library/Containers/com.cmuxterm.app.nightly.share', 'Library/Group Containers/group.com.cmuxterm.app.nightly'):
    assert any(row[0] == str(home / rel) and row[3] == 'n' for row in rows), (rel, rows)
# Check content too, not only the manifest's claim that these paths were skipped.
for path in (snapshot / 'roots').rglob('marker'):
    assert b'container must stay outside snapshot:' not in path.read_bytes(), path
PY
    for rel in 'Library/Containers/com.cmuxterm.app.nightly.share' \
        'Library/Group Containers/group.com.cmuxterm.app.nightly'; do
        printf 'new protected container content\n' > "$HOME/$rel/marker"
    done
    inspect "$HOME/Library/Containers" > "$CASE_DIR/containers.changed"
    inspect "$HOME/Library/Group Containers" > "$CASE_DIR/groups.changed"
    printf 'cannot displace yet\n' > "$HOME/.config/cmux/marker"
    cp "$HOME/.config/cmux/marker" "$CASE_DIR/blocked-profile"
    /usr/libexec/PlistBuddy -c 'Set :theme changed' "$PREF_DOMAIN"
    printf '# changed hook\n' >> "$ICON_DIR/reapply.sh"
    NONWRITABLE_DIR=$HOME/.config
    chmod a-w "$NONWRITABLE_DIR"
    # Fail setup clearly if the runner has root/ACL privileges that bypass chmod.
    assert test ! -w "$NONWRITABLE_DIR"
    expect 5 rollback
    cp "$CASE_DIR/command.out" "$CASE_DIR/partial-rollback.out"
    assert_old
    inspect --equal-plists "$SNAP/prefs/$CMUX_BUNDLE_ID.plist" "$PREF_DOMAIN"
    cmp "$CMUX_TEST_HOOK" "$ICON_DIR/reapply.sh"
    cmp "$CASE_DIR/blocked-profile" "$HOME/.config/cmux/marker"
    assert test -z "$(field "$record" rolled_back_at)"
    assert grep -Eiq '(fail|error|unable).*\.config/cmux|\.config/cmux.*(fail|error|unable)' "$CASE_DIR/command.out"
    assert grep -Eiq 'summary|failures|failed.*(root|path)' "$CASE_DIR/command.out"
    python3 -I - "$CASE_DIR/partial-rollback.out" <<'PY'
from pathlib import Path
import re, sys
lines = Path(sys.argv[1]).read_text().splitlines()
patterns = (r'restor.*app', r'restor.*pref', r'restor.*hook', r'(restor|displac|fail|error).*\.config/cmux')
positions = []
for pattern in patterns:
    found = [i for i, line in enumerate(lines) if re.search(pattern, line, re.I)]
    assert found, (pattern, lines)
    positions.append(found[0])
assert positions == sorted(set(positions)), ('Expected app, prefs, hook, profile order', positions, lines)
PY
    chmod u+w "$NONWRITABLE_DIR"; NONWRITABLE_DIR=
    expect 0 rollback
    assert_old
    assert_restored_profile
    assert_preserved_file "$CASE_DIR/blocked-profile"
    inspect "$HOME/Library/Containers" > "$CASE_DIR/containers.after"
    inspect "$HOME/Library/Group Containers" > "$CASE_DIR/groups.after"
    cmp "$CASE_DIR/containers.changed" "$CASE_DIR/containers.after"
    cmp "$CASE_DIR/groups.changed" "$CASE_DIR/groups.after"
    # No container subtree may appear in any rollback's displaced profile.
    for id in "$STATE"/rollback-displaced/*; do
        assert test ! -e "$id/profile/Library/Containers"
        assert test ! -e "$id/profile/Library/Group Containers"
    done
}
T39() {
    local record completed
    expect 0 install
    load_state
    record=$STATE/records/$(field "$STATE/state.env" runid).env
    expect 0 rollback
    completed=$(field "$record" rolled_back_at)
    assert test -n "$completed"
    printf 'old app wrote new data after rollback\n' > "$HOME/.config/cmux/marker"
    inspect "$HOME" > "$CASE_DIR/rerun.before"
    inspect "$APP" > "$CASE_DIR/rerun.app.before"
    expect 0 rollback
    assert grep -Fq 'already rolled back at' "$CASE_DIR/command.out"
    assert grep -Fq "$completed" "$CASE_DIR/command.out"
    inspect "$HOME" > "$CASE_DIR/rerun.after"
    inspect "$APP" > "$CASE_DIR/rerun.app.after"
    cmp "$CASE_DIR/rerun.before" "$CASE_DIR/rerun.after"
    cmp "$CASE_DIR/rerun.app.before" "$CASE_DIR/rerun.app.after"
    assert test "$(field "$record" rolled_back_at)" = "$completed"
    expect 0 rollback --help
    assert grep -Fq -- '--force' "$CASE_DIR/command.out"
    expect 0 rollback --force
    assert_restored_profile
}
T40() {
    local displaced
    export CMUX_UPD_LSREGISTER=$CASE_DIR/record-lsregister
    export CMUX_TEST_LS_CALLS=$CASE_DIR/lsregister.calls
    cat > "$CMUX_UPD_LSREGISTER" <<'LS'
#!/bin/bash
set -eu
printf '%s\t%s\t%s\n' "$1" "$2" "$([ -d "$2" ] && echo exists || echo missing)" >> "$CMUX_TEST_LS_CALLS"
LS
    chmod +x "$CMUX_UPD_LSREGISTER"
    unset CMUX_UPD_NO_LSREGISTER
    expect 0 guarded_lsregister "$PACKAGE_DIR/install-next.sh" --dmg "$CMUX_TEST_DMG"
    assert test ! -e "$CASE_DIR/system-lsregister.calls"
    load_state
    assert grep -Fxq -- "$(printf '%s\t%s\texists' -u "$BACK")" "$CMUX_TEST_LS_CALLS"
    expect 0 guarded_lsregister "$PACKAGE_DIR/rollback-next.sh"
    assert test ! -e "$CASE_DIR/system-lsregister.calls"
    displaced=$(find "$STATE/rollback-displaced" -name "$CMUX_APP_NAME" -type d -prune)
    assert test -n "$displaced"
    assert grep -Fxq -- "$(printf '%s\t%s\texists' -u "$displaced")" "$CMUX_TEST_LS_CALLS"
    cp "$CMUX_TEST_LS_CALLS" "$CASE_DIR/calls.before-disabled"
    export CMUX_UPD_NO_LSREGISTER=1
    expect 0 guarded_lsregister "$PACKAGE_DIR/install-next.sh" --dmg "$CMUX_TEST_DMG"
    expect 0 guarded_lsregister "$PACKAGE_DIR/rollback-next.sh"
    assert test ! -e "$CASE_DIR/system-lsregister.calls"
    cmp "$CASE_DIR/calls.before-disabled" "$CMUX_TEST_LS_CALLS"
}
T41() {
    local installed_app installed_apps source
    expect 0 install
    load_state
    installed_app=$APP; installed_apps=$APPS_DIR
    approval_app "$CMUX_TEST_OLD_APP" damaged-legacy
    start_bundle_process
    expect 0 reapply --force
    assert_icon_state yes yes
    assert grep -Fq AppIcon-Xightly "$APP/Contents/Resources/Assets.car"
    stop_dummy
    # Restore the original main executable after the test process stops: this
    # backup's failed verification must come from the legacy resource patch.
    rm "$APP/Contents/MacOS/cmux"
    /bin/cp -cp "$CMUX_TEST_OLD_APP/Contents/MacOS/cmux" "$APP/Contents/MacOS/cmux"
    source=$APP
    inspect "$source" > "$CASE_DIR/source.before"
    if /usr/bin/codesign --verify --deep "$source"; then
        echo 'Test backup unexpectedly has a valid sealed-resource signature'; return 1
    fi
    APP=$installed_app; APPS_DIR=$installed_apps
    export CMUX_UPD_APPS_DIR=$APPS_DIR
    rm -rf "$BACK"
    expect 0 rollback --from-backup "$source"
    assert grep -Eiq 'warn.*damaged|damaged.*warn' "$CASE_DIR/command.out"
    python3 -I - "$CASE_DIR/command.out" <<'PY'
from pathlib import Path
import re, sys
text = Path(sys.argv[1]).read_text().lower()
for pattern in (r'reinstall', r'old.*official.*nightly|official.*old.*nightly', r'pristine', r'launch.*once', r'hook.*(re.?patch|patch.*again)'):
    assert re.search(pattern, text, re.S), (pattern, text)
PY
    inspect "$source" > "$CASE_DIR/source.after"
    inspect "$APP" > "$CASE_DIR/restored"
    cmp "$CASE_DIR/source.before" "$CASE_DIR/source.after"
    cmp "$CASE_DIR/source.before" "$CASE_DIR/restored"
}

T42() {
    prepare_resource_mappings
    # Include the two mapping fixtures in the old-app restoration oracle.
    inspect "$APP" > "$CASE_DIR/app.before"
    start_resource_mapping
    expect 0 install --stage-only
    assert kill -0 "$DUMMY_PID"
    assert test -f "$STATE/staged/$CMUX_NEXT_BUILD/staged.ok"
    assert test ! -d "$STATE/snapshots"
    assert_old
    inspect "$HOME" > "$CASE_DIR/home.after-stage"
    cmp "$CASE_DIR/home.before" "$CASE_DIR/home.after-stage"

    expect 0 install
    assert kill -0 "$DUMMY_PID"
    assert_pristine_install
    load_state
    assert_profile_snapshot
    assert_inventory_snapshot
    stop_dummy

    # The first mapping moved with the backup. Map the newly installed app
    # before rollback so that the rollback gate sees the same real condition.
    prepare_resource_mappings
    start_resource_mapping
    expect 0 rollback
    assert kill -0 "$DUMMY_PID"
    assert_old
    assert_restored_profile
    stop_dummy
}

T44() {
    local directory=$HOME/Library/Application\ Support/cmux-tui/host-exe/message-test
    local name pid
    local blockers=()
    # Relative argv[0] forces the mapping path. Two distinct executables prove
    # the diagnostic identifies every blocker, including paths with spaces.
    for name in blocker-one blocker-two; do
        prepare_sleep "$directory/$name"
        start_relative_process "$directory" "$name" "./$name"
        blockers+=("$DUMMY_PID" "$directory/$name")
    done
    expect 75 install
    assert test -f "$STATE/staged/$CMUX_NEXT_BUILD/staged.ok"
    assert test ! -d "$STATE/snapshots"
    assert_old
    python3 -I - "$CASE_DIR/command.out" "${blockers[@]}" <<'PY'
from pathlib import Path
import re
import sys

lines = Path(sys.argv[1]).read_text().splitlines()
for pid, executable in zip(sys.argv[2::2], sys.argv[3::2]):
    assert any(re.search(r"(?<![0-9])" + re.escape(pid) + r"(?![0-9])", line)
               and executable in line for line in lines), \
        f"Exit-75 diagnostic must name pid {pid} and executable {executable} on the same line"
PY
    for pid in "${blockers[@]}"; do
        case "$pid" in *[!0-9]*) continue ;; esac
        assert kill -0 "$pid"
        DUMMY_PID=$pid
        stop_dummy
    done
}

T45() {
    local file=$HOME/.config/cmux/large-data id mtime_result=0
    # Use an old, integral mtime so an in-place write differs even on filesystems
    # and fingerprints with one-second precision. No old mtime is restored.
    python3 -I - "$file" <<'PY'
import os, sys
with open(sys.argv[1], 'wb') as stream:
    for _ in range(51):
        stream.write(b'A' * 1024 * 1024)
os.utime(sys.argv[1], (946684800, 946684800))
PY
    fingerprint "$file" > "$CASE_DIR/mtime.before"
    touch -t 200001020000 "$file"
    fingerprint "$file" > "$CASE_DIR/mtime.after"
    python3 -I - "$file" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
assert path.stat().st_size == 51 * 1024 * 1024
assert path.read_bytes() == b'A' * (51 * 1024 * 1024), 'mtime-only fixture changed bytes'
assert path.stat().st_mtime != 946684800
PY
    if cmp -s "$CASE_DIR/mtime.before" "$CASE_DIR/mtime.after"; then
        echo 'FAIL T45 unit: changing only a large file mtime did not change its fingerprint' >&2
        mtime_result=1
    fi
    cp -p "$file" "$CASE_DIR/large.expected"
    expect 0 install
    load_state
    # shellcheck disable=SC2016
    id=$(awk -F '\t' '$3==".config/cmux" {print $1}' "$SNAP/roots.tsv")
    assert test -n "$id"
    cmp "$CASE_DIR/large.expected" "$SNAP/roots/$id/large-data"
    python3 -I - "$file" "$SNAP/roots/$id/large-data" <<'PY'
from pathlib import Path
import sys
live, saved = map(Path, sys.argv[1:])
before = live.stat()
assert saved.stat().st_mtime_ns == before.st_mtime_ns, 'Snapshot lost large-file mtime'
with live.open('r+b') as stream:
    for _ in range(51):
        stream.write(b'B' * 1024 * 1024)
after = live.stat()
assert after.st_ino == before.st_ino, 'Must rewrite the existing inode'
assert after.st_size == before.st_size == 51 * 1024 * 1024
assert after.st_mtime_ns != before.st_mtime_ns, 'Rewritten file needs a different mtime'
PY
    expect 0 rollback
    cmp "$CASE_DIR/large.expected" "$file"
    inspect "$CASE_DIR/large.expected" > "$CASE_DIR/large.expected.json"
    inspect "$file" > "$CASE_DIR/large.restored.json"
    cmp "$CASE_DIR/large.expected.json" "$CASE_DIR/large.restored.json"
    assert_old
    assert test "$mtime_result" = 0
}

T46() {
    local record snapshot old_inode
    old_inode=$(stat -f %i "$APP")
    cp -p "$ICON_DIR/reapply.sh" "$CASE_DIR/hook.original"
    inspect "$ICON_DIR" > "$CASE_DIR/icon.before"
    CMUX_UPD_TEST_FAIL_HOOK_UPGRADE=1 expect 5 traced_install "$CASE_DIR/hook-failure.trace"
    echo 'Verified hook-failure installer exited 5; checking trace.'
    python3 -I - "$TEST_DIR/check-protected-trace.py" "$CASE_DIR/hook-failure.trace" "$APP" "$STATE" <<'PYCODE'
from pathlib import Path
import runpy, sys
parse = runpy.run_path(sys.argv[1])['commands']
rows = list(parse(Path(sys.argv[2]).read_text()))
app, state = sys.argv[3:]
swaps = [i for i, args in enumerate(rows) if Path(args[0]).name == 'mv'
         and len(args) >= 3 and args[-1] == app and args[-2].startswith(state + '/staged/')]
hooks = [i for i, args in enumerate(rows) if args[0] == 'upgrade_hook']
assert swaps and hooks and swaps[0] < hooks[0], 'Failure must occur after NEXT was swapped in'
restores = [i for i, args in enumerate(rows) if Path(args[0]).name == 'mv'
            and len(args) >= 3 and args[-1] == app and args[-2].startswith(state + '/backups/')]
assert restores and hooks[0] < restores[-1], 'Hook failure must rename the old backup back into place'
PYCODE
    assert grep -Eiq 'hook.*(fail|error)|(fail|error).*hook' "$CASE_DIR/command.out"
    assert_old
    assert test "$(stat -f %i "$APP")" = "$old_inode"
    assert test "$(generation "$APP")" = legacy
    cmp "$CASE_DIR/hook.original" "$ICON_DIR/reapply.sh"
    inspect "$ICON_DIR" > "$CASE_DIR/icon.after"
    cmp "$CASE_DIR/icon.before" "$CASE_DIR/icon.after"
    # The hook failure must not be published as a completed install.
    record=$(find "$STATE/records" -name '*.env' -type f -print)
    assert test -f "$record"
    assert test -z "$(field "$record" completed_at)"
    snapshot=$(field "$record" snapshot_dir)
    assert test -f "$snapshot/snapshot.ok"
    cmp "$CASE_DIR/hook.original" "$snapshot/hook/script"
    assert test ! -e "$STATE/.lock"
    expect 0 install
    assert test "$(generation "$APP")" = next
    assert_pristine_install
}

T47() {
    local r1 r2 marker=$HOME/.config/cmux/marker
    expect 0 install
    r1=$(field "$STATE/state.env" runid)
    expect 0 rollback
    assert_old
    assert test -n "$(field "$STATE/records/$r1.env" rolled_back_at)"
    cp -p "$STATE/state.env" "$CASE_DIR/r1-state.env"
    cp -p "$STATE/records/$r1.env" "$CASE_DIR/r1-record.env"

    # R2 has its own profile snapshot as well as a real swapped NEXT app and
    # backup. Like T27, remove completion to simulate interruption after swap.
    printf 'R2 profile before interrupted install\n' > "$marker"
    cp -p "$marker" "$CASE_DIR/r2-marker"
    expect 0 install
    load_state
    r2=$(field "$STATE/state.env" runid)
    assert test "$r1" != "$r2"
    assert test -d "$BACK"
    assert test -f "$SNAP/snapshot.ok"
    assert test "$(generation "$APP")" = next
    sed '/^completed_at=/d; /^rolled_back_at=/d' "$STATE/state.env" > "$STATE/records/$r2.env"
    cp -p "$CASE_DIR/r1-state.env" "$STATE/state.env"
    printf 'R2 data written by NEXT\n' > "$marker"
    python3 -I - "$STATE/records/$r1.env" "$STATE/records/$r2.env" <<'PY'
from pathlib import Path
import sys
first, second = map(Path, sys.argv[1:])
assert first.name < second.name, 'Interrupted R2 must sort after completed R1'
assert first.stat().st_mtime_ns < second.stat().st_mtime_ns, 'R2 must also be newest by mtime'
PY
    # No --run-id: stale state.env must not hide a more recent interrupted run.
    expect 0 rollback
    assert_old
    cmp "$CASE_DIR/r2-marker" "$marker"
    assert test -n "$(field "$STATE/records/$r2.env" rolled_back_at)"
    cmp "$CASE_DIR/r1-record.env" "$STATE/records/$r1.env"
}

T48() {
    # The new test-only seam must propagate discovery failure through callers
    # using pipelines/process substitutions, before any app rename occurs.
    local old_inode
    old_inode=$(stat -f %i "$APP")
    CMUX_UPD_TEST_FAIL_DISCOVERY=1 expect 6 install
    assert grep -Eiq 'discover|enumerat|inventory' "$CASE_DIR/command.out"
    assert_old
    assert test "$(stat -f %i "$APP")" = "$old_inode"
    inspect "$HOME" > "$CASE_DIR/discovery.home.after"
    cmp "$CASE_DIR/home.before" "$CASE_DIR/discovery.home.after"
    assert test ! -e "$STATE/state.env"
    assert test ! -d "$STATE/backups"
    assert test ! -e "$STATE/.lock"
    expect 0 install
    assert_pristine_install
}

T49() {
    local directory inner result=0
    python3 -I "$TEST_DIR/check-protected-trace.py" --self-test
    for directory in Containers 'Group Containers'; do
        inner=$HOME/Library/$directory/com.cmuxterm.app.nightly.share/blocked
        mkdir -p "$inner"
        printf 'protected marker: %s\n' "$directory" > "$inner/marker"
        UNREADABLE_DIRS+=("$inner")
        chmod 000 "$inner"
    done
    python3 -I - "${UNREADABLE_DIRS[@]}" <<'PY'
from pathlib import Path
import sys
for value in sys.argv[1:]:
    path = Path(value)
    try:
        list(path.iterdir())
    except PermissionError:
        continue
    raise AssertionError(f'Protected fixture is readable: {path}; run without root privileges')
PY
    # Xtrace observes absolute commands too, including Perl File::Find calls
    # that a PATH shim would miss. dry-run also covers report_roots sizing.
    expect 0 traced_install "$CASE_DIR/protected-dry.trace" --dry-run
    expect 0 traced_install "$CASE_DIR/protected-install.trace"
    echo 'Verified protected-path installer exited 0; checking traces.'
    load_state
    python3 -I "$TEST_DIR/check-protected-trace.py" "$HOME" \
        "$CASE_DIR/protected-dry.trace" "$CASE_DIR/protected-install.trace" || result=1
    python3 -I - "$HOME" "$SNAP/inventory.tsv" "$SNAP/roots.tsv" <<'PY'
import csv
from pathlib import Path
import sys
home, inventory, roots = map(Path, sys.argv[1:])
with inventory.open() as stream:
    rows = list(csv.reader(stream, delimiter='\t'))[1:]
protected = [row for row in rows if any(row[0].startswith(str(home / 'Library' / name) + '/')
                                      for name in ('Containers', 'Group Containers'))]
for directory in ('Containers', 'Group Containers'):
    expected = str(home / 'Library' / directory / 'com.cmuxterm.app.nightly.share')
    assert sum(row[0] == expected for row in protected) == 1, (expected, protected)
assert all(len(row) == 4 and row[2:] == ['not measured (protected)', 'n'] for row in protected), protected
assert all('/blocked' not in row[0] for row in rows), 'Inventory descended into a protected root'
with roots.open() as stream:
    for row in csv.reader(stream, delimiter='\t'):
        assert not row[2].startswith(('Library/Containers/', 'Library/Group Containers/')), row
PY
    for inner in "${UNREADABLE_DIRS[@]}"; do chmod 700 "$inner"; done
    for directory in Containers 'Group Containers'; do
        assert grep -Fxq "protected marker: $directory" \
            "$HOME/Library/$directory/com.cmuxterm.app.nightly.share/blocked/marker"
    done
    assert test "$(generation "$APP")" = next
    assert test "$result" = 0
}
