# AGENTS.md

Guidance for coding agents working in the Blitz repository.

## Overview

Blitz is an on-device iOS sideloading app (iOS 26+, SwiftUI + C++17 `CZsign` bridge). It signs IPA files directly on the iPhone using a paid Apple Developer account's App Store Connect API key, then installs them via a loopback HTTPS server and an `itms-services://` manifest link—no computer, VPN, or pairing file required.

- **Bundle ID:** `app.blitzsign.ios` (configured in `xtool.yml`)
- **Platform:** iOS 26.0+ (`Package.swift`)
- **Languages:** Swift (Swift 5 language mode, tools-version 6.2), C++17 (`CZsign`)
- **Dependencies:** Modified `zsign` (MIT) + statically linked OpenSSL `libcrypto.a` (`Vendor/openssl`), system `zlib`, and `compression` (libcompression).

## Repository Layout

- `Package.swift`: Swift Package defining the `Blitz` library target and `CZsign` C/C++ target.
- `build.sh`: Builds `KyoSign.ipa` using `xtool` on Linux or `swift build` + `bundle.py` on macOS. Copies sources to `KYOSIGN_BUILD_DIR` (default `/tmp/kyosign-build`) first so local paths do not leak into the binary.
- `bundle.py`: Assembles `KyoSign.app` from a compiled binary, `xtool.yml`, and `Info.plist` (used on macOS builds).
- `icon.py`: Generates full-bleed primary and alternate PNG app icon sets from `Resources/AppIcons/svg/` (`generate`) and copies/verifies them in the built app bundle (`add <app>`).
- `Resources/AppIcons/`: Original KyoSign SVG icon variants (`svg/`) and pre-rendered PNG sets for `Classic` (primary `AppIcon`) plus 8 alternates (`OLED`, `Sunset`, `Spring`, `Summer`, `Autumn`, `Frost`, `Halloween`, `Christmas`).
- `xtool.yml`: App metadata (`bundleID`, `infoPath`, `iconPath`, bundled `resources`).
- `Info.plist`: Document types (`.ipa`), `UIBackgroundModes` (`audio`), `NSAppTransportSecurity` (`NSAllowsArbitraryLoads`), and local network usage description.
- `Sources/Blitz/`: SwiftUI app source files.
- `Sources/CZsign/`: C/C++ bridge (`include/CZsign.h`, `bridge.cpp`, `keys.cpp`, `unpack.cpp`) wrapping `Sources/CZsign/zsign/`.
- `Vendor/openssl/`: Prebuilt static OpenSSL headers and `lib/libcrypto.a`.
- `Resources/Licenses.txt`: Full third-party license texts bundled into the app.
- `.github/workflows/`: CI workflows (`build.yml`, `compile-icon.yml`).

## Architecture & Key Modules

### App Entry & Navigation
- `BlitzApp.swift`: Configures `URLCache.shared` (64 MB memory / 512 MB disk) for Discover icons/screenshots and releases leftover incoming files.
- `ContentView.swift`: Root `TabView` with three tabs (`Discover`, `Install`, `Settings`), handles `.onOpenURL` for incoming IPAs shared from other apps, hosts the extension keep/remove alert modifier (`AsksAboutExtensions`), and presents `Onboarding` as a full-screen cover until `setup.done` is true.

### Signing Pipeline (`Signer.swift`, `SignedPackage.swift`, `ProfileCache.swift`)
1. **Unpack:** Runs `czsign_extract(..., CZSIGN_WITHOUT_EXTENSIONS)` on a background task while reading `Info.plist` and extension paths (`czsign_list_extensions`) directly from the IPA without full extraction.
2. **Extensions:** If extensions exist (and `extensions.keepAll` is false), asks the user whether to keep or remove them. Kept extensions are extracted via `CZSIGN_ONLY_EXTENSIONS` and each gets its own provisioning profile (`<newBundleID>.<ext>`).
3. **Profiles:** `ProfileCache` caches provisioning profiles in `Application Support/profiles` (reused if >30 days remaining and matching cert + UDID). Otherwise `AppleAPI.makeProfile` creates/updates the App ID, capabilities (`PUSH_NOTIFICATIONS`, `APP_GROUPS`, `ICLOUD`, `HEALTHKIT`, `ASSOCIATED_DOMAINS`), and development profile.
4. **Sign:** Calls `czsign_sign` with the `.p12` (written with `.completeFileProtection` and removed via `defer`), password, profiles, and target bundle ID (`<orig>.<team>`).
5. **Lazy IPA plan:** Usually `czsign_sign` returns a `plan` pointer (`SignedPackage`) that streams the signed IPA on demand by combining the original IPA and modified files without writing a full `signed.ipa`. Falls back to reading `signed.ipa` if `plan` is null. Old work folders under `tmp/signing` are moved to `tmp/signing-trash` and deleted in the background.

### Installation (`Installer.swift`, `LocalServer.swift`, `LocalCertificate.swift`)
- `LocalCertificate`: Generates a per-device self-signed CA + server cert via `czsign_make_install_identity`, stored in Keychain (`install-certificate`). Valid ~820 days (renewed at 810). The CA private key is discarded immediately.
- `LocalServer`: Minimal loopback-only (`127.0.0.1`) HTTP/HTTPS server built on `Network.framework` (`NWListener`/`NWConnection`). Supports `Range` (206 Partial Content), streaming reads in 4 MB chunks with read-ahead, and `POST` handling (used for profile/UDID flows).
- `Installer`: Serves `manifest.plist` and `app.ipa` over HTTPS on port `8444` at `https://127.0.0.1.sslip.io:8444/<uuid>/...`, verifies the manifest via `URLSession` (catches untrusted certs), then opens `itms-services://?action=download-manifest&url=...`. Serves the CA cert over HTTP on port `8480` during setup.

