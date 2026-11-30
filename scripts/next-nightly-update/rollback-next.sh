#!/bin/bash
set -eu
set -o pipefail
UPD_PACKAGE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$UPD_PACKAGE_DIR/lib/common.sh"
SELECTED_RUN=; FROM_BACKUP=; DRY_RUN=0; FORCE=0
RERUN=$(printf '%q ' /bin/bash "$UPD_PACKAGE_DIR/rollback-next.sh" "$@")
usage() {
    echo 'Usage: rollback-next.sh [--run-id ID] [--from-backup PATH] [--dry-run] [--force] [-h]'
    echo '--force restores the snapshot again even if this run already has rolled_back_at.'
}
while [ "$#" -gt 0 ]; do
    case "$1" in
        --run-id) [ "$#" -ge 2 ] || { usage; exit 2; }; SELECTED_RUN=$2; shift 2 ;;
        --from-backup) [ "$#" -ge 2 ] || { usage; exit 2; }; FROM_BACKUP=$2; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --force) FORCE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
 done
validate_paths
case "$SELECTED_RUN" in *[!a-zA-Z0-9_-]*) die 2 'Invalid run id.' ;; esac
load_record() {
    if [ -n "$SELECTED_RUN" ]; then RECORD=$STATE/records/$SELECTED_RUN.env
    else RECORD=$(latest_run_record) || die 6 'Could not select the newest install record.'; fi
    [ -f "$RECORD" ] || die 6 'No install record; specify an existing --run-id.'
    RECORD_RUNID=$(field "$RECORD" runid)
    case "$RECORD_RUNID" in ''|*[!a-zA-Z0-9_-]*) die 6 'Invalid recorded run id.' ;; esac
    # Prefer the per-run record, including a completion recorded before state.env.
    if [ -f "$STATE/records/$RECORD_RUNID.env" ]; then RECORD=$STATE/records/$RECORD_RUNID.env; fi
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
    if [ "$(prefs_mode)" = bundle ]; then bundle_prefs_match; return; fi
    if [ -f "$SNAPSHOT/prefs/target.path" ]; then
        same_fingerprint "$PREF_DOMAIN" "$SNAPSHOT/prefs/link.fingerprint" || return 1
    elif [ -L "$PREF_DOMAIN" ]; then
        # Restore the recorded regular file without following a new target.
        return 1
    fi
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
    local rel roots
    roots=$(all_roots) || return 1
    while IFS= read -r rel; do
        [ "$(snapshot_policy "$rel")" = snapshot ] || continue
        if ! awk -F '\t' -v p="$rel" '$3==p {found=1} END {exit !found}' "$SNAPSHOT/roots.tsv"; then
            if exists "$UPD_HOME/$rel"; then printf '%s\n' "$rel"; fi
        fi
    done <<< "$roots"
}
profile_matches() {
    local id state rel kind path extra
    while IFS=$'\t' read -r id state rel; do
        [ "$(root_policy "$rel")" = snapshot ] || continue
        snapshot_root_matches "$id" "$rel" || return 1
    done < "$SNAPSHOT/roots.tsv"
    extra=$(extra_current_roots) || return 1
    [ -z "$extra" ] || return 1
    prefs_match || return 1
    for kind in script icon_dir icon_target; do
        case "$kind" in
            script) path=$HOOK_PATH ;;
            icon_dir) path=$ICON_DIR ;;
            icon_target)
                [ -f "$SNAPSHOT/hook/icon_target.path" ] || continue
                path=$(cat "$SNAPSHOT/hook/icon_target.path") || return 1
                protected_container "$path" && return 1 ;;
        esac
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
    local id state rel target
    while IFS=$'\t' read -r id state rel; do
        case "$id" in ''|*[!0-9]*) die 6 'Invalid snapshot root id.' ;; esac
        case "$rel" in ''|/*|../*|*/../*|*/..) die 6 'Invalid snapshot root path.' ;; esac
        case "$state" in present|absent) ;; *) die 6 'Invalid snapshot root state.' ;; esac
        # Older records may include the now inventory-only NEXT nightly logs.
        [ "$(root_policy "$rel")" = snapshot ] || continue
        same_fingerprint "$SNAPSHOT/roots/$id" "$SNAPSHOT/fingerprints/$id" || die 6 "Damaged snapshot root: $rel"
        if [ -f "$SNAPSHOT/targets/$id.path" ]; then
            target=$(cat "$SNAPSHOT/targets/$id.path")
            valid_path "$target"
            protected_container "$target" && continue
            same_fingerprint "$SNAPSHOT/targets/$id" "$SNAPSHOT/target-fingerprints/$id" || die 6 "Damaged snapshot target: $rel"
        fi
    done < "$SNAPSHOT/roots.tsv"
    if [ "$(field "$SNAPSHOT/prefs/state.env" prefs_state)" = present ]; then
        same_fingerprint "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" "$SNAPSHOT/prefs/fingerprint" || die 6 'Damaged preferences snapshot.'
        if [ -f "$SNAPSHOT/prefs/target.path" ]; then
            valid_path "$(cat "$SNAPSHOT/prefs/target.path")"
            same_fingerprint "$SNAPSHOT/prefs/link" "$SNAPSHOT/prefs/link.fingerprint" || die 6 'Damaged preferences link snapshot.'
        fi
    fi
    for kind in bashrc script icon_dir icon_target; do
        if [ "$kind" = icon_target ]; then
            [ -f "$SNAPSHOT/hook/icon_target.path" ] || continue
            target=$(cat "$SNAPSHOT/hook/icon_target.path") || die 6 'Unreadable icon target record.'
            valid_path "$target"
            protected_container "$target" && die 6 'Recorded icon target is protected; refusing rollback.'
        fi
        same_fingerprint "$SNAPSHOT/hook/$kind" "$SNAPSHOT/hook/$kind.fingerprint" || die 6 "Damaged hook snapshot: $kind"
    done
}
already_rolled_back() {
    local completed
    completed=$(field "$RECORD" rolled_back_at)
    if [ -n "$completed" ] && [ "$FORCE" = 0 ]; then
        log "already rolled back at $completed"
        exit 0
    fi
}
write_rollback_completion() {
    local completed=$1 record
    for record in "$RECORD" "$STATE/state.env"; do
        [ -f "$record" ] || continue
        [ "$(field "$record" runid)" = "$RECORD_RUNID" ] || continue
        /usr/bin/awk '!/^rolled_back_at=/' "$record" > "$record.rollback-$$" || return 1
        if [ -n "$completed" ]; then kv rolled_back_at "$completed" >> "$record.rollback-$$" || return 1; fi
        mv -f "$record.rollback-$$" "$record" || return 1
    done
}
record_rollback_completion() {
    local completed
    completed=$(date -u '+%Y-%m-%dT%H:%M:%SZ') || return 1
    write_rollback_completion "$completed"
}
restore_path() {
    local path=$1 saved=$2 mark=$3 displaced=$4
    protected_entry "$path" && return 1
    if same_fingerprint "$path" "$mark"; then return 0; fi
    if exists "$path"; then
        mkdir -p "$(dirname "$displaced")" || return 1
        mv "$path" "$displaced" || return 1
    fi
    if exists "$saved"; then snapshot_copy "$saved" "$path" || return 1; fi
    same_fingerprint "$path" "$mark"
}
validate_restore_source() {
    RESTORE_FROM=$BACKUP; COPY_BACKUP=0
    # A prior partial restore may have consumed the backup by renaming it back.
    if app_matches || [ "$FROM_VERSION" = missing ]; then return 0; fi
    if [ ! -d "$BACKUP" ]; then
        if [ -z "$FROM_BACKUP" ]; then
            die 4 'Recorded backup is missing; supply --from-backup PATH (source will only be copied).'
        fi
        RESTORE_FROM=$FROM_BACKUP; COPY_BACKUP=1
    fi
    if [ "$(plist "$RESTORE_FROM" CFBundleIdentifier)" != "$CMUX_BUNDLE_ID" ] ||
        [ "$(plist "$RESTORE_FROM" CFBundleShortVersionString)" != "$FROM_VERSION" ]; then
        die 4 'Backup bundle id/version does not match the record.'
    fi
    if [ "$COPY_BACKUP" = 0 ] && [ "$(stat -f %d "$APPS_DIR")" != "$(stat -f %d "$(dirname "$RESTORE_FROM")")" ]; then
        die 4 'Backup and app must be on the same volume.'
    fi
}
restore_app() {
    local restore_ok had_current result
    log "Restoring app $FROM_VERSION."
    # Defer termination until both renames (or their compensation) finish.
    trap 'INTERRUPTED=130' INT
    trap 'INTERRUPTED=143' TERM HUP
    if ! app_matches; then
        had_current=0
        if exists "$APP"; then
            mv "$APP" "$DISPLACED/$CMUX_APP_NAME" || { permission_message; return 1; }
            unregister_app "$DISPLACED/$CMUX_APP_NAME"
            had_current=1
        fi
        restore_ok=1
        if [ "$FROM_VERSION" != missing ]; then
            if [ "$COPY_BACKUP" = 1 ]; then
                /usr/bin/ditto "$RESTORE_FROM" "$APP" || restore_ok=0
            else mv "$RESTORE_FROM" "$APP" || restore_ok=0; fi
        fi
        if [ "$restore_ok" = 0 ]; then
            if exists "$APP"; then
                mv "$APP" "$DISPLACED/incomplete-restore.app" || {
                    log "ERROR: incomplete app could not be moved; previous app remains at $DISPLACED/$CMUX_APP_NAME"
                    return 1
                }
            fi
            if [ "$had_current" = 1 ]; then
                mv "$DISPLACED/$CMUX_APP_NAME" "$APP" || log "ERROR: previous app remains at $DISPLACED/$CMUX_APP_NAME"
                register_app "$APP"
            fi
            permission_message; return 1
        fi
    fi
    if [ "$FROM_VERSION" != missing ]; then
        if [ "$(plist "$APP" CFBundleIdentifier)" != "$CMUX_BUNDLE_ID" ] ||
            [ "$(plist "$APP" CFBundleShortVersionString)" != "$FROM_VERSION" ]; then
            log 'ERROR: restored app has unexpected identity/version.'; return 1
        fi
        result=0
        /usr/bin/codesign --verify --deep "$APP" > "$DISPLACED/restored-codesign.txt" 2>&1 || result=$?
        kv codesign_status "$result" > "$DISPLACED/rollback.env" || return 1
        log "Restored app non-strict codesign status=$result (recorded; NEXT and legacy icon patches invalidate sealed resources)."
        if [ "$COPY_BACKUP" = 1 ] && [ "$result" != 0 ]; then
            log 'WARNING: this --from-backup copy has a broken resource seal and a new file identity. macOS 26.1 Gatekeeper may refuse this never-launched copy as "damaged and cannot be opened".'
            log 'Reinstall the old official nightly pristine, launch it once, then let the hook re-patch its icon.'
        fi
        register_app "$APP"
    fi
}
restore_prefs() {
    log 'Restoring preferences.'
    protected_entry "$PREF_DOMAIN" && return 1
    if prefs_match; then return 0; fi
    if [ "$(prefs_mode)" = bundle ]; then
        local result=0
        mkdir -p "$DISPLACED/prefs" || return 1
        export_bundle_prefs "$DISPLACED/prefs/$CMUX_BUNDLE_ID.plist" || result=$?
        case "$result" in
            0) /usr/bin/defaults delete "$CMUX_BUNDLE_ID" || return 1 ;;
            2) ;; # An absent current domain needs no deletion.
            *) return 1 ;;
        esac
        if [ "$(field "$SNAPSHOT/prefs/state.env" prefs_state)" = present ]; then
            /usr/bin/defaults import "$CMUX_BUNDLE_ID" "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" || return 1
        fi
        prefs_match
        return
    fi
    if [ -f "$SNAPSHOT/prefs/target.path" ]; then
        local target
        target=$(cat "$SNAPSHOT/prefs/target.path") || return 1
        protected_container "$target" && return 1
        restore_path "$target" "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" "$SNAPSHOT/prefs/fingerprint" "$DISPLACED/prefs/target" || return 1
        restore_path "$PREF_DOMAIN" "$SNAPSHOT/prefs/link" "$SNAPSHOT/prefs/link.fingerprint" "$DISPLACED/prefs/link" || return 1
        prefs_match
        return
    fi
    mkdir -p "$DISPLACED/prefs" "$(dirname "$PREF_DOMAIN")" || return 1
    if exists "$PREF_DOMAIN"; then
        # Preserve a newly introduced link itself, never copy its target's
        # contents (which may now live inside a protected container).
        /bin/cp -PRp "$PREF_DOMAIN" "$DISPLACED/prefs/$CMUX_BUNDLE_ID.plist" || return 1
        /bin/rm -f "$PREF_DOMAIN" || return 1
    fi
    if [ "$(field "$SNAPSHOT/prefs/state.env" prefs_state)" = present ]; then
        /bin/cp -p "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" "$PREF_DOMAIN" || return 1
    fi
    prefs_match
}
rollback_failure() {
    FAILURES=$((FAILURES + 1))
    log "ERROR: failed to restore $1; rerun rollback after correcting the error."
}
load_record
already_rolled_back
[ -z "$FROM_BACKUP" ] || valid_path "$FROM_BACKUP"
validate_restore_source
PIDS=$(running_pids) || die 6 'Cannot inspect running processes; refusing rollback.'
[ -z "$PIDS" ] || block_running 'ROLLBACK BLOCKED.' "$PIDS" "$RERUN"
if [ "$DRY_RUN" = 1 ]; then
    log "PLAN: restore app version $FROM_VERSION from ${FROM_BACKUP:-$BACKUP}; restore $SNAPSHOT; preserve current data in $STATE/rollback-displaced. No writes."
    report_next_roots_left_in_place
    exit 0
