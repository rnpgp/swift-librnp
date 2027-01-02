//
//  ConformanceOperations.swift
//  ConformanceTests
//
//  Manifest operation implementations for the conformance runner.
//

import Foundation
import Librnp

// MARK: - Operations

extension ConformanceRunner {
    func runParseCertificate(_ testCase: ConformanceCase) throws {
        let id = testCase.id
        let certificate = try requireData(testCase.certificate, "certificate", id)
        let rnp = try Rnp(password: "")
        if testCase.expectError == true {
            try runInvalidCertificate(testCase, rnp: rnp, certificate: certificate)
            return
        }
        let key = try importCertificateKey(testCase, rnp: rnp, certificate: certificate)
        try checkCertificateMetadata(key, expect: testCase.expect, id: id)
    }

    /// Rejection path for malformed certificates. Uses the strict keyring
    /// loader rather than Rnp.importKeys, whose permissive flag makes
    /// librnp 0.19.0-rc.1 loop forever on non-key input (fixed upstream).
    private func runInvalidCertificate(
        _ testCase: ConformanceCase,
        rnp: Rnp,
        certificate: Data
    ) throws {
        do {
            try rnp.loadKeys(certificate, public: true, secret: false)
        } catch {
            // librnp rejected the certificate, as expected.
            return
        }
        let imported = try rnp.publicKeyCount
        guard imported == 0 else {
            throw ConformanceFailure("\(testCase.id): invalid certificate was accepted")
        }
    }

    func runVerifyDetached(_ testCase: ConformanceCase) throws {
        let id = testCase.id
        let data = try requireData(testCase.data, "data", id)
        let signature = try requireData(testCase.signature, "signature", id)
        let rnp = try Rnp(password: "")
        let fingerprints = try loadKeys(rnp, testCase.certificate, "certificate", id)
        guard !fingerprints.isEmpty else {
            throw ConformanceFailure("\(id): certificate imported no keys")
        }
        let expectedValid = testCase.expect?.valid ?? false
        do {
            let verification = try rnp.verifyDetachedDetailed(signature: signature, data: data)
            if expectedValid {
                try requireValidSignature(
                    verification,
                    expectedFingerprint: testCase.expect?.signerFingerprint,
                    id: id
                )
            } else if verification.hasValidSignature {
                throw ConformanceFailure(
                    "\(id): signature verified but was expected to be rejected"
                )
            }
        } catch let failure as ConformanceFailure {
            throw failure
        } catch {
            if expectedValid {
                throw ConformanceFailure("\(id): verification failed: \(error)")
            }
            // A rejected signature may surface as a librnp error.
        }
    }

    func runSignDetachedRoundtrip(_ testCase: ConformanceCase) throws {
        let id = testCase.id
        let data = try requireData(testCase.data, "data", id)
        let signer = try Rnp(password: "")
        let key = try loadSecretKey(signer, testCase.secretKey, id)
        let expectedFingerprint = try testCase.expect?.signerFingerprint ?? key.fingerprint
        let signature: Data
        do {
            signature = try signer.signDetached(data, with: key)
        } catch {
            throw ConformanceFailure("\(id): signing failed: \(error)")
        }
        guard !signature.isEmpty else {
            throw ConformanceFailure("\(id): signing produced an empty signature")
        }
        let verifier = try Rnp(password: "")
        let fingerprints = try loadKeys(verifier, testCase.certificate, "certificate", id)
        guard !fingerprints.isEmpty else {
            throw ConformanceFailure("\(id): certificate imported no keys")
        }
        let verification: RnpVerification
        do {
            verification = try verifier.verifyDetachedDetailed(signature: signature, data: data)
        } catch {
            throw ConformanceFailure("\(id): round-trip verification failed: \(error)")
        }
        try requireValidSignature(
            verification,
            expectedFingerprint: expectedFingerprint,
            id: id
        )
    }

