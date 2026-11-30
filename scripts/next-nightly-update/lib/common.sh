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
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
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
    local p
    for p in "$UPD_HOME" "$APPS_DIR" "$STATE" "$ICON_DIR"; do valid_path "$p"; done
    case "$STATE/" in "$APP/"*|"$ICON_DIR/"*) die 6 'State overlaps the app or icon directory.' ;; esac
    case "$ICON_DIR/" in "$STATE/"*) die 6 'Icon directory cannot be inside updater state.' ;; esac
    while IFS= read -r p; do
        [ "$(root_policy "$p")" = snapshot ] || continue
        case "$STATE/" in "$UPD_HOME/$p/"*) die 6 "State cannot be inside a snapshotted root: $p" ;; esac
    done < <(all_roots)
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
register_app() {
    [ "${CMUX_UPD_NO_LSREGISTER:-0}" != 1 ] || return 0
    "$LSREGISTER" -f "$1" >/dev/null 2>&1 || :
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
running_pids() {
    # Match argv[0], never an ancestor shell's argument mentioning this path.
    local listing
    listing=$(/bin/ps -axww -o pid=,command=) || return 1
    printf '%s\n' "$listing" | /usr/bin/awk -v app_prefix="$APP/" \
        -v host_prefix="$UPD_HOME/Library/Application Support/cmux-tui/host-exe/" -v self="$$" '
        { pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "");
          if (pid != self && (index($0,app_prefix)==1 || index($0,host_prefix)==1)) print pid }'
}
main_process_launch_approved() {
    # Helpers can survive a Sparkle swap. Only the exact main executable counts,
    # and its process must have started after this on-disk executable was placed.
    local executable=$1/Contents/MacOS/cmux identity ctime listing pids pid started epoch
    identity=$(/usr/bin/stat -f '%d:%i:%c' "$executable") || return 1
    ctime=${identity##*:}
    case "$ctime" in ''|*[!0-9]*) return 1 ;; esac
    listing=$(/bin/ps -axww -o pid=,command=) || return 1
    pids=$(printf '%s\n' "$listing" | /usr/bin/awk -v executable="$executable" -v self="$$" '
        { pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "");
          if (pid != self && ($0 == executable || index($0,executable " ")==1)) print pid }') || return 1
    while IFS= read -r pid; do
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        started=$(LC_ALL=C /bin/ps -o lstart= -p "$pid") || continue
        # ps pads single-digit days and may pad the entire field. Normalize both.
        started=$(printf '%s\n' "$started" | /usr/bin/awk 'NF==5 {printf "%s %s %2d %s %s\n",$1,$2,$3,$4,$5}') || continue
        [ -n "$started" ] || continue
        epoch=$(LC_ALL=C /bin/date -j -f '%a %b %e %T %Y' "$started" '+%s' 2>/dev/null) || continue
        case "$epoch" in ''|*[!0-9]*) continue ;; esac
        if [ "$epoch" -ge "$ctime" ] && kill -0 "$pid" 2>/dev/null &&
            [ "$(/usr/bin/stat -f '%d:%i:%c' "$executable")" = "$identity" ]; then
            return 0
        fi
    done <<< "$pids"
    return 1
}
block_running() {
    log "$1"
    log "cmux NIGHTLY is running (pids $(printf '%s' "$2" | tr '\n' ' ')). Nothing was changed in the app or profile."
    if [ "$(generation "$APP" 2>/dev/null || :)" = legacy ]; then
        log "$LEGACY_RUNNING_QUIT_MESSAGE"
    else log "$RUNNING_QUIT_MESSAGE"; fi
    log "$3"
    exit 75
}
clone_copy() {
    mkdir -p "$(dirname "$2")"
    if ! /bin/cp -cRp "$1" "$2" 2>/dev/null; then
        rm -rf "$2"
        # ditto preserves nested links but follows a source-argument symlink.
        # Copy a root link itself, including dangling links, without cloning.
        if [ -L "$1" ]; then /bin/cp -PRp "$1" "$2"
        else /usr/bin/ditto "$1" "$2"; fi
    fi
}
fingerprint() {
    # Sorted escaped relative paths, sizes, hashes (<50 MiB), modes and symlinks.
    /usr/bin/perl -MDigest::SHA -MFile::Find -e '
        use strict; use warnings;
        my ($root,$full)=@ARGV; my @paths;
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
            } elsif (!-d _) { $kind="other"; $size=$s[7]; }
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
    shopt -s nullglob dotglob
    local dir path base
    for dir in 'Application Support' Preferences Caches HTTPStorages WebKit 'Saved Application State' Containers 'Group Containers' Logs LaunchAgents; do
        for path in "$UPD_HOME/Library/$dir/"*; do
            base=${path##*/}
            if printf '%s\n' "$base" | grep -qi cmux; then
                valid_path "$path"; printf '%s\n' "${path#"$UPD_HOME/"}"
            fi
        done
    done
    for path in "$UPD_HOME"/.cmux* "$UPD_HOME/.config/cmux"; do
        if exists "$path"; then valid_path "$path"; printf '%s\n' "${path#"$UPD_HOME/"}"; fi
    done
    for path in "$UPD_HOME/.local/state/"*; do
        base=${path##*/}
        if printf '%s\n' "$base" | grep -qi '^cmux'; then
            valid_path "$path"; printf '%s\n' "${path#"$UPD_HOME/"}"
        fi
    done
)
all_roots() { { known_roots; next_inventory_roots; printf '%s\n' "$PREF_REL"; discovered_roots; } | sort -u; }
root_policy() {
    if [ "$1" = "$PREF_REL" ]; then printf 'prefs\n'
    elif next_inventory_roots | grep -Fxq "$1"; then printf 'inventory\n'
    elif case "$1" in Library/Caches/*) true ;; *) false ;; esac; then printf 'inventory\n'
    elif known_roots | grep -Fxq "$1"; then printf 'snapshot\n'
    elif printf '%s\n' "${1##*/}" | grep -qi nightly; then printf 'snapshot\n'
    else printf 'inventory\n'; fi
}
report_roots() {
    local rel
    while IFS= read -r rel; do
        if exists "$UPD_HOME/$rel"; then log "ROOT: $rel bytes=$(path_bytes "$UPD_HOME/$rel") policy=$(root_policy "$rel")"
        else log "ROOT: $rel absent bytes=0 policy=$(root_policy "$rel")"; fi
    done < <(all_roots)
}
report_next_roots_left_in_place() {
    local rel
    log 'Inventory-only NEXT roots left in place (never snapshotted or restored):'
    while IFS= read -r rel; do
        if exists "$UPD_HOME/$rel"; then log "  $UPD_HOME/$rel"; fi
    done < <(next_inventory_roots)
}
find_hook() {
    [ -f "$UPD_HOME/.bashrc" ] || return 0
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
        for my $path (@candidates) { if (-f $path) { print "$path\n"; exit } }
        print "$candidates[0]\n" if @candidates;
    ' "$UPD_HOME/.bashrc" "$UPD_HOME"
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
snapshot_profile() {
    local rel path policy kind bytes id=0 state
    SNAPSHOT=$STATE/snapshots/$RUNID
    mkdir -p "$SNAPSHOT/roots" "$SNAPSHOT/fingerprints" "$SNAPSHOT/prefs" "$SNAPSHOT/hook"
    : > "$SNAPSHOT/roots.tsv"
    printf 'path\tkind\tbytes\tsnapshotted\n' > "$SNAPSHOT/inventory.tsv"
    while IFS= read -r rel; do
        path=$UPD_HOME/$rel; policy=$(root_policy "$rel"); bytes=0; kind=absent; state=absent
        if [ "$policy" = snapshot ]; then
            case "$STATE/" in "$path/"*) die 6 "Refusing to snapshot updater state inside $path" ;; esac
        fi
        if exists "$path"; then
            state=present; kind='file'
            if [ -L "$path" ]; then kind=symlink; elif [ -d "$path" ]; then kind=directory; fi
            bytes=$(path_bytes "$path")
        fi
        case "$policy" in
            snapshot)
                id=$((id + 1))
                printf '%s\t%s\t%s\n' "$id" "$state" "$rel" >> "$SNAPSHOT/roots.tsv"
                if [ "$state" = present ]; then clone_copy "$path" "$SNAPSHOT/roots/$id"; fi
                fingerprint "$path" > "$SNAPSHOT/fingerprints/$id"
                printf '%s\t%s\t%s\t%s\n' "$path" "$kind" "$bytes" "$([ "$state" = present ] && echo y || echo n)" >> "$SNAPSHOT/inventory.tsv"
                ;;
            prefs)
                kv prefs_state "$state" > "$SNAPSHOT/prefs/state.env"
                if [ "$state" = present ]; then
                    /bin/cp -p "$PREF_DOMAIN" "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist"
                fi
                printf '%s\t%s\t%s\t%s\n' "$path" "$kind" "$bytes" "$([ "$state" = present ] && echo y || echo n)" >> "$SNAPSHOT/inventory.tsv"
                ;;
            inventory) printf '%s\t%s\t%s\tn\n' "$path" "$kind" "$bytes" >> "$SNAPSHOT/inventory.tsv" ;;
        esac
    done < <(all_roots)
    HOOK_PATH=$(find_hook)
    [ -n "$HOOK_PATH" ] || HOOK_PATH=$ICON_DIR/reapply.sh
    valid_path "$HOOK_PATH"
    kv hook_path "$HOOK_PATH" > "$SNAPSHOT/hook/state.env"
    for kind in bashrc script icon_dir; do
        case "$kind" in bashrc) path=$UPD_HOME/.bashrc ;; script) path=$HOOK_PATH ;; icon_dir) path=$ICON_DIR ;; esac
        state=absent
        if exists "$path"; then state=present; clone_copy "$path" "$SNAPSHOT/hook/$kind"; fi
        kv "${kind}_state" "$state" >> "$SNAPSHOT/hook/state.env"
        fingerprint "$path" > "$SNAPSHOT/hook/$kind.fingerprint"
    done
    fingerprint "$APP" > "$SNAPSHOT/app.fingerprint"
    if [ -f "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" ]; then
        fingerprint "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" > "$SNAPSHOT/prefs/fingerprint"
    fi
    kv runid "$RUNID" > "$SNAPSHOT/snapshot.ok"
    log "Snapshot complete: $SNAPSHOT"
}
ensure_icon() {
    mkdir -p "$ICON_DIR"
    if [ -f "$ICNS" ]; then
        if [ "$(sha256 "$ICNS")" != "$CMUX_SPIKE_ICNS_SHA256" ]; then log "WARNING: existing icon differs; preserving $ICNS"; fi
    elif [ -f "$UPD_PACKAGE_DIR/cmux-spike.icns" ]; then
        [ "$(sha256 "$UPD_PACKAGE_DIR/cmux-spike.icns")" = "$CMUX_SPIKE_ICNS_SHA256" ] || die 3 'Bundled icon hash mismatch.'
        /bin/cp -p "$UPD_PACKAGE_DIR/cmux-spike.icns" "$ICNS"
    else log "WARNING: no bundled icon; place the pinned cmux-spike.icns at $ICNS"; fi
}
upgrade_hook() {
    ensure_icon
    mkdir -p "$ICON_DIR/.next-nightly-update/lib" "$(dirname "$HOOK_PATH")"
    /bin/cp -p "$UPD_PACKAGE_DIR/manifest.env" "$ICON_DIR/.next-nightly-update/manifest.env"
    /bin/cp -p "$UPD_PACKAGE_DIR/lib/common.sh" "$ICON_DIR/.next-nightly-update/lib/common.sh"
    /bin/cp -p "$UPD_PACKAGE_DIR/reapply-icon.sh" "$HOOK_PATH.next-update-$$"
    chmod 755 "$HOOK_PATH.next-update-$$"
    mv -f "$HOOK_PATH.next-update-$$" "$HOOK_PATH"
    if [ "$(field "$SNAPSHOT/hook/state.env" script_state)" = absent ]; then
        log "Optional shell rc line (not added): $(printf '%q' "$HOOK_PATH")"
    fi
    log "Version-aware hook installed: $HOOK_PATH"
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
    for kind in icon_dir script; do
        case "$kind" in
            icon_dir) path=$ICON_DIR ;;
            script) path=$HOOK_PATH; case "$path" in "$ICON_DIR/"*) continue ;; esac ;;
        esac
        if same_fingerprint "$path" "$SNAPSHOT/hook/$kind.fingerprint"; then continue; fi
        mkdir -p "$failed"
        if exists "$path"; then mv "$path" "$failed/$kind" || return 1; fi
        if exists "$SNAPSHOT/hook/$kind"; then clone_copy "$SNAPSHOT/hook/$kind" "$path" || return 1; fi
    done
    HOOK_PENDING=0
}
