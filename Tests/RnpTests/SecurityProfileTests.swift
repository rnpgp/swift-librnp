//
//  SecurityProfileTests.swift
//  swift-rnp
//
//  Tests for the security-profile wrapper against the linked librnp.
//

import XCTest
@testable import Librnp

final class SecurityProfileTests: XCTestCase {
    func testDefaultRuleEnumeration() throws {
        let rnp = try Rnp(password: "password")
        let count = try rnp.securityRuleCount()
        XCTAssertGreaterThan(count, 0)
        let rules = try rnp.securityRules()
        XCTAssertEqual(rules.count, count)
        for (index, rule) in rules.enumerated() {
            XCTAssertEqual(try rnp.securityRule(at: index), rule)
        }
        XCTAssertTrue(rules.contains {
            $0.type == .hashAlgorithm && $0.name == "SHA1" && $0.level == .insecure
        })
        XCTAssertThrowsError(try rnp.securityRule(at: count))
    }

    func testAddAndRemoveRule() throws {
        let rnp = try Rnp(password: "password")
        let initial = try rnp.securityRule(type: .hashAlgorithm, name: "SHA256")
        XCTAssertEqual(initial.level, .default)
        try rnp.addSecurityRule(
            type: .hashAlgorithm, name: "SHA256", level: .insecure, from: 1_700_000_000
        )
        let added = try rnp.securityRule(
            type: .hashAlgorithm, name: "SHA256", time: 1_700_000_000
        )
        XCTAssertEqual(added.level, .insecure)
        XCTAssertEqual(added.from, 1_700_000_000)
        let removed = try rnp.removeSecurityRule(
            type: .hashAlgorithm, name: "SHA256", level: .insecure, from: 1_700_000_000
        )
        XCTAssertEqual(removed, 1)
    }

    func testFipsQueryAndFlagConstants() throws {
        let rnp = try Rnp(password: "password")
        XCTAssertFalse(try rnp.isFipsModeEnabled())
        XCTAssertEqual(RnpSecurityRuleFlags.signKey.rawValue, 1 << 3)
        XCTAssertEqual(RnpSecurityRuleFlags.signData.rawValue, 1 << 4)
        XCTAssertEqual(RnpSecurityRuleFlags.encrypt.rawValue, 1 << 5)
        XCTAssertEqual(RnpSecurityRuleFlags.decrypt.rawValue, 1 << 6)
        XCTAssertEqual(RnpSecurityRuleFlags.generateKey.rawValue, 1 << 7)
        XCTAssertEqual(RnpSecurityRuleFlags.removeAll.rawValue, 1 << 16)
    }
}