    func runEncryptDecryptRoundtrip(_ testCase: ConformanceCase) throws {
        let id = testCase.id
        let data = try requireData(testCase.data, "data", id)
        let expected = try expectedPlaintext(testCase)
        let encryptor = try Rnp(password: "")
        let recipient = try loadPrimaryKey(encryptor, testCase.certificate, "certificate", id)

        // Version 6 recipients use PKESK v6 with SEIPD v2 AEAD.
        let aead: Rnp.EncryptAEAD
        let pkeskVersion: Rnp.EncryptPKESKVersion
        if try recipient.version >= 6 {
            guard Rnp.supportsPKESKv6 else {
                throw ConformanceSkip("\(id): v6 encryption requires PKESK v6 support")
            }
            guard Rnp.supportsFeature(.aeadAlgorithm, "OCB") else {
                throw ConformanceSkip("\(id): v6 encryption requires AEAD-OCB support")
            }
            aead = .ocb
            pkeskVersion = .v6
        } else {
            aead = .none
            pkeskVersion = .v3
        }
        let ciphertext: Data
        do {
            ciphertext = try encryptor.encrypt(
                data,
                for: [recipient],
                cipher: "AES256",
                hash: "SHA256",
                aead: aead,
                pkeskVersion: pkeskVersion
            )
        } catch {
            throw ConformanceFailure("\(id): encryption failed: \(error)")
        }
        let decryptor = try Rnp(password: "")
        _ = try loadSecretKey(decryptor, testCase.secretKey, id)
        let decrypted: Data
        do {
            decrypted = try decryptor.decrypt(ciphertext)
        } catch {
            throw ConformanceFailure("\(id): decryption failed: \(error)")
        }
        try assertPlaintext(decrypted, expected: expected, id: id)
    }

    func runDecrypt(_ testCase: ConformanceCase) throws {
        let id = testCase.id
        let ciphertext = try requireData(testCase.ciphertext, "ciphertext", id)
        let rnp = try Rnp(password: "")
        _ = try loadSecretKey(rnp, testCase.secretKey, id)
        if testCase.expectError == true {
            do {
                _ = try rnp.decrypt(ciphertext)
            } catch {
                return
            }
            throw ConformanceFailure("\(id): invalid ciphertext decrypted successfully")
        }
        let expected = try expectedPlaintext(testCase)
        let decrypted: Data
        do {
            decrypted = try rnp.decrypt(ciphertext)
        } catch {
            throw ConformanceFailure("\(id): decryption failed: \(error)")
        }
        try assertPlaintext(decrypted, expected: expected, id: id)
    }

    func runVerifyReceipt(_ testCase: ConformanceCase) throws {
        let id = testCase.id
        let receipt = try requireData(testCase.receipt, "receipt", id)
        let signature = try requireData(testCase.signature, "signature", id)
        let rnp = try Rnp(password: "")
        let fingerprints = try loadKeys(rnp, testCase.certificate, "certificate", id)
        guard !fingerprints.isEmpty else {
            throw ConformanceFailure("\(id): certificate imported no keys")
        }
        let verification: RnpVerification
        do {
            verification = try rnp.verifyDetachedDetailed(signature: signature, data: receipt)
        } catch {
            throw ConformanceFailure("\(id): receipt signature verification failed: \(error)")
        }
        try requireValidSignature(
            verification,
            expectedFingerprint: testCase.expect?.signerFingerprint,
            id: id
        )
        guard let text = String(data: receipt, encoding: .utf8) else {
            throw ConformanceFailure("\(id): receipt is not valid UTF-8")
        }
        for required in testCase.expect?.contains ?? [] {
            guard text.contains(required) else {
                throw ConformanceFailure("\(id): receipt is missing \(required)")
            }
        }
    }

