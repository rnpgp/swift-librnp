# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

Swift bindings over [librnp](https://github.com/rnpgp/rnp) (OpenPGP). The package composes a low-level FFI wrapper with higher-level mail-security targets (key lifecycle, trust, Autocrypt, keyserver discovery, post-quantum hybrids, SwiftUI components) intended for consumption by a Mail.app extension. Supported platforms are macOS 14+ and iOS 16+.

## Common commands

```bash
swift build                              # build all targets (macOS)
swift test                               # run all tests (macOS)
swift test --filter RnpTests             # run one test target
swift test --filter RnpTests/RnpKeyGen   # run one test case
swift run RnpDemo                        # smoke-test the FFI wrapper

./scripts/build-rnp-framework.sh                            # CI/release: full source build (macOS + iOS device + iOS Simulator)
PLATFORMS=macos ./scripts/build-rnp-framework.sh            # macOS-only framework
PLATFORMS="ios iossimulator" ./scripts/build-rnp-framework.sh  # iOS slices only
USE_PREFIX=/path/to/prefix ./scripts/build-rnp-framework.sh # dev fast path (prebuilt macOS static libs)

# Validate iOS builds against a locally built framework
RNP_LOCAL_FRAMEWORK_PATH=Vendor/RNPFramework.xcframework \
  xcodebuild build -scheme swift-librnp-Package -destination 'generic/platform=iOS'
RNP_LOCAL_FRAMEWORK_PATH=Vendor/RNPFramework.xcframework \
  xcodebuild test -scheme swift-librnp-Package -destination 'platform=iOS Simulator,name=iPhone 16'
```

`swift build` requires either (a) `librnp` discoverable via pkg-config (e.g. `brew install rnp`) **or** (b) the binary `RNPFramework.xcframework` target in `Package.swift` resolving from GitHub Releases. For local iOS validation, set `RNP_LOCAL_FRAMEWORK_PATH` to a locally built `Vendor/RNPFramework.xcframework`; the manifest then uses the local binary target instead of the release URL. The Mail.app extension consumer requires (b).

## Architecture

### Three-layer FFI chain

`Sources/Librnp` (Swift API) → `Sources/CRnp` (system-module wrapper around `shim.h`) → `RNPFramework` (binary xcframework, fetched from `releases/download/v<ver>/RNPFramework.xcframework.zip`).

- `Sources/CRnp/module.modulemap` exposes `shim.h` as the umbrella header. `shim.h` includes `<rnp/rnp.h>` when present, otherwise falls back to the vendored copies in `Sources/CRnp/rnp/` (used when building from Xcode without pkg-config).
- `Sources/CRnp/dummy.c` exists so SwiftPM's link phase produces `CRnp.o`; do not remove it.
- Bumping the vendored framework means updating **both** the `url` and `checksum` in `Package.swift`, then cutting a release with the matching `v<ver>` tag.

### Experimental librnp APIs

`shim.h` defines `RNP_EXPERIMENTAL_CRYPTO_REFRESH` (PKESK v6 / SEIPDv2) and `RNP_EXPERIMENTAL_PQC` (ML-KEM, ML-DSA, SLH-DSA hybrids) before including `rnp.h`. The macros only gate C-declaration visibility; the underlying librnp build already implements the APIs. Swift callers additionally probe via `dlsym` at runtime (see `Rnp+ExperimentalFeatureDetection.swift`) before invoking PQC/v6 entry points.

### Framework build paths

`scripts/build-rnp-framework.sh` has two modes:

- **Fast path** (`USE_PREFIX` set): assemble a macOS framework from a local prefix with prebuilt `librnp.a`, `libsexpp.a`, plus Homebrew `botan` and `json-c` (json-c is no longer used by librnp 0.19). For iterative local dev only; iOS slices are not built on this path.
- **Full source build** (default; used by `framework.yml` CI): download pinned tarballs of `rnp`, `Botan`, and the `sexpp` submodule at the refs in `Vendor/SOURCES.md`. Build Botan and librnp/sexpp as per-platform static libs, then link one framework per requested platform and combine them into a single `RNPFramework.xcframework` with `xcodebuild -create-xcframework`.

Platforms and slices:

| `PLATFORMS` token | Slice | Archs (default) | Deployment target | Framework layout |
|---|---|---|---|---|
| `macos` | `macos-*` | `ARCHS` = `arm64 x86_64` | `MACOS_DEPLOYMENT_TARGET` = 12.0 | versioned `Versions/A` with symlinks |
| `ios` | `ios-arm64` | `IOS_ARCHS` = `arm64` | `IOS_DEPLOYMENT_TARGET` = 16.0 | flat bundle, `Info.plist` at root |
| `iossimulator` | `ios-arm64_x86_64-simulator` | `IOS_SIM_ARCHS` = `arm64 x86_64` | `IOS_DEPLOYMENT_TARGET` = 16.0 | flat bundle, universal binary via `lipo` |

`PLATFORMS` defaults to `macos ios iossimulator`; set `PLATFORMS=macos` for the legacy macOS-only output.

Critical details that are easy to break:
- rnp forces `CXX_VISIBILITY_PRESET hidden` for static builds; the script rewrites it to `default` so FFI symbols re-export. Do not "tidy up" that `sed`.
- Cross-compiling Botan for `x86_64` on Apple Silicon (and for iOS) requires the compiler-wrapper-script trick in `build_botan()`; Botan's compiler probe otherwise selects the host arch/triple. iOS Botan builds use `--os=ios` and wrappers with `-target <arch>-apple-ios16.0[-simulator] -isysroot <sdk>`.
- iOS librnp builds use `-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos|iphonesimulator`, `-DCMAKE_MACOSX_BUNDLE=OFF` (keeps unused CLI install rules valid), and `-DBOTAN_ROOT_DIR` plus the Botan prefix in `-DCMAKE_FIND_ROOT_PATH` (librnp forces `CMAKE_FIND_ROOT_PATH_MODE_* ONLY` when cross-compiling, which otherwise hides the Botan prefix). Only `librnp` and `sexpp` targets are built and installed (`--component development`) for iOS.
- iOS frameworks are flat bundles with `CFBundleSupportedPlatforms` (`iPhoneOS` / `iPhoneSimulator`), `DTPlatformName`, `DTSDKName` and `MinimumOSVersion`; `xcodebuild -create-xcframework` writes the `SupportedPlatform` / `SupportedPlatformVariant` entries in the xcframework `Info.plist`. The script validates those entries and asserts the expected platform/arch set after linking.
- The framework is `codesign --sign -` ad-hoc; pass `SIGN_IDENTITY` to sign with a Developer ID.
- After building, the script writes `Vendor/pkgconfig/librnp.pc` pointing at the macOS slice (or first slice for an iOS-only build) so SwiftPM/Xcode can resolve it without `brew install rnp`.

### Platform conditional code

- `Librnp`, `CRnp`, `KeyringStore`, `TrustStore`, `KeyStateStore`, `KeyLifecycle`, `Autocrypt`, `PostQuantum`, `KeyServerClient` and `MailSecurityEngine` compile unchanged on iOS (Security/CryptoKit/LocalAuthentication are available there; Keychain access needs a signed host app with entitlements for app-group sharing on device).
- `RnpMailUI` uses SwiftUI on both platforms. Platform differences live in `Sources/RnpMailUI/PlatformSupport.swift` (`RnpPlatformImage`, `RnpSurface` semantic colors, `RnpClipboard`) and `#if canImport(AppKit)` branches (QR image rendering, save panel, app icon, printing). `QRCodeGenerator.generate` returns `NSImage` on macOS and `UIImage` on iOS.
- `MailSecurityUI` has two implementations of `MailSecurityBannerView`: the AppKit `NSView` in `MailSecurityBannerView.swift` (`#if os(macOS)`), including the AppKit-only `+DecryptionFailureRow.swift`, and a UIKit `UIView` in `MailSecurityBannerView+iOS.swift` (`#if os(iOS)`) with the same public types (`Signer`, `EncryptionInfo`, fetch action). `DecryptionFailurePresentation` is platform-neutral.
- AppKit-only tests are wrapped in `#if os(macOS)`; pure tests and SwiftUI render tests (using `UIHostingController` on iOS) remain cross-platform.

### Higher-level targets

`MailSecurityEngine` is the integration kernel — it depends on `Librnp`, `KeyServerClient`, `TrustStore`, `KeyStateStore`, `Autocrypt`, and `PostQuantum`. `KeyLifecycle` and the SwiftUI targets (`RnpMailUI`, `MailSecurityUI`) sit on top. Keep the dependency graph acyclic and avoid introducing reverse edges back into `Librnp` from leaf targets.

## CI

| Workflow | Purpose |
|---|---|
| `framework.yml` | Build the multi-platform `RNPFramework.xcframework` (macOS, iOS device, iOS Simulator) from source on `macos-15`, validate its `Info.plist` platform metadata and exported symbols, and verify Swift can import the macOS and iOS slices. Triggered on changes to the build script, `Vendor/SOURCES.md`, or the workflow itself. |
| `test.yml` | Build librnp from source against Homebrew's OpenSSL backend, then `swift build` / `swift test` against a matrix of rnp versions; the `ios-simulator` job builds the iOS slices locally, builds every product scheme for generic iOS device and generic iOS Simulator, and runs the `RnpTests` suite on a simulator device when a runtime is available. |
| `release.yml` | `workflow_dispatch`-driven one-click tag + GitHub Release cutter. Pushing a tag re-triggers it but the `if:` skips the bot actor so the release isn't created twice. |

CI runners ship `aws/tap` pre-tapped but untrusted, which makes `brew install` fail. Both macOS workflows run `brew untap aws/tap 2>/dev/null || true` before any `brew install` to clear this.

The `v*` tag is the release boundary: `Package.swift` points at `releases/download/v0.1.0/...` — never push tags yourself (the user owns that step) and never modify the binary-target URL without a matching release existing.

## Constraints

- **macOS 14+ and iOS 16+.** SwiftPM declares `.macOS(.v14)` and `.iOS(.v16)`; the framework deployment targets are 12.0 (macOS) and 16.0 (iOS). Keep `IOS_DEPLOYMENT_TARGET` and `.iOS(.v16)` in sync.
- **No source files in `Vendor/` other than `SOURCES.md`.** The xcframework is gitignored; it's either built locally or fetched as a binary target.
- **`Vendor/SOURCES.md` is the source of truth for pinned dependency versions.** When bumping anything, update that table (and the corresponding `*.sha256` file under `scripts/`) — the build script verifies hashes.
