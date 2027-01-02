//
//  ConformanceTests.swift
//  ConformanceTests
//
//  Runs the shared cross-binding OpenPGP conformance corpus
//  (conformance/v1) as part of the normal test suite. See
//  conformance/README.md for the manifest protocol.
//

import XCTest
@testable import Librnp

final class ConformanceTests: XCTestCase {
    private var runner: ConformanceRunner!

    override func setUpWithError() throws {
        let corpus = try ConformanceCorpus.locate()
        runner = try ConformanceRunner(corpus: corpus)
    }

    func testManifestVersionAndOperations() throws {
        XCTAssertEqual(runner.manifest.version, 1)
        XCTAssertFalse(runner.manifest.cases.isEmpty)
        let declared = Set(runner.manifest.operations.map(\.id))
        for testCase in runner.manifest.cases {
            XCTAssertTrue(
                declared.contains(testCase.operation),
                "\(testCase.id): operation \(testCase.operation) is not declared"
            )
            XCTAssertTrue(
                ConformanceRunner.supportedOperations.contains(testCase.operation),
                "\(testCase.id): operation \(testCase.operation) is not implemented"
            )
        }
    }

    func testParseCertificate() throws {
        try runOperation("parse_certificate")
    }

    func testVerifyDetached() throws {
        try runOperation("verify_detached")
    }

    func testSignDetachedRoundtrip() throws {
        try runOperation("sign_detached_roundtrip")
    }

    func testEncryptDecryptRoundtrip() throws {
        try runOperation("encrypt_decrypt_roundtrip")
    }

    func testDecrypt() throws {
        try runOperation("decrypt")
    }

    func testVerifyReceipt() throws {
        try runOperation("verify_receipt")
    }

    func testPolicyOverride() throws {
        try runOperation("policy_override")
    }

    private struct OperationResult {
        let operation: String
        let total: Int
        var passed: [String] = []
        var skipped: [String] = []
        var failures: [String] = []
    }

    private func runOperation(
        _ operation: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let cases = runner.cases(for: operation)
        if cases.isEmpty {
            let version = runner.manifest.version
            throw XCTSkip("no \(operation) cases in conformance corpus v\(version)")
        }
        var result = OperationResult(operation: operation, total: cases.count)
        for testCase in cases {
            collect(runner.evaluate(testCase), for: testCase, into: &result)
        }
        try finishOperation(result, file: file, line: line)
    }

    private func collect(
        _ outcome: ConformanceOutcome,
        for testCase: ConformanceCase,
        into result: inout OperationResult
    ) {
        switch outcome {
        case .passed:
            result.passed.append(testCase.id)
            print("PASS \(testCase.id)")
        case .skipped(let reason):
            result.skipped.append("\(testCase.id): \(reason)")
            print("SKIP \(testCase.id): \(reason)")
            XCTContext.runActivity(named: "SKIP \(testCase.id): \(reason)") { _ in }
        case .failed(let message):
            result.failures.append("\(testCase.id): \(message)")
            print("FAIL \(testCase.id): \(message)")
        }
    }

    private func finishOperation(
        _ result: OperationResult,
        file: StaticString,
        line: UInt
    ) throws {
        let operation = result.operation
        if result.passed.isEmpty, result.failures.isEmpty, !result.skipped.isEmpty {
            let reasons = result.skipped.joined(separator: "; ")
            throw XCTSkip("all \(operation) cases skipped: \(reasons)")
        }
        XCTAssertTrue(
            result.failures.isEmpty,
            "conformance failures:\n" + result.failures.joined(separator: "\n"),
            file: file,
            line: line
        )
        XCTAssertFalse(
            result.passed.isEmpty,
            "no \(operation) conformance cases ran",
            file: file,
            line: line
        )
        XCTAssertEqual(
            result.passed.count + result.skipped.count + result.failures.count,
            result.total,
            "case accounting mismatch for \(operation)",
            file: file,
            line: line
        )
        if !result.skipped.isEmpty {
            let summary = "\(result.skipped.count)/\(result.total) \(operation) cases skipped: "
                + result.skipped.joined(separator: "; ")
            print("SKIP \(operation): \(summary)")
            XCTContext.runActivity(named: "SKIP \(operation): \(summary)") { _ in }
        }
    }
}
