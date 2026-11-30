#!/bin/bash
set -eu
set -o pipefail
UPD_PACKAGE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# A drop-in hook can live anywhere; its runtime is retained with the icon data.
own_runtime() {
    [ -f "$1/lib/common.sh" ] && [ -f "$1/manifest.env" ] &&
        grep -q '^CMUX_NEXT_DMG_SHA256=' "$1/manifest.env" 2>/dev/null
}
if ! own_runtime "$UPD_PACKAGE_DIR"; then
    UPD_PACKAGE_DIR=${CMUX_UPD_ICON_DIR:-${CMUX_UPD_HOME:-$HOME}/Library/Application Support/cmux-spike-icon}/.next-nightly-update
fi
own_runtime "$UPD_PACKAGE_DIR" || exit 0
# shellcheck source=lib/common.sh
. "$UPD_PACKAGE_DIR/lib/common.sh"
FORCE=0; CHECK=0; REFRESH_DOCK=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --app) [ "$#" -ge 2 ] || exit 2; APP=$2; shift 2 ;;
        --force) FORCE=1; shift ;;
        --check) CHECK=1; shift ;;
        --refresh-dock) REFRESH_DOCK=1; shift ;;
        -h|--help) echo 'Usage: reapply-icon.sh [--app PATH] [--force] [--check | --refresh-dock] [-h]'; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
 done
# Preserve the read-only contract of --check.
if [ "$CHECK" = 1 ] && [ "$REFRESH_DOCK" = 1 ]; then
    echo '--check and --refresh-dock cannot be combined.' >&2; exit 2
fi
refresh_dock() {
    [ "$REFRESH_DOCK" = 1 ] || return 0
    local cache=${CMUX_UPD_DOCK_CACHE:-}
    if [ -z "$cache" ]; then cache="$(/usr/bin/getconf DARWIN_USER_CACHE_DIR)com.apple.dock.iconcache"; fi
    /bin/rm -f "$cache"
    if [ -n "${CMUX_UPD_KILLALL_DOCK_CMD:-}" ]; then
        "$CMUX_UPD_KILLALL_DOCK_CMD"
    else
        /usr/bin/killall Dock
    fi
}
if [ "$CHECK" = 0 ] && { [ ! -d "$APP" ] || [ ! -f "$ICNS" ]; }; then exit 0; fi
STAMP=$ICON_DIR/.last-check
icon_log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$ICON_DIR/reapply.log"; }
if [ "$CHECK" = 0 ] && [ "$FORCE" = 0 ] && [ "$REFRESH_DOCK" = 0 ] && [ -f "$STAMP" ] && [ -n "$(find "$STAMP" -mmin -60 -print 2>/dev/null)" ]; then exit 0; fi
GENERATION=$(generation "$APP") || exit 1
case "$GENERATION" in next) METHOD=catalog-patch-next ;; legacy) METHOD=catalog-patch ;; missing) METHOD=none ;; *) exit 1 ;; esac
legacy_applied() {
    local name resources=$APP/Contents/Resources
    [ -f "$resources/Assets.car" ] || return 1
    if LC_ALL=C grep -aqE 'AppIcon-Nightly|AppIconDark|AppIconLight' "$resources/Assets.car"; then return 1; fi
    for name in AppIcon-Xightly AppIcXnDark AppIcXnLight; do
        LC_ALL=C grep -aq "$name" "$resources/Assets.car" || return 1
    done
    for name in AppIcon-Nightly AppIconDark AppIconLight; do cmp -s "$ICNS" "$resources/$name.icns" || return 1; done
}
applied() { if [ "$GENERATION" = next ]; then next_icon_applied "$APP"; else legacy_applied; fi; }
if [ "$CHECK" = 1 ]; then
    LAUNCH_APPROVED=no
    if main_process_launch_approved "$APP" 2>/dev/null; then LAUNCH_APPROVED=yes; fi
    APPLIED=no
    if [ -f "$ICNS" ] && [ "$(sha256 "$ICNS")" = "$CMUX_SPIKE_ICNS_SHA256" ] && applied; then APPLIED=yes; fi
    echo "generation=$GENERATION method=$METHOD applied=$APPLIED launch_approved=$LAUNCH_APPROVED"
    if [ "$APPLIED" = yes ]; then exit 0; else exit 1; fi
