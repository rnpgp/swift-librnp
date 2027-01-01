//
//  ConformanceRunner.swift
//  ConformanceTests
//
//  Manifest-driven runner for the shared cross-binding conformance corpus
//  (conformance/v1). Kept free of XCTest so the XCTest wrapper and local
//  probes exercise the same logic.
//

import Foundation
import Librnp

/// Decoded `conformance/v1/manifest.json`.
struct ConformanceManifest: Decodable {
    struct Operation: Decodable {
        let id: String
        let description: String
    }

    struct Rule: Decodable {
        let type: String
        let name: String
        let level: String
        let `override`: Bool
    }

    struct Expectation: Decodable {
        let fingerprint: String?
        let version: Int?
        let algorithm: String?
        let userid: String?
        let subkeyAlgorithms: [String]?
        let valid: Bool?
        let signerFingerprint: String?
        let contains: [String]?
        let plaintext: String?
    }

    struct ConformanceCase: Decodable {
        let id: String
        let operation: String
        let capabilities: [String]?
        let certificate: String?
        let secretKey: String?
        let data: String?
        let signature: String?
        let ciphertext: String?
        let receipt: String?
        let rule: Rule?
        let expect: Expectation?
        let expectError: Bool?
    }

    let version: Int
    let description: String
    let plaintext: String
    let operations: [Operation]
    let cases: [ConformanceCase]
}

typealias ConformanceCase = ConformanceManifest.ConformanceCase

/// Outcome of one manifest case.
enum ConformanceOutcome: Equatable {
    case passed
    case failed(String)
    case skipped(String)
}

/// A case expectation did not match.
struct ConformanceFailure: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// A case cannot run against the linked librnp at runtime.
struct ConformanceSkip: Error {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}

/// Locates and reads the checked-in `conformance/v1` corpus.
struct ConformanceCorpus {
    let root: URL

    /// Walks up from the source file until `conformance/v1/manifest.json`
    /// is found, falling back to the current working directory.
    static func locate(
        from file: String = #filePath,
        fileManager: FileManager = .default
    ) throws -> ConformanceCorpus {
        let relativeManifest = "conformance/v1/manifest.json"
        var directory = URL(fileURLWithPath: file).deletingLastPathComponent()
        while true {
            let manifest = directory.appendingPathComponent(relativeManifest)
            if fileManager.fileExists(atPath: manifest.path) {
                return ConformanceCorpus(
                    root: directory.appendingPathComponent("conformance/v1", isDirectory: true)
                )
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path {
                break
            }
            directory = parent
        }
        let workingDirectory = URL(
            fileURLWithPath: fileManager.currentDirectoryPath,
            isDirectory: true
        )
        let fallback = workingDirectory.appendingPathComponent(relativeManifest)
        if fileManager.fileExists(atPath: fallback.path) {
            return ConformanceCorpus(
                root: workingDirectory.appendingPathComponent("conformance/v1", isDirectory: true)
            )
        }
        throw ConformanceFailure(
            "conformance/v1/manifest.json not found walking up from \(file)"
        )
    }

    func loadManifest() throws -> ConformanceManifest {
        let url = root.appendingPathComponent("manifest.json")
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ConformanceFailure("cannot read \(url.path): \(error)")
        }
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(ConformanceManifest.self, from: data)
        } catch {
            throw ConformanceFailure("cannot decode \(url.path): \(error)")
        }
    }

    func read(_ relativePath: String) throws -> Data {
        let url = root.appendingPathComponent(relativePath)
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ConformanceFailure("cannot read corpus file \(relativePath): \(error)")
        }
    }
}

/// Executes conformance corpus cases through the high-level Librnp API.
struct ConformanceRunner {
    static let supportedOperations: Set<String> = [
        "parse_certificate",
        "verify_detached",
        "sign_detached_roundtrip",
        "encrypt_decrypt_roundtrip",
        "decrypt",
        "verify_receipt",
        "policy_override"
    ]

    let corpus: ConformanceCorpus
    let manifest: ConformanceManifest

    init(corpus: ConformanceCorpus) throws {
        self.corpus = corpus
        let manifest = try corpus.loadManifest()
        guard manifest.version == 1 else {
            let version = manifest.version
            throw ConformanceFailure(
                "unsupported conformance corpus version \(version); runner supports version 1"
            )
        }
        self.manifest = manifest
    }

    func cases(for operation: String) -> [ConformanceCase] {
        manifest.cases.filter { $0.operation == operation }
    }

    /// Runtime availability of a manifest capability tag.
    static func unsupportedCapabilityReason(_ capability: String) -> String? {
        switch capability {
        case "crypto-refresh":
            return Rnp.supportsPKESKv6
                ? nil
                : "linked librnp does not export PKESK v6 (crypto-refresh)"
        case "pqc":
            return Rnp.hasPostQuantumSupport
                ? nil
                : "linked librnp does not carry the post-quantum composites"
        case "aead":
            return Rnp.supportsFeature(.aeadAlgorithm, "OCB")
                ? nil
                : "linked librnp does not support AEAD-OCB"
        case "security-rules":
            do {
                let rnp = try Rnp(password: "")
                _ = try rnp.securityRuleCount()
                return nil
            } catch {
                return "linked librnp security-rule API unavailable: \(error)"
            }
        default:
            return "unknown capability tag '\(capability)'"
        }
    }

