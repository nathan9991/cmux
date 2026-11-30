#!/bin/bash
# shellcheck disable=SC2034
# Variables in this sourced library are also consumed by its callers.
# All callers set UPD_PACKAGE_DIR before sourcing this file.
# shellcheck source=../manifest.env
. "$UPD_PACKAGE_DIR/manifest.env"
UPD_HOME=${CMUX_UPD_HOME:-$HOME}
APPS_DIR=${CMUX_UPD_APPS_DIR:-/Applications}
STATE=${CMUX_UPD_STATE_DIR:-$UPD_HOME/Library/Application Support/cmux-next-update}
ICON_DIR=${CMUX_UPD_ICON_DIR:-$UPD_HOME/Library/Application Support/cmux-spike-icon}
APP=$APPS_DIR/$CMUX_APP_NAME
# Shared exit-75 guidance; keep the wording here for later UI copy changes.
RUNNING_QUIT_MESSAGE='Quit cmux NIGHTLY and end its terminal sessions: press Shift-Cmd-P (command palette), run "Quit and End Sessions, Keep Layout", wait ~40 s, then run:'
LEGACY_RUNNING_QUIT_MESSAGE='Quit cmux NIGHTLY with Cmd-Q, then run:'
ICNS=$ICON_DIR/cmux-spike.icns
PREF_REL=Library/Preferences/$CMUX_BUNDLE_ID.plist
PREF_DOMAIN=$UPD_HOME/$PREF_REL
LSREGISTER=${CMUX_UPD_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}
LOG_FILE=
LOCK_OWNED=0
MOUNTPOINT=
MOUNT_ATTACHED=0
SWAP_PENDING=0
HOOK_PENDING=0
RUNID=$(date -u '+%Y%m%dT%H%M%SZ')-$$
export LC_ALL=C

