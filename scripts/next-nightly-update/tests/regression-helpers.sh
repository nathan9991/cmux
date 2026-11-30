#!/bin/bash
# Sourced by run.sh. Executable/process fixtures stay inside CASE_DIR.
# shellcheck disable=SC2154
bounded() { python3 -I "$TEST_DIR/bounded-command.py" "$@"; }
prepare_sleep() {
    local executable=$1 temporary
    case "$executable" in "$CASE_DIR/"*) ;; *) echo 'Refusing non-test executable'; return 1 ;; esac
    mkdir -p "$(dirname "$executable")"
    # A fresh inode is required for the Sparkle replacement regression.
    rm -f "$executable"
    # arm64 system-binary copies need ad hoc signing. Sign outside the bundle
    # so codesign does not try to interpret a synthetic enclosing app manifest.
    temporary=$(mktemp "$CASE_DIR/test-sleep.XXXXXX")
    /bin/cp /bin/sleep "$temporary"
    chmod 755 "$temporary"
    /usr/bin/codesign -s - --force "$temporary"
    mv "$temporary" "$executable"
    bounded 10 "$executable" 0
}
process_test_bundle() {
    # Executing an ad hoc helper inside the vendor-signed fixture can stall in
    # macOS assessment before the test reaches process detection. Only bundle
    # identity and path are relevant here; retain the vendor copy as input.
    local saved=$1 next=0
    if [ -d "$APP/Contents/Frameworks/CmuxNextApp.framework" ]; then next=1; fi
    mv "$APP" "$saved"
    mkdir -p "$APP/Contents"
    cp -p "$saved/Contents/Info.plist" "$APP/Contents/Info.plist"
    if [ "$next" = 1 ]; then mkdir -p "$APP/Contents/Frameworks/CmuxNextApp.framework"; fi
}
wait_for_argv() {
    local expected=$1 attempt=0 actual
    while [ "$attempt" -lt 100 ]; do
        actual=$(/bin/ps -ww -p "$DUMMY_PID" -o command=) || {
            echo 'Process fixture setup requires permission to run ps' >&2
            return 1
        }
        case "$actual" in "$expected "*) return 0 ;; esac
        kill -0 "$DUMMY_PID" 2>/dev/null || return 1
        sleep 0.1; attempt=$((attempt + 1))
    done
    echo "Process $DUMMY_PID did not publish argv[0]=$expected" >&2
    return 1
}
assert_mapped_executable() {
    bounded 15 /usr/sbin/lsof -nP -a -p "$DUMMY_PID" -d txt -F in > "$CASE_DIR/mapping.txt"
    python3 -I - "$CASE_DIR/mapping.txt" "$1" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[2])
inode = None
for line in Path(sys.argv[1]).read_text().splitlines():
    if line.startswith('f'):
        inode = None
    elif line.startswith('i'):
        inode = line[1:]
    elif line == 'n' + str(path) and inode == str(path.stat().st_ino):
        break
else:
    raise AssertionError(f'Test process does not map {path} at its current inode')