    func runPolicyOverride(_ testCase: ConformanceCase) throws {
        let id = testCase.id
        guard let rule = testCase.rule else {
            throw ConformanceFailure("\(id): manifest case has no rule")
        }
        let data = try requireData(testCase.data, "data", id)
        let signature = try requireData(testCase.signature, "signature", id)
        try assertRejectedByDefault(testCase, data: data, signature: signature)

        let feature = try ruleFeatureType(rule.type, id: id)
        let level = try ruleLevel(rule.level, id: id)
        let rnp = try Rnp(password: "")
        let fingerprints = try loadKeys(rnp, testCase.certificate, "certificate", id)
        guard !fingerprints.isEmpty else {
            throw ConformanceFailure("\(id): certificate imported no keys")
        }
        try addSecurityRule(
            rnp,
            rule: rule,
            feature: feature,
            level: level,
            id: id
        )
        try checkEffectiveRule(
            rnp,
            rule: rule,
            feature: feature,
            level: level,
            id: id
        )
        try verifyAfterOverride(
            rnp,
            testCase: testCase,
            data: data,
            signature: signature
        )
    }

    private func assertPlaintext(_ actual: Data, expected: Data, id: String) throws {
        guard actual == expected else {
            throw ConformanceFailure(
                "\(id): decrypted plaintext mismatch "
                    + "(got \(actual.count) bytes, expected \(expected.count))"
            )
        }
    }

    private func assertRejectedByDefault(
        _ testCase: ConformanceCase,
        data: Data,
        signature: Data
    ) throws {
        let id = testCase.id
        let rnp = try Rnp(password: "")
        let fingerprints = try loadKeys(rnp, testCase.certificate, "certificate", id)
        guard !fingerprints.isEmpty else {
            throw ConformanceFailure("\(id): certificate imported no keys")
        }
        do {
            let verification = try rnp.verifyDetachedDetailed(
                signature: signature,
                data: data
            )
            guard !verification.hasValidSignature else {
                throw ConformanceFailure(
                    "\(id): signature verified before the override rule was added"
                )
            }
        } catch let failure as ConformanceFailure {
            throw failure
        } catch {
            // Rejected by the default profile via a librnp error, as expected.
        }
    }

    private func addSecurityRule(
        _ rnp: Rnp,
        rule: ConformanceManifest.Rule,
        feature: RnpFeatureType,
        level: RnpSecurityLevel,
        id: String
    ) throws {
        var flags: RnpSecurityRuleFlags = []
        if rule.`override` {
            flags.insert(.override)
        }
        do {
            try rnp.addSecurityRule(
                type: feature,
                name: rule.name,
                level: level,
                flags: flags,
                from: 0
            )
        } catch {
            throw ConformanceFailure("\(id): adding security rule failed: \(error)")
        }
    }

    private func checkEffectiveRule(
        _ rnp: Rnp,
        rule: ConformanceManifest.Rule,
        feature: RnpFeatureType,
        level: RnpSecurityLevel,
        id: String
    ) throws {
        let effective: RnpSecurityRuleState
        do {
            effective = try rnp.securityRule(type: feature, name: rule.name)
        } catch {
            throw ConformanceFailure("\(id): querying the security rule failed: \(error)")
        }
        guard effective.level == level else {
            let actual = effective.level.rawValue
            let wanted = level.rawValue
            throw ConformanceFailure(
                "\(id): effective rule level \(actual) != expected \(wanted)"
            )
        }
        if rule.`override`, !effective.flags.contains(.override) {
            throw ConformanceFailure(
                "\(id): effective rule does not carry the override flag"
            )
        }
    }

    private func verifyAfterOverride(
        _ rnp: Rnp,
        testCase: ConformanceCase,
        data: Data,
        signature: Data
    ) throws {
        let verification: RnpVerification
        do {
            verification = try rnp.verifyDetachedDetailed(signature: signature, data: data)
        } catch {
            throw ConformanceFailure(
                "\(testCase.id): verification failed after override: \(error)"
            )
        }
        try requireValidSignature(
            verification,
            expectedFingerprint: testCase.expect?.signerFingerprint,
            id: testCase.id
        )
    }
}
