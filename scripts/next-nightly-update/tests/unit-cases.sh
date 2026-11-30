#!/bin/bash
# Sourced by run.sh; no external fixtures. T17 needs real process inspection.
# shellcheck disable=SC2154
T17() {
    # Keep the standard restart command out of all automatic entrypoints.
    if grep -Ei '(killall|pkill)[[:space:]].*Dock|launchctl.*com\.apple\.Dock' \
        "$PACKAGE_DIR/install-next.sh" "$PACKAGE_DIR/rollback-next.sh" "$PACKAGE_DIR/lib/common.sh"; then
        echo 'Automatic entrypoint contains a Dock restart command'; return 1
    fi
    local source_package=$PACKAGE_DIR
    local PACKAGE_DIR=$CASE_DIR/package
    mkdir -p "$PACKAGE_DIR/lib" "$APP/Contents/Resources" "$APP/Contents/MacOS" "$APP/Contents/Frameworks/CmuxNextApp.framework"
    cp "$source_package/reapply-icon.sh" "$source_package/manifest.env" "$PACKAGE_DIR/"
    cp "$source_package/lib/common.sh" "$PACKAGE_DIR/lib/"
    printf 'test Spike icon\n' > "$ICNS"
    # A private package pins this synthetic icon; the shipped manifest stays intact.
    printf '\nCMUX_SPIKE_ICNS_SHA256=%s\n' "$(sha256 "$ICNS")" >> "$PACKAGE_DIR/manifest.env"
    python3 -I - "$APP/Contents/Info.plist" "$CMUX_BUNDLE_ID" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as stream:
    plistlib.dump({'CFBundleIdentifier': sys.argv[2]}, stream)
PY
    printf 'AppIcon-Nightly\n' > "$APP/Contents/Resources/Assets.car"
    printf stock > "$APP/Contents/Resources/AppIcon-Nightly.icns"
    prepare_sleep "$APP/Contents/MacOS/cmux"
    export CMUX_UPD_DOCK_CACHE=$CASE_DIR/fake-dock.iconcache
    export CMUX_UPD_KILLALL_DOCK_CMD=$CASE_DIR/fake-restart
    cat > "$CMUX_UPD_KILLALL_DOCK_CMD" <<'SH'
#!/bin/bash
set -eu
# Assert ordering: cache removal must precede restart.
[ ! -e "$CMUX_UPD_DOCK_CACHE" ]
printf 'restart\n' >> "$CMUX_UPD_DOCK_CACHE.calls"
SH
    chmod +x "$CMUX_UPD_KILLALL_DOCK_CMD"
    printf cached > "$CMUX_UPD_DOCK_CACHE"
    assert_icon_state no no
    assert_deferred --force
    assert_deferred --refresh-dock
    assert test ! -e "$ICON_DIR/.last-check"
    assert test -f "$CMUX_UPD_DOCK_CACHE"
    assert test ! -e "$CMUX_UPD_DOCK_CACHE.calls"
    start_dummy "$APP/Contents/MacOS/cmux"
    assert_icon_state no no
    assert_deferred --force
    stop_dummy
    start_bundle_process
    assert_icon_state no yes
    expect 0 reapply --force
    expect 0 reapply --check
    expect 0 reapply
    assert test -f "$CMUX_UPD_DOCK_CACHE"
    assert test ! -e "$CMUX_UPD_DOCK_CACHE.calls"

    # Already applied with a fresh debounce stamp must still refresh on request.
    expect 0 reapply --refresh-dock
    assert test ! -e "$CMUX_UPD_DOCK_CACHE"
    assert test "$(wc -l < "$CMUX_UPD_DOCK_CACHE.calls" | tr -d ' ')" = 1
    # A stock update needs a new main process before even an explicit refresh.
    printf cached > "$CMUX_UPD_DOCK_CACHE"
    local old_inode
    old_inode=$(stat -f %i "$APP/Contents/MacOS/cmux")
    mv "$APP" "$CASE_DIR/patched.app"
    clone_app "$CASE_DIR/patched.app" "$APP"
    printf 'AppIcon-Nightly\n' > "$APP/Contents/Resources/Assets.car"
    printf stock > "$APP/Contents/Resources/AppIcon-Nightly.icns"
    assert test "$(stat -f %i "$APP/Contents/MacOS/cmux")" != "$old_inode"
    assert_icon_state no no
    assert_deferred --refresh-dock
    assert test -f "$CMUX_UPD_DOCK_CACHE"
    assert test "$(wc -l < "$CMUX_UPD_DOCK_CACHE.calls" | tr -d ' ')" = 1
    stop_dummy
    start_bundle_process
    expect 0 reapply --refresh-dock
    expect 0 reapply --check
    assert test ! -e "$CMUX_UPD_DOCK_CACHE"
    assert test "$(wc -l < "$CMUX_UPD_DOCK_CACHE.calls" | tr -d ' ')" = 2

    printf cached > "$CMUX_UPD_DOCK_CACHE"
    expect 0 reapply --force
    expect 0 reapply --check
    expect 0 reapply
    assert test -f "$CMUX_UPD_DOCK_CACHE"
    assert test "$(wc -l < "$CMUX_UPD_DOCK_CACHE.calls" | tr -d ' ')" = 2
    # Read-only and refresh flags are incompatible; failed validation never refreshes.
    expect 2 reapply --check --refresh-dock
    printf wrong > "$ICNS"
    expect 1 reapply --refresh-dock
    assert test -f "$CMUX_UPD_DOCK_CACHE"
    assert test "$(wc -l < "$CMUX_UPD_DOCK_CACHE.calls" | tr -d ' ')" = 2
    stop_dummy
}

