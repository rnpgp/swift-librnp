// swift-tools-version: 5.9
import Foundation
import PackageDescription

// The binary target built by release.yml carries macOS and iOS device/Simulator
// slices. Set RNP_LOCAL_FRAMEWORK_PATH to a locally built
// RNPFramework.xcframework (for example Vendor/RNPFramework.xcframework from
// scripts/build-rnp-framework.sh) to build or test against it without
// editing this manifest.
let rnpFrameworkTarget: Target = {
    if let localPath = ProcessInfo.processInfo.environment["RNP_LOCAL_FRAMEWORK_PATH"],
       !localPath.isEmpty
    {
        return .binaryTarget(name: "RNPFramework", path: localPath)
    }
    // librnp 0.19.0-rc.1 ships as swift-librnp 0.4.1. The v0.4.1 framework
    // asset is built and attached by .github/workflows/release.yml, which
    // prints its SHA-256; update `url` and `checksum` together from the
    // published RNPFramework.xcframework.zip.sha256. Until that asset
    // exists the manifest keeps the last published binary rather than
    // carrying a checksum that cannot be verified yet. The iOS slices ship
    // in the next release built by that workflow.
    return .binaryTarget(
        name: "RNPFramework",
        url: "https://github.com/rnpgp/swift-librnp/releases/download/v0.4.1/RNPFramework.xcframework.zip",
        checksum: "e006dc331603a1751dc095a2207d59a9f265228a36fa22e4b2a47870127f5ae0"
    )
}()

let package = Package(
    name: "swift-librnp",
    platforms: [
        .macOS(.v14),
        .iOS(.v16)
    ],
    products: [
        .library(name: "Librnp", targets: ["Librnp"]),
        .library(name: "MailSecurityEngine", targets: ["MailSecurityEngine"]),
        .library(name: "KeyLifecycle", targets: ["KeyLifecycle"]),
        .library(name: "KeyServerClient", targets: ["KeyServerClient"]),
        .library(name: "RnpMailUI", targets: ["RnpMailUI"]),
        .library(name: "MailSecurityUI", targets: ["MailSecurityUI"]),
        .library(name: "TrustStore", targets: ["TrustStore"]),
        .library(name: "KeyStateStore", targets: ["KeyStateStore"]),
        .library(name: "Autocrypt", targets: ["Autocrypt"]),
        .library(name: "PostQuantum", targets: ["PostQuantum"])
    ],
    targets: [
        rnpFrameworkTarget,
        .target(
            name: "CRnp",
            dependencies: ["RNPFramework"],
            path: "Sources/CRnp",
            publicHeadersPath: "."
        ),
        .target(
            name: "Librnp",
            dependencies: ["CRnp"],
            path: "Sources/Librnp"
        ),
        .target(
            name: "TrustStore",
            dependencies: ["KeyStateStore"]
        ),
        .target(
            name: "KeyStateStore",
            dependencies: []
        ),
        .target(
            name: "KeyringStore",
            dependencies: ["Librnp", "TrustStore", "KeyStateStore"]
        ),
        .target(
            name: "Autocrypt",
            dependencies: []
        ),
        .target(
            name: "PostQuantum",
            dependencies: []
        ),
        .target(
            name: "MailSecurityEngine",
            dependencies: ["Librnp", "KeyringStore", "KeyServerClient", "TrustStore", "KeyStateStore", "Autocrypt", "PostQuantum", "KeyLifecycle"]
        ),
        .target(
            name: "KeyLifecycle",
            dependencies: ["Librnp", "KeyringStore"]
        ),
        .target(
            name: "RnpMailUI",
            dependencies: ["MailSecurityEngine"],
            resources: [
                .copy("Resources/Licenses")
            ]
        ),
        .target(
            name: "MailSecurityUI",
            dependencies: ["MailSecurityEngine"]
        ),
        .target(
            name: "KeyServerClient",
            dependencies: []
        ),
        .executableTarget(
            name: "RnpDemo",
            dependencies: ["Librnp"]
        ),
        .testTarget(
            name: "RnpTests",
            dependencies: ["Librnp"]
        ),
        .testTarget(
            name: "ConformanceTests",
            dependencies: ["Librnp"]
        ),
        .testTarget(
            name: "MailSecurityEngineTests",
            dependencies: ["MailSecurityEngine"],
            resources: [
                .copy("Fixtures")
            ]
        ),
        .testTarget(
            name: "KeyLifecycleTests",
            dependencies: ["KeyLifecycle", "Librnp", "MailSecurityEngine"]
        ),
        .testTarget(
            name: "KeyServerClientTests",
            dependencies: ["KeyServerClient"]
        ),
        .testTarget(
            name: "TrustStoreTests",
            dependencies: ["TrustStore"]
        ),
        .testTarget(
            name: "KeyStateStoreTests",
            dependencies: ["KeyStateStore"]
        ),
        .testTarget(
            name: "AutocryptTests",
            dependencies: ["Autocrypt"]
        ),
        .testTarget(
            name: "PostQuantumTests",
            dependencies: ["PostQuantum"]
        )
    ]
)
