# swift-rnp

Swift bindings for [librnp](https://github.com/rnpgp/rnp), the open-source OpenPGP library.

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
| `RnpMailUI` | SwiftUI views + view models shared by any RNP-based mail client. |
| `MailSecurityUI` | SwiftUI banner components for security-state display. |

## Usage

```swift
// Package.swift
.package(url: "https://github.com/rnpgp/swift-rnp", from: "0.1.0")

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

A library built from an older librnp, or with a crypto backend that lacks the FIPS 203, 204 and 205 modules, reports no support and the catalog names are rejected at key generation.

At the librnp commit currently pinned, a passphrase-protected post-quantum key cannot be unlocked, with `ML-KEM-768+X25519` as the only exception. Keys meant to sign have to stay unprotected until that is fixed; `Tests/RnpTests/PostQuantumRoundTripTests.swift` records the defect.

## Vendored framework

The Mail.app extension that consumes this library needs `RNPFramework.xcframework` (a static framework built from librnp sources). Build it with:

```
./scripts/build-rnp-framework.sh
```

The script downloads librnp at the commit pinned in `Vendor/SOURCES.md`, builds Botan and librnp for macOS (arm64 + x86_64 by default, `ARCHS=arm64` for a single slice), and emits the xcframework into `Vendor/RNPFramework.xcframework`. `WORK_DIR` and `OUT_DIR` relocate the scratch tree and the result, and `BUILD_JOBS` caps the parallelism.

## License

BSD-2-Clause, same as librnp.
