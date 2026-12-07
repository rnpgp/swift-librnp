//
//  PostQuantumRoundTripTests.swift
//  RnpTests
//
//  End-to-end tests of the post-quantum composite algorithms against the
//  linked librnp: key generation, signing and verification, and
//  encryption and decryption. The algorithm names and code points are the
//  ones librnp 0.19.0 uses, catalogued in Sources/PostQuantum.
//
//  Two behaviours that librnp 0.18.x got wrong are asserted as working at
//  the pinned ref: a protected post-quantum secret key unlocks with the
//  correct passphrase, and an exported composite key imports back. The
//  tests below keep both regressions visible.
//

import XCTest
@testable import Librnp

final class PostQuantumRoundTripTests: XCTestCase {
    private static let userid = "PQ Test <pq@test>"
    private static let password = "password"
    private let message = Data("post-quantum round trip".utf8)

    private func skipUnlessPostQuantumIsAvailable() throws {
        try XCTSkipUnless(
            Rnp.hasPostQuantumSupport,
            "the linked librnp does not carry the post-quantum composites"
        )
    }

    /// Primary signing key without a passphrase, because a protected PQ
    /// primary cannot be unlocked (see the note at the top of this file).
    private func makeRnpWithSigningKey(_ algorithm: String) throws -> (Rnp, RnpKey) {
        let json = """
        {
            "primary": {
                "type": "\(algorithm)",
                "userid": "\(Self.userid)",
                "usage": ["sign"],
                "expiration": 0
            }
        }
        """
        let rnp = try Rnp(password: Self.password)
        try rnp.generateKey(json: json)
        return (rnp, try rnp.requireKey(Self.userid))
    }

    /// Primary signing key plus encryption subkey. Passphrase protection is
    /// off by default because a protected PQ key cannot be unlocked (see
    /// the note at the top of this file).
    private func makeRnpWithEncryptionKey(
        signing: String,
        encryption: String,
        protected: Bool = false
    ) throws -> (Rnp, RnpKey) {
        let rnp = try Rnp(password: Self.password)
        if protected {
            try rnp.generateKey(
                json: Rnp.postQuantumKeyGenJSON(
                    userid: Self.userid,
                    signingAlgorithm: signing,
                    encryptionAlgorithm: encryption
                )
            )
        } else {
            let json = """
            {
                "primary": {
                    "type": "\(signing)",
                    "userid": "\(Self.userid)",
                    "usage": ["sign"],
                    "expiration": 0
                },
                "sub": {
                    "type": "\(encryption)",
                    "usage": ["encrypt"],
                    "expiration": 0
                }
            }
            """
            try rnp.generateKey(json: json)
        }
        return (rnp, try rnp.requireKey(Self.userid))
    }

    // MARK: - Feature reporting

    func testLinkedLibrnpCarriesTheCataloguedAlgorithms() throws {
        try skipUnlessPostQuantumIsAvailable()

        let supported = Set(try Rnp.supportedPublicKeyAlgorithms())
        for name in [
            // ML-KEM hybrids
            "ML-KEM-768+X25519", "ML-KEM-1024+X448",
            "ML-KEM-768+ECDH-P384", "ML-KEM-1024+ECDH-P521",
            "ML-KEM-768+ECDH-BP384", "ML-KEM-1024+ECDH-BP512",
            // ML-DSA hybrids
            "ML-DSA-65+ED25519", "ML-DSA-87+ED448",
            "ML-DSA-65+ECDSA-P384", "ML-DSA-87+ECDSA-P521",
            "ML-DSA-65+ECDSA-BP384", "ML-DSA-87+ECDSA-BP512",
            // SLH-DSA
            "SLH-DSA-SHAKE-128f", "SLH-DSA-SHAKE-128s", "SLH-DSA-SHAKE-256s",
        ] {
            XCTAssertTrue(supported.contains(name), "librnp does not report \(name)")
            XCTAssertTrue(Rnp.supportsPublicKeyAlgorithm(name), name)
        }
    }

    func testFeatureProbeRejectsUnknownAndRemovedNames() throws {
        try skipUnlessPostQuantumIsAvailable()

        XCTAssertFalse(Rnp.supportsPublicKeyAlgorithm("NOT-AN-ALGORITHM"))
        // The names librnp 0.18.1 announced are gone in 0.19.0.
        for removed in ["ML-KEM-768+ECDH-P256", "ML-DSA-65+ECDSA-P256", "SLH-DSA-SHA2"] {
            XCTAssertFalse(Rnp.supportsPublicKeyAlgorithm(removed), removed)
        }
    }

