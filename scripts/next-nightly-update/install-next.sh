#!/bin/bash
set -eu
set -o pipefail
UPD_PACKAGE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$UPD_PACKAGE_DIR/lib/common.sh"
DMG=; DRY_RUN=0; STAGE_ONLY=0; STATUS=0; NO_ICON=0
usage() { echo 'Usage: install-next.sh [--dmg PATH] [--dry-run] [--stage-only] [--status] [--no-icon] [-h]'; }
RERUN=$(printf '%q ' /bin/bash "$UPD_PACKAGE_DIR/install-next.sh" "$@")
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dmg) [ "$#" -ge 2 ] || { usage; exit 2; }; DMG=$2; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --stage-only) STAGE_ONLY=1; shift ;;
        --status) STATUS=1; shift ;;
        --no-icon) NO_ICON=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
 done
validate_paths
detect_app
if [ "$DRY_RUN" = 1 ]; then
    log "PLAN: generation=$GENERATION version=$VERSION app=$APP"
    log "Verify artifact ${DMG:-$STATE/downloads/$CMUX_NEXT_DMG_NAME} (sha256 $CMUX_NEXT_DMG_SHA256), require 3 GB free; stage and verify $CMUX_NEXT_VERSION."
    log 'Check running processes, snapshot app data and hook, upgrade the hook, rename the old app to backups, swap the staged app, record rollback state.'
    log "stage_only=$STAGE_ONLY no_icon=$NO_ICON; no writes, lock, download, mount, or log in dry-run."
    report_roots
    log "Hook: $(find_hook); icon directory: $ICON_DIR"
    log "Extra rollback sources: $(extra_backups)"
    exit 0
fi
if [ "$STATUS" = 1 ]; then
    log "Installed: generation=$GENERATION version=$VERSION build=$BUILD"
    report_roots
    for category in staged snapshots; do
        log "$category:"
        if [ -d "$STATE/$category" ]; then find "$STATE/$category" -mindepth 1 -maxdepth 1 -print; fi
    done
    if [ -f "$STATE/state.env" ]; then cat "$STATE/state.env"; else log 'No install record.'; fi
    /bin/bash "$UPD_PACKAGE_DIR/reapply-icon.sh" --check || :
    exit 0
fi
acquire_lock
start_log install
# Re-read after acquiring the lock to exclude a just-completed other install.
detect_app
log "Detected generation=$GENERATION version=$VERSION"
if [ "$GENERATION" = next ] && [ "$BUILD" -ge "$CMUX_NEXT_BUILD" ]; then
    log "already on cmux NEXT NIGHTLY $VERSION"
    if [ "$NO_ICON" = 0 ]; then
        /bin/bash "$UPD_PACKAGE_DIR/reapply-icon.sh" --force || log 'WARNING: icon reapply failed; installed app left in place.'
    fi
    exit 0
fi
mkdir -p "$STATE/downloads" "$STATE/staged"
AVAILABLE=$(df -Pk "$STATE" | awk 'END {print $4}')
[ "$AVAILABLE" -ge 3000000 ] || die 3 'At least 3 GB free space is required.'
if [ -z "$DMG" ]; then
    DMG=$STATE/downloads/$CMUX_NEXT_DMG_NAME
    if [ ! -f "$DMG" ]; then
        log "Downloading/resuming ${CMUX_UPD_DMG_URL:-$CMUX_NEXT_DMG_URL}"
        CURL_STATUS=0
        /usr/bin/curl -fL --retry 5 -C - -o "$DMG.part" "${CMUX_UPD_DMG_URL:-$CMUX_NEXT_DMG_URL}" || CURL_STATUS=$?
        # Stock Python http.server (and some mirrors) do not implement Range.
        # Keep resume as the first attempt; restart only when explicitly unsupported.
        if [ "$CURL_STATUS" = 33 ]; then
            log 'Server does not support ranges; restarting the download.'
            rm -f "$DMG.part"
            /usr/bin/curl -fL --retry 5 -C - -o "$DMG.part" "${CMUX_UPD_DMG_URL:-$CMUX_NEXT_DMG_URL}" || die 3 'Download interrupted; partial file retained for resume.'
        elif [ "$CURL_STATUS" != 0 ]; then die 3 'Download interrupted; partial file retained for resume.'; fi
        if ! verify_artifact "$DMG.part"; then rm -f "$DMG.part"; die 3 'Artifact size/sha256 mismatch; bad partial file removed.'; fi
        mv "$DMG.part" "$DMG"
    fi
