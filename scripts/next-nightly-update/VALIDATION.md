# Validation summary: classic cmux NIGHTLY → cmux NEXT NIGHTLY (2026-11-30)

The scripts in this directory were validated on a Mac mini (macOS 26.7.1) and in disposable APFS clones of a macOS 26.1
(25B78) tart VM. That VM matches the target laptop: same OS build, WebKit 21622.2.11.11.9, Gatekeeper on, and no
Command Line Tools. The raw evidence (screenshots, logs, fingerprints) stays on the Mini under
`~/cmux-next-extensions-update/`. This file summarises it. No user data, profiles or binaries are committed.

## Artifact (A1)
| Item | Value |
| --- | --- |
| Download | `https://cmux.com/api/download/next` → 307 → `https://files-next.cmux.com/nightly-next/cmux-nightly-next-macos-arm64-4633054079301.dmg` |
| Version | 1.0.0-nightly.4633054079301 (CFBundleVersion 4633054079301), CMUXCommit e0381fe (upstream e0381fe39808bbfb49f2a4ffcb2eaf97195b54dc) |
| Size / sha256 | 261590576 / f4d5dd1803df486bb52f414867bdc9b4c14115ade37be23ee97c466d510b2e49 (MD5 = CDN ETag 5e687f64…) |
| Sparkle EdDSA | the appcast `edSignature` verifies against the app's SUPublicEDKey IOPItMLj…; a negative control with one flipped bit fails |
| Signing | DMG and app: Developer ID Application: Manaflow, Inc. (7WLXT3NR37), hardened runtime. `codesign --verify --deep --strict` OK. `spctl` accepted, source=Notarized Developer ID. Ticket stapled to the DMG. |
| Bundle | `cmux NIGHTLY.app`, `com.cmuxterm.app.nightly` (same id as classic NIGHTLY), arm64, LSMinimumSystemVersion 14.0 |
| Feed | SUFeedURL `…/nightly-next/appcast-arm64.xml`. Classic's feed (`files.cmux.com/nightly/…`) uses a different EdDSA key, so classic's updater can never move itself to NEXT. NEXT's updater delegate always uses the feed baked into its Info.plist, so a stale `SUFeedURL` in the shared preferences cannot redirect it. |

Newer NEXT nightlies appear several times a day. The package pins the tested build, and after install NEXT updates
itself: on the nightly-next track the default is to install when idle. Real self-updates over this build (to 4634095991101,
4634992967901 and 4635901076201) installed and relaunched on 26.1 in the VM, including over an icon-patched bundle.

## Acceptance results (macOS 26.1 VM)
- **A1 launch on 26.1:** PASS. No crash reports across about 10 launches.
- **A2 Chrome Web Store extension:** PASS.
  - uBlock Origin Lite (`ddkjiahejlhfcafbddmgiahcphecmpfh`, 2026.1124.1811, MV3) was installed with the store's own "Add to cmux" button. Chromium records it as `from_webstore: true`, Source "Chrome Web Store".
  - Install path: `~/Library/Application Support/com.cmuxterm.app.nightly/Chromium/Profile-8E5C0D1F-…/Extensions/<id>/<ver>_0`.
  - It works on its own: an ad probe went from 1/7 to 7/7 blocked, and with the built-in uBO off, adblock-tester went from 41 to 100.
  - It persisted across 4 relaunches and an app update.
  - Note: NEXT also bundles uBlock Origin (built in, not from the store).
- **A3 sign-in regression:** PASS.
  - Six YouTube "Sign in" clicks reached accounts.google.com. The runs included closing and reopening tabs, switching workspaces during navigation, and a webauthn.io passkey create/get smoke test.
  - Results: 0 crashes, and 0 `isDeviceConfiguredForPasskeys` / `NSInvalidArgumentException` / NSXPC log hits from any cmux process.
  - cmux's own binaries contain no `isDeviceConfiguredForPasskeys`. Only Chromium's framework does (its iCloud-Keychain passkey code), and it was not triggered.
- **A4 terminal and workspaces:** PASS.
  - A heartbeat kept running through navigation and app quits (max gap 2 s).
  - Workspaces and tabs persist across ⌘Q and relaunch. Terminals keep running in NEXT's daemon.
  - Migration from a synthetic classic profile, after the user answers **Import**: workspaces, terminal tabs with scrollback, the browser tab URL, working directories and `browser.*` preferences come over.
  - Not migrated: a custom `terminal.copyOnSelect` setting stays only in the shared defaults.
  - NEXT moves NEXT-named items (e.g. `~/.config/cmux/themes/`) to `~/.config/cmux-next/`.
  - The "Import from classic cmux?" prompt came back on the second launch; this is NEXT's behaviour.
- **A5 icon:** PASS, with one optional user step.
  - A Finder custom icon (signature-preserving) shows only in Finder; the Dock ignores it.
  - The working method is a narrow two-file patch, applied only after NEXT's first launch:
    - rename `AppIcon-Nightly`→`AppIcon-Xightly` in `Assets.car` (same length);
    - replace `AppIcon-Nightly.icns`.
  - With the patch, Spike shows in Finder and in NEXT's own UI.
  - The Dock keeps a per-user icon cache. A one-time `reapply-icon.sh --refresh-dock` (user-initiated, restarts the Dock) shows Spike in light and dark mode, and it then persists across updates.