T18() {
    local line prefix suffix path expected missing first referenced
    # HOME differs deliberately: both supported expansions must use CMUX_UPD_HOME.
    local HOME=$CASE_DIR/ignored-home
    mkdir -p "$HOME"
    # shellcheck source=../lib/common.sh
    . "$PACKAGE_DIR/lib/common.sh"
    expected=$CMUX_UPD_HOME/Library/Application\ Support/cmux-spike-icon/reapply.sh
    mkdir -p "$(dirname "$expected")"
    cp "$PACKAGE_DIR/reapply-icon.sh" "$expected"
    # Exercise every path spelling with every invocation wrapper and trailer.
    # All variables in these lines are deliberately literal .bashrc input.
    # shellcheck disable=SC2016,SC2088
    for path in '"$HOME/Library/Application Support/cmux-spike-icon/reapply.sh"' \
        '"${HOME}/Library/Application Support/cmux-spike-icon/reapply.sh"' \
        '~/Library/Application\ Support/cmux-spike-icon/reapply.sh' \
        '"/Users/cmux-updater-missing/Library/Application Support/cmux-spike-icon/reapply.sh"' \
        "'/Users/cmux-updater-missing/Library/Application Support/cmux-spike-icon/reapply.sh'" \
        '/Users/cmux-updater-missing/Library/Application\ Support/cmux-spike-icon/reapply.sh'; do
        case "$path" in *'/Users/'*) expected='/Users/cmux-updater-missing/Library/Application Support/cmux-spike-icon/reapply.sh' ;;
            *) expected=$CMUX_UPD_HOME/Library/Application\ Support/cmux-spike-icon/reapply.sh ;;
        esac
        referenced=$expected
        # Parsing accepts an absolute reference, but discovery only selects an
        # existing Spike hook. A missing reference falls back to the real hook.
        if [ ! -f "$expected" ]; then expected=$ICON_DIR/reapply.sh; fi
        for prefix in '' 'bash ' '/bin/bash ' 'source ' '. ' \
            "[ -f $path ] && " "[ -f $path ] && bash " \
            "test -f $path && source " "[[ -f $path ]] && . "; do
            for suffix in '' ' --force' ' &' ' >/dev/null 2>&1 &' '&>/dev/null' ' --force > /dev/null'; do
                line=$prefix$path$suffix
                printf '%s\n' "$line" > "$CMUX_UPD_HOME/.bashrc"
                assert test "$(hook_references "$CMUX_UPD_HOME/.bashrc")" = "$referenced"
                assert test "$(find_hook)" = "$expected"
            done
        done
    done
    missing=$CMUX_UPD_HOME/missing/reapply.sh
    first=$CMUX_UPD_HOME/first/reapply.sh
    mkdir -p "$(dirname "$first")"
    cp "$PACKAGE_DIR/reapply-icon.sh" "$first"
    printf '  # "%s"\n"%s"\nbash "%s" --force\n"%s"\n' \
        "$ICON_DIR/reapply.sh" "$missing" "$first" "$ICON_DIR/reapply.sh" > "$CMUX_UPD_HOME/.bashrc"
    assert test "$(find_hook)" = "$first"
    rm "$first" "$ICON_DIR/reapply.sh"
    assert test -z "$(find_hook)"
    # Shell expressions are data, never evaluated or expanded beyond HOME/tilde.
    cat > "$CMUX_UPD_HOME/.bashrc" <<'RC'
  # "$HOME/Library/Application Support/cmux-spike-icon/reapply.sh"
echo "$HOME/Library/Application Support/cmux-spike-icon/reapply.sh"
"$ICON_DIR/reapply.sh"
"${OTHER}/reapply.sh"
"$(touch "$HOME/should-not-exist")/reapply.sh"
"`touch "$HOME/should-not-exist"`/reapply.sh"
printf 'no hook\n'
RC
    assert test -z "$(find_hook)"
    assert test ! -e "$CMUX_UPD_HOME/should-not-exist"
    assert test ! -e "$HOME/should-not-exist"
    rm "$CMUX_UPD_HOME/.bashrc"
    assert test -z "$(find_hook)"
}

T19() {
    python3 -I "$TEST_DIR/check-clt-tools.py" "$PACKAGE_DIR"
    # Inspect real Mach-O bytes without executing the binary or needing CLT.
    /bin/cp -c /bin/ls "$CASE_DIR/arm64 executable"
    assert has_arm64 "$CASE_DIR/arm64 executable"
    printf '#!/bin/sh\nprintf arm64\\n\n' > "$CASE_DIR/arm64 script"
    chmod +x "$CASE_DIR/arm64 script"
    if has_arm64 "$CASE_DIR/arm64 script"; then
        echo 'FAIL arm64 text mistaken for a Mach-O architecture'; return 1
    fi
    if has_arm64 "$CASE_DIR/missing-arm64"; then
        echo 'FAIL missing executable accepted'; return 1
    fi
    echo 'PASS arm64 Mach-O accepted; script and missing executable rejected'
}

