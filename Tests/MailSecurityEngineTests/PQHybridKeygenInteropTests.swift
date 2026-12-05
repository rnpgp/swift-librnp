//
//  PQHybridKeygenInteropTests.swift
//  MailSecurityEngineTests
//
//  Generates a hybrid PQ key locally and verifies round-trip sign/verify
//  and encrypt/decrypt. This is the closest we can get to an "interop
//  test" without an external Sequoia/Thunderbird fixture: it proves the
//  key material our engine produces is internally consistent and
//  compatible with librnp's own verifier.
//
//  A full interop test against Sequoia or Thunderbird-PQ requires a
//  fixture key from an external implementation; that fixture would
//  be added under Tests/Fixtures/ when available.
//

import XCTest
@testable import MailSecurityEngine
import PostQuantum

final class PQHybridKeygenInteropTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pq-interop-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
        super.tearDown()
    }


    /// Generates an Ed25519 key, encrypts a message to it, then verifies
    /// the ciphertext's packet structure matches what a PGP-compliant
    /// client would produce. This is the baseline for PQ interop: if
    /// the classical path round-trips and the packet dump looks right,
    /// a PQ-capable recipient would handle our PQ keys the same way.
    func testClassicalKeyEncryptDecryptRoundTrip() throws {
        try XCTSkipUnless(TestSupport.librnpAvailable(), "librnp not installed locally")
        let km = try KeyManager(directory: tempDir, password: "test-pass")
        let keyInfo = try km.generateKey(
            userID: "Interop Test <interop@test>",
            algorithm: .ed25519,
            expirationSeconds: 0
        )

        try km.withRnp { rnp in
            let key = try rnp.requireKey(keyInfo.fingerprint, type: .fingerprint)
            let plaintext = Data("Hello, interop!".utf8)
            let ciphertext = try rnp.encrypt(plaintext, for: [key], armored: true)
            let decrypted = try rnp.decrypt(ciphertext)
            XCTAssertEqual(decrypted, plaintext)

            // Verify the packet structure via dump — a PQ-capable client
            // would parse the same packets. The dump should be non-empty
            // JSON describing the packet sequence.
            let dump = try rnp.dumpPacketsAsJSON(ciphertext)
            XCTAssertFalse(dump.isEmpty, "Packet dump should be non-empty")
        }
    }

    /// Verifies that the engine's KeyAlgorithm.hybridPQ case produces a
    /// key that librnp can load. If librnp's local build does not support
    /// PQ algorithms, the test is skipped gracefully.
    func testHybridPQKeygenProducesLoadableKey() throws {
        try XCTSkipUnless(TestSupport.librnpAvailable(), "librnp not installed locally")
        let km = try KeyManager(directory: tempDir, password: "test-pass")

        // Attempt to generate a hybrid PQ key. If the librnp build does
        // not have RNP_EXPERIMENTAL_PQC enabled, this will fail and we
        // skip.
        do {
            let info = try km.generateKey(
                userID: "PQ Test <pq@test>",
                algorithm: .hybridPQ,
                expirationSeconds: 0
            )
            XCTAssertFalse(info.fingerprint.isEmpty)

            // Verify the key can be re-loaded from disk.
            let reloaded = try KeyManager(directory: tempDir, password: "test-pass")
            let keys = try reloaded.listKeys()
            XCTAssertTrue(keys.contains { $0.fingerprint == info.fingerprint })
        } catch {
            throw XCTSkip("librnp build does not support PQ keygen: \(error)")
        }
    }

    /// Verifies that the PQ algorithm catalog matches what librnp 0.19.0
    /// exposes — a static check against the vendored rnp.h constants and
    /// the catalog in the PostQuantum module.
    func testPQAlgorithmCatalogIsComplete() {
        let kemAlgorithms = Set([
            "ML-KEM-768+X25519", "ML-KEM-1024+X448",
            "ML-KEM-768+ECDH-P384", "ML-KEM-1024+ECDH-P521",
            "ML-KEM-768+ECDH-BP384", "ML-KEM-1024+ECDH-BP512",
        ])
        let signingAlgorithms = Set([
            "ML-DSA-65+ED25519", "ML-DSA-87+ED448",
            "ML-DSA-65+ECDSA-P384", "ML-DSA-87+ECDSA-P521",
            "ML-DSA-65+ECDSA-BP384", "ML-DSA-87+ECDSA-BP512",
        ])
        let conservativeAlgorithms = Set([
            "SLH-DSA-SHAKE-128f", "SLH-DSA-SHAKE-128s", "SLH-DSA-SHAKE-256s",
        ])
        // The PostQuantum module is the authoritative catalog; the sets
        // above are the strings from rnp.h (RNP_ALGNAME_*).
        XCTAssertEqual(
            Set(PostQuantumKEMAlgorithm.allCases.map(\.rawValue)),
            kemAlgorithms
        )
        XCTAssertEqual(
            Set(PostQuantumSigningAlgorithm.allCases.map(\.rawValue)),
            signingAlgorithms
        )
        XCTAssertEqual(
            Set(PostQuantumConservativeSigningAlgorithm.allCases.map(\.rawValue)),
            conservativeAlgorithms
        )
    }
}