- **A6 deploy and rollback:** PASS. The final package was run end to end on the macOS 26.1 guest without Command Line Tools and without emulation (next section).

## Final package run (package built 2026-11-30T11:44:16Z, macOS 26.1, no CLT)
The guest was laptop-like:
- the user's patched classic NIGHTLY 0.65.2-nightly.4407414398301, kept in the Dock
- the user's original `~/.bashrc` icon hook
- a synthetic classic profile made by really using the old app
- a manual backup copy
- Gatekeeper set to "App Store & Known Developers"

| Step | Result |
| --- | --- |
| `shasum -c`, `--dry-run`, `--status` | 0; fingerprint, preferences and state unchanged |
| Installer run inside the running old app's terminal | 75 "STAGED … Nothing was changed". Listed only the real cmux pids with their executables; Notification Center and usernoted were mapping the bundle's `InfoPlist.strings` and were correctly ignored. The printed re-run command has an absolute `--dmg`. |
| After ⌘Q, the printed command in Terminal.app from `~` | 0. No CLT dialog, no App Management prompt. |
| Post-install | Pristine NEXT, strict codesign OK, spctl accepted. The backup is a rename (same file id). The hook was upgraded and its debounce stamp cleared. `.bashrc` and the profile were unchanged. |
| First launch | No Gatekeeper dialog. The hook in a new NEXT terminal applied Spike immediately. Finder showed Spike; after `--refresh-dock`, so did the Dock, in light and dark. |
| Real self-update to 1.0.0-nightly.4635901076201 | The hook re-applied Spike to the updated bundle without a manual relaunch, using the inode-based launch check. |
| Installer re-run | 0 "already on cmux NEXT NIGHTLY …"; nothing written |
| Rollback while NEXT's sessions run | 75, naming cmux-holder and the `Contents/Resources/bin/cmux` daemons |
| Rollback after "Quit and End Sessions" | 0, "0 failures". The NEXT share-extension container was left alone. |
| Verify | Same app file id. The fingerprint of all 11 roots and `defaults export` are byte-identical to pre-install. The original hook is back. The old app relaunched with no Gatekeeper dialog, showing its workspaces, browser tab and Spike. |
| Rollback re-run after using the old app | 0 "already rolled back at …"; the newer session was kept |

Earlier VM runs found 6 package bugs, and an independent review (two passes) found more. All are fixed, each with a
regression test committed in a failing state before its fix. They were:
- `lipo` needing CLT
- deleting a user-supplied DMG
- a relative re-run path
- a ctime-based post-update launch check
- rollback EPERM on `Library/Containers`
- rollback re-runs reverting newer data
- Notification Center and Dock-helper false positives
- launchd helpers with relative argv[0]
- snapshot/fingerprint drift
- hook mis-selection
- symlinked roots
- the `cfprefsd` preferences path
- interrupted-swap recovery
- large-file fingerprints

## Known limitations and findings
- **Not evidenced live:** the Dock tile-plugin helper case (the Dock loading the classic app's Dock-tile plugin). It is covered by the own-executable rule and a regression test only.
- **NEXT itself (not this package):** about 11 s after first launch, NEXT's `acpmux` daemon runs `lipo`. On a Mac without the Command Line Tools this shows Apple's "requires the command line developer tools" dialog. Cancel is harmless.
- **The "Import from classic cmux?" prompt** can reappear on the second launch after an import, even though NEXT's own ledger marks the import as complete.
- **Rollback leaves NEXT-only data and agents:** NEXT-only data roots (`~/.config/cmux-next`, `~/Library/Application Support/cmux-next`, …) stay in place. Any NEXT server or background agents the user explicitly enabled stay registered.

## Signature and updater consequences (honest)
- **After the icon patch:**
  - `codesign --verify` reports "a sealed resource is missing or invalid" (Assets.car, AppIcon-Nightly.icns), and `spctl` rejects.
  - The already-approved app keeps launching (Gatekeeper approval is keyed by the bundle's file id).
  - TCC, Keychain and NEXT's runtime peer checks were unaffected in testing.
- **First launch:** macOS 26.1 refuses the *first* launch of a never-launched bundle whose seal is broken: "damaged and can't be opened", even without quarantine. So the installer installs NEXT pristine, and the hook patches only while the main executable is running from the current bundle.
- **Sparkle:** updates install over a patched host. The new bundle is stock, and the hook re-patches it after relaunch.
- **NEXT's own kept-build rollback copy:** NEXT refuses to pre-warm the copy of a patched build ("its signature is not this app's"). Our rollback does not depend on it.
- **Copied backups:** a backup made by copying, not renaming, gets a new file id. If it is patched, Gatekeeper refuses it on first launch. The installer's own backup is a rename.

## Hermetic tests
`/bin/bash scripts/next-nightly-update/tests/run.sh` runs T1–T49 under `/bin/bash` 3.2 on the Mini. It uses:
- synthetic HOME/Applications sandboxes
- APFS clones of the official bundles
- a Range-capable local download server
- real dummy processes

It never touches the real `/Applications`, `~/Library` or defaults domains. Last full run: 49 PASS, 0 FAIL, 0 SKIP.
