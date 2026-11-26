# YouTube "Sign in" crash on macOS 26.1: WebAuthn capability probe (#21372)

On macOS 26.1, clicking **Sign in** on youtube.com in a cmux browser pane
crashes the whole app. Official 0.64.25 crashes on every click, and so does the
latest stable release, 0.65.2.2. The fix is upstream
[PR #21448](https://github.com/manaflow-ai/cmux/pull/21448), merged to `main`
on 2026-10-18 as `bb354866dfba2442b26f1548580db0a50a21a52b`. No stable release
contains it yet. This fork's `main` (`d400996e`) and the official nightly
(`448d275`) both contain it, and neither crashes on the same OS build.

No change to this fork was needed. This note records the evidence.

## What happens

1. Google's sign-in page asks whether a platform passkey authenticator is available.
2. cmux's injected WebAuthn bridge forwards that as a `capabilities` script message.
3. In 0.64.25, `BrowserWebAuthnCoordinator` handles the message inside
   `Task { @MainActor in … }` and calls `deviceConfiguredForPasskeys()`.
4. That function calls the undocumented selector
   `+[ASAuthorizationWebBrowserPublicKeyCredentialManager isDeviceConfiguredForPasskeys]`
   through an IMP cast (`Sources/Panels/BrowserWebAuthnSupport.swift:1830` at
   `v0.64.25`).
5. On 26.1, AuthenticationServicesCore forwards it over an async-only XPC proxy, which raises:

   ```
   NSInvalidArgumentException: [NSXPCConnection sendInvocation]: Return type of methods sent over
   this proxy must be 'void' or 'NSProgress *' (isDeviceConfiguredForPasskeysWithTestOptions:)
     objc_exception_throw ← -[NSXPCConnection _sendInvocation:…] ← _CF_forwarding_prep_0
     ← -[ASCAgentProxy isDeviceConfiguredForPasskeysWithTestOptions:] (AuthenticationServicesCore)
     ← AuthenticationServices ×2 ← cmux+0x606f60 … ← completeTaskWithClosure (Swift concurrency)
   ```

6. The exception unwinds through the Swift concurrency job. `-[NSApplication run]`
   swallows it, and Swift's thread-local executor tracking is left pointing at a dead
   stack frame.
7. About 80–265 ms later, the next main-actor isolation check dereferences that garbage.
   This matches the
   [Swift maintainers' diagnosis](https://github.com/swiftlang/swift/issues/89197#issuecomment-4845997855)
   of this signature.

That check is usually WebKit's own: `RemoteLayerTreePropertyApplier::applyHierarchyUpdates+72`
calls `+[WKMaterialHostingSupport contentLayerForMaterialHostingLayer:]`. That is a
Swift `@MainActor` thunk from `WebKit/WKMaterialHostingSupport.swift`, and it calls
`swift_task_isCurrentExecutor` on every layer-tree commit that changes children.
So the crash report blames WebKit (`WebKit+0x773e0`), but WebKit only detects the
corruption.

Crash reports carry a thread named `HIE: M_<hash> <timestamp>`. The timestamp is
the moment of the swallowed throw.

Responsibility: Apple's private method throws on 26.1, and the throw did not
happen on 26.7.1. But the selector is undocumented, and cmux called it with no
exception boundary inside a concurrency job. The defect belongs in cmux, and
upstream's fix removes the call. The bridge now returns no synthetic
capabilities, so WebKit's own `PublicKeyCredential` methods answer the question.

## Reproduction

The exact OS and WebKit build ran in a macOS VM: tart 2.42.0, image
`cirruslabs/macos-tahoe-vanilla:26.1`. The guest reports **26.1 (25B78), WebKit
21622.2.11.11.9**, the same as the reporter's laptop. Each build was copied in
with its signature intact and run with a fresh isolated profile. The procedure
was: open a browser tab, go to `https://www.youtube.com`, make a real VNC click
on **Sign in**, then wait for `accounts.google.com`. No credentials were ever entered.

| Build (macOS 26.1 VM) | Sign-in clicks | Result |
|---|---|---|
| Official 0.64.25 (106), arm64 UUID `2A6FF3F6-…` (same binary as the reported crash) | 8 | **8 crashes.** Same exception before each. Faults: WebKit layer commit (7) and a notification observer during window resize (1) |
| Official 0.64.25 with `-NSApplicationCrashOnExceptions YES` | 3 | 3 terminations at the throw |
| Official 0.65.2.2 (113), latest stable | 3 | **3 crashes.** Same exception. PR #18452 makes 0.65.1+ terminate at the throw instead of later |
| Official nightly 0.65.2-nightly.4407414398301 (`448d275`) | 5, plus A2/A3 | **0 crashes**, 0 exceptions, sign-in reached each time |
| Dev build of this fork's `main` `d400996e` | 5, plus A2/A3 | **0 crashes**, 0 exceptions. The debug log shows `webauthn.dispatch kind=capabilities` → `reply=["ok": true, "capabilities": [:]]` (3 per sign-in navigation) |

The variants covered in each campaign were:
- the consent-page Sign in
- "Reject all", then the masthead Sign in
- a click 1 s after Enter
- a second tab
- a window resize 0.3 s after the click
- a workspace switch 0.3 s after the click
- closing the tab during navigation

Other results:
- **A2 (lifecycle):** close/reopen of the browser pane and workspace switches around sign-in navigation never crashed the fixed builds.
- **A3 (terminal):** a terminal heartbeat (`date +%s >> tick.log` every second) ran with no gap over 2 s across every fixed run. A fresh `echo A3-<n> $((6*7))` printed `42` after navigation.

The official builds carry the `com.apple.developer.web-browser.public-key-credential`
entitlement, and the ad-hoc dev build can't. That's why only the nightly showed macOS
passkey UI after the fix: an authorization prompt the first time, then the "Sign In"
passkey sheet. This is ordinary browser passkey behavior, not part of the crash.

On the macOS 26.7.1 host (WebKit 21624.5.1.11.3), official 0.64.25 did **not**
crash or throw in 15 sign-in clicks: 9 OS-level clicks and 6 CLI clicks. A
50-line AppKit probe that raises inside `Task { @MainActor }` does reproduce the
exact signature there, `KERN_INVALID_ADDRESS 0x1e` with identical frames and
offsets. So 26.7.1 still corrupts and detects the same way; it just doesn't throw
on this path.

## Upstream references

- **#21372**: this crash, closed by **PR #21448** (`bb354866`, +8/−98 in
  `BrowserWebAuthnSupport.swift`). It adds `BrowserWebAuthnCapabilityTests` and
  `BrowserWebContentProcessTests.webAuthnCapabilityQueriesDoNotCrash`.
  It supersedes an outside contributor's PR #8630.
- **#17491** (open): the same `WebKit+0x773e0` signature reported on 0.64.25/0.65.0 on 26.1.
- **#9038** and **#9553** (earlier reports): fixed other throw sites.
- **PR #18452** (in 0.65.1+): registers `NSApplicationCrashOnExceptions`, so an escaped
  exception ends the process at the throw. This changes the crash site, not the
  crash.
- **PR #18293** (open): the same policy, with the mechanism write-up.
- **Release status:** v0.65.2 is 80 commits behind `bb354866`. v0.65.2.2 is a 3-commit TLS hotfix on
  top of v0.65.2, and its `BrowserWebAuthnSupport.swift` still contains
  `isDeviceConfiguredForPasskeys`. The Homebrew cask still pins 0.64.25.

## Checks run

- **Build:** a tagged Debug build of `d400996e`:
  `CMUX_DEV_BACKEND_MODE=local CMUX_GHOSTTYKIT_PREPROVISIONED=1 ./scripts/reload.sh --tag ytsignin-main --no-global-cli-links --cmux-tui-manifest-url <57abfdd0 manifest>`.
  It ran with Xcode 27.0 (27A266a), Swift 6.4 and the macOS 27.0 SDK, on macOS 26.7.1 (25G241), and succeeded. The result is
  bundle `com.cmuxterm.app.debug.ytsignin.main`, named "cmux DEV ytsignin-main".
- **Package tests:** `swift test --package-path Packages/macOS/CmuxBrowser --filter BrowserWebAuthn`:
  7 tests in 2 suites passed, including `nativeCapabilityReplyOmitsUnavailablePlatformSignals`.
- **Not run:** the app-host test `webAuthnCapabilityQueriesDoNotCrash`. It needs an
  Xcode test host, and it can only fail on 26.1. The VM campaign above is the
  behavioral check on that OS.

## Limits

- The VM is a `VirtualMac2,1` with a 1x 1440×900 display, not the reporter's MacBook.
- Its egress is in the UK, so YouTube showed a consent page first. Both Sign-in buttons crash.
- The VM crashes faulted at `0x0`, `0xaaaa0` or a PAC trap, not the reporter's `0x1e`.
  The frames above the fault are identical.
- The reporter's own unified log was not read, so this run did not confirm that the
  same exception preceded the original crash.
- Telemetry was off in the reproduction runs, with one exception. A single 0.64.25 run had
  Sentry initialized with all egress blocked, and it crashed the same way.

## Notes for anyone repeating this

- `-sendAnonymousTelemetry NO` does not disable telemetry in 0.64.25. It arrives as a
  string, and the setting accepts only a boolean. Use `-sendAnonymousTelemetry '<false/>'`
  and `defaults write <bundle-id> sendAnonymousTelemetry -bool false`.
  One host launch with the string form opened Sentry and PostHog connections for
  about 34 s before it was stopped. No crash data was sent.
- `CFFIXED_USER_HOME` does not isolate cfprefs. 0.64.25 skips creating its control
  socket when the path is longer than 103 characters.
- Under `NSApplicationCrashOnExceptions`, the throw's reason and backtrace appear only
  in the unified log (`[com.apple.AppKit:General]`), not in the `.ips`.