fi
acquire_lock
load_record
already_rolled_back
validate_restore_source
validate_snapshot
EXTRA_ROOTS=$(extra_current_roots) || die 6 'Profile discovery failed; refusing rollback before any restore.'
start_log rollback
PIDS=$(running_pids) || die 6 'Cannot inspect running processes; refusing rollback.'
[ -z "$PIDS" ] || block_running 'ROLLBACK BLOCKED.' "$PIDS" "$RERUN"
# A forced restore is a new incomplete attempt until every step succeeds.
# Clear both records before mutation so an ordinary rerun can finish failures.
if [ "$FORCE" = 1 ]; then
    write_rollback_completion '' || die 5 'Could not clear the previous rollback completion; no restore attempted.'
fi
DISPLACED=$STATE/rollback-displaced/$RUNID
mkdir -p "$DISPLACED" || die 5 'Could not create rollback displacement directory.'
FAILURES=0
INTERRUPTED=0
restore_app || rollback_failure "app $APP"
trap 'exit 130' INT
trap 'exit 143' TERM HUP
[ "$INTERRUPTED" = 0 ] || exit "$INTERRUPTED"
if [ "${CMUX_UPD_TEST_FAIL_AFTER_APP_RESTORE:-0}" = 1 ]; then
    die 5 'Test-only interruption after app restore; rerun rollback to finish.'