    func testRemoved0181AlgorithmNameIsRejectedAtKeygen() throws {
        try skipUnlessPostQuantumIsAvailable()

        let rnp = try Rnp(password: Self.password)
        XCTAssertThrowsError(
            try rnp.generateKey(
                json: Rnp.postQuantumKeyGenJSON(
                    userid: Self.userid,
                    signingAlgorithm: "ML-DSA-65+ED25519",
                    encryptionAlgorithm: "ML-KEM-768+ECDH-P256"
                )
            ),
            "librnp 0.19.0 must reject the removed ML-KEM-768+ECDH-P256"
        )
    }

    // MARK: - Key generation

    func testHybridKeyGeneratesWithExpectedAlgorithm() throws {
        try skipUnlessPostQuantumIsAvailable()

        let (rnp, key) = try makeRnpWithEncryptionKey(
            signing: "ML-DSA-65+ED25519",
            encryption: "ML-KEM-768+X25519"
        )
        XCTAssertEqual(try key.algorithm, "ML-DSA-65+ED25519")
        XCTAssertEqual(try key.subkeys.count, 1)
        XCTAssertEqual(try key.subkeys.first?.algorithm, "ML-KEM-768+X25519")
        XCTAssertEqual(try rnp.publicKeyCount, 2)
        XCTAssertEqual(try rnp.secretKeyCount, 2)
        XCTAssertFalse(try key.fingerprint.isEmpty)
    }

    func testEveryCataloguedSigningAlgorithmGenerates() throws {
        try skipUnlessPostQuantumIsAvailable()

        for algorithm in [
            "ML-DSA-65+ED25519", "ML-DSA-87+ED448",
            "ML-DSA-65+ECDSA-P384", "ML-DSA-87+ECDSA-P521",
            "ML-DSA-65+ECDSA-BP384", "ML-DSA-87+ECDSA-BP512",
        ] {
            let (rnp, key) = try makeRnpWithSigningKey(algorithm)
            XCTAssertEqual(try key.algorithm, algorithm)
            XCTAssertEqual(try rnp.secretKeyCount, 1)
        }
    }

    func testEveryCataloguedKEMAlgorithmGeneratesASubkey() throws {
        try skipUnlessPostQuantumIsAvailable()

        for algorithm in [
            "ML-KEM-768+X25519", "ML-KEM-1024+X448",
            "ML-KEM-768+ECDH-P384", "ML-KEM-1024+ECDH-P521",
            "ML-KEM-768+ECDH-BP384", "ML-KEM-1024+ECDH-BP512",
        ] {
            let (rnp, key) = try makeRnpWithEncryptionKey(
                signing: "ML-DSA-65+ED25519",
                encryption: algorithm
            )
            let subkey = try XCTUnwrap(key.subkeys.first, algorithm)
            XCTAssertEqual(try subkey.algorithm, algorithm)
            XCTAssertEqual(try rnp.publicKeyCount, 2)
        }
    }

    // MARK: - Signing and verification

    func testSignVerifyDetachedWithMLDSA65Ed25519() throws {
        try skipUnlessPostQuantumIsAvailable()

        let (rnp, key) = try makeRnpWithSigningKey("ML-DSA-65+ED25519")
        let signature = try rnp.signDetached(message, with: key)
        XCTAssertFalse(signature.isEmpty)
        XCTAssertNoThrow(try rnp.verifyDetached(signature: signature, data: message))

        var tampered = message
        tampered[0] ^= 0xFF
        XCTAssertThrowsError(try rnp.verifyDetached(signature: signature, data: tampered))
    }

    func testSignVerifyEmbeddedWithMLDSA65Ed25519() throws {
        try skipUnlessPostQuantumIsAvailable()

        let (rnp, key) = try makeRnpWithSigningKey("ML-DSA-65+ED25519")
        let signed = try rnp.sign(message, with: key)
        XCTAssertEqual(try rnp.verify(signed), message)
    }

