#!/bin/bash
set -eu
set -o pipefail
UPD_PACKAGE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$UPD_PACKAGE_DIR/lib/common.sh"
SELECTED_RUN=; FROM_BACKUP=; DRY_RUN=0
RERUN=$(printf '%q ' /bin/bash "$UPD_PACKAGE_DIR/rollback-next.sh" "$@")
usage() { echo 'Usage: rollback-next.sh [--run-id ID] [--from-backup PATH] [--dry-run] [-h]'; }
while [ "$#" -gt 0 ]; do
    case "$1" in
        --run-id) [ "$#" -ge 2 ] || { usage; exit 2; }; SELECTED_RUN=$2; shift 2 ;;
        --from-backup) [ "$#" -ge 2 ] || { usage; exit 2; }; FROM_BACKUP=$2; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
 done
validate_paths
case "$SELECTED_RUN" in *[!a-zA-Z0-9_-]*) die 2 'Invalid run id.' ;; esac
load_record() {
    RECORD=$STATE/state.env
    if [ -n "$SELECTED_RUN" ]; then RECORD=$STATE/records/$SELECTED_RUN.env; fi
    [ -f "$RECORD" ] || die 6 'No install record; specify an existing --run-id.'
    FROM_VERSION=$(field "$RECORD" from_version)
    BACKUP=$(field "$RECORD" backup_app)
    SNAPSHOT=$(field "$RECORD" snapshot_dir)
    HOOK_PATH=$(field "$RECORD" hook_path)
    [ -n "$FROM_VERSION" ] || die 6 'Incomplete install record.'
    for path in "$BACKUP" "$SNAPSHOT" "$HOOK_PATH"; do valid_path "$path"; done
    case "$SNAPSHOT/" in "$STATE/snapshots/"*) ;; *) die 6 'Snapshot is outside this state directory.' ;; esac
    [ -f "$SNAPSHOT/snapshot.ok" ] || die 6 'Snapshot is incomplete.'
}
prefs_match() {
    if [ "$(field "$SNAPSHOT/prefs/state.env" prefs_state)" = absent ]; then
        if exists "$PREF_DOMAIN"; then return 1; fi
        return 0
    else
        local current saved
        exists "$PREF_DOMAIN" || return 1
        # Normalize the actual files, independent of preferences-service caches.
        current=$(plist_xml "$PREF_DOMAIN") || return 1
        saved=$(plist_xml "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist") || return 1
        [ "$current" = "$saved" ]
    fi
}
extra_current_roots() {
    local rel
    while IFS= read -r rel; do
        [ "$(root_policy "$rel")" = snapshot ] || continue
        if ! awk -F '\t' -v p="$rel" '$3==p {found=1} END {exit !found}' "$SNAPSHOT/roots.tsv"; then
            if exists "$UPD_HOME/$rel"; then printf '%s\n' "$rel"; fi
        fi
    done < <(all_roots)
}
profile_matches() {
    local id state rel kind path
    while IFS=$'\t' read -r id state rel; do
        [ "$(root_policy "$rel")" = snapshot ] || continue
        same_fingerprint "$UPD_HOME/$rel" "$SNAPSHOT/fingerprints/$id" || return 1
    done < "$SNAPSHOT/roots.tsv"
    [ -z "$(extra_current_roots)" ] || return 1
    prefs_match || return 1
    for kind in bashrc script icon_dir; do
        case "$kind" in bashrc) path=$UPD_HOME/.bashrc ;; script) path=$HOOK_PATH ;; icon_dir) path=$ICON_DIR ;; esac
        same_fingerprint "$path" "$SNAPSHOT/hook/$kind.fingerprint" || return 1
    done
}
app_matches() {
    if [ "$FROM_VERSION" = missing ]; then
        if exists "$APP"; then return 1; fi
        return 0
    fi
    [ "$(plist "$APP" CFBundleIdentifier)" = "$CMUX_BUNDLE_ID" ] && [ "$(plist "$APP" CFBundleShortVersionString)" = "$FROM_VERSION" ] || return 1
    if [ -f "$SNAPSHOT/app.fingerprint" ]; then same_fingerprint "$APP" "$SNAPSHOT/app.fingerprint"; fi
}
validate_snapshot() {
    local id state rel
    while IFS=$'\t' read -r id state rel; do
        case "$id" in ''|*[!0-9]*) die 6 'Invalid snapshot root id.' ;; esac
        case "$rel" in ''|/*|../*|*/../*|*/..) die 6 'Invalid snapshot root path.' ;; esac
        case "$state" in present|absent) ;; *) die 6 'Invalid snapshot root state.' ;; esac
        # Older records may include the now inventory-only NEXT nightly logs.
        [ "$(root_policy "$rel")" = snapshot ] || continue
        same_fingerprint "$SNAPSHOT/roots/$id" "$SNAPSHOT/fingerprints/$id" || die 6 "Damaged snapshot root: $rel"
    done < "$SNAPSHOT/roots.tsv"
    if [ "$(field "$SNAPSHOT/prefs/state.env" prefs_state)" = present ]; then
        same_fingerprint "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" "$SNAPSHOT/prefs/fingerprint" || die 6 'Damaged preferences snapshot.'
    fi
    for kind in bashrc script icon_dir; do
        same_fingerprint "$SNAPSHOT/hook/$kind" "$SNAPSHOT/hook/$kind.fingerprint" || die 6 "Damaged hook snapshot: $kind"
    done
}
load_record
PIDS=$(running_pids) || die 6 'Cannot inspect running processes; refusing rollback.'
[ -z "$PIDS" ] || block_running 'ROLLBACK BLOCKED.' "$PIDS" "$RERUN"
if [ "$DRY_RUN" = 1 ]; then
    log "PLAN: restore app version $FROM_VERSION from ${FROM_BACKUP:-$BACKUP}; restore $SNAPSHOT; preserve current data in $STATE/rollback-displaced. No writes."
    report_next_roots_left_in_place
    exit 0