### Install Queue (`InstallQueue.swift`, `InstallView.swift`, `MemorySheet.swift`)
- `@MainActor @Observable` queue that processes IPAs sequentially: signs one, starts install when active, advances when delivered or skipped.
- Tracks `SigningStep` (`.unpack`, `.profile`, `.sign`), extension prompt continuation, and the Increased Memory Limit workflow (checks Apple's API, opens the Apple Developer portal page for the App ID, re-checks on return, invalidates `ProfileCache`, and re-signs once enabled).
- Uses `BackgroundTime` (silent audio mode) and disables idle timer during signing.

### App Store Connect API & Keys (`AppleAPI.swift`, `Keys.swift`, `Keychain.swift`)
- `AppleAPI`: Signs ES256 JWTs with `CryptoKit` (`P256.Signing.PrivateKey`) using the team's `.p8` key, `key_id`, and `issuer_id`. Manages devices, certificates, bundle IDs, capabilities, and provisioning profiles.
- Caches immutable Apple certificate/device IDs in `UserDefaults` under `asc.id.*` and clears them on failure for a single retry.
- `SigningKeys` (`signing-keys`) and `SigningIdentity` (`signing-identity`) are stored in Keychain. `SigningIdentity` is preserved even if other keys are removed because Apple blocks issuing another development cert to an API key while one is active.

### Sources / Discover (`Catalog.swift`, `Repo.swift`, `DiscoverView.swift`, `SourcesView.swift`, `AppDetail.swift`, `SourceLinks.swift`)
- Supports AltStore and Feather JSON repositories. Source URLs are saved in `UserDefaults` (`sources`) and cached in `Caches/source-<sha256>.json`.
- `Catalog.refresh()` uses plain concurrent `Task`s instead of `withTaskGroup` to avoid an iOS 27 concurrency runtime crash noted in the code.
- `Downloader` downloads IPAs one at a time, moves them via `IncomingFile`, and reports whole-percent progress hops to the main actor.

### Onboarding & Settings (`Onboarding.swift`, `SetupModel.swift`, `KeySetup.swift`, `SettingsView.swift`, `DeviceCheck.swift`, `SettingsLinks.swift`)
- 4-step guided setup: install local CA cert, enter App Store Connect API key, provide device UDID, and create/reuse signing certificate.

### App Icons (`AppIconManager.swift`, `AppIconPickerView.swift`, `icon.py`)
- 9 KyoSign icon variants defined in `KyoSignIcon` (`classic` primary + 8 `CFBundleAlternateIcons` entries in `Info.plist`: `KyoSignOLED`, `KyoSignSunset`, `KyoSignSpring`, `KyoSignSummer`, `KyoSignAutumn`, `KyoSignFrost`, `KyoSignHalloween`, `KyoSignChristmas`).
- `icon.py generate` strips SVG corner rounding for full-bleed opaque iOS PNGs (`60x60@2x`, `60x60@3x`, `76x76@2x~ipad`, `83.5x83.5@2x~ipad`) and updates `AppIcon.png`, `docs/app-icon.png`, and `docs/icons-preview.png`.
- `icon.py add <app>` runs during `build.sh` on both Linux and macOS, copies `Resources/AppIcons/*.png` into the bundle root, and verifies every icon referenced by `Info.plist` exists.

### Build Commands

```sh
# Build KyoSign.ipa (uses xtool on Linux, Xcode toolchain + bundle.py on macOS)
./build.sh
```

Note: Building on Linux requires `xtool` configured with an iOS 26 SDK. Pre-rendered icon PNGs live in `Resources/AppIcons/`; run `python3 icon.py generate` (requires `rsvg-convert` and `Pillow`) only when changing SVGs under `Resources/AppIcons/svg/`.

## Important Conventions & Gotchas

- **Swift 5 mode with Xcode/Swift 6.2 tools:** Keep `swiftLanguageModes: [.v5]` in `Package.swift` unless explicitly migrating.
- **No `withTaskGroup` in `Catalog.refresh()`:** Intentionally uses plain `Task`s due to a runtime crash observed on iOS 27.
- **Neutral build directory:** `build.sh` copies only listed files/folders into `/tmp/blitz-build` (or `$BLITZ_BUILD_DIR`). If you add a new top-level resource or source directory, update `build.sh` (and `xtool.yml` if it's a bundled resource).
- **CZsign ABI:** `Sources/CZsign/include/CZsign.h` is the sole interface between Swift and C++. Buffers returned by `czsign_list_extensions`, `czsign_read_app_file`, `czsign_make_install_identity`, `czsign_make_csr`, and `czsign_make_p12` are `malloc`'d and must be freed by the caller.
- **LocalServer sends:** Every chunk sent on `NWConnection` uses `isComplete: true` (leaving intermediate chunks incomplete stalls the final message).
- **Setup flag:** Onboarding visibility is gated by `@AppStorage("setup.done")`, not `keys == nil`, because iOS persists Keychain items across app reinstalls.