fi
if ! verify_artifact "$DMG"; then rm -f "$DMG"; die 3 'Artifact size/sha256 mismatch; bad file removed.'; fi
log "Artifact verified: $DMG"
STAGE=$STATE/staged/$CMUX_NEXT_BUILD
RECEIPT=$STAGE/staged.ok
REUSE=0
ICON_APPLIED=no
if [ -d "$STAGE/$CMUX_APP_NAME" ] && [ -f "$RECEIPT" ] &&
    [ "$(field "$RECEIPT" receipt_format)" = 2 ] &&
    [ "$(field "$RECEIPT" dmg_sha256)" = "$CMUX_NEXT_DMG_SHA256" ]; then
    # The cached app has intentionally invalid resource seals after patching.
    # Bind its full content check to the fingerprint of the verified DMG app.
    [ "$(field "$RECEIPT" pristine_verified)" = yes ] &&
        [ "$(field "$RECEIPT" before_icon_strict_codesign_status)" = 0 ] &&
        [ -f "$STAGE/pristine.fingerprint" ] && [ -f "$STAGE/pristine-signature.env" ] &&
        [ "$(sha256 "$STAGE/pristine.fingerprint")" = "$(field "$RECEIPT" pristine_fingerprint_sha256)" ] &&
        [ "$(sha256 "$STAGE/pristine-signature.env")" = "$(field "$RECEIPT" pristine_signature_sha256)" ] ||
        die 4 'Cached pristine verification record is missing or damaged.'
    ICON_APPLIED=$(field "$RECEIPT" icon_applied)
    verify_stage_contents "$STAGE/$CMUX_APP_NAME" "$STAGE/pristine.fingerprint" "$ICON_APPLIED" "$STAGE/current.fingerprint" ||
        die 4 'Cached staged app differs from the pristine app beyond its recorded icon patch.'
    REUSE=1
    log "Reusing verified staged app: $STAGE (pristine fingerprint and permitted icon changes checked)"
fi
if [ "$REUSE" = 0 ]; then
    TEMP_STAGE=$STAGE.tmp
    rm -rf "$TEMP_STAGE"
    mkdir -p "$TEMP_STAGE" "$STATE/mounts"
    MOUNTPOINT=$(mktemp -d "$STATE/mounts/dmg.XXXXXX")
    log "Mounting DMG read-only at $MOUNTPOINT"
    MOUNT_ATTACHED=1
    if ! ATTACH_TEXT=$(/usr/bin/hdiutil attach "$DMG" -nobrowse -readonly -noautoopen -mountpoint "$MOUNTPOINT" 2>&1); then
        # If attach failed before mounting, the empty directory can be removed.
        if rmdir "$MOUNTPOINT" 2>/dev/null; then MOUNTPOINT=; MOUNT_ATTACHED=0; fi
        log "$ATTACH_TEXT"
        if printf '%s\n' "$ATTACH_TEXT" | grep -qi 'Resource busy'; then
            die 4 'Could not attach DMG: image already attached elsewhere; detach it or use a copy.'
        fi
        die 4 'Could not attach DMG.'
    fi
    /usr/bin/ditto "$MOUNTPOINT/$CMUX_APP_NAME" "$TEMP_STAGE/$CMUX_APP_NAME" || die 4 'Could not copy DMG app.'
    if VERIFY_TEXT=$(verify_next "$TEMP_STAGE/$CMUX_APP_NAME" 2>&1); then log "$VERIFY_TEXT"
    else log "$VERIFY_TEXT"; die 4 'Staged app verification failed.'; fi
    fingerprint "$MOUNTPOINT/$CMUX_APP_NAME" full > "$TEMP_STAGE/pristine.fingerprint" || die 4 'Could not fingerprint pristine DMG app.'
    verify_stage_contents "$TEMP_STAGE/$CMUX_APP_NAME" "$TEMP_STAGE/pristine.fingerprint" no "$TEMP_STAGE/current.fingerprint" ||
        die 4 'Pristine staged copy differs from the DMG app.'
    record_signature "$TEMP_STAGE/$CMUX_APP_NAME" before_icon_ > "$TEMP_STAGE/pristine-signature.env"
    [ "$(field "$TEMP_STAGE/pristine-signature.env" before_icon_strict_codesign_status)" = 0 ] || die 4 'Pristine staged signature changed before icon application.'
    detach_image || die 4 'Could not detach DMG.'