fi
acquire_lock
load_record
validate_snapshot
if app_matches && profile_matches; then log 'already rolled back'; report_next_roots_left_in_place; exit 0; fi
start_log rollback
RESTORE_FROM=$BACKUP; COPY_BACKUP=0
# If the app was restored in a previous partial rollback, finish the data restore.
NEED_APP=1
if app_matches; then NEED_APP=0; fi
if [ "$NEED_APP" = 1 ] && [ "$FROM_VERSION" != missing ]; then
    if [ ! -d "$BACKUP" ]; then
        [ -n "$FROM_BACKUP" ] || die 6 'Recorded backup is missing; supply --from-backup PATH (source will only be copied).'
        RESTORE_FROM=$FROM_BACKUP; COPY_BACKUP=1
    fi
    valid_path "$RESTORE_FROM"
    [ "$(plist "$RESTORE_FROM" CFBundleIdentifier)" = "$CMUX_BUNDLE_ID" ] && [ "$(plist "$RESTORE_FROM" CFBundleShortVersionString)" = "$FROM_VERSION" ] || die 4 'Backup bundle id/version does not match the record.'
    if [ "$COPY_BACKUP" = 0 ] && [ "$(stat -f %d "$APPS_DIR")" != "$(stat -f %d "$(dirname "$RESTORE_FROM")")" ]; then die 5 'Backup and app must be on the same volume.'; fi
