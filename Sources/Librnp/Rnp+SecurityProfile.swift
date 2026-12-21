//
//  Rnp+SecurityProfile.swift
//  Librnp
//
//  Security profile rules: per-algorithm policy levels and actions, plus
//  the FIPS-mode build query.
//
//  Wraps `rnp_add_security_rule`, `rnp_get_security_rule`,
//  `rnp_remove_security_rule`, `rnp_get_security_rule_count`,
//  `rnp_get_security_rule_at`, and `rnp_is_fips_mode_enabled`. The
//  enumeration and FIPS functions are resolved with `dlsym` so the
//  package still loads against librnp builds that predate them.
//

import CRnp
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Security level of a rule in librnp's security profile.
public enum RnpSecurityLevel: UInt32, Sendable {
    /// The algorithm is disabled completely.
    case prohibited = 0
    /// The algorithm is allowed but marked insecure.
    case insecure = 1
    /// The algorithm is considered secure.
    case `default` = 2
}

/// Flags refining a security rule: an override plus action limits.
public struct RnpSecurityRuleFlags: OptionSet, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Override all other rules for the specified feature.
    public static let `override` = RnpSecurityRuleFlags(rawValue: 1 << 0)
    /// Limit the rule to key signature verification.
    public static let verifyKey = RnpSecurityRuleFlags(rawValue: 1 << 1)
    /// Limit the rule to data signature verification.
    public static let verifyData = RnpSecurityRuleFlags(rawValue: 1 << 2)
    /// Limit the rule to creating key signatures.
    public static let signKey = RnpSecurityRuleFlags(rawValue: 1 << 3)
    /// Limit the rule to creating data signatures.
    public static let signData = RnpSecurityRuleFlags(rawValue: 1 << 4)
    /// Limit the rule to encryption.
    public static let encrypt = RnpSecurityRuleFlags(rawValue: 1 << 5)
    /// Limit the rule to decryption.
    public static let decrypt = RnpSecurityRuleFlags(rawValue: 1 << 6)
    /// Limit the rule to key generation.
    public static let generateKey = RnpSecurityRuleFlags(rawValue: 1 << 7)
    /// Remove all matching rules.
    public static let removeAll = RnpSecurityRuleFlags(rawValue: 1 << 16)
}

/// A rule in librnp's security-rule table.
public struct RnpSecurityRule: Equatable, Sendable {
    public let type: RnpFeatureType
    public let name: String
    public let level: RnpSecurityLevel
    public let flags: RnpSecurityRuleFlags
    public let from: UInt64

    public init(
        type: RnpFeatureType,
        name: String,
        level: RnpSecurityLevel,
        flags: RnpSecurityRuleFlags,
        from: UInt64
    ) {
        self.type = type
        self.name = name
        self.level = level
        self.flags = flags
        self.from = from
    }
}

/// The rule in effect for a feature and timestamp.
public struct RnpSecurityRuleState: Equatable, Sendable {
    public let level: RnpSecurityLevel
    public let flags: RnpSecurityRuleFlags
    public let from: UInt64

    public init(level: RnpSecurityLevel, flags: RnpSecurityRuleFlags, from: UInt64) {
        self.level = level
        self.flags = flags
        self.from = from
    }
}

/// Function pointers for the security-rule enumeration and FIPS query,
/// added in librnp 0.19.0. Resolved at runtime so older librnp builds keep
/// loading; callers get an error when the symbol is missing.
private enum SecurityProfileSymbols {
    typealias CountFn = @convention(c) (rnp_ffi_t, UnsafeMutablePointer<Int>) -> rnp_result_t
    typealias AtFn = @convention(c) (
        rnp_ffi_t,
        Int,
        UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
        UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
        UnsafeMutablePointer<UInt32>?,
        UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt32>?
    ) -> rnp_result_t
    typealias FipsFn = @convention(c) (rnp_ffi_t, UnsafeMutablePointer<Int>) -> rnp_result_t

    static let count: CountFn? = lookup("rnp_get_security_rule_count")
    static let at: AtFn? = lookup("rnp_get_security_rule_at")
    static let fips: FipsFn? = lookup("rnp_is_fips_mode_enabled")

    private static func lookup<T>(_ name: String) -> T? {
        guard let handle = dlopen(nil, RTLD_NOW), let raw = dlsym(handle, name) else {
            return nil
        }
        return unsafeBitCast(raw, to: T.self)
    }
}

public extension Rnp {
    // MARK: - Security profile

    /// Add a rule to the security profile.
    func addSecurityRule(
        type: RnpFeatureType,
        name: String,
        level: RnpSecurityLevel,
        flags: RnpSecurityRuleFlags = [],
        from: UInt64 = 0
    ) throws {
        let status = type.rawValue.withCString { typeC in
            name.withCString { nameC in
                rnp_add_security_rule(ffi, typeC, nameC, flags.rawValue, from, level.rawValue)
            }
        }
        try rnpCheck(status, operation: "add security rule")
    }