else
    TEMP_STAGE=$STAGE
fi
if [ "$NO_ICON" = 0 ]; then
    # This also runs for cached stock stages; never touch the live hook stamp.
    mkdir -p "$TEMP_STAGE/icon-work"
    ICON_SOURCE=$ICNS
    if [ ! -f "$ICON_SOURCE" ]; then ICON_SOURCE=$UPD_PACKAGE_DIR/cmux-spike.icns; fi
    if [ -f "$ICON_SOURCE" ]; then
        /bin/cp -p "$ICON_SOURCE" "$TEMP_STAGE/icon-work/cmux-spike.icns"
        CMUX_UPD_ICON_DIR="$TEMP_STAGE/icon-work" /bin/bash "$UPD_PACKAGE_DIR/reapply-icon.sh" --app "$TEMP_STAGE/$CMUX_APP_NAME" --force || die 4 'Staged icon application failed.'
        ICON_APPLIED=yes
    else log 'WARNING: no icon available; staging the stock icon.'; fi
    rm -rf "$TEMP_STAGE/icon-work"
fi
verify_stage_contents "$TEMP_STAGE/$CMUX_APP_NAME" "$TEMP_STAGE/pristine.fingerprint" "$ICON_APPLIED" "$TEMP_STAGE/current.fingerprint" ||
    die 4 'Staged app must match the pristine DMG app except exactly the two NEXT icon resources when patched.'
{
    kv receipt_format 2
    kv dmg_sha256 "$CMUX_NEXT_DMG_SHA256"; kv version "$CMUX_NEXT_VERSION"; kv build "$CMUX_NEXT_BUILD"
    kv created_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    kv pristine_verified yes
    kv pristine_fingerprint_sha256 "$(sha256 "$TEMP_STAGE/pristine.fingerprint")"
    kv pristine_signature_sha256 "$(sha256 "$TEMP_STAGE/pristine-signature.env")"
    cat "$TEMP_STAGE/pristine-signature.env"
    kv icon_applied "$ICON_APPLIED"
    if [ "$ICON_APPLIED" = yes ]; then kv icon_method catalog-patch-next; else kv icon_method stock; fi
    kv changed_files "$(fingerprint_diff "$TEMP_STAGE/pristine.fingerprint" "$TEMP_STAGE/current.fingerprint" | tr '\n' '|')"
    record_signature "$TEMP_STAGE/$CMUX_APP_NAME" after_icon_
} > "$TEMP_STAGE/staged.ok.tmp"
if [ "$ICON_APPLIED" = yes ]; then
    log 'NEXT icon patch verified: only Assets.car and AppIcon-Nightly.icns changed. Post-icon codesign/spctl failures are expected and recorded.'
