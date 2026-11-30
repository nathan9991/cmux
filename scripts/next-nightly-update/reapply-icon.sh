#!/bin/bash
set -eu
set -o pipefail
UPD_PACKAGE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# A drop-in hook can live anywhere; its runtime is retained with the icon data.
if [ ! -f "$UPD_PACKAGE_DIR/lib/common.sh" ]; then
    UPD_PACKAGE_DIR=${CMUX_UPD_ICON_DIR:-${CMUX_UPD_HOME:-$HOME}/Library/Application Support/cmux-spike-icon}/.next-nightly-update
fi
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
[ -d "$APP" ] && [ -f "$ICNS" ] || exit 0
STAMP=$ICON_DIR/.last-check
if [ "$CHECK" = 0 ] && [ "$FORCE" = 0 ] && [ "$REFRESH_DOCK" = 0 ] && [ -f "$STAMP" ] && [ -n "$(find "$STAMP" -mmin -60 -print 2>/dev/null)" ]; then exit 0; fi
icon_log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$ICON_DIR/reapply.log"; }
if [ "$(sha256 "$ICNS")" != "$CMUX_SPIKE_ICNS_SHA256" ]; then
    if [ "$CHECK" = 0 ]; then touch "$STAMP"; icon_log 'FAILED: icns sha256 mismatch; icon not applied'; fi
    exit 1
fi
GENERATION=$(generation "$APP") || exit 1
case "$GENERATION" in next) METHOD=catalog-patch-next ;; legacy) METHOD=catalog-patch ;; *) exit 1 ;; esac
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
    if applied; then echo "generation=$GENERATION method=$METHOD applied=yes"; exit 0; fi
    echo "generation=$GENERATION method=$METHOD applied=no"; exit 1
fi
# Forced already-applied runs preserve timestamps too (installer idempotence).
if applied; then
    if [ "$FORCE" = 0 ]; then touch "$STAMP"; fi
    refresh_dock
    exit 0
fi
# Failed attempts are debounced too; App Management can deny the bundle write.
touch "$STAMP"
if [ "$GENERATION" = next ]; then
    /usr/bin/perl -pi -e 's/AppIcon-Nightly/AppIcon-Xightly/g' "$APP/Contents/Resources/Assets.car" 2>/dev/null || :
    /bin/cp "$ICNS" "$APP/Contents/Resources/AppIcon-Nightly.icns" 2>/dev/null || :
else
    /usr/bin/perl -pi -e 's/AppIcon-Nightly/AppIcon-Xightly/g; s/AppIconDark/AppIcXnDark/g; s/AppIconLight/AppIcXnLight/g' "$APP/Contents/Resources/Assets.car" 2>/dev/null || :
    for name in AppIcon-Nightly AppIconDark AppIconLight; do
        /bin/cp "$ICNS" "$APP/Contents/Resources/$name.icns" 2>/dev/null || :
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