fi
restore_prefs || rollback_failure "preferences $PREF_DOMAIN"
log 'Restoring original hook.'
if [ -f "$SNAPSHOT/hook/icon_target.path" ]; then
    TARGET=$(cat "$SNAPSHOT/hook/icon_target.path")
    if protected_container "$TARGET"; then rollback_failure "protected icon target $TARGET"
    else
        restore_path "$TARGET" "$SNAPSHOT/hook/icon_target" "$SNAPSHOT/hook/icon_target.fingerprint" "$DISPLACED/hook/icon_target" ||
            rollback_failure "icon target $TARGET"
    fi
fi
restore_path "$ICON_DIR" "$SNAPSHOT/hook/icon_dir" "$SNAPSHOT/hook/icon_dir.fingerprint" "$DISPLACED/hook/icon_dir" || rollback_failure "hook $ICON_DIR"
# A script inside ICON_DIR has already been attempted with that directory.
case "$HOOK_PATH" in "$ICON_DIR/"*) ;; *)
    restore_path "$HOOK_PATH" "$SNAPSHOT/hook/script" "$SNAPSHOT/hook/script.fingerprint" "$DISPLACED/hook/script" || rollback_failure "hook $HOOK_PATH" ;;
esac
if ! same_fingerprint "$UPD_HOME/.bashrc" "$SNAPSHOT/hook/bashrc.fingerprint"; then
    log 'The current .bashrc differs from the snapshot; leaving your changes in place.'
