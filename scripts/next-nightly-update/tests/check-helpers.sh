#!/bin/bash
# Focused checks requiring no DMG mount, process listing or preferences service.
set -eu
set -o pipefail
TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
UPD_PACKAGE_DIR=$(cd "$TEST_DIR/.." && pwd)
WORK=$(mktemp -d "$TEST_DIR/.helpers.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
export CMUX_UPD_HOME=$WORK/home CMUX_UPD_APPS_DIR=$WORK/Applications
export CMUX_UPD_STATE_DIR=$WORK/state CMUX_UPD_ICON_DIR=$WORK/icon
export CMUX_UPD_NO_LSREGISTER=1
# shellcheck source=../lib/common.sh
. "$UPD_PACKAGE_DIR/lib/common.sh"

# Trace parsing must complete promptly even with full bundle fingerprints.
python3 -I "$TEST_DIR/check-protected-trace.py" --self-test

# Plist files can encode the same dictionary as binary or XML.
/usr/libexec/PlistBuddy -c 'Add :theme string spike' "$WORK/prefs.xml" >/dev/null
/usr/libexec/PlistBuddy -c 'Add :fontSize integer 15' "$WORK/prefs.xml"
/usr/libexec/PlistBuddy -c 'Add :enabled bool true' "$WORK/prefs.xml"
cp "$WORK/prefs.xml" "$WORK/prefs.binary"
/usr/bin/plutil -convert binary1 "$WORK/prefs.binary"
[ "$(plist_xml "$WORK/prefs.xml")" = "$(plist_xml "$WORK/prefs.binary")" ]
/usr/libexec/PlistBuddy -c 'Set :fontSize 16' "$WORK/prefs.binary"
[ "$(plist_xml "$WORK/prefs.xml")" != "$(plist_xml "$WORK/prefs.binary")" ]
echo 'PASS binary/XML preference comparison distinguishes actual value changes'

mkdir -p "$WORK/source" "$WORK/target"
printf original > "$WORK/target/file"
ln -s "$WORK/target/file" "$WORK/source/link"
ln -s "$WORK/missing" "$WORK/source/dangling"
ln -s "$WORK/target" "$WORK/root-link"
fingerprint "$WORK/source" > "$WORK/source.fp"
fingerprint "$WORK/root-link" > "$WORK/link.fp"
clone_copy "$WORK/source" "$WORK/saved"
clone_copy "$WORK/root-link" "$WORK/saved-link"
printf changed > "$WORK/target/file"
same_fingerprint "$WORK/saved" "$WORK/source.fp"
same_fingerprint "$WORK/saved-link" "$WORK/link.fp"
rm "$WORK/saved/link"
ln -s "$WORK/different-target" "$WORK/saved/link"
if same_fingerprint "$WORK/saved" "$WORK/source.fp"; then echo 'FAIL changed link target accepted'; exit 1; fi
echo 'PASS nested, dangling and root symlinks compare target strings'

mkdir -p "$WORK/pristine.app/Contents/Resources" "$WORK/pristine.app/Contents/MacOS"
printf 'AppIcon-Nightly AppIconDark AppIconLight\n' > "$WORK/pristine.app/Contents/Resources/Assets.car"
printf stock > "$WORK/pristine.app/Contents/Resources/AppIcon-Nightly.icns"
# The old profile fingerprint deliberately omits hashes for files this large.
dd if=/dev/zero of="$WORK/pristine.app/Contents/MacOS/large" bs=1048576 count=1 seek=50 2>/dev/null
fingerprint "$WORK/pristine.app" full > "$WORK/pristine.fp"
clone_copy "$WORK/pristine.app" "$WORK/patched.app"
verify_stage_contents "$WORK/patched.app" "$WORK/pristine.fp" "$WORK/current.fp"
printf 'AppIcon-Xightly AppIconDark AppIconLight\n' > "$WORK/patched.app/Contents/Resources/Assets.car"
printf test-icon > "$WORK/patched.app/Contents/Resources/AppIcon-Nightly.icns"
# Only this fixture uses an arbitrary icon; the shipped tool pins its real hash.
CMUX_SPIKE_ICNS_SHA256=$(sha256 "$WORK/patched.app/Contents/Resources/AppIcon-Nightly.icns")
if verify_stage_contents "$WORK/patched.app" "$WORK/pristine.fp" "$WORK/current.fp"; then
    echo 'FAIL icon-patched stage accepted before first launch'; exit 1
fi
cp -p "$WORK/pristine.app/Contents/Resources/Assets.car" "$WORK/patched.app/Contents/Resources/Assets.car"
cp -p "$WORK/pristine.app/Contents/Resources/AppIcon-Nightly.icns" "$WORK/patched.app/Contents/Resources/AppIcon-Nightly.icns"
printf X | dd of="$WORK/patched.app/Contents/MacOS/large" bs=1 conv=notrunc 2>/dev/null
if verify_stage_contents "$WORK/patched.app" "$WORK/pristine.fp" "$WORK/current.fp"; then
    echo 'FAIL same-size large-file corruption accepted'; exit 1
fi
cp -p "$WORK/pristine.app/Contents/MacOS/large" "$WORK/patched.app/Contents/MacOS/large"
ln -s missing "$WORK/patched.app/extra-root-entry"
if verify_stage_contents "$WORK/patched.app" "$WORK/pristine.fp" "$WORK/current.fp"; then
    echo 'FAIL extra bundle-root entry accepted'; exit 1
fi
rm "$WORK/patched.app/extra-root-entry"
verify_stage_contents "$WORK/patched.app" "$WORK/pristine.fp" "$WORK/current.fp"
echo 'PASS pristine stage only; icon patches, extra entries and large-file corruption rejected'

mkdir -p "$APP/Contents/Frameworks/CmuxNextApp.framework"
/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $CMUX_BUNDLE_ID" "$APP/Contents/Info.plist" >/dev/null
RESULT=0
(block_running BLOCKED $'123\t/bin/sleep\n456\t/Applications/cmux NIGHTLY.app/Contents/MacOS/cmux' '/bin/bash /package/rollback-next.sh --run-id example') > "$WORK/message" || RESULT=$?
[ "$RESULT" = 75 ]
grep -Fxq '  pid 123: /bin/sleep' "$WORK/message"
grep -Fxq '  pid 456: /Applications/cmux NIGHTLY.app/Contents/MacOS/cmux' "$WORK/message"
grep -Fxq "$RUNNING_QUIT_MESSAGE" "$WORK/message"
grep -Fxq '/bin/bash /package/rollback-next.sh --run-id example' "$WORK/message"
rmdir "$APP/Contents/Frameworks/CmuxNextApp.framework"
RESULT=0
(block_running BLOCKED $'123\t/bin/sleep\n456\t/Applications/cmux NIGHTLY.app/Contents/MacOS/cmux' '/bin/bash /package/install-next.sh --dmg /example.dmg') > "$WORK/message" || RESULT=$?
[ "$RESULT" = 75 ]
grep -Fxq '  pid 123: /bin/sleep' "$WORK/message"
grep -Fxq '  pid 456: /Applications/cmux NIGHTLY.app/Contents/MacOS/cmux' "$WORK/message"
grep -Fxq "$LEGACY_RUNNING_QUIT_MESSAGE" "$WORK/message"
grep -Fxq '/bin/bash /package/install-next.sh --dmg /example.dmg' "$WORK/message"
echo 'PASS NEXT/legacy exit-75 guidance and exact rerun command'

# Snapshot the real synthetic plist bytes and metadata without a preferences service.
mkdir -p "$(dirname "$PREF_DOMAIN")" "$ICON_DIR"
cp -p "$WORK/prefs.binary" "$PREF_DOMAIN"
chmod 640 "$PREF_DOMAIN"
touch -t 202001020304 "$PREF_DOMAIN"
snapshot_profile
cmp "$PREF_DOMAIN" "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist"
[ "$(stat -f '%m %Lp' "$PREF_DOMAIN")" = "$(stat -f '%m %Lp' "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist")" ]
python3 -I "$TEST_DIR/inspect.py" --equal-plists "$PREF_DOMAIN" "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist"
rm "$PREF_DOMAIN"
RUNID=absent-prefs
snapshot_profile
[ "$(field "$SNAPSHOT/prefs/state.env" prefs_state)" = absent ]
[ ! -e "$SNAPSHOT/prefs/$CMUX_BUNDLE_ID.plist" ]
echo 'PASS preference snapshots preserve file bytes/metadata and record absence'