fi
rm -f "$TEMP_STAGE/current.fingerprint"
mv "$TEMP_STAGE/staged.ok.tmp" "$TEMP_STAGE/staged.ok"
if [ "$REUSE" = 0 ]; then
    if [ -d "$STAGE" ]; then mv "$STAGE" "$STATE/staged/$CMUX_NEXT_BUILD.previous-$RUNID"; fi
    mv "$TEMP_STAGE" "$STAGE"
fi
log "Staged receipt: $RECEIPT"
if [ "$STAGE_ONLY" = 1 ]; then log "STAGED: $CMUX_NEXT_VERSION at $STAGE"; exit 0; fi
PIDS=$(running_pids) || die 6 'Cannot inspect running processes; refusing to snapshot or swap.'
[ -z "$PIDS" ] || block_running "STAGED: cmux NEXT NIGHTLY $CMUX_NEXT_VERSION is verified and staged at $STAGE." "$PIDS" "$RERUN"
# Both renames must stay on the same volume (mv must not silently copy/delete).
[ -d "$APPS_DIR" ] || die 5 "Applications directory is missing: $APPS_DIR"
if [ "$(stat -f %d "$APPS_DIR")" != "$(stat -f %d "$STATE")" ]; then die 5 'APPS_DIR and STATE must be on the same volume for atomic renames.'; fi
snapshot_profile
HOOK_PENDING=1
upgrade_hook
PIDS=$(running_pids) || die 6 'Cannot inspect running processes; refusing to swap.'
[ -z "$PIDS" ] || block_running 'STAGED: an app started after the snapshot; re-run to take a fresh snapshot.' "$PIDS" "$RERUN"
BACKUP=$STATE/backups/$RUNID/$CMUX_APP_NAME
mkdir -p "$(dirname "$BACKUP")" "$STATE/records"
# Persist recovery coordinates before the first rename, including failure cases.
{
    kv runid "$RUNID"; kv from_version "$VERSION"; kv to_version "$CMUX_NEXT_VERSION"
    kv backup_app "$BACKUP"; kv snapshot_dir "$SNAPSHOT"; kv staged_receipt "$RECEIPT"
    kv hook_path "$HOOK_PATH"; kv started_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    kv extra_rollback_sources "$(extra_backups | tr '\n' '|')"
} > "$STATE/records/$RUNID.env"
# Defer handled termination through the two renames and durable state write.
# EXIT cleanup still compensates an actual command failure.
INTERRUPTED=0
trap 'INTERRUPTED=130' INT
trap 'INTERRUPTED=143' TERM HUP
HAD_APP=0
if exists "$APP"; then
    SWAP_PENDING=1
    if ! mv "$APP" "$BACKUP"; then permission_message; die 5 'Could not back up app; old app remains intact.'; fi
    HAD_APP=1
fi
SWAPPED=0
if [ "${CMUX_UPD_TEST_FAIL_AFTER_BACKUP:-0}" != 1 ]; then
    if mv "$STAGE/$CMUX_APP_NAME" "$APP"; then SWAPPED=1; fi
fi
if [ "$SWAPPED" != 1 ]; then
    if [ "$HAD_APP" = 1 ]; then mv "$BACKUP" "$APP" || die 5 "Restore failed; old app is intact at $BACKUP"; fi
    permission_message
    die 5 'Swap failed; old app restored. Snapshot and staged app retained.'
fi
SWAP_PENDING=0
HOOK_PENDING=0
register_app "$APP"
kv completed_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" >> "$STATE/records/$RUNID.env"
cp -p "$STATE/records/$RUNID.env" "$STATE/state.env.tmp"
mv "$STATE/state.env.tmp" "$STATE/state.env"
log "Installed cmux NEXT NIGHTLY $CMUX_NEXT_VERSION. Backup: $BACKUP. Snapshot: $SNAPSHOT"
log "Rollback: $(printf '%q ' /bin/bash "$UPD_PACKAGE_DIR/rollback-next.sh" --run-id "$RUNID")"
log "Additional rollback sources (untouched): $(extra_backups)"

if [ "$INTERRUPTED" != 0 ]; then exit "$INTERRUPTED"; fi