fi
while IFS=$'\t' read -r ID _ROOT_STATE REL; do
    [ "$(root_policy "$REL")" = snapshot ] || continue
    log "Restoring profile root: $REL"
    if [ -f "$SNAPSHOT/targets/$ID.path" ]; then
        TARGET=$(cat "$SNAPSHOT/targets/$ID.path")
        if protected_container "$TARGET"; then rollback_failure "protected target $TARGET for $REL"
        else restore_path "$TARGET" "$SNAPSHOT/targets/$ID" "$SNAPSHOT/target-fingerprints/$ID" "$DISPLACED/targets/$ID" || rollback_failure "target $TARGET for $REL"; fi
    fi
    restore_path "$UPD_HOME/$REL" "$SNAPSHOT/roots/$ID" "$SNAPSHOT/fingerprints/$ID" "$DISPLACED/profile/$REL" || rollback_failure "profile root $REL"
done < "$SNAPSHOT/roots.tsv"
while IFS= read -r REL; do
    [ -n "$REL" ] || continue
    log "Displacing profile root created after snapshot: $REL"
    if ! protected_entry "$UPD_HOME/$REL" && mkdir -p "$(dirname "$DISPLACED/profile/$REL")" && mv "$UPD_HOME/$REL" "$DISPLACED/profile/$REL"; then :
    else rollback_failure "new profile root $REL"; fi
done <<< "$EXTRA_ROOTS"
if profile_matches; then log 'Restored profile matches snapshot.'
else rollback_failure 'profile verification'; fi
log "Rollback summary: $FAILURES failures. Displaced app/data preserved at $DISPLACED."
report_next_roots_left_in_place
[ "$FAILURES" = 0 ] || exit 5
record_rollback_completion || die 5 'Restore completed, but recording rolled_back_at failed; rerun rollback.'
log "Restored app $FROM_VERSION, profile, preferences and original hook from $SNAPSHOT."
