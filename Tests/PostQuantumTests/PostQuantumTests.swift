//
//  PostQuantumTests.swift
//  PostQuantumTests
//
//  Catalog-level tests. The names and code points are the ones librnp
//  0.19.0 writes (include/repgp/repgp_def.h and include/rnp/rnp.h at the
//  ref pinned in Vendor/SOURCES.md). Integration tests that generate,
//  sign and encrypt with these algorithms live in Tests/RnpTests.
//

import XCTest
@testable import PostQuantum

final class PostQuantumTests: XCTestCase {

    func testKEMCatalogMatchesLibrnpSurface() {
        let expected: Set<String> = [
            "ML-KEM-768+X25519",
            "ML-KEM-1024+X448",
            "ML-KEM-768+ECDH-P384",
            "ML-KEM-1024+ECDH-P521",
            "ML-KEM-768+ECDH-BP384",
            "ML-KEM-1024+ECDH-BP512",
        ]
        let actual = Set(PostQuantumKEMAlgorithm.allCases.map(\.rawValue))
        XCTAssertEqual(actual, expected)
    }

    func testSigningCatalogMatchesLibrnpSurface() {
        let expected: Set<String> = [
            "ML-DSA-65+ED25519",
            "ML-DSA-87+ED448",
            "ML-DSA-65+ECDSA-P384",
            "ML-DSA-87+ECDSA-P521",
            "ML-DSA-65+ECDSA-BP384",
            "ML-DSA-87+ECDSA-BP512",
        ]
        let actual = Set(PostQuantumSigningAlgorithm.allCases.map(\.rawValue))
        XCTAssertEqual(actual, expected)
    }

    func testConservativeCatalogMatchesLibrnpSurface() {
        let expected: Set<String> = [
            "SLH-DSA-SHAKE-128f",
            "SLH-DSA-SHAKE-128s",
            "SLH-DSA-SHAKE-256s",
        ]
        let actual = Set(PostQuantumConservativeSigningAlgorithm.allCases.map(\.rawValue))
        XCTAssertEqual(actual, expected)
    }

    /// The code points are the IETF draft values, 30 to 44. Nothing may
    /// carry one of the experimental numbers librnp 0.18.x used (105 to
    /// 119), because librnp 0.19.0 has no mapping for them.
    func testCodePointsMatchIETFDraftValues() {
        let expected: [PostQuantumAlgorithm: UInt8] = [
            .signing(.mlDsa65Ed25519): 30,
            .signing(.mlDsa87Ed448): 31,
            .conservativeSigning(.slhDsaShake128s): 32,
            .conservativeSigning(.slhDsaShake128f): 33,
            .conservativeSigning(.slhDsaShake256s): 34,
            .kem(.mlKem768X25519): 35,
            .kem(.mlKem1024X448): 36,
            .kem(.mlKem768P384): 37,
            .kem(.mlKem1024P521): 38,
            .kem(.mlKem768BP384): 39,
            .kem(.mlKem1024BP512): 40,
            .signing(.mlDsa65P384): 41,
            .signing(.mlDsa87P521): 42,
            .signing(.mlDsa65BP384): 43,
            .signing(.mlDsa87BP512): 44,
        ]
        XCTAssertEqual(expected.count, PostQuantumAlgorithm.allCases.count)
        for algorithm in PostQuantumAlgorithm.allCases {
            XCTAssertEqual(algorithm.codePoint, expected[algorithm], algorithm.name)
        }
    }

    func testCodePointsAreUnique() {
        let points = PostQuantumAlgorithm.allCases.map(\.codePoint)
        XCTAssertEqual(points.count, Set(points).count)
    }

    /// The names librnp 0.18.1 announced are gone and must not resurface:
    /// librnp 0.19.0 rejects them at key generation.
    func testRemoved0181NamesAreAbsent() {
        let removed = [
            "ML-KEM-768+ECDH-P256",
            "ML-KEM-1024+ECDH-P384",
            "ML-KEM-768+ECDH-BP256",
            "ML-KEM-1024+ECDH-BP384",
            "ML-DSA-65+ECDSA-P256",
            "ML-DSA-87+ECDSA-P384",
            "ML-DSA-65+ECDSA-BP256",
            "ML-DSA-87+ECDSA-BP384",
            "SLH-DSA-SHA2",
            "SLH-DSA-SHAKE",
        ]
        let catalogued = Set(PostQuantumAlgorithm.allCases.map(\.name))
        for name in removed {
            XCTAssertFalse(catalogued.contains(name), "\(name) was removed in librnp 0.19.0")
            XCTAssertNil(PostQuantumAlgorithm.named(name))
        }
    }

    func testNamedLooksUpEveryCatalogEntry() {
        for algorithm in PostQuantumAlgorithm.allCases {
            XCTAssertEqual(PostQuantumAlgorithm.named(algorithm.name), algorithm)
        }
    }

    func testOnlyKEMHybridsCanEncrypt() {
        for algorithm in PostQuantumAlgorithm.allCases {
            XCTAssertEqual(algorithm.canEncrypt, algorithm.name.hasPrefix("ML-KEM"))
            XCTAssertEqual(algorithm.canSign, !algorithm.canEncrypt)
        }
    }

    func testHybridPolicySelectsRecommendedAlgorithms() {
        XCTAssertEqual(PostQuantumPolicy.hybrid.signingAlgorithm, .mlDsa65Ed25519)
        XCTAssertEqual(PostQuantumPolicy.hybrid.kemAlgorithm, .mlKem768X25519)
    }

    func testClassicalPolicySelectsNoPQAlgorithms() {
        XCTAssertNil(PostQuantumPolicy.classical.signingAlgorithm)
        XCTAssertNil(PostQuantumPolicy.classical.kemAlgorithm)
        XCTAssertNil(PostQuantumPolicy.classical.conservativeSigningAlgorithm)
    }

    func testConservativePolicySelectsSLHDSA() {
        XCTAssertEqual(
            PostQuantumPolicy.conservative.conservativeSigningAlgorithm,
            .slhDsaShake128s
        )
        // Conservative still has no PQ KEM because librnp doesn't expose one.
        XCTAssertNil(PostQuantumPolicy.conservative.kemAlgorithm)
        XCTAssertNil(PostQuantumPolicy.conservative.signingAlgorithm)
    }

    func testSecurityStrengthsAreSane() {
        for algorithm in PostQuantumAlgorithm.allCases {
            XCTAssertTrue([128, 192, 256].contains(algorithm.securityStrength), algorithm.name)
        }
    }
}