assert_lsof_blockers() {
    local label=$1 executable=$2 expected=$3 mapped
    shift 3
    # Contract: lsof_blockers APP HOST_EXE reads lsof -F pn from stdin and
    # emits pid<TAB>executable once per blocker. The first n entry is the
    # executable; synthetic PIDs keep this pure parser independent of ps.
    {
        printf 'p2000000001\nn%s\n' "$executable"
        for mapped in "$@"; do printf 'n%s\n' "$mapped"; done
    } > "$CASE_DIR/lsof.in"
    : > "$CASE_DIR/lsof.expected"
    if [ "$expected" = blocked ]; then
        printf '2000000001\t%s\n' "$executable" > "$CASE_DIR/lsof.expected"
    fi
    echo "T43 classifier: $label"
    lsof_blockers "$APP" "$T43_HOST_EXE" < "$CASE_DIR/lsof.in" > "$CASE_DIR/lsof.actual"
    diff -u "$CASE_DIR/lsof.expected" "$CASE_DIR/lsof.actual"
}

T43() {
    # Paths deliberately do not exist. Classification reads only the stream,
    # never Mach-O bytes, permissions, ps, or a list of system executables.
    local APP=$CASE_DIR/Applications\ with\ spaces/cmux\ NIGHTLY.app
    local T43_HOST_EXE=$HOME/Library/Application\ Support/cmux-tui/host-exe
    local image=$APP/Contents/PlugIns/Test.plugin/Contents/MacOS/Test
    local resource=$APP/Contents/Resources/en.lproj/InfoPlist.strings executable
    declare -F lsof_blockers >/dev/null || { echo 'FAIL T43: missing pure lsof_blockers parser' >&2; return 1; }
    assert_lsof_blockers own-app "$APP/Contents/MacOS/cmux" blocked "$resource" "$image"
    assert_lsof_blockers own-app-text "$resource" blocked /Users/x/tool
    assert_lsof_blockers own-host "$T43_HOST_EXE/version with spaces/host" blocked /Users/x/tool
    for executable in /Users/x/tool '/Users/x/my tool' \
        /System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter \
        /usr/sbin/usernoted /Systematic/tool; do
        assert_lsof_blockers outside-text-then-image "$executable" allowed "$resource" "$image"
        assert_lsof_blockers outside-image-then-text "$executable" allowed "$image" "$resource"
        assert_lsof_blockers outside-host-mapping "$executable" allowed "$T43_HOST_EXE/host"
    done
    assert_lsof_blockers duplicate-mappings "$image" blocked "$image" "$image"
    assert_lsof_blockers app-prefix-boundary "$APP.other/Contents/MacOS/cmux" allowed "$image"
    assert_lsof_blockers host-prefix-boundary "$T43_HOST_EXE-other/host" allowed "$image"

    # Each p record resets the first-n rule. Only the second PID is inside APP;
    # its later outside mapping cannot undo the decision. A final p has no n.
    printf 'p2000000001\nn/Users/x/first tool\nn%s\nn%s\np2000000002\nn%s\nn/Users/x/tool\nn%s\np2000000003\n' \
        "$resource" "$image" "$image" "$resource" > "$CASE_DIR/lsof.in"
    printf '2000000002\t%s\n' "$image" > "$CASE_DIR/lsof.expected"
    lsof_blockers "$APP" "$T43_HOST_EXE" < "$CASE_DIR/lsof.in" > "$CASE_DIR/lsof.actual"
    diff -u "$CASE_DIR/lsof.expected" "$CASE_DIR/lsof.actual"

    # Empty PID records at the start, middle and EOF must not borrow another
    # PID's executable or prevent the last real blocker from being emitted.
    printf 'p2000000001\np2000000002\nn/Users/x/tool\nn%s\np2000000003\np2000000004\nn%s\n' \
        "$image" "$T43_HOST_EXE/last host" > "$CASE_DIR/lsof.in"
    printf '2000000004\t%s\n' "$T43_HOST_EXE/last host" > "$CASE_DIR/lsof.expected"
    lsof_blockers "$APP" "$T43_HOST_EXE" < "$CASE_DIR/lsof.in" > "$CASE_DIR/lsof.actual"
    diff -u "$CASE_DIR/lsof.expected" "$CASE_DIR/lsof.actual"
    printf 'p2000000001\n' | lsof_blockers "$APP" "$T43_HOST_EXE" > "$CASE_DIR/lsof.actual"
    assert test ! -s "$CASE_DIR/lsof.actual"
    lsof_blockers "$APP" "$T43_HOST_EXE" < /dev/null > "$CASE_DIR/lsof.actual"
    assert test ! -s "$CASE_DIR/lsof.actual"
}