fi
PIDS=$(running_pids) || die 6 'Cannot inspect running processes; refusing rollback.'
[ -z "$PIDS" ] || block_running 'ROLLBACK BLOCKED.' "$PIDS" "$RERUN"
DISPLACED=$STATE/rollback-displaced/$RUNID
mkdir -p "$DISPLACED"
if [ "$NEED_APP" = 1 ]; then
    HAD_CURRENT=0
    if exists "$APP"; then
        mv "$APP" "$DISPLACED/$CMUX_APP_NAME" || { permission_message; die 5 'Could not displace current app.'; }
        HAD_CURRENT=1
    fi
    RESTORED=1
    if [ "$FROM_VERSION" != missing ]; then
        if [ "$COPY_BACKUP" = 1 ]; then
            /usr/bin/ditto "$RESTORE_FROM" "$APP" || RESTORED=0
        else mv "$RESTORE_FROM" "$APP" || RESTORED=0; fi
    fi
    if [ "$RESTORED" = 0 ]; then
        if exists "$APP"; then mv "$APP" "$DISPLACED/incomplete-restore.app"; fi
        if [ "$HAD_CURRENT" = 1 ]; then mv "$DISPLACED/$CMUX_APP_NAME" "$APP"; fi
        permission_message; die 5 'App restore failed; previous app restored.'
    fi
fi
if [ "$FROM_VERSION" != missing ]; then
    [ "$(plist "$APP" CFBundleIdentifier)" = "$CMUX_BUNDLE_ID" ] && [ "$(plist "$APP" CFBundleShortVersionString)" = "$FROM_VERSION" ] || die 4 'Restored app has unexpected identity/version.'
    RESULT=0
    /usr/bin/codesign --verify --deep "$APP" > "$DISPLACED/restored-codesign.txt" 2>&1 || RESULT=$?
    kv codesign_status "$RESULT" > "$DISPLACED/rollback.env"
    log "Restored app non-strict codesign status=$RESULT (recorded; NEXT and legacy icon patches invalidate sealed resources)."
fi
restore_path() {
    local path=$1 saved=$2 mark=$3 displaced=$4
    if same_fingerprint "$path" "$mark"; then return 0; fi
    if exists "$path"; then mkdir -p "$(dirname "$displaced")"; mv "$path" "$displaced"; fi
    if exists "$saved"; then clone_copy "$saved" "$path"; fi
}
while IFS=$'\t' read -r ID _ROOT_STATE REL; do
    [ "$(root_policy "$REL")" = snapshot ] || continue
    restore_path "$UPD_HOME/$REL" "$SNAPSHOT/roots/$ID" "$SNAPSHOT/fingerprints/$ID" "$DISPLACED/profile/$REL"
done < "$SNAPSHOT/roots.tsv"
while IFS= read -r REL; do
    mkdir -p "$(dirname "$DISPLACED/profile/$REL")"
    mv "$UPD_HOME/$REL" "$DISPLACED/profile/$REL"
done < <(extra_current_roots)
if ! prefs_match; then
    mkdir -p "$DISPLACED/prefs" "$(dirname "$PREF_DOMAIN")"
    if exists "$PREF_DOMAIN"; then
        /bin/cp -p "$PREF_DOMAIN" "$DISPLACED/prefs/$CMUX_BUNDLE_ID.plist"
        /bin/rm -f "$PREF_DOMAIN"
    fi
    if [ "$(field "$SNAPSHOT/prefs/state.env" prefs_state)" = present ]; then
        /bin/cp -p "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" "$PREF_DOMAIN"
    fi
fi
restore_path "$ICON_DIR" "$SNAPSHOT/hook/icon_dir" "$SNAPSHOT/hook/icon_dir.fingerprint" "$DISPLACED/hook/icon_dir"
# A script inside ICON_DIR has already been restored with that directory.
case "$HOOK_PATH" in "$ICON_DIR/"*) ;; *)
    restore_path "$HOOK_PATH" "$SNAPSHOT/hook/script" "$SNAPSHOT/hook/script.fingerprint" "$DISPLACED/hook/script" ;;
esac
restore_path "$UPD_HOME/.bashrc" "$SNAPSHOT/hook/bashrc" "$SNAPSHOT/hook/bashrc.fingerprint" "$DISPLACED/hook/bashrc"
profile_matches || die 6 "Restored profile verification failed; all displaced data remains at $DISPLACED"
if [ "$FROM_VERSION" != missing ]; then register_app "$APP"; fi
log "Restored app $FROM_VERSION, profile, preferences and original hook from $SNAPSHOT."
log "Displaced app/data preserved at $DISPLACED."
report_next_roots_left_in_place
