# swift-librnp

Swift bindings for [librnp](https://github.com/rnpgp/rnp), the open-source OpenPGP library.
Formerly published as `swift-rnp`; the package was renamed for the librnp 0.19.0 update.

The package supports macOS 14+ and iOS 16+.

Documentation for the shared C library, command-line tools, task tutorials and other bindings is at the [RNP documentation hub](https://www.rnpgp.org/docs/). The vendored `RNPFramework` binary carries
macOS, iOS device and iOS Simulator slices; see [Vendored framework](#vendored-framework).

## Targets

| Target | Purpose |
|---|---|
| `Librnp` | FFI wrapper around librnp. Generate keys, encrypt/decrypt, sign/verify, export formats (paperkey, Autocrypt, v6 PKESK), PQC hybrids. |
| `CRnp` | system-library wrapper that finds librnp via pkg-config. |
| `PostQuantum` | Catalog of post-quantum algorithms exposed by librnp (ML-KEM, ML-DSA, SLH-DSA). |
| `Autocrypt` | Level 1 + 1.1 (Gossip) header parse/emit, per-account prefer-encrypt policy. |
| `KeyStateStore` | Tamper-evident signed-JSON persistence for key state. |
| `TrustStore` | Trust database with Ed25519-signed records. |
| `KeyServerClient` | WKD / VKS / HKP discovery and publish. |
| `MailSecurityEngine` | Compose policy, BCC handling, decryption-failure taxonomy, mailbox scan, recovery actions, offline publish queue. |
| `KeyLifecycle` | Key rotation, expiry extension, transition certifications. |
| `RnpMailUI` | SwiftUI views + view models shared by any RNP-based mail client (macOS + iOS). |
| `MailSecurityUI` | OpenPGP security banner: AppKit (`NSView`) implementation on macOS and a UIKit (`UIView`) implementation on iOS, with SwiftUI-presentation models shared by both. |

## Usage

```swift
// Package.swift
.package(url: "https://github.com/rnpgp/swift-librnp", from: "0.4.0")

// In your target:
import Librnp

let rnp = try Rnp(password: "keyring-passphrase")
try rnp.generateKey(json: Rnp.rsaKeyGenJSON(userid: "alice@example.com"))
let encrypted = try rnp.encrypt(plaintext, for: [key])
let decrypted = try rnp.decrypt(encrypted)
```

## Building

Requires `librnp` available on the system:

```
brew install rnp        # macOS
apt install librnp-dev  # Debian/Ubuntu
```

Then:

```
swift build
swift test
```

For iOS, build the xcframework locally and point SwiftPM at it with
`RNP_LOCAL_FRAMEWORK_PATH` (the SwiftPM manifest otherwise fetches the
published binary target from GitHub Releases):

```
./scripts/build-rnp-framework.sh

# Generic iOS device build
RNP_LOCAL_FRAMEWORK_PATH=Vendor/RNPFramework.xcframework \
  xcodebuild build -scheme swift-librnp-Package \
  -destination 'generic/platform=iOS'

# Build and run the Librnp tests on an iOS Simulator
RNP_LOCAL_FRAMEWORK_PATH=Vendor/RNPFramework.xcframework \
  xcodebuild test -scheme swift-librnp-Package \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

`PLATFORMS=ios` or `PLATFORMS=iossimulator` builds only the slices needed for
one iOS destination. The iOS Simulator slice is universal (`arm64` + `x86_64`),
so simulator builds work on both Apple Silicon and Intel Macs. On iOS the
AppKit-specific views are replaced by cross-platform SwiftUI code or UIKit
implementations (`MailSecurityBannerView`, QR rendering, pasteboard, printing).

On iOS, Keychain sharing between a host app and an extension (and the shared
keyring directory) requires both targets to be signed with matching
`keychain-access-groups` / App Group entitlements and to carry the
`RNPMAILKeychainAccessGroup` / `RNPMAILAppGroup` Info.plist keys;
`AppGroup` falls back to Application Support when no group container is
available, and unsigned Simulator builds exercise the fallback paths.

The `MailSecurityEngine` target uses the librnp crypto-refresh APIs (PQC, v6 PKESK, AEAD-OCB). These are gated behind `RNP_EXPERIMENTAL_CRYPTO_REFRESH` and `RNP_EXPERIMENTAL_PQC` macros in `Sources/CRnp/shim.h` and detected at runtime via `dlsym`.

## Post-quantum algorithms

`RNPFramework.xcframework` is built with `-DENABLE_PQC=On -DENABLE_CRYPTO_REFRESH=On`, so it carries the composite algorithms of librnp 0.19.0: the ML-KEM hybrids `ML-KEM-768+X25519`, `ML-KEM-1024+X448`, `ML-KEM-768+ECDH-P384`, `ML-KEM-1024+ECDH-P521`, `ML-KEM-768+ECDH-BP384` and `ML-KEM-1024+ECDH-BP512`, the ML-DSA hybrids `ML-DSA-65+ED25519`, `ML-DSA-87+ED448`, `ML-DSA-65+ECDSA-P384`, `ML-DSA-87+ECDSA-P521`, `ML-DSA-65+ECDSA-BP384` and `ML-DSA-87+ECDSA-BP512`, and the SLH-DSA sets `SLH-DSA-SHAKE-128f`, `SLH-DSA-SHAKE-128s` and `SLH-DSA-SHAKE-256s`. The `PostQuantum` module catalogs them with their code points, and `Rnp.supportsPublicKeyAlgorithm` and `Rnp.supportedPublicKeyAlgorithms` ask the linked library what it really carries:

```swift
import Librnp

let rnp = try Rnp(password: "keyring-passphrase")
if Rnp.hasPostQuantumSupport {
    try rnp.generateKey(json: Rnp.hybridPQKeyGenJSON(userid: "alice@example.com"))
}
```

A library built with a crypto backend that lacks the FIPS 203, 204 and 205 modules reports no support, and the catalog names are rejected at key generation.

## Migrating from librnp 0.18.x

librnp 0.19.0 changes the post-quantum identifiers and the RFC 9580 crypto-refresh behaviour in ways that are not backwards compatible. Read this before upgrading a keyring or a message store that was written by librnp 0.18.x (which includes every release of this package up to and including 0.3.x).

**Post-quantum keys made by 0.18.x must be generated again.** librnp 0.18.x wrote the composites with provisional algorithm code points 105 to 119; librnp 0.19.0 uses the RFC 9980 and draft-ietf-openpgp-nist-bp-comp code points 30 to 44 and has no mapping for the old values. A post-quantum key generated by 0.18.x is therefore skipped with a message when 0.19.0 reads it, including the keys made with the defaults this package used, `ML-DSA-65+ED25519` and `ML-KEM-768+X25519`. Classical keys (RSA, ECDSA, ECDH, EdDSA) are not affected. Generate a replacement post-quantum key, certify it, and let the old one expire or revoke it.

**Version 6 signatures made by 0.18.x fail verification in 0.19.0.** librnp 0.18.x did not feed the salt of a version 6 signature into the hash before the document data, as RFC 9580 section 5.2.4 requires. A document signed with a version 6 key by 0.18.x therefore reports an invalid signature under 0.19.0, and 0.19.0 signatures do not verify under 0.18.x. Version 6 keys and their self-signatures from 0.18.x stay valid; re-sign the affected documents. Symmetrically encrypted data packets are refused by default, and armored version 6 keys, signatures and SEIPDv2 messages no longer carry the CRC24 footer.

Use `Rnp.hasPostQuantumSupport` and `Rnp.supportedPublicKeyAlgorithms()` before offering a post-quantum algorithm to the user; a framework built against a backend without the FIPS modules reports no support instead of failing at key generation.

## Vendored framework

The Mail.app extension that consumes this library needs `RNPFramework.xcframework` (a framework built from librnp sources). Build it with:

```
./scripts/build-rnp-framework.sh
```

The script downloads librnp at the pinned ref in `Vendor/SOURCES.md`, builds Botan and librnp for every requested platform, and emits the multi-platform xcframework into `Vendor/RNPFramework.xcframework`:

| Platform | Slice | Architectures | Minimum OS |
|---|---|---|---|
| macOS | `macos-arm64_x86_64` | `arm64`, `x86_64` | 12.0 |
| iOS device | `ios-arm64` | `arm64` | 16.0 |
| iOS Simulator | `ios-arm64_x86_64-simulator` | `arm64`, `x86_64` | 16.0 |

`PLATFORMS` selects the slice families to build (default `macos ios iossimulator`; use `PLATFORMS=macos` for the old macOS-only output). `ARCHS` sets the macOS architectures, `IOS_ARCHS` the device architectures (default `arm64`), and `IOS_SIM_ARCHS` the simulator architectures (default `arm64 x86_64`). `MACOS_DEPLOYMENT_TARGET` and `IOS_DEPLOYMENT_TARGET` override the minimum OS versions. `WORK_DIR` and `OUT_DIR` relocate the scratch tree and the result, and `BUILD_JOBS` caps the parallelism.

The `USE_PREFIX` fast path assembles a macOS-only framework from a local install prefix (`librnp.a`, `libsexpp.a`, a static Botan library) for iterative local development; the iOS slices are built only by the full source build.

`Package.swift` consumes the xcframework as a binary target and declares `.macOS(.v14)` and `.iOS(.v16)`. The release workflow (`.github/workflows/release.yml`) builds the full multi-platform xcframework from the pinned ref, packages `RNPFramework.xcframework.zip`, attaches it to the GitHub release and prints its SHA-256; the manifest's `url` and `checksum` move to that version once the asset exists. The pull-request workflow (`.github/workflows/framework.yml`) builds and validates all slices (platform metadata and Swift import on macOS and iOS) and uploads the artifact, and `.github/workflows/test.yml` builds the iOS slices from source and runs an iOS Simulator build/test leg.

## License

BSD-2-Clause, same as librnp.