    /// Runtime probe for the standalone Ed448/X448 operations the classical
    /// v6 fixtures depend on. librnp 0.19.0-rc.1 parses those keys but cannot
    /// verify Ed448 signatures or encrypt to X448 subkeys (fixed in
    /// 0.19.0-rc.2, rnp#2648/#2649), so affected cases skip visibly there.
    static let supportsClassicalCryptoRefresh: Bool = {
        guard let rnp = try? Rnp(password: "") else {
            return false
        }
        let message = Data("conformance probe".utf8)
        let userid = "Conformance probe <probe@conformance.rnp>"
        let json = """
        {
            "primary": {
                "type": "ED448",
                "userid": "\(userid)",
                "usage": ["sign"],
                "expiration": 0
            }
        }
        """
        do {
            try rnp.generateKey(json: json)
            let key = try rnp.requireKey(userid)
            let signature = try rnp.signDetached(message, with: key)
            let verification = try rnp.verifyDetachedDetailed(
                signature: signature,
                data: message
            )
            return verification.hasValidSignature
        } catch {
            return false
        }
    }()

    /// Runs one manifest case, mapping unsupported cases to a visible skip.
    func evaluate(_ testCase: ConformanceCase) -> ConformanceOutcome {
        guard Self.supportedOperations.contains(testCase.operation) else {
            return .skipped("operation '\(testCase.operation)' is not supported")
        }
        for capability in testCase.capabilities ?? [] {
            if let reason = Self.unsupportedCapabilityReason(capability) {
                return .skipped("capability '\(capability)' is not supported: \(reason)")
            }
        }
        if let reason = classicalCurveSkipReason(for: testCase) {
            return .skipped(reason)
        }
        do {
            try execute(testCase)
            return .passed
        } catch let skip as ConformanceSkip {
            return .skipped(skip.reason)
        } catch let failure as ConformanceFailure {
            return .failed(failure.message)
        } catch {
            return .failed("unexpected error: \(error)")
        }
    }

    private func classicalCurveSkipReason(for testCase: ConformanceCase) -> String? {
        guard !Self.supportsClassicalCryptoRefresh else {
            return nil
        }
        let algorithms = fixtureAlgorithms(for: testCase)
        guard algorithms.contains("ED448") || algorithms.contains("X448") else {
            return nil
        }
        return "linked librnp cannot process Ed448/X448 keys "
            + "(fixed in librnp 0.19.0-rc.2; the linked framework is older)"
    }

    /// Key algorithms present in a case's certificate or secret key
    /// fixtures, used for runtime capability checks only.
    private func fixtureAlgorithms(for testCase: ConformanceCase) -> Set<String> {
        if testCase.operation == "parse_certificate" {
            var algorithms = Set<String>()
            if let algorithm = testCase.expect?.algorithm {
                algorithms.insert(algorithm.uppercased())
            }
            for algorithm in testCase.expect?.subkeyAlgorithms ?? [] {
                algorithms.insert(algorithm.uppercased())
            }
            return algorithms
        }
        guard testCase.expectError != true else {
            return []
        }
        var algorithms = Set<String>()
        let paths = [testCase.certificate, testCase.secretKey].compactMap { $0 }
        for path in paths {
            guard let data = try? corpus.read(path),
                  let rnp = try? Rnp(password: ""),
                  let fingerprints = try? importFingerprints(rnp, data: data),
                  let fingerprint = fingerprints.first,
                  let key = try? rnp.locateKey(fingerprint, type: .fingerprint)
            else {
                continue
            }
            if let algorithm = try? key.algorithm {
                algorithms.insert(algorithm.uppercased())
            }
            if let subkeys = try? key.subkeys {
                for subkey in subkeys {
                    if let algorithm = try? subkey.algorithm {
                        algorithms.insert(algorithm.uppercased())
                    }
                }
            }
        }
        return algorithms
    }

    private func execute(_ testCase: ConformanceCase) throws {
        switch testCase.operation {
        case "parse_certificate":
            try runParseCertificate(testCase)
        case "verify_detached":
            try runVerifyDetached(testCase)
        case "sign_detached_roundtrip":
            try runSignDetachedRoundtrip(testCase)
        case "encrypt_decrypt_roundtrip":
            try runEncryptDecryptRoundtrip(testCase)
        case "decrypt":
            try runDecrypt(testCase)
        case "verify_receipt":
            try runVerifyReceipt(testCase)
        case "policy_override":
            try runPolicyOverride(testCase)
        default:
            throw ConformanceFailure("\(testCase.id): unhandled operation '\(testCase.operation)'")
        }
    }
}
