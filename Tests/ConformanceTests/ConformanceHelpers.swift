//
//  ConformanceHelpers.swift
//  ConformanceTests
//
//  Corpus file access, key import, and shared assertions for the
//  conformance runner.
//

import Foundation
import Librnp

// MARK: - Corpus helpers

extension ConformanceRunner {
    func requireData(
        _ path: String?,
        _ label: String,
        _ id: String
    ) throws -> Data {
        guard let path else {
            throw ConformanceFailure("\(id): manifest case has no \(label)")
        }
        do {
            return try corpus.read(path)
        } catch let failure as ConformanceFailure {
            throw ConformanceFailure("\(id): \(failure.message)")
        }
    }

    func expectedPlaintext(_ testCase: ConformanceCase) throws -> Data {
        let path = testCase.expect?.plaintext ?? manifest.plaintext
        return try requireData(path, "expected plaintext", testCase.id)
    }

    func importFingerprints(_ rnp: Rnp, data: Data) throws -> [String] {
        let json = try rnp.importKeys(data)
        guard let jsonData = json.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let keys = object["keys"] as? [[String: Any]]
        else {
            throw ConformanceFailure("unexpected key import result: \(json)")
        }
        return keys.compactMap { $0["fingerprint"] as? String }
    }

    func loadKeys(
        _ rnp: Rnp,
        _ path: String?,
        _ label: String,
        _ id: String
    ) throws -> [String] {
        let data = try requireData(path, label, id)
        do {
            return try importFingerprints(rnp, data: data)
        } catch let failure as ConformanceFailure {
            throw ConformanceFailure("\(id): \(label) import failed: \(failure.message)")
        } catch {
            throw ConformanceFailure("\(id): \(label) import failed: \(error)")
        }
    }

    func loadPrimaryKey(
        _ rnp: Rnp,
        _ path: String?,
        _ label: String,
        _ id: String
    ) throws -> RnpKey {
        let fingerprints = try loadKeys(rnp, path, label, id)
        guard let primaryFingerprint = fingerprints.first else {
            throw ConformanceFailure("\(id): \(label) file imported no keys")
        }
        guard let key = try rnp.locateKey(primaryFingerprint, type: .fingerprint) else {
            throw ConformanceFailure(
                "\(id): imported key \(primaryFingerprint) could not be located"
            )
        }
        return key
    }

    func loadSecretKey(
        _ rnp: Rnp,
        _ path: String?,
        _ id: String
    ) throws -> RnpKey {
        let key = try loadPrimaryKey(rnp, path, "secret key", id)
        guard try key.hasSecret else {
            throw ConformanceFailure("\(id): imported secret key has no secret material")
        }
        return key
    }

    func assertFingerprint(
        _ actual: String?,
        _ expected: String,
        _ label: String,
        _ id: String
    ) throws {
        guard let actual, !actual.isEmpty else {
            throw ConformanceFailure("\(id): \(label) missing; expected \(expected)")
        }
        guard actual.uppercased() == expected.uppercased() else {
            throw ConformanceFailure("\(id): \(label) \(actual) != expected \(expected)")
        }
    }

    func requireValidSignature(
        _ verification: RnpVerification,
        expectedFingerprint: String?,
        id: String
    ) throws {
        guard let signature = verification.signatures.first(where: { $0.status == .valid }) else {
            let statuses = verification.signatures
                .map { "\($0.status.rawValue)(\($0.fingerprint ?? "unknown"))" }
                .joined(separator: ", ")
            throw ConformanceFailure(
                "\(id): no valid signature (found: \(statuses.isEmpty ? "none" : statuses))"
            )
        }
        if let expectedFingerprint {
            try assertFingerprint(
                signature.fingerprint,
                expectedFingerprint,
                "signer fingerprint",
                id
            )
        }
    }

    func importCertificateKey(
        _ testCase: ConformanceCase,
        rnp: Rnp,
        certificate: Data
    ) throws -> RnpKey {
        let id = testCase.id
        let fingerprints: [String]
        do {
            fingerprints = try importFingerprints(rnp, data: certificate)
        } catch let failure as ConformanceFailure {
            throw ConformanceFailure("\(id): certificate import failed: \(failure.message)")
        } catch {
            throw ConformanceFailure("\(id): certificate import failed: \(error)")
        }
        guard let primaryFingerprint = fingerprints.first else {
            throw ConformanceFailure("\(id): certificate imported no keys")
        }
        guard let key = try rnp.locateKey(primaryFingerprint, type: .fingerprint) else {
            throw ConformanceFailure(
                "\(id): imported key \(primaryFingerprint) could not be located"
            )
        }
        return key
    }

    func checkCertificateMetadata(
        _ key: RnpKey,
        expect: ConformanceManifest.Expectation?,
        id: String
    ) throws {
        if let expected = expect?.fingerprint {
            try assertFingerprint(try key.fingerprint, expected, "fingerprint", id)
        }
        if let expected = expect?.version {
            try checkVersion(try key.version, expected: expected, id: id)
        }
        if let expected = expect?.algorithm {
            try checkAlgorithm(try key.algorithm, expected: expected, id: id)
        }
        if let expected = expect?.userid {
            try checkUserID(try key.userIDs, expected: expected, id: id)
        }
        if let expected = expect?.subkeyAlgorithms {
            let actual = try key.subkeys.map { try $0.algorithm }
            try checkSubkeyAlgorithms(actual, expected: expected, id: id)
        }
    }

    private func checkVersion(_ actual: Int, expected: Int, id: String) throws {
        guard actual == expected else {
            throw ConformanceFailure("\(id): version \(actual) != expected \(expected)")
        }
    }

    private func checkAlgorithm(_ actual: String, expected: String, id: String) throws {
        guard actual == expected else {
            throw ConformanceFailure("\(id): algorithm \(actual) != expected \(expected)")
        }
    }

    private func checkUserID(_ actual: [String], expected: String, id: String) throws {
        guard actual.contains(expected) else {
            throw ConformanceFailure(
                "\(id): user ID \(expected) not found (have: \(actual.joined(separator: ", ")))"
            )
        }
    }

    private func checkSubkeyAlgorithms(
        _ actual: [String],
        expected: [String],
        id: String
    ) throws {
        guard actual == expected else {
            throw ConformanceFailure(
                "\(id): subkey algorithms \(actual) != expected \(expected)"
            )
        }
    }

    func ruleFeatureType(_ name: String, id: String) throws -> RnpFeatureType {
        switch name.lowercased() {
        case "hash algorithm", "hash":
            return .hashAlgorithm
        case "symmetric algorithm", "symmetric":
            return .symmetricAlgorithm
        case "public key algorithm", "public-key":
            return .publicKeyAlgorithm
        case "aead algorithm":
            return .aeadAlgorithm
        case "protection mode":
            return .protectionMode
        case "compression algorithm":
            return .compressionAlgorithm
        case "elliptic curve":
            return .ellipticCurve
        default:
            throw ConformanceFailure("\(id): unsupported rule type '\(name)'")
        }
    }

    func ruleLevel(_ name: String, id: String) throws -> RnpSecurityLevel {
        switch name.lowercased() {
        case "prohibited":
            return .prohibited
        case "insecure":
            return .insecure
        case "default":
            return .default
        default:
            throw ConformanceFailure("\(id): unsupported rule level '\(name)'")
        }
    }
}