fi
if [ "$(sha256 "$ICNS")" != "$CMUX_SPIKE_ICNS_SHA256" ]; then
    icon_log 'FAILED: icns sha256 mismatch; icon not applied'
    exit 1
fi
# Forced already-applied runs preserve timestamps too (installer idempotence).
if applied; then
    if [ "$FORCE" = 0 ]; then touch "$STAMP"; fi
    refresh_dock
    exit 0
fi
# Only a pending patch needs launch approval. --force bypasses debounce only.
if ! main_process_launch_approved "$APP" 2>/dev/null; then
    # The log itself rate-limits repeated deferrals; a no-op must not write stamps.
    DEFER_ID=$(stat -f '%d:%i' "$APP/Contents/MacOS/cmux" 2>/dev/null || :)
    DEFER_MESSAGE="deferred: $APP main process not running from the current bundle (Gatekeeper first-launch safety) [bundle=$DEFER_ID]"
    LAST_LOG=$(tail -n 1 "$ICON_DIR/reapply.log" 2>/dev/null || :)
    if [[ "$LAST_LOG" != *" $DEFER_MESSAGE" ]] ||
        [ -z "$(find "$ICON_DIR/reapply.log" -mmin -60 -print 2>/dev/null)" ]; then
        icon_log "$DEFER_MESSAGE" 2>/dev/null || :
    fi
    exit 0
fi
# Failed attempts are debounced too; App Management can deny the bundle write.
touch "$STAMP"
resource_temp() {
    # macOS can interrupt mkstemp while a replaced bundle is being assessed.
    # Retry EINTR only; permissions and other errors remain genuine failures.
    local attempt diagnostic
    for attempt in 1 2 3; do
        if diagnostic=$(mktemp "$1" 2>&1); then
            printf '%s\n' "$diagnostic"
            return 0
        fi
        case "$diagnostic" in *': Interrupted system call') ;; *) break ;; esac
    done
    printf '%s\n' "$diagnostic" >&2
    return 1
}
patch_catalog() (
    local resources=$APP/Contents/Resources temp expression
    temp=$(resource_temp "$resources/.spike-catalog.XXXXXX") || exit 1
    trap 'rm -f "$temp"' EXIT
    /bin/cp -p "$resources/Assets.car" "$temp" || exit 1
    expression='s/AppIcon-Nightly/AppIcon-Xightly/g'
    if [ "$GENERATION" = legacy ]; then
        expression="$expression; s/AppIconDark/AppIcXnDark/g; s/AppIconLight/AppIcXnLight/g"
    fi
    # Perl edits a private file; only the completed catalog becomes visible.
    /usr/bin/perl -pi -e "$expression" "$temp" || exit 1
    /bin/mv -f "$temp" "$resources/Assets.car"
)
replace_icns() (
    local destination=$APP/Contents/Resources/$1.icns temp
    temp=$(resource_temp "$APP/Contents/Resources/.spike-icon.XXXXXX") || exit 1
    trap 'rm -f "$temp"' EXIT
    /bin/cp -p "$ICNS" "$temp" || exit 1
    if [ -f "$destination" ]; then chmod "$(stat -f %Lp "$destination")" "$temp" || exit 1; fi
    /bin/mv -f "$temp" "$destination"
)
if PATCH_ERROR=$(patch_catalog 2>&1); then :
else icon_log "FAILED catalog replacement: $PATCH_ERROR"; fi
if [ "$GENERATION" = next ]; then
    if PATCH_ERROR=$(replace_icns AppIcon-Nightly 2>&1); then :
    else icon_log "FAILED icon replacement: $PATCH_ERROR"; fi
else
    for name in AppIcon-Nightly AppIconDark AppIconLight; do
        if PATCH_ERROR=$(replace_icns "$name" 2>&1); then :
        else icon_log "FAILED $name replacement: $PATCH_ERROR"; fi
    done
fi
if ! applied; then
    icon_log 'FAILED to reapply (no write permission in this context?)'
    exit 1
fi
touch "$APP" "$STAMP"
register_app "$APP"
icon_log "reapplied spike icon (verified) generation=$GENERATION method=$METHOD"
refresh_dock