PY
}
start_bundle_process() {
    "$APP/Contents/MacOS/cmux" 600 </dev/null >/dev/null 2>&1 &
    DUMMY_PID=$!
    wait_for_argv "$APP/Contents/MacOS/cmux"
    assert_mapped_executable "$APP/Contents/MacOS/cmux"
}
start_relative_process() {
    local directory=$1 argv0=$2 executable=$3
    (cd "$directory" || exit; exec /bin/bash -c 'exec -a "$1" "$2" 600' _ "$argv0" "$executable") </dev/null >/dev/null 2>&1 &
    DUMMY_PID=$!
    wait_for_argv "$argv0"
    assert_mapped_executable "$directory/${executable#./}"
}
prepare_resource_mappings() {
    # Only the sandbox clone is changed; the vendor fixture is read-only input.
    local resource=$APP/Contents/Resources/en.lproj/InfoPlist.strings
    local image=$APP/Contents/PlugIns/Test.plugin/Contents/MacOS/Test
    mkdir -p "$(dirname "$resource")" "$(dirname "$image")"
    if [ ! -s "$resource" ]; then printf 'CFBundleDisplayName = "cmux NIGHTLY";\n' > "$resource"; fi
    /bin/cp /bin/ls "$image"
}
start_resource_mapping() {
    local resource=$APP/Contents/Resources/en.lproj/InfoPlist.strings attempt=0 executable path
    local image=$APP/Contents/PlugIns/Test.plugin/Contents/MacOS/Test
    assert test -s "$resource"
    assert test -s "$image"
    rm -f "$CASE_DIR/mmap.ready"
    python3 -I "$TEST_DIR/mmap-resource.py" "$resource" "$image" "$CASE_DIR/mmap.ready" \
        </dev/null > "$CASE_DIR/mmap.log" 2>&1 &
    DUMMY_PID=$!
    while [ ! -s "$CASE_DIR/mmap.ready" ] && [ "$attempt" -lt 100 ]; do
        kill -0 "$DUMMY_PID" 2>/dev/null || { cat "$CASE_DIR/mmap.log"; return 1; }
        sleep 0.1; attempt=$((attempt + 1))
    done
    assert test -s "$CASE_DIR/mmap.ready"
    assert kill -0 "$DUMMY_PID"
    if ! bounded 15 /usr/sbin/lsof -nP -w -a -p "$DUMMY_PID" -d txt -F pn > "$CASE_DIR/resource-mapping.txt"; then
        stop_dummy
        echo 'SKIP: T42 lsof -d txt failed; both mappings must be verified to exercise this regression' >&2
        exit 77
    fi
    # Restrict records to this PID, and prove that the first n is outside both
    # blocking roots. Later mappings must include BOTH text and Mach-O content.
    # shellcheck disable=SC2016
    awk -v pid="$DUMMY_PID" '/^p/ {own=(substr($0,2)==pid)} own && /^n/ {print substr($0,2)}' \
        "$CASE_DIR/resource-mapping.txt" > "$CASE_DIR/resource-paths.txt"
    executable=$(head -1 "$CASE_DIR/resource-paths.txt")
    if [ -z "$executable" ]; then
        stop_dummy
        echo 'SKIP: T42 lsof did not report the helper executable or mappings' >&2
        exit 77
    fi
    case "$executable" in "$APP/"*|"$HOME/Library/Application Support/cmux-tui/host-exe/"*)
        echo "FAIL T42: helper executable is inside a blocking root: $executable" >&2; return 1 ;;
    esac
    for path in "$resource" "$image"; do
        if ! grep -Fxq "$path" "$CASE_DIR/resource-paths.txt"; then
            cat "$CASE_DIR/resource-mapping.txt"
            stop_dummy
            echo "SKIP: T42 lsof -d txt did not report required mapping $path" >&2
            exit 77
        fi
        echo "Verified read-only txt mapping: pid=$DUMMY_PID executable=$executable mapping=$path"
    done
}
approval_app() {
    local source=$1 name=${2:-approval}
    # Never alter the real executable in a pristine fixture or staged bundle.
    APPS_DIR=$SB/$name-apps
    export CMUX_UPD_APPS_DIR=$APPS_DIR
    APP=$APPS_DIR/$CMUX_APP_NAME
    mkdir -p "$APPS_DIR"
    clone_app "$source" "$APP"
    prepare_sleep "$APP/Contents/MacOS/cmux"
    APPROVAL_BASELINE=$CASE_DIR/$name-baseline.app
    clone_app "$APP" "$APPROVAL_BASELINE"
}
start_server() {
    local mode=${1:-range} attempt=0
    python3 -I "$TEST_DIR/range-server.py" "$mode" "$CMUX_TEST_DMG" "$CMUX_NEXT_DMG_NAME" \
        "$CASE_DIR/server.port" "$CASE_DIR/requests.jsonl" </dev/null > "$CASE_DIR/server.log" 2>&1 &
    SERVER_PID=$!
    while [ ! -s "$CASE_DIR/server.port" ] && [ "$attempt" -lt 100 ]; do
        kill -0 "$SERVER_PID" 2>/dev/null || { cat "$CASE_DIR/server.log"; return 1; }
        sleep 0.1; attempt=$((attempt + 1))
    done
    assert test -s "$CASE_DIR/server.port"
    CMUX_UPD_DMG_URL=http://127.0.0.1:$(cat "$CASE_DIR/server.port")/$CMUX_NEXT_DMG_NAME
    export CMUX_UPD_DMG_URL
}
assert_download_receipt() {
    python3 -I - "$CASE_DIR/requests.jsonl" "$1" "$CMUX_TEST_DMG" <<'PY'
import json
from pathlib import Path
import sys
rows = [json.loads(line) for line in Path(sys.argv[1]).read_text().splitlines()]
size = Path(sys.argv[3]).stat().st_size
offset = 40 * 1024 * 1024
if sys.argv[2] == 'range':
    assert any(r['range'] == f'bytes={offset}-' and r['status'] == 206 for r in rows), rows
    assert sum(r['bytes'] for r in rows) == size - offset < size, rows
else:
    assert any(r['range'] == f'bytes={offset}-' and r['status'] == 200 for r in rows), rows
    assert any(not r['range'] and r['status'] == 200 and r['bytes'] == size for r in rows), rows
PY
}
assert_restored_profile() {
    local _id _state rel saved_hook
    while IFS=$'\t' read -r _id _state rel; do
        inspect "$CASE_DIR/profile-before/$rel" > "$CASE_DIR/root.expected"
        inspect "$HOME/$rel" > "$CASE_DIR/root.actual"
        cmp "$CASE_DIR/root.expected" "$CASE_DIR/root.actual"
    done < "$SNAP/roots.tsv"
    inspect --equal-plists "$SNAP/prefs/$CMUX_BUNDLE_ID.plist" "$PREF_DOMAIN"
    inspect "$SNAP/hook/icon_dir" > "$CASE_DIR/hook.expected"
    inspect "$ICON_DIR" > "$CASE_DIR/hook.actual"
    cmp "$CASE_DIR/hook.expected" "$CASE_DIR/hook.actual"
    saved_hook=$(field "$SNAP/hook/state.env" hook_path)
    case "$saved_hook" in "$ICON_DIR/"*) ;; *)
        inspect "$SNAP/hook/script" > "$CASE_DIR/script.expected"
        inspect "$saved_hook" > "$CASE_DIR/script.actual"
        cmp "$CASE_DIR/script.expected" "$CASE_DIR/script.actual" ;;
    esac
}
assert_preserved_file() {
    # A displaced link back to live bytes does not prove those bytes were saved.
    python3 -I - "$STATE/rollback-displaced" "$1" <<'PY'
import os
from pathlib import Path
import sys
expected = Path(sys.argv[2]).read_bytes()
for root, dirs, files in os.walk(sys.argv[1], followlinks=False):
    for name in files:
        path = Path(root) / name
        if not path.is_symlink() and path.is_file() and path.stat().st_size == len(expected) and path.read_bytes() == expected:
            print(f'Preserved changed content: {path}')
            raise SystemExit(0)
raise AssertionError('Changed bytes missing from rollback-displaced')
PY
}