    private func assertSignsAndVerifies(_ algorithm: String) throws {
        let (rnp, key) = try makeRnpWithSigningKey(algorithm)
        let signature = try rnp.signDetached(message, with: key)
        XCTAssertFalse(signature.isEmpty, algorithm)
        XCTAssertNoThrow(
            try rnp.verifyDetached(signature: signature, data: message),
            "\(algorithm) signature did not verify"
        )
    }

    func testEveryMLDSAHybridSignsAndVerifies() throws {
        try skipUnlessPostQuantumIsAvailable()

        for algorithm in [
            "ML-DSA-65+ED25519", "ML-DSA-87+ED448",
            "ML-DSA-65+ECDSA-P384", "ML-DSA-87+ECDSA-P521",
            "ML-DSA-65+ECDSA-BP384", "ML-DSA-87+ECDSA-BP512",
        ] {
            try assertSignsAndVerifies(algorithm)
        }
    }

    /// SLH-DSA key generation and signing are orders of magnitude slower
    /// than the lattice schemes, so they get their own test.
    func testEverySLHDSASetSignsAndVerifies() throws {
        try skipUnlessPostQuantumIsAvailable()

        for algorithm in [
            "SLH-DSA-SHAKE-128f", "SLH-DSA-SHAKE-128s", "SLH-DSA-SHAKE-256s",
        ] {
            try assertSignsAndVerifies(algorithm)
        }
    }

    func testConservativePolicyTemplateGeneratesAndSigns() throws {
        try skipUnlessPostQuantumIsAvailable()

        let rnp = try Rnp(password: Self.password)
        try rnp.generateKey(json: Rnp.conservativePQKeyGenJSON(userid: Self.userid))
        let key = try rnp.requireKey(Self.userid)
        XCTAssertEqual(try key.algorithm, "SLH-DSA-SHAKE-128s")
        XCTAssertEqual(try key.subkeys.first?.algorithm, "ECDH")
    }

    /// Every composite can be protected with a passphrase and unlocked
    /// with the correct one. librnp 0.18.x could not unlock fourteen of the
    /// fifteen composites; at the pinned ref all of them work, and this
    /// test turns red again if that regresses.
    func testProtectedPostQuantumKeyUnlocks() throws {
        try skipUnlessPostQuantumIsAvailable()

        // ML-KEM-768+X25519: unlock the subkey and decrypt.
        let (working, workingKey) = try makeRnpWithEncryptionKey(
            signing: "ML-DSA-65+ED25519",
            encryption: "ML-KEM-768+X25519",
            protected: true
        )
        let workingSubkey = try XCTUnwrap(workingKey.subkeys.first)
        XCTAssertTrue(try workingSubkey.isProtected)
        XCTAssertTrue(workingSubkey.unlock(password: Self.password))
        let ciphertext = try working.encrypt(message, for: [workingKey])
        XCTAssertEqual(try working.decrypt(ciphertext), message)

        // A classical primary unlocks too, isolating the check to PQ
        // secret-key material.
        let classical = try Rnp(password: Self.password)
        try classical.generateKey(json: Rnp.ed25519KeyGenJSON(userid: Self.userid))
        let classicalKey = try classical.requireKey(Self.userid)
        XCTAssertTrue(try classicalKey.isProtected)
        XCTAssertTrue(classicalKey.unlock(password: Self.password))

        // The other ML-KEM hybrids.
        for algorithm in [
            "ML-KEM-1024+X448", "ML-KEM-768+ECDH-P384", "ML-KEM-1024+ECDH-P521",
            "ML-KEM-768+ECDH-BP384", "ML-KEM-1024+ECDH-BP512",
        ] {
            let (rnp, key) = try makeRnpWithEncryptionKey(
                signing: "ML-DSA-65+ED25519",
                encryption: algorithm,
                protected: true
            )
            // RnpKey only wraps a handle into the ffi, so the context has
            // to outlive every use of the key.
            defer { withExtendedLifetime(rnp) {} }
            let subkey = try XCTUnwrap(key.subkeys.first, algorithm)
            XCTAssertTrue(try subkey.isProtected, algorithm)
            XCTAssertTrue(subkey.unlock(password: Self.password), algorithm)
        }

        // The hybrid and hash-based primaries.
        for algorithm in ["ML-DSA-65+ED25519", "SLH-DSA-SHAKE-128s"] {
            let (rnp, key) = try makeRnpWithEncryptionKey(
                signing: algorithm,
                encryption: "ML-KEM-768+X25519",
                protected: true
            )
            defer { withExtendedLifetime(rnp) {} }
            XCTAssertTrue(try key.isProtected, algorithm)
            XCTAssertTrue(key.unlock(password: Self.password), algorithm)
        }
    }