    /// Look up the rule in effect for `(type, name)` at `time` with
    /// `usage` scope.
    func securityRule(
        type: RnpFeatureType,
        name: String,
        time: UInt64 = 0,
        usage: RnpSecurityRuleFlags = []
    ) throws -> RnpSecurityRuleState {
        var flags = usage.rawValue
        var from: UInt64 = 0
        var level: UInt32 = 0
        let status = type.rawValue.withCString { typeC in
            name.withCString { nameC in
                rnp_get_security_rule(ffi, typeC, nameC, time, &flags, &from, &level)
            }
        }
        try rnpCheck(status, operation: "get security rule")
        guard let parsed = RnpSecurityLevel(rawValue: level) else {
            throw RnpError.ffiFailed(
                operation: "get security rule",
                code: rnpStatusSuccess,
                message: "unknown security level \(level)"
            )
        }
        return RnpSecurityRuleState(
            level: parsed,
            flags: RnpSecurityRuleFlags(rawValue: flags),
            from: from
        )
    }

    /// Remove rules matching the parameters. Pass `nil` for `type` to clear
    /// all rules, or `nil` for `name` to clear all rules of that type.
    /// Returns the number of rules removed.
    @discardableResult
    func removeSecurityRule(
        type: RnpFeatureType? = nil,
        name: String? = nil,
        level: RnpSecurityLevel = .default,
        flags: RnpSecurityRuleFlags = [],
        from: UInt64 = 0
    ) throws -> Int {
        var removed = 0
        let status: rnp_result_t
        switch (type, name) {
        case let (type?, name?):
            status = type.rawValue.withCString { typeC in
                name.withCString { nameC in
                    rnp_remove_security_rule(
                        ffi, typeC, nameC, level.rawValue, flags.rawValue, from, &removed
                    )
                }
            }
        case let (type?, nil):
            status = type.rawValue.withCString { typeC in
                rnp_remove_security_rule(
                    ffi, typeC, nil, level.rawValue, flags.rawValue, from, &removed
                )
            }
        case let (nil, name?):
            status = name.withCString { nameC in
                rnp_remove_security_rule(
                    ffi, nil, nameC, level.rawValue, flags.rawValue, from, &removed
                )
            }
        case (nil, nil):
            status = rnp_remove_security_rule(
                ffi, nil, nil, level.rawValue, flags.rawValue, from, &removed
            )
        }
        try rnpCheck(status, operation: "remove security rule")
        return removed
    }

    /// Number of rules in the profile, including default rules.
    func securityRuleCount() throws -> Int {
        guard let countFn = SecurityProfileSymbols.count else {
            throw RnpError.ffiFailed(
                operation: "security rule count",
                code: rnpStatusSuccess,
                message: "linked librnp does not export rnp_get_security_rule_count (requires 0.19.0)"
            )
        }
        var count = 0
        try rnpCheck(countFn(ffi, &count), operation: "security rule count")
        return count
    }

    /// Get the rule at `index` in the profile's rule table. Out-of-range
    /// indices throw.
    func securityRule(at index: Int) throws -> RnpSecurityRule {
        guard let atFn = SecurityProfileSymbols.at else {
            throw RnpError.ffiFailed(
                operation: "security rule at",
                code: rnpStatusSuccess,
                message: "linked librnp does not export rnp_get_security_rule_at (requires 0.19.0)"
            )
        }
        var typePtr: UnsafeMutablePointer<CChar>?
        var namePtr: UnsafeMutablePointer<CChar>?
        var level: UInt32 = 0
        var from: UInt64 = 0
        var flags: UInt32 = 0
        try rnpCheck(
            atFn(ffi, index, &typePtr, &namePtr, &level, &from, &flags),
            operation: "security rule at"
        )
        defer {
            if let typePtr {
                rnp_buffer_destroy(typePtr)
            }
            if let namePtr {
                rnp_buffer_destroy(namePtr)
            }
        }
        guard let typePtr, let namePtr else {
            throw RnpError.ffiFailed(
                operation: "security rule at",
                code: rnpStatusSuccess,
                message: "unexpected NULL rule field"
            )
        }
        guard let type = Rnp.ruleType(from: String(cString: typePtr)) else {
            throw RnpError.ffiFailed(
                operation: "security rule at",
                code: rnpStatusSuccess,
                message: "unknown security rule type \(String(cString: typePtr))"
            )
        }
        guard let parsedLevel = RnpSecurityLevel(rawValue: level) else {
            throw RnpError.ffiFailed(
                operation: "security rule at",
                code: rnpStatusSuccess,
                message: "unknown security level \(level)"
            )
        }
        return RnpSecurityRule(
            type: type,
            name: String(cString: namePtr),
            level: parsedLevel,
            flags: RnpSecurityRuleFlags(rawValue: flags),
            from: from
        )
    }

    /// Enumerate every rule in the profile (default rules included).
    func securityRules() throws -> [RnpSecurityRule] {
        let count = try securityRuleCount()
        return try (0..<count).map { try securityRule(at: $0) }
    }

    /// Whether librnp was built with FIPS-compliant defaults
    /// (`ENABLE_FIPS_MODE=On`). Reflects the compile-time build switch only.
    func isFipsModeEnabled() throws -> Bool {
        guard let fipsFn = SecurityProfileSymbols.fips else {
            throw RnpError.ffiFailed(
                operation: "FIPS mode query",
                code: rnpStatusSuccess,
                message: "linked librnp does not export rnp_is_fips_mode_enabled (requires 0.19.0)"
            )
        }
        var enabled = 0
        try rnpCheck(fipsFn(ffi, &enabled), operation: "FIPS mode query")
        return enabled != 0
    }

    private static func ruleType(from string: String) -> RnpFeatureType? {
        switch string {
        case "hash":
            return .hashAlgorithm
        case "symmetric":
            return .symmetricAlgorithm
        case "public-key":
            return .publicKeyAlgorithm
        default:
            return nil
        }
    }
}