reapply_with_lsof_error() {
    local result=$1; shift
    # Bash 3.2 functions can shadow an absolute command name. Source only the
    # normal hook entrypoint so no shipped file or host executable is rewritten.
    # shellcheck disable=SC2016
    env CMUX_TEST_LSOF_STATUS="$result" CMUX_TEST_LSOF_CALLS="$CASE_DIR/lsof.calls" \
        /bin/bash -c '/usr/sbin/lsof() { echo called >> "$CMUX_TEST_LSOF_CALLS"; return "$CMUX_TEST_LSOF_STATUS"; }; entrypoint=$1/reapply-icon.sh; shift; . "$entrypoint" "$@"' _ "$PACKAGE_DIR" "$@"
}

guarded_lsregister() {
    # Guard the system path while still requiring the requested env override.
    # Current code ignores that override; it must fail without changing the
    # user's real LaunchServices database. Arguments are expanded by the child.
    # shellcheck disable=SC2016
    env CMUX_TEST_SYSTEM_LS_CALLS="$CASE_DIR/system-lsregister.calls" \
        /bin/bash -c '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister() { echo blocked >> "$CMUX_TEST_SYSTEM_LS_CALLS"; return 99; }; entrypoint=$1; shift; . "$entrypoint" "$@"' _ "$@"
}

traced_install() {
    local trace=$1
    shift
    PS4='+ ' /bin/bash -x "$PACKAGE_DIR/install-next.sh" --dmg "$CMUX_TEST_DMG" "$@" 2> "$trace"
}