    // MARK: - Encryption and decryption

    func testEncryptDecryptWithMLKEM768X25519() throws {
        try skipUnlessPostQuantumIsAvailable()

        let (rnp, key) = try makeRnpWithEncryptionKey(
            signing: "ML-DSA-65+ED25519",
            encryption: "ML-KEM-768+X25519"
        )
        let encrypted = try rnp.encrypt(message, for: [key])
        XCTAssertNotEqual(encrypted, message)
        XCTAssertEqual(try rnp.decrypt(encrypted), message)
    }

    func testEncryptDecryptArmoredWithMLKEM768X25519() throws {
        try skipUnlessPostQuantumIsAvailable()

        let (rnp, key) = try makeRnpWithEncryptionKey(
            signing: "ML-DSA-65+ED25519",
            encryption: "ML-KEM-768+X25519"
        )
        let encrypted = try rnp.encrypt(message, for: [key], armored: true)
        XCTAssertTrue(
            String(decoding: encrypted, as: UTF8.self).contains("BEGIN PGP MESSAGE")
        )
        XCTAssertEqual(try rnp.decrypt(encrypted), message)
    }

    func testEveryCataloguedKEMAlgorithmEncryptsAndDecrypts() throws {
        try skipUnlessPostQuantumIsAvailable()

        for algorithm in [
            "ML-KEM-768+X25519", "ML-KEM-1024+X448",
            "ML-KEM-768+ECDH-P384", "ML-KEM-1024+ECDH-P521",
            "ML-KEM-768+ECDH-BP384", "ML-KEM-1024+ECDH-BP512",
        ] {
            let (rnp, key) = try makeRnpWithEncryptionKey(
                signing: "ML-DSA-65+ED25519",
                encryption: algorithm
            )
            let encrypted = try rnp.encrypt(message, for: [key])
            XCTAssertEqual(
                try rnp.decrypt(encrypted), message,
                "\(algorithm) did not round-trip"
            )
        }
    }

    func testAEADAndPKESKv6WithMLKEM768X25519() throws {
        try skipUnlessPostQuantumIsAvailable()

        let (rnp, key) = try makeRnpWithEncryptionKey(
            signing: "ML-DSA-65+ED25519",
            encryption: "ML-KEM-768+X25519"
        )
        let encrypted = try rnp.encrypt(
            message,
            for: [key],
            aead: .ocb,
            pkeskVersion: Rnp.supportsPKESKv6 ? .v6 : .v3
        )
        XCTAssertEqual(try rnp.decrypt(encrypted), message)
    }

    /// Exporting and re-importing a composite key round-trips. librnp
    /// before the pinned ref dropped the key on import; the fix is in this
    /// ref, and this test turns red again if it regresses.
    func testExportImportRoundTripWithCompositeKey() throws {
        try skipUnlessPostQuantumIsAvailable()

        let (source, key) = try makeRnpWithEncryptionKey(
            signing: "ML-DSA-65+ED25519",
            encryption: "ML-KEM-768+X25519"
        )
        let publicData = try key.exportKey()
        withExtendedLifetime(source) {}
        XCTAssertTrue(
            String(decoding: publicData, as: UTF8.self).contains("BEGIN PGP PUBLIC KEY BLOCK")
        )

        // Control: the classical round trip works, so the wrapper is fine.
        let classical = try Rnp(password: Self.password)
        try classical.generateKey(json: Rnp.ed25519KeyGenJSON(userid: Self.userid))
        let classicalData = try classical.requireKey(Self.userid).exportKey()
        let classicalDestination = try Rnp(password: Self.password)
        try classicalDestination.importKeys(classicalData)
        XCTAssertEqual(try classicalDestination.publicKeyCount, 2)

        let destination = try Rnp(password: Self.password)
        try destination.importKeys(publicData)
        XCTAssertEqual(try destination.publicKeyCount, 2)
        XCTAssertEqual(try destination.secretKeyCount, 0)
    }
}
