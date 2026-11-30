#!/bin/bash
set -eu
set -o pipefail
UPD_PACKAGE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$UPD_PACKAGE_DIR/lib/common.sh"
usage() { echo 'Usage: build-package.sh OUTDIR [--dmg PATH] [--icns PATH]'; }
[ "$#" -gt 0 ] || { usage; exit 2; }
case "$1" in -h|--help) usage; exit 0 ;; -*) usage; exit 2 ;; esac
OUT=$1; shift
DMG=; ICON=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dmg) [ "$#" -ge 2 ] || { usage; exit 2; }; DMG=$2; shift 2 ;;
        --icns) [ "$#" -ge 2 ] || { usage; exit 2; }; ICON=$2; shift 2 ;;
        *) usage; exit 2 ;;
    esac
done
if [ -n "$DMG" ]; then verify_artifact "$DMG" || die 3 'DMG size/sha256 mismatch; source left intact.'; fi
if [ -n "$ICON" ]; then
    [ -f "$ICON" ] && [ "$(sha256 "$ICON")" = "$CMUX_SPIKE_ICNS_SHA256" ] || die 3 'ICNS sha256 mismatch; source left intact.'
fi
if exists "$OUT"; then die 6 "Output already exists: $OUT"; fi
mkdir -p "$OUT/lib"
for file in install-next.sh rollback-next.sh reapply-icon.sh manifest.env README.md; do cp -p "$UPD_PACKAGE_DIR/$file" "$OUT/$file"; done
cp -p "$UPD_PACKAGE_DIR/lib/common.sh" "$OUT/lib/common.sh"
if [ -n "$DMG" ]; then clone_copy "$DMG" "$OUT/$CMUX_NEXT_DMG_NAME"; fi
if [ -n "$ICON" ]; then cp -p "$ICON" "$OUT/cmux-spike.icns"; fi
{
    kv version "$CMUX_NEXT_VERSION"; kv build "$CMUX_NEXT_BUILD"; kv commit "$CMUX_NEXT_COMMIT"
    kv url "$CMUX_NEXT_DMG_URL"; kv sha256 "$CMUX_NEXT_DMG_SHA256"; kv created_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
} > "$OUT/PACKAGE.txt"
(
    cd "$OUT"
    # SHA256SUMS is explicitly excluded from its own inventory.
    # shellcheck disable=SC2094
    find . -type f ! -name SHA256SUMS | LC_ALL=C sort | while IFS= read -r file; do /usr/bin/shasum -a 256 "$file"; done > SHA256SUMS
)
log "Package ready: $OUT"