log() {
    printf '%s\n' "$*"
    if [ -n "$LOG_FILE" ]; then printf '%s\n' "$*" >> "$LOG_FILE"; fi
}
die() { local code=$1; shift; log "ERROR: $*"; exit "$code"; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
sha256() { /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{print $1}'; }
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null; }
field() { /usr/bin/awk -v k="$2" 'index($0,k "=")==1 {print substr($0,length(k)+2); exit}' "$1"; }
kv() { printf '%s=%s\n' "$1" "$2"; }
valid_path() {
    case "$1" in /*) ;; *) die 6 "Paths must be absolute: $1" ;; esac
    case "$1" in *$'\t'*|*$'\n'*|*$'\r'*) die 6 'Paths containing tabs or newlines are unsupported.' ;; esac
}
validate_paths() {
    local p roots
    for p in "$UPD_HOME" "$APPS_DIR" "$STATE" "$ICON_DIR"; do valid_path "$p"; done
    case "$STATE/" in "$APP/"*|"$ICON_DIR/"*) die 6 'State overlaps the app or icon directory.' ;; esac
    case "$ICON_DIR/" in "$STATE/"*) die 6 'Icon directory cannot be inside updater state.' ;; esac
    roots=$(all_roots) || die 6 'Profile discovery failed; refusing to continue.'
    while IFS= read -r p; do
        [ "$(root_policy "$p")" = snapshot ] || continue
        case "$STATE/" in "$UPD_HOME/$p/"*) die 6 "State cannot be inside a snapshotted root: $p" ;; esac
    done <<< "$roots"
}
generation() {
    if ! exists "$1"; then printf 'missing\n'; return; fi
    [ "$(plist "$1" CFBundleIdentifier)" = "$CMUX_BUNDLE_ID" ] || return 1
    if [ -d "$1/Contents/Frameworks/CmuxNextApp.framework" ]; then printf 'next\n'; else printf 'legacy\n'; fi
}
detect_app() {
    GENERATION=$(generation "$APP") || die 6 "Unexpected bundle id at $APP"
    VERSION=missing; BUILD=0
    if [ "$GENERATION" != missing ]; then
        VERSION=$(plist "$APP" CFBundleShortVersionString) || die 6 'Missing app version.'
        BUILD=$(plist "$APP" CFBundleVersion) || die 6 'Missing app build.'
        case "$BUILD" in ''|*[!0-9]*) die 6 "Non-numeric app build: $BUILD" ;; esac
    fi
}
run_state() {
    if [ -n "$(field "$1" rolled_back_at)" ]; then printf 'rolled back\n'
    elif [ -n "$(field "$1" completed_at)" ]; then printf 'completed\n'
    else printf 'interrupted\n'; fi
}
run_records() (
    shopt -s nullglob
    local record id
    for record in "$STATE/records/"*.env; do printf '%s\n' "$record"; done
    # Older packages may have only the latest record.
    if [ -f "$STATE/state.env" ]; then
        id=$(field "$STATE/state.env" runid)
        if [ ! -f "$STATE/records/$id.env" ]; then printf '%s\n' "$STATE/state.env"; fi
    fi
)
latest_run_record() {
    local records record id latest='' selected=''
    records=$(run_records) || return 1
    while IFS= read -r record; do
        [ -n "$record" ] || continue
        id=$(field "$record" runid) || return 1
        if [ -z "$selected" ] || [[ "$id" > "$latest" ]]; then
            latest=$id; selected=$record
        fi
    done <<< "$records"
    printf '%s\n' "$selected"
}
register_app() {
    [ "${CMUX_UPD_NO_LSREGISTER:-0}" != 1 ] || return 0
    "$LSREGISTER" -f "$1" >/dev/null 2>&1 || :
}
unregister_app() {
    [ "${CMUX_UPD_NO_LSREGISTER:-0}" != 1 ] || return 0
    "$LSREGISTER" -u "$1" >/dev/null 2>&1 || :
}
detach_image() {
    [ -n "$MOUNTPOINT" ] || return 0
    if [ "$MOUNT_ATTACHED" = 0 ]; then
        rmdir "$MOUNTPOINT" 2>/dev/null || :
        MOUNTPOINT=
        return 0
    fi
    if /usr/bin/hdiutil detach "$MOUNTPOINT" >/dev/null 2>&1; then
        rmdir "$MOUNTPOINT" 2>/dev/null || :
        MOUNTPOINT=
        MOUNT_ATTACHED=0
    else
        log "WARNING: could not detach private mount $MOUNTPOINT; detach it with hdiutil."
        return 1
    fi
}
cleanup() {
    local result=$?
    trap - EXIT
    detach_image || :
    if [ "$SWAP_PENDING" = 1 ] && ! exists "$APP" && exists "$BACKUP"; then
        if mv "$BACKUP" "$APP"; then log 'Restored old app after interrupted swap.'
        else log "ERROR: old app preserved at $BACKUP; restore it before retrying."; fi
    fi
    if [ "$HOOK_PENDING" = 1 ]; then restore_failed_hook || log "ERROR: restore the hook from $SNAPSHOT/hook before retrying."; fi
    if [ "$LOCK_OWNED" = 1 ] && [ "$(cat "$STATE/.lock/pid" 2>/dev/null)" = "$$" ]; then
        rm -f "$STATE/.lock/pid"
        rmdir "$STATE/.lock" 2>/dev/null || :
    fi
    exit "$result"
}
acquire_lock() {
    mkdir -p "$STATE"
    if ! mkdir "$STATE/.lock" 2>/dev/null; then
        local pid
        pid=$(cat "$STATE/.lock/pid" 2>/dev/null || :)
        case "$pid" in ''|*[!0-9]*) die 6 "Lock has no valid owner; another run may be starting: $STATE/.lock" ;; esac
        if kill -0 "$pid" 2>/dev/null; then die 6 "Another update is running (pid $pid)."; fi
        mkdir "$STATE/.lock-reaper" 2>/dev/null || die 6 'Another run is recovering the lock.'
        if [ "$(cat "$STATE/.lock/pid" 2>/dev/null)" != "$pid" ] || kill -0 "$pid" 2>/dev/null; then
            rmdir "$STATE/.lock-reaper"; die 6 'Lock ownership changed; retry.'
        fi
        rm -f "$STATE/.lock/pid"
        rmdir "$STATE/.lock" || { rmdir "$STATE/.lock-reaper"; die 6 'Unexpected files in lock.'; }
        if ! mkdir "$STATE/.lock" 2>/dev/null; then
            rmdir "$STATE/.lock-reaper"; die 6 'Another update acquired the lock.'
        fi
        rmdir "$STATE/.lock-reaper"
    fi
    printf '%s\n' "$$" > "$STATE/.lock/pid"
    LOCK_OWNED=1
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
}
start_log() {
    mkdir -p "$STATE/logs"
    LOG_FILE=$STATE/logs/$1-$RUNID.log
    log "$1 run $RUNID ($(date -u '+%Y-%m-%dT%H:%M:%SZ'))"
}
lsof_mappings() (
    # Keep native process inspection bounded, including kernel calls that lsof's
    # own -S timeout cannot interrupt. Only this invocation's child is signalled.
    local child watchdog result=0
    /usr/sbin/lsof "$@" &
    child=$!
    /usr/bin/perl -e 'sleep 10; kill 9, $ARGV[0]' "$child" </dev/null >/dev/null 2>&1 &
    watchdog=$!
    trap 'kill "$watchdog" "$child" 2>/dev/null || :' INT TERM HUP
    wait "$child" || result=$?
    kill "$watchdog" 2>/dev/null || :
    wait "$watchdog" 2>/dev/null || :
    return "$result"
)
lsof_blockers() {
    # The first name in each process record is its own executable. Later txt
    # mappings can be bundle resources or plugins loaded by unrelated processes.
    /usr/bin/awk -v app_prefix="${1%/}/" -v host_prefix="${2%/}/" '
        /^p[0-9]+$/ {pid=substr($0,2); first=1; next}
        /^n/ && first {
            first=0; name=substr($0,2);
            if (!seen[pid]++ && (index(name,app_prefix)==1 || index(name,host_prefix)==1))
                print pid "\t" name;
        }'
}
running_pids() {
    # Match argv[0], never an ancestor shell's argument mentioning this path.
    local listing mappings service details pids mapped service_pids='' service_pid service_executable uid
    listing=$(/bin/ps -axww -o pid=,command=) || { log 'ERROR: ps process inspection failed.' >&2; return 1; }
    mappings=$(lsof_mappings -nP -w -F pn -d txt) || {
        log 'ERROR: lsof executable mapping inspection failed; refusing to change app or profile.' >&2
        return 1
    }
    pids=$(printf '%s\n' "$listing" | /usr/bin/awk -v app_prefix="$APP/" \
        -v host_prefix="$UPD_HOME/Library/Application Support/cmux-tui/host-exe/" -v self="$$" '
        { pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "");
          if (pid != self && (index($0,app_prefix)==1 || index($0,host_prefix)==1)) print pid "\t" $0 }') || return 1
    mapped=$(printf '%s\n' "$mappings" | lsof_blockers "$APP" \
        "$UPD_HOME/Library/Application Support/cmux-tui/host-exe") || return 1
    uid=$(/usr/bin/id -u) || return 1
    for service in server launch-preread; do
        # A missing service is normal; launchctl reports it with a nonzero exit.
        if details=$(/bin/launchctl print "gui/$uid/$CMUX_BUNDLE_ID.$service" 2>/dev/null); then
            if printf '%s\n' "$details" | grep -Eq '^[[:space:]]*state = running[[:space:]]*$'; then
                service_pid=$(printf '%s\n' "$details" | /usr/bin/awk '$1=="pid" && $2=="=" && $3~/^[0-9]+$/ {print $3; exit}') || return 1
                if [ -z "$service_pid" ]; then
                    log "ERROR: running launchd service $service has no inspectable pid; refusing update." >&2
                    return 1
                fi
                service_executable=$(printf '%s\n' "$details" | /usr/bin/awk '
                    /^[[:space:]]*program = / {sub(/^[[:space:]]*program = /, ""); print; exit}') || return 1
                service_pids="$service_pids
$service_pid$(printf '\t')$service_executable"
            fi
        fi
    done
    # Preserve the executable from the same lsof scan for every selected pid,
    # including blockers selected by argv[0] or launchctl. Keep argv[0] as a
    # diagnostic fallback when a process exits during inspection.
    printf '%s\nBLOCKERS\n%s\n%s\n%s\n' "$mappings" "$mapped" "$pids" "$service_pids" |
        /usr/bin/awk '
            $0=="BLOCKERS" {blockers=1; next}
            !blockers && /^p[0-9]+$/ {pid=substr($0,2); first=1; next}
            !blockers && /^n/ && first {names[pid]=substr($0,2); first=0; next}
            blockers && NF && !seen[$1]++ {
                pid=$1; sub(/^[0-9]+\t?/, "");
                name=(pid in names) ? names[pid] : $0;
                if (!length(name)) {
                    print "ERROR: executable unavailable for running pid " pid "; refusing update." > "/dev/stderr";
                    failed=1; next;
                }
                print pid "\t" name;
            }
            END {exit failed}' | sort -n
}
main_process_launch_approved() {
    # Helpers can survive a Sparkle swap. Match this exact main executable's
    # inode, regardless of metadata changes made since the process launched.
    local executable=$1/Contents/MacOS/cmux inode listing pids pid mappings
    inode=$(/usr/bin/stat -f %i "$executable") || return 1
    case "$inode" in ''|*[!0-9]*) return 1 ;; esac
    listing=$(/bin/ps -axww -o pid=,command=) || return 1
    pids=$(printf '%s\n' "$listing" | /usr/bin/awk -v executable="$executable" -v self="$$" '
        { pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "");
          if (pid != self && ($0 == executable || index($0,executable " ")==1)) print pid }') || return 1
    while IFS= read -r pid; do
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        mappings=$(lsof_mappings -nP -a -p "$pid" -d txt -F in) || return 1
        if printf '%s\n' "$mappings" | /usr/bin/awk -v executable="$executable" -v expected="$inode" '
            /^f/ {inode=""}
            /^i/ {inode=substr($0,2)}
            /^n/ {if (substr($0,2)==executable && ("i" inode)==("i" expected)) found=1}
            END {exit !found}' && kill -0 "$pid" 2>/dev/null &&
            [ "$(/usr/bin/stat -f %i "$executable")" = "$inode" ]; then
            return 0
        fi
    done <<< "$pids"
    return 1
}
block_running() {
    local pid executable
    log "$1"
    log 'cmux NIGHTLY is running. Nothing was changed in the app or profile.'
    while IFS=$'\t' read -r pid executable; do
        log "  pid $pid: $executable"
    done <<< "$2"
    if [ "$(generation "$APP" 2>/dev/null || :)" = legacy ]; then
        log "$LEGACY_RUNNING_QUIT_MESSAGE"
    else log "$RUNNING_QUIT_MESSAGE"; fi
    log "$3"
    exit 75
}
clone_copy() {
    mkdir -p "$(dirname "$2")" || return 1
    if ! /bin/cp -cRp "$1" "$2" 2>/dev/null; then
        rm -rf "$2" || return 1
        # Recursive physical copying also preserves root/dangling links and
        # never opens FIFO content if a source changes type during the copy.
        /bin/cp -PRp "$1" "$2"
    fi
}
snapshot_copy() (
    # Never pass a directory containing IPC nodes to ditto. The explicit tar
    # member list excludes special files; tar itself never reads FIFO content.
    # Pax retains subsecond mtimes as well as modes, xattrs and physical links.
    set -o pipefail
    if [ -L "$1" ] || [ -f "$1" ]; then clone_copy "$1" "$2"; return; fi
    [ -d "$1" ] || return 0
    mkdir -p "$2" || return 1
    cd "$1" || return 1
    /usr/bin/perl -MFile::Find -e '
        use strict; use warnings;
        $SIG{__WARN__}=sub {die @_};
        find({no_chdir=>1, wanted=>sub {
            lstat($_) or die "lstat $_: $!";
            print "$_\0" if -l _ || -f _ || -d _;
        }}, ".");' |
        /usr/bin/tar --format=pax -cpf - --no-recursion --null -T - |
        /usr/bin/tar -xpf - -C "$2"
)
fingerprint() {
    # The fifth column is SHA-256, a link target, or mtime for unhashed files.
    /usr/bin/perl -MDigest::SHA -MFile::Find -MTime::HiRes=lstat -e '
        use strict; use warnings;
        my ($root,$full)=@ARGV; my @paths;
        $SIG{__WARN__}=sub {die @_};
        sub esc { my $s=shift; $s =~ s/([%\t\r\n])/sprintf("%%%02X",ord($1))/ge; return $s }
        if (!-e $root && !-l $root) { print "absent\n"; exit }
        find({no_chdir=>1, follow=>0, wanted=>sub {push @paths,$File::Find::name}}, $root);
        for my $p (sort @paths) {
            my @s=lstat($p); die "lstat $p: $!" unless @s;
            my $rel=$p eq $root ? "." : substr($p,length($root)+1);
            my ($kind,$size,$hash)=("d",0,"-");
            if (-l _) { $kind="l"; $hash=esc(readlink($p)); }
            elsif (-f _) { $kind="f"; $size=$s[7];
                if ($full eq "full" || $size < 50*1024*1024) { open my $f,"<",$p or die "$p: $!";
                    binmode $f; $hash=Digest::SHA->new(256)->addfile($f)->hexdigest; }
                else { $hash=sprintf("mtime:%.9f",$s[9]); }
            } elsif (!-d _) { next; }
            printf "%s\t%s\t%o\t%d\t%s\n",esc($rel),$kind,$s[2]&07777,$size,$hash;
        }' "$1" "${2:-profile}"
}
same_fingerprint() { local now; now=$(fingerprint "$1") || return 1; [ "$now" = "$(cat "$2")" ]; }
fingerprint_diff() {
    # Manifest paths are escaped and unique; report added, removed or changed paths.
    /usr/bin/perl -e '
        use strict; use warnings;
        sub read_manifest {
            my $path=shift; open my $f,"<",$path or die "$path: $!";
            my %entries;
            while (<$f>) { chomp; my ($key)=split /\t/; $entries{$key}=$_ }
            return \%entries;
        }
        my ($before,$after)=map {read_manifest($_)} @ARGV;
        my %paths=(%$before,%$after);
        for my $path (sort keys %paths) {
            print "$path\n" if !exists $before->{$path} || !exists $after->{$path}
                || $before->{$path} ne $after->{$path};
        }' "$1" "$2"
}
next_icon_applied() {
    local resources=$1/Contents/Resources
    [ -f "$resources/Assets.car" ] && [ -f "$resources/AppIcon-Nightly.icns" ] || return 1
    if LC_ALL=C grep -aq 'AppIcon-Nightly' "$resources/Assets.car"; then return 1; fi
    [ "$(sha256 "$resources/AppIcon-Nightly.icns")" = "$CMUX_SPIKE_ICNS_SHA256" ]
}
verify_stage_contents() {
    local target=$1 baseline=$2 current=$3 differences
    fingerprint "$target" full > "$current" || return 1
    differences=$(fingerprint_diff "$baseline" "$current") || return 1
    [ -z "$differences" ]
}
plist_xml() { /usr/bin/plutil -convert xml1 -o - "$1"; }
prefs_mode() {
    # Read the account's home, not a test's substituted HOME. No shell expansion
    # of user names or input, preferences access, or filesystem writes here.
    local real_home
    if [ -z "${CMUX_UPD_HOME:-}" ]; then printf 'bundle\n'; return; fi
    real_home=$(/usr/bin/perl -e 'my @p=getpwuid($<); @p && length($p[7]) or exit 1; print "$p[7]\n"') || return 1
    if [ "$CMUX_UPD_HOME" = "$real_home" ]; then printf 'bundle\n'; else printf 'file\n'; fi
}
export_bundle_prefs() {
    # Return 2 only for a missing domain; other errors must abort the operation.
    local output result=0
    output=$(/usr/bin/defaults export "$CMUX_BUNDLE_ID" "$1" 2>&1) || result=$?
    if [ "$result" = 0 ]; then
        if [ "$1" = - ]; then printf '%s\n' "$output"; fi
        return 0
    fi
    case "$output" in *"$CMUX_BUNDLE_ID"*'does not exist'*) return 2 ;; esac
    log "ERROR: could not export preferences: $output" >&2
    return 1
}
bundle_prefs_match() {
    local current saved result=0
    current=$(export_bundle_prefs -) || result=$?
    if [ "$(field "$SNAPSHOT/prefs/state.env" prefs_state)" = absent ]; then
        [ "$result" = 2 ]; return
    fi
    [ "$result" = 0 ] || return 1
    current=$(printf '%s\n' "$current" | /usr/bin/plutil -convert xml1 -o - -) || return 1
    saved=$(plist_xml "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist") || return 1
    [ "$current" = "$saved" ]
}
path_bytes() {
    /usr/bin/perl -MFile::Find -e '
        my $n=0; find({no_chdir=>1,wanted=>sub {my @s=lstat($_); $n+=$s[7] if -f _}},shift);
        print "$n\n";' "$1"
}
known_roots() {
    printf '%s\n' \
        'Library/Application Support/com.cmuxterm.app.nightly' \
        'Library/Application Support/cmux' '.config/cmux' \
        'Library/Saved Application State/com.cmuxterm.app.nightly.savedState' \
        'Library/HTTPStorages/com.cmuxterm.app.nightly' \
        'Library/HTTPStorages/com.cmuxterm.app.nightly.binarycookies' \
        'Library/WebKit/com.cmuxterm.app.nightly' \
        'Library/Caches/com.cmuxterm.app.nightly'
}
next_inventory_roots() {
    printf '%s\n' \
        '.config/cmux-next' \
        'Library/Application Support/cmux-next' \
        'Library/Application Support/cmux-tui' \
        '.cmux' '.acpmux' '.local/state/cmux' '.local/state/cmux-next' \
        'Library/Caches/cmux-next' 'Library/Logs/cmux-next' \
        'Library/Logs/com.cmuxterm.app.nightly'
}
discovered_roots() (
    if [ "${CMUX_UPD_TEST_FAIL_DISCOVERY:-0}" = 1 ]; then
        log 'ERROR: test-only profile discovery failure.' >&2
        return 1
    fi
    local dir
    local parents=()
    for dir in 'Application Support' Preferences Caches HTTPStorages WebKit 'Saved Application State' Containers 'Group Containers' Logs LaunchAgents; do
        case "$dir" in Containers|'Group Containers')
                # A symlinked parent may itself lead inside a protected entry.
                if [ -L "$UPD_HOME/Library/$dir" ]; then printf '%s\n' "Library/$dir"
                else parents+=("Library/$dir"); fi ;;
            *)
                if protected_container "$UPD_HOME/Library/$dir"; then printf '%s\n' "Library/$dir"
                else parents+=("Library/$dir"); fi ;;
        esac
    done
    if protected_container "$UPD_HOME/.local/state"; then printf '%s\n' '.local/state'
    else parents+=('.local/state'); fi
    parents+=('')
    # List parent names only. Unlike globs, opendir/readdir report read failures.
    /usr/bin/perl -e '
        use strict; use warnings;
        my $home=shift;
        my @dirs=@ARGV;
        for my $dir (@dirs) {
            my $path=length($dir) ? "$home/$dir" : $home;
            my $entries;
            if (!opendir($entries,$path)) {
                next if $!{ENOENT};
                die "Discovery could not open $path: $!\n";
            }
            while (1) {
                $!=0; my $name=readdir($entries);
                if (!defined $name) { die "Discovery could not read $path: $!\n" if $!; last }
                next unless $dir eq "" ? $name =~ /^\.cmux/ :
                    $dir eq ".local/state" ? $name =~ /^cmux/i : $name =~ /cmux/i;
                die "Discovery found a path containing tabs or newlines\n" if $name =~ /[\t\r\n]/;
                print length($dir) ? "$dir/$name\n" : "$name\n";
            }
            closedir($entries) or die "Discovery could not close $path: $!\n";
        }' "$UPD_HOME" "${parents[@]}"
)
all_roots() (
    set -o pipefail
    { known_roots; next_inventory_roots; printf '%s\n' "$PREF_REL"; discovered_roots; } | sort -u
)
resolved_path() { /usr/bin/perl -MCwd=abs_path -e 'my $p=abs_path(shift); defined $p or exit 1; print "$p\n"' "$1"; }
path_location() {
    # Resolve parent aliases, but not the last component: moving an outside
    # symlink does not move the container content it refers to.
    local parent
    parent=$(resolved_path "$(dirname "$1")") || return 1
    printf '%s/%s\n' "$parent" "${1##*/}"
}
protected_container() {
    local path=$1 mode=${2:-contents} base canonical canonical_home
    # Reject literal container paths before resolving or inspecting the entry.
    for base in "$UPD_HOME/Library/Containers" "$UPD_HOME/Library/Group Containers"; do
        case "$path" in "$base"|"$base/"*) return 0 ;; esac
    done
    if [ "$mode" = entry ]; then canonical=$(path_location "$path") || canonical=$path
    else canonical=$(resolved_path "$path") || canonical=$path; fi
    canonical_home=$(resolved_path "$UPD_HOME") || canonical_home=$UPD_HOME
    for base in "$UPD_HOME/Library/Containers" "$UPD_HOME/Library/Group Containers" \
        "$canonical_home/Library/Containers" "$canonical_home/Library/Group Containers"; do
        case "$path" in "$base"|"$base/"*) return 0 ;; esac
        base=$(resolved_path "$base") || :
        [ -n "$base" ] || continue
        case "$canonical" in "$base"|"$base/"*) return 0 ;; esac
        # A real ancestor contains protected data; an outside symlink entry
        # can be displaced without following it into that data.
        if [ "$mode" != entry ] || [ ! -L "$path" ]; then
            case "$base/" in "$canonical/"*) return 0 ;; esac
        fi
    done
    return 1
}
protected_entry() { protected_container "$1" entry; }
root_policy() {
    # Keep recorded policy independent of the current root's symlink target.
    # Older records may contain direct container roots: always skip those.
    case "$1" in Library/Containers|Library/Containers/*|Library/'Group Containers'|Library/'Group Containers'/*)
        printf 'inventory\n'; return ;;
    esac
    if [ "$1" = "$PREF_REL" ]; then printf 'prefs\n'
    elif next_inventory_roots | grep -Fxq "$1"; then printf 'inventory\n'
    elif case "$1" in Library/Caches/*) true ;; *) false ;; esac; then printf 'inventory\n'
    elif known_roots | grep -Fxq "$1"; then printf 'snapshot\n'
    elif printf '%s\n' "${1##*/}" | grep -qi nightly; then printf 'snapshot\n'
    else printf 'inventory\n'; fi
}
snapshot_policy() {
    if protected_container "$UPD_HOME/$1"; then printf 'inventory\n'
    else root_policy "$1"; fi
}
report_roots() {
    local rel roots bytes
    roots=$(all_roots) || die 6 'Profile discovery failed; cannot report inventory.'
    while IFS= read -r rel; do
        if protected_container "$UPD_HOME/$rel"; then
            log "ROOT: $rel bytes=not measured (protected) policy=inventory"
        elif exists "$UPD_HOME/$rel"; then
            bytes=$(path_bytes "$UPD_HOME/$rel") || die 6 "Could not measure inventory root: $rel"
            log "ROOT: $rel bytes=$bytes policy=$(snapshot_policy "$rel")"
        else log "ROOT: $rel absent bytes=0 policy=$(snapshot_policy "$rel")"; fi
    done <<< "$roots"
}
report_next_roots_left_in_place() {
    local rel
    log 'Inventory-only NEXT roots left in place (never snapshotted or restored):'
    while IFS= read -r rel; do
        if exists "$UPD_HOME/$rel"; then log "  $UPD_HOME/$rel"; fi
    done < <(next_inventory_roots)
}
hook_references() {
    [ -f "$1" ] || return 0
    # Tokenize quotes, escaped spaces and control operators without running rc code.
    # Only command positions count, not a guard operand or an echo argument.
    /usr/bin/perl -MText::ParseWords=shellwords -e '
        use strict; use warnings;
        my ($rc,$home)=@ARGV; open my $f,"<",$rc or die $!;
        my @candidates;
        while (my $line=<$f>) {
            next if $line =~ /^\s*#/;
            my @tokens;
            while ($line =~ /\G\s*(
                (?:(?:"(?:\\.|[^"\\])*"|\x27[^\x27]*\x27|\\[^\n]|[^\s"\x27\\;&|<>])+)
                |&&|\|\||[;&|<>]
            )/gx) {
                last if $1 =~ /^#/;
                push @tokens,$1;
            }
            my $command=1;
            for my $raw (@tokens) {
                if ($raw =~ /^(?:&&|\|\||[;&|])$/) { $command=1; next }
                next unless $command;
                next if $raw =~ m{^(?:bash|/bin/bash|source|\.)$};
                $command=0;
                my ($path)=shellwords($raw);
                next unless defined $path;
                # Check the raw prefix so single-quoted or escaped variables stay literal.
                if ($raw =~ /^"?\$(?:HOME(?=\/)|\{HOME\})/) {
                    $path =~ s/^\$(?:HOME(?=\/)|\{HOME\})/$home/;
                } elsif ($raw =~ m{^~/}) { $path =~ s/^~/$home/ }
                next if $path =~ /[\$`\r\t\n]/;
                push @candidates,$path if $path =~ m{^/.*/reapply[^/]*\.sh$};
            }
        }
        print "$_\n" for @candidates;
    ' "$1" "$UPD_HOME"
}
is_spike_hook() {
    [ -f "$1" ] && grep -Fq cmux-spike-icon "$1" && grep -Fq AppIcon-Xightly "$1"
}
find_hook() {
    local candidate
    while IFS= read -r candidate; do
        if is_spike_hook "$candidate"; then printf '%s\n' "$candidate"; return; fi
    done < <(hook_references "$UPD_HOME/.bashrc")
    if is_spike_hook "$ICON_DIR/reapply.sh"; then printf '%s\n' "$ICON_DIR/reapply.sh"; fi
    return 0
}
warn_other_hooks() {
    local rc candidate
    for rc in .bash_profile .profile .zshrc .zprofile; do
        while IFS= read -r candidate; do
            [ "$candidate" != "$HOOK_PATH" ] || continue
            if [ "$candidate" = "$ICON_DIR/reapply.sh" ] && is_spike_hook "$candidate"; then continue; fi
            log "WARNING: $UPD_HOME/$rc references $candidate; that script was not upgraded."
        done < <(hook_references "$UPD_HOME/$rc")
    done
}
verify_artifact() {
    local actual_size actual_sha256
    [ -f "$1" ] || { log "Artifact not found: $1"; return 1; }
    actual_size=$(stat -f %z "$1") || return 1
    actual_sha256=$(sha256 "$1") || return 1
    if [ "$actual_size" != "$CMUX_NEXT_DMG_SIZE" ] || [ "$actual_sha256" != "$CMUX_NEXT_DMG_SHA256" ]; then
        log "Artifact mismatch: $1"
        log "Expected: sha256=$CMUX_NEXT_DMG_SHA256 size=$CMUX_NEXT_DMG_SIZE"
        log "Actual: sha256=$actual_sha256 size=$actual_size"
        return 1
    fi
}
has_arm64() {
    local description
    [ -f "$1" ] || return 1
    description=$(/usr/bin/file -bL "$1") || return 1
    case "$description" in Mach-O*arm64*) return 0 ;; *) return 1 ;; esac
}
verify_next() {
    local target=$1 executable team assessment status
    [ "$(generation "$target")" = next ] || return 1
    [ "$(plist "$target" CFBundleShortVersionString)" = "$CMUX_NEXT_VERSION" ] || return 1
    [ "$(plist "$target" CFBundleVersion)" = "$CMUX_NEXT_BUILD" ] || return 1
    executable=$(plist "$target" CFBundleExecutable) || return 1
    case "$executable" in ''|*/*) return 1 ;; esac
    has_arm64 "$target/Contents/MacOS/$executable" || return 1
    /usr/bin/codesign --verify --deep --strict "$target" 2>&1 || return 1
    team=$(/usr/bin/codesign -dv --verbose=4 "$target" 2>&1) || return 1
    printf '%s\n' "$team" | grep -Fxq "TeamIdentifier=$CMUX_TEAM_ID" || return 1
    status=0
    assessment=$(/usr/sbin/spctl -a -t exec -vv "$target" 2>&1) || status=$?
    printf '%s\n' "$assessment"
    if printf '%s\n' "$assessment" | grep -qi 'assessments disabled'; then
        log 'WARNING: Gatekeeper assessments disabled; continuing on codesign checks.'
    else
        [ "$status" = 0 ] && printf '%s\n' "$assessment" | grep -q 'accepted' &&
            printf '%s\n' "$assessment" | grep -q 'Notarized Developer ID' || return 1
    fi
}
record_signature() {
    local target=$1 prefix=${2:-} result text
    # Keep all stdout/stderr diagnostics, flattened to one receipt line, never truncated.
    result=0; text=$(/usr/bin/codesign --verify --deep --strict --verbose=4 "$target" 2>&1) || result=$?
    kv "${prefix}strict_codesign_status" "$result"; kv "${prefix}strict_codesign_text" "$(printf '%s' "$text" | tr '\r\n' '||')"
    result=0; text=$(/usr/bin/codesign --verify --deep --verbose=4 "$target" 2>&1) || result=$?
    kv "${prefix}codesign_status" "$result"; kv "${prefix}codesign_text" "$(printf '%s' "$text" | tr '\r\n' '||')"
    text=$(/usr/bin/codesign -dv --verbose=4 "$target" 2>&1) || text=
    kv "${prefix}team_identifier" "$(printf '%s\n' "$text" | sed -n 's/^TeamIdentifier=//p')"
    result=0; text=$(/usr/sbin/spctl -a -t exec -vv "$target" 2>&1) || result=$?
    kv "${prefix}spctl_status" "$result"; kv "${prefix}spctl_text" "$(printf '%s' "$text" | tr '\r\n' '||')"
}
snapshot_verified_copy() {
    local path=$1 saved=$2 mark=$3
    protected_container "$path" && return 1
    if exists "$path"; then snapshot_copy "$path" "$saved" || return 1; fi
    fingerprint "$saved" > "$mark" || return 1
    same_fingerprint "$path" "$mark"
}
snapshot_root_matches() {
    local id=$1 rel=$2 target
    same_fingerprint "$UPD_HOME/$rel" "$SNAPSHOT/fingerprints/$id" || return 1
    protected_entry "$UPD_HOME/$rel" && return 1
    if [ -f "$SNAPSHOT/targets/$id.path" ]; then
        target=$(cat "$SNAPSHOT/targets/$id.path") || return 1
        protected_container "$target" && return 1
        same_fingerprint "$target" "$SNAPSHOT/target-fingerprints/$id" || return 1
    fi
}
snapshot_prefs_match() {
    local target=$PREF_DOMAIN
    if [ "$(prefs_mode)" = bundle ]; then bundle_prefs_match; return; fi
    if [ -f "$SNAPSHOT/prefs/target.path" ]; then
        same_fingerprint "$PREF_DOMAIN" "$SNAPSHOT/prefs/link.fingerprint" || return 1
        target=$(cat "$SNAPSHOT/prefs/target.path") || return 1
    fi
    same_fingerprint "$target" "$SNAPSHOT/prefs/fingerprint"
}
snapshot_profile_attempt() {
    local rel path policy kind bytes id=0 state target mode prefs_result canonical_state
    mode=$(prefs_mode) || return 1
    if protected_container "$PREF_DOMAIN" || protected_container "$ICON_DIR"; then
        die 6 'Preferences or icon directory resolves into a protected container; refusing snapshot.'
    fi
    mkdir -p "$SNAPSHOT/roots" "$SNAPSHOT/fingerprints" "$SNAPSHOT/prefs" "$SNAPSHOT/hook" \
        "$SNAPSHOT/targets" "$SNAPSHOT/target-fingerprints" || return 1
    : > "$SNAPSHOT/roots.tsv" || return 1
    printf 'path\tkind\tbytes\tsnapshotted\n' > "$SNAPSHOT/inventory.tsv" || return 1
    # A process substitution would hide discovery failure and accept partial output.
    all_roots > "$SNAPSHOT/discovery.tmp" || die 6 'Profile discovery failed; snapshot aborted before the app swap.'
    while IFS= read -r rel; do
        path=$UPD_HOME/$rel
        if protected_container "$path"; then
            printf '%s\tprotected\tnot measured (protected)\tn\n' "$path" >> "$SNAPSHOT/inventory.tsv" || return 1
            continue
        fi
        policy=$(snapshot_policy "$rel"); bytes=0; kind=absent; state=absent
        if [ "$policy" = snapshot ]; then
            case "$STATE/" in "$path/"*) die 6 "Refusing to snapshot updater state inside $path" ;; esac
        fi
        if exists "$path"; then
            state=present; kind='file'
            if [ -L "$path" ]; then kind=symlink; elif [ -d "$path" ]; then kind=directory; fi
            bytes=$(path_bytes "$path") || return 1
        fi
        case "$policy" in
            snapshot)
                id=$((id + 1))
                printf '%s\t%s\t%s\n' "$id" "$state" "$rel" >> "$SNAPSHOT/roots.tsv" || return 1
                snapshot_verified_copy "$path" "$SNAPSHOT/roots/$id" "$SNAPSHOT/fingerprints/$id" || return 1
                if [ -L "$path" ] && [ -e "$path" ]; then
                    target=$(resolved_path "$path") || return 1
                    valid_path "$target"
                    case "$STATE/" in "$target/"*) die 6 "Refusing to snapshot updater state inside $target" ;; esac
                    protected_container "$target" && return 1
                    printf '%s\n' "$target" > "$SNAPSHOT/targets/$id.path" || return 1
                    snapshot_verified_copy "$target" "$SNAPSHOT/targets/$id" "$SNAPSHOT/target-fingerprints/$id" || return 1
                fi
                printf '%s\t%s\t%s\t%s\n' "$path" "$kind" "$bytes" "$([ "$state" = present ] && echo y || echo n)" >> "$SNAPSHOT/inventory.tsv" || return 1
                ;;
            prefs)
                if [ "$mode" = bundle ]; then
                    prefs_result=0
                    export_bundle_prefs "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" || prefs_result=$?
                    case "$prefs_result" in
                        0) state=present ;;
                        2) state=absent ;;
                        *) return 1 ;;
                    esac
                    fingerprint "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" > "$SNAPSHOT/prefs/fingerprint" || return 1
                else
                    target=$path
                    if [ -L "$path" ] && [ -e "$path" ]; then
                        target=$(resolved_path "$path") || return 1
                        valid_path "$target"
                        snapshot_verified_copy "$path" "$SNAPSHOT/prefs/link" "$SNAPSHOT/prefs/link.fingerprint" || return 1
                        printf '%s\n' "$target" > "$SNAPSHOT/prefs/target.path" || return 1
                    fi
                    snapshot_verified_copy "$target" "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" "$SNAPSHOT/prefs/fingerprint" || return 1
                fi
                kv prefs_state "$state" > "$SNAPSHOT/prefs/state.env" || return 1
                kv prefs_mode "$mode" >> "$SNAPSHOT/prefs/state.env" || return 1
                printf '%s\t%s\t%s\t%s\n' "$path" "$kind" "$bytes" "$([ "$state" = present ] && echo y || echo n)" >> "$SNAPSHOT/inventory.tsv" || return 1
                ;;
            inventory) printf '%s\t%s\t%s\tn\n' "$path" "$kind" "$bytes" >> "$SNAPSHOT/inventory.tsv" || return 1 ;;
        esac
    done < "$SNAPSHOT/discovery.tmp"
    rm -f "$SNAPSHOT/discovery.tmp" || return 1
    HOOK_PATH=$(find_hook) || return 1
    if [ -z "$HOOK_PATH" ]; then
        HOOK_PATH=$ICON_DIR/reapply.sh
        if exists "$HOOK_PATH"; then HOOK_PATH=$ICON_DIR/reapply-icon.sh; fi
        if exists "$HOOK_PATH" && ! is_spike_hook "$HOOK_PATH"; then
            die 6 "Refusing to replace unrelated script: $HOOK_PATH"
        fi
    fi
    valid_path "$HOOK_PATH"
    kv hook_path "$HOOK_PATH" > "$SNAPSHOT/hook/state.env" || return 1
    for kind in bashrc script icon_dir icon_target; do
        case "$kind" in
            bashrc) path=$UPD_HOME/.bashrc ;;
            script) path=$HOOK_PATH ;;
            icon_dir) path=$ICON_DIR ;;
            icon_target)
                [ -L "$ICON_DIR" ] && [ -e "$ICON_DIR" ] || continue
                path=$(resolved_path "$ICON_DIR") || return 1
                valid_path "$path"
                canonical_state=$(resolved_path "$STATE") || return 1
                case "$canonical_state/" in "$path/"*) die 6 'Icon target contains updater state; refusing snapshot.' ;; esac
                case "$path/" in "$canonical_state/"*) die 6 'Icon target is inside updater state; refusing snapshot.' ;; esac
                printf '%s\n' "$path" > "$SNAPSHOT/hook/icon_target.path" || return 1 ;;
        esac
        state=absent
        if exists "$path"; then state=present; fi
        snapshot_verified_copy "$path" "$SNAPSHOT/hook/$kind" "$SNAPSHOT/hook/$kind.fingerprint" || return 1
        kv "${kind}_state" "$state" >> "$SNAPSHOT/hook/state.env" || return 1
    done
    fingerprint "$APP" > "$SNAPSHOT/app.fingerprint" || return 1
    # Compare all copies again after the last copy, before publishing snapshot.ok.
    while IFS=$'\t' read -r id state rel; do
        snapshot_root_matches "$id" "$rel" || return 1
    done < "$SNAPSHOT/roots.tsv"
    snapshot_prefs_match || return 1
    for kind in bashrc script icon_dir icon_target; do
        case "$kind" in
            bashrc) path=$UPD_HOME/.bashrc ;;
            script) path=$HOOK_PATH ;;
            icon_dir) path=$ICON_DIR ;;
            icon_target)
                [ -f "$SNAPSHOT/hook/icon_target.path" ] || continue
                path=$(cat "$SNAPSHOT/hook/icon_target.path") || return 1 ;;
        esac
        same_fingerprint "$path" "$SNAPSHOT/hook/$kind.fingerprint" || return 1
    done
}
snapshot_profile() {
    local attempt
    SNAPSHOT=$STATE/snapshots/$RUNID
    for attempt in 1 2; do
        if snapshot_profile_attempt; then
            kv runid "$RUNID" > "$SNAPSHOT/snapshot.ok" || die 6 'Could not complete snapshot record.'
            log "Snapshot complete: $SNAPSHOT"
            return 0
        fi
        log "WARNING: snapshot copy differs from live data or could not be read (attempt $attempt)."
        rm -rf "$SNAPSHOT" || die 6 'Could not remove incomplete snapshot.'
    done
    die 6 'Snapshot could not be verified after one retry; hook and app unchanged.'
}
ensure_icon() {
    mkdir -p "$ICON_DIR" || return 1
    if [ -f "$ICNS" ]; then
        if [ "$(sha256 "$ICNS")" != "$CMUX_SPIKE_ICNS_SHA256" ]; then log "WARNING: existing icon differs; preserving $ICNS"; fi
    elif [ -f "$UPD_PACKAGE_DIR/cmux-spike.icns" ]; then
        [ "$(sha256 "$UPD_PACKAGE_DIR/cmux-spike.icns")" = "$CMUX_SPIKE_ICNS_SHA256" ] || { log 'ERROR: bundled icon hash mismatch during hook upgrade.'; return 1; }
        /bin/cp -p "$UPD_PACKAGE_DIR/cmux-spike.icns" "$ICNS" || return 1
    else log "WARNING: no bundled icon; place the pinned cmux-spike.icns at $ICNS"; fi
}
install_hook_script() {
    local path=$1
    mkdir -p "$(dirname "$path")" || return 1
    if ! /bin/cp -p "$UPD_PACKAGE_DIR/reapply-icon.sh" "$path.next-update-$$" ||
        ! chmod 755 "$path.next-update-$$" || ! mv -f "$path.next-update-$$" "$path"; then
        rm -f "$path.next-update-$$" || :
        return 1
    fi
    log "Version-aware hook installed: $path"
}
upgrade_hook() {
    # Explicit guards are required: the caller tests this function, disabling errexit.
    ensure_icon || return 1
    mkdir -p "$ICON_DIR/.next-nightly-update/lib" || return 1
    /bin/cp -p "$UPD_PACKAGE_DIR/manifest.env" "$ICON_DIR/.next-nightly-update/manifest.env" || return 1
    /bin/cp -p "$UPD_PACKAGE_DIR/lib/common.sh" "$ICON_DIR/.next-nightly-update/lib/common.sh" || return 1
    install_hook_script "$HOOK_PATH" || return 1
    [ "${CMUX_UPD_TEST_FAIL_HOOK_UPGRADE:-0}" != 1 ] || return 1
    if [ "$HOOK_PATH" != "$ICON_DIR/reapply.sh" ] && is_spike_hook "$ICON_DIR/reapply.sh"; then
        install_hook_script "$ICON_DIR/reapply.sh" || return 1
    fi
    rm -f "$ICON_DIR/.last-check" || return 1
    if [ "$(field "$SNAPSHOT/hook/state.env" script_state)" = absent ]; then
        log "Optional shell rc line (not added): $(printf '%q' "$HOOK_PATH")"
    fi
    warn_other_hooks
}
permission_message() {
    log 'Allow this terminal under System Settings > Privacy & Security > App Management, or run from a terminal hosted by cmux.'
}
extra_backups() (
    shopt -s nullglob
    local path
    for path in "$UPD_HOME/Library/Application Support/cmux-update-backups/"*/"$CMUX_APP_NAME"; do printf '%s\n' "$path"; done
)

restore_failed_hook() {
    # Keep every changed hook byte for diagnosis; restore the pre-transaction copy.
    local kind path failed=$STATE/failed-install-displaced/$RUNID/hook
    for kind in icon_target icon_dir script; do
        case "$kind" in
            icon_target)
                [ -f "$SNAPSHOT/hook/icon_target.path" ] || continue
                path=$(cat "$SNAPSHOT/hook/icon_target.path") || return 1
                protected_container "$path" && return 1 ;;
            icon_dir) path=$ICON_DIR ;;
            script) path=$HOOK_PATH; case "$path" in "$ICON_DIR/"*) continue ;; esac ;;
        esac
        if same_fingerprint "$path" "$SNAPSHOT/hook/$kind.fingerprint"; then continue; fi
        mkdir -p "$failed" || return 1
        if exists "$path"; then mv "$path" "$failed/$kind" || return 1; fi
        if exists "$SNAPSHOT/hook/$kind"; then clone_copy "$SNAPSHOT/hook/$kind" "$path" || return 1; fi
        same_fingerprint "$path" "$SNAPSHOT/hook/$kind.fingerprint" || return 1
    done
    HOOK_PENDING=0
}
