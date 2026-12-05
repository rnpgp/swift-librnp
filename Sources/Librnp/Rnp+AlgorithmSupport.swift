//
//  Rnp+AlgorithmSupport.swift
//  Librnp
//
//  Runtime probe for the algorithms the linked librnp actually carries.
//  The `RNPFramework.xcframework` is built with `ENABLE_PQC` and
//  `ENABLE_CRYPTO_REFRESH`, but librnp turns both off again when the
//  crypto backend lacks the FIPS 203/204/205 modules. Callers therefore
//  need to ask the library rather than trust the catalog.
//
//  Wraps `rnp_supports_feature` and `rnp_supported_features`, which are
//  the two functions librnp provides for exactly this question.
//

import CRnp
import Foundation

/// Feature types `rnp_supports_feature` / `rnp_supported_features` accept.
/// Clang does not import `#define` string macros into Swift, so the
/// `RNP_FEATURE_*` values from `Sources/CRnp/rnp/rnp.h` are repeated here.
public enum RnpFeatureType: String, Sendable {
    case symmetricAlgorithm = "symmetric algorithm"
    case aeadAlgorithm = "aead algorithm"
    case protectionMode = "protection mode"
    case publicKeyAlgorithm = "public key algorithm"
    case hashAlgorithm = "hash algorithm"
    case compressionAlgorithm = "compression algorithm"
    case ellipticCurve = "elliptic curve"
}

public extension Rnp {
    /// True when the linked librnp supports the named feature.
    ///
    /// - Parameters:
    ///   - type: which feature class `name` belongs to.
    ///   - name: feature name in librnp's spelling, for example
    ///     `"ML-KEM-768+ECDH-P384"`.
    static func supportsFeature(_ type: RnpFeatureType, _ name: String) -> Bool {
        var supported = false
        let status = name.withCString { nameC in
            type.rawValue.withCString { typeC in
                rnp_supports_feature(typeC, nameC, &supported)
            }
        }
        return status == rnpStatusSuccess && supported
    }

    /// True when the linked librnp can generate and use the named
    /// public-key algorithm.
    static func supportsPublicKeyAlgorithm(_ name: String) -> Bool {
        supportsFeature(.publicKeyAlgorithm, name)
    }

    /// Names of every feature of `type` the linked librnp supports, in
    /// librnp's own order.
    ///
    /// - Throws: `RnpError.ffiFailed` when librnp rejects the feature type
    ///   or answers with something other than a JSON array of strings.
    static func supportedFeatures(_ type: RnpFeatureType) throws -> [String] {
        var result: UnsafeMutablePointer<CChar>?
        try rnpCheck(
            type.rawValue.withCString { rnp_supported_features($0, &result) },
            operation: "supported features"
        )
        let raw = try rnpTakeString(result, operation: "supported features")
        // librnp answers with a JSON array of strings, one feature per
        // element, in its own order.
        guard let data = raw.data(using: .utf8),
              let names = try? JSONDecoder().decode([String].self, from: data) else {
            throw RnpError.ffiFailed(
                operation: "supported features",
                code: rnpStatusSuccess,
                message: "unexpected payload, expected a JSON array of strings"
            )
        }
        return names
    }

    /// Names of every public-key algorithm the linked librnp supports.
    static func supportedPublicKeyAlgorithms() throws -> [String] {
        try supportedFeatures(.publicKeyAlgorithm)
    }

    /// True when the linked librnp carries the post-quantum composites.
    /// Checks the two most widely deployed hybrids rather than the whole
    /// catalog, so a backend with a partial module set still reports true
    /// only for what it really has.
    static var hasPostQuantumSupport: Bool {
        supportsPublicKeyAlgorithm("ML-KEM-768+X25519")
            && supportsPublicKeyAlgorithm("ML-DSA-65+ED25519")
    }
}
