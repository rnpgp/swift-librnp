//
//  PostQuantumAlgorithm.swift
//  PostQuantum
//
//  Catalog of the post-quantum algorithms exposed by librnp, verified
//  against librnp at the ref pinned in `Vendor/SOURCES.md`:
//  `include/repgp/repgp_def.h` for the code points (`PGP_PKA_*`) and
//  `include/rnp/rnp.h` for the names (`RNP_ALGNAME_*`). The string values
//  match what `rnp_op_generate_set` and the key algorithm fields expect.
//
//  librnp exposes only classical+PQ hybrids (not PQ-only KEM); this
//  module mirrors that policy: there is no pure-PQ encryption algorithm
//  in the catalog, only pure-PQ signature algorithms (SLH-DSA).
//
//  The code points are the ones librnp 0.19.0 writes. RFC 9980 assigns
//  30 to 36 ONLY: 30 ML-DSA-65+ED25519, 31 ML-DSA-87+ED448,
//  32/33/34 the SLH-DSA-SHAKE sets, 35 ML-KEM-768+X25519 and
//  36 ML-KEM-1024+X448. Code points 37 to 44 belong to the Internet-Draft
//  draft-ietf-openpgp-nist-bp-comp (ML-KEM+ECDH-P384/P521/BP384/BP512 and
//  ML-DSA+ECDSA-P384/P521/BP384/BP512) and are NOT part of RFC 9980.
//
//  None of them are the experimental numbers librnp 0.18.x used, which
//  occupied 105 to 119. librnp 0.19.0 has no mapping for the old values, so
//  post-quantum keys made by 0.18.x cannot be read by 0.19.0 and have to be
//  generated again; version 6 signatures that 0.18.x made over documents
//  also fail verification in 0.19.0.
//

import Foundation

/// Hybrid post-quantum key-encapsulation (encryption) algorithms exposed
/// by librnp. Each pairs a classical KEM with ML-KEM (FIPS 203).
///
/// `ML-KEM-768+X25519` and `ML-KEM-1024+X448` are RFC 9980 code points 35
/// and 36. The ECDH-P384, ECDH-P521, ECDH-BP384 and ECDH-BP512 variants are
/// code points 37 to 40 from draft-ietf-openpgp-nist-bp-comp, not RFC 9980.
public enum PostQuantumKEMAlgorithm: String, CaseIterable, Sendable {
    /// Recommended default. The same hybrid TLS uses (X25519 + ML-KEM-768).
    case mlKem768X25519 = "ML-KEM-768+X25519"
    case mlKem1024X448 = "ML-KEM-1024+X448"
    case mlKem768P384 = "ML-KEM-768+ECDH-P384"
    case mlKem1024P521 = "ML-KEM-1024+ECDH-P521"
    case mlKem768BP384 = "ML-KEM-768+ECDH-BP384"
    case mlKem1024BP512 = "ML-KEM-1024+ECDH-BP512"

    /// OpenPGP public-key algorithm number (`PGP_PKA_KYBER*` in
    /// `include/repgp/repgp_def.h`).
    public var codePoint: UInt8 {
        switch self {
        case .mlKem768X25519: return 35
        case .mlKem1024X448: return 36
        case .mlKem768P384: return 37
        case .mlKem1024P521: return 38
        case .mlKem768BP384: return 39
        case .mlKem1024BP512: return 40
        }
    }

    /// NIST security strength of the ML-KEM half, in bits.
    public var securityStrength: Int {
        switch self {
        case .mlKem768X25519, .mlKem768P384, .mlKem768BP384: return 128
        case .mlKem1024X448, .mlKem1024P521, .mlKem1024BP512: return 256
        }
    }
}

/// Hybrid post-quantum signature algorithms exposed by librnp. Each pairs
/// a classical signing algorithm with ML-DSA (FIPS 204).
///
/// `ML-DSA-65+ED25519` and `ML-DSA-87+ED448` are RFC 9980 code points 30
/// and 31. The ECDSA-P384, ECDSA-P521, ECDSA-BP384 and ECDSA-BP512 variants
/// are code points 41 to 44 from draft-ietf-openpgp-nist-bp-comp, not
/// RFC 9980.
public enum PostQuantumSigningAlgorithm: String, CaseIterable, Sendable {
    /// Recommended default for new keys.
    case mlDsa65Ed25519 = "ML-DSA-65+ED25519"
    case mlDsa87Ed448 = "ML-DSA-87+ED448"
    case mlDsa65P384 = "ML-DSA-65+ECDSA-P384"
    case mlDsa87P521 = "ML-DSA-87+ECDSA-P521"
    case mlDsa65BP384 = "ML-DSA-65+ECDSA-BP384"
    case mlDsa87BP512 = "ML-DSA-87+ECDSA-BP512"

    /// OpenPGP public-key algorithm number (`PGP_PKA_DILITHIUM*` in
    /// `include/repgp/repgp_def.h`).
    public var codePoint: UInt8 {
        switch self {
        case .mlDsa65Ed25519: return 30
        case .mlDsa87Ed448: return 31
        case .mlDsa65P384: return 41
        case .mlDsa87P521: return 42
        case .mlDsa65BP384: return 43
        case .mlDsa87BP512: return 44
        }
    }

    /// NIST security strength of the ML-DSA half, in bits.
    public var securityStrength: Int {
        switch self {
        case .mlDsa65Ed25519, .mlDsa65P384, .mlDsa65BP384: return 128
        case .mlDsa87Ed448, .mlDsa87P521, .mlDsa87BP512: return 192
        }
    }
}

/// Conservative hash-based PQ signature algorithms (SLH-DSA, FIPS 205; no
/// lattice assumptions). Very large signatures; suitable for users who want
/// to hedge against lattice-based breaks. librnp 0.19.0 ships the three
/// SHAKE parameter sets, RFC 9980 code points 32 to 34; the SHA2 sets that
/// 0.18.1 announced are gone.
public enum PostQuantumConservativeSigningAlgorithm: String, CaseIterable, Sendable {
    /// Fast signing and verification, with the largest signatures.
    case slhDsaShake128f = "SLH-DSA-SHAKE-128f"
    /// Slower than 128f, with distinctly smaller signatures. Recommended
    /// conservative default.
    case slhDsaShake128s = "SLH-DSA-SHAKE-128s"
    /// NIST level 5; the largest security margin and the slowest set.
    case slhDsaShake256s = "SLH-DSA-SHAKE-256s"

    /// OpenPGP public-key algorithm number (`PGP_PKA_SPHINCSPLUS_SHAKE_*`
    /// in `include/repgp/repgp_def.h`).
    public var codePoint: UInt8 {
        switch self {
        case .slhDsaShake128s: return 32
        case .slhDsaShake128f: return 33
        case .slhDsaShake256s: return 34
        }
    }

    /// NIST security strength, in bits.
    public var securityStrength: Int {
        switch self {
        case .slhDsaShake128f, .slhDsaShake128s: return 128
        case .slhDsaShake256s: return 256
        }
    }
}

/// Every post-quantum public-key algorithm librnp exposes, keyed by name.
/// Use this to turn a string reported by librnp (for example the result of
/// `rnp_supported_features`) into a catalog entry.
public enum PostQuantumAlgorithm: Hashable, CaseIterable, Sendable {
    case kem(PostQuantumKEMAlgorithm)
    case signing(PostQuantumSigningAlgorithm)
    case conservativeSigning(PostQuantumConservativeSigningAlgorithm)

    public static var allCases: [PostQuantumAlgorithm] {
        PostQuantumKEMAlgorithm.allCases.map { .kem($0) }
            + PostQuantumSigningAlgorithm.allCases.map { .signing($0) }
            + PostQuantumConservativeSigningAlgorithm.allCases.map { .conservativeSigning($0) }
    }

    /// The librnp algorithm string, as used in key-generation JSON and
    /// reported by `rnp_key_get_alg`.
    public var name: String {
        switch self {
        case .kem(let alg): return alg.rawValue
        case .signing(let alg): return alg.rawValue
        case .conservativeSigning(let alg): return alg.rawValue
        }
    }

    /// OpenPGP public-key algorithm number.
    public var codePoint: UInt8 {
        switch self {
        case .kem(let alg): return alg.codePoint
        case .signing(let alg): return alg.codePoint
        case .conservativeSigning(let alg): return alg.codePoint
        }
    }

    /// NIST security strength in bits.
    public var securityStrength: Int {
        switch self {
        case .kem(let alg): return alg.securityStrength
        case .signing(let alg): return alg.securityStrength
        case .conservativeSigning(let alg): return alg.securityStrength
        }
    }

    /// True for the algorithms that can encrypt, which are the ML-KEM
    /// hybrids. librnp does not expose a PQ-only KEM.
    public var canEncrypt: Bool {
        if case .kem = self { return true }
        return false
    }

    /// True for the algorithms that can sign: the ML-DSA hybrids and the
    /// SLH-DSA sets.
    public var canSign: Bool {
        !canEncrypt
    }

    /// Looks an algorithm up by its librnp name.
    public static func named(_ name: String) -> PostQuantumAlgorithm? {
        allCases.first { $0.name == name }
    }
}

/// Top-level policy: what class of cryptographic algorithm the engine
/// should use when generating new keys.
public enum PostQuantumPolicy: String, CaseIterable, Sendable {
    /// Default. Classical algorithms (Ed25519, RSA-3072, ECDSA P-256).
    /// Recipients still receive hybrid encryption when their key
    /// advertises a hybrid KEM subkey — that happens automatically inside
    /// librnp's encrypt op, independent of this policy.
    case classical

    /// Hybrid classical+PQ key generation. New primary keys use
    /// `ML-DSA-65+ED25519`; new encryption subkeys use
    /// `ML-KEM-768+X25519`. Larger keys, slightly slower, maximum
    /// long-term confidentiality.
    case hybrid

    /// PQ-only signatures (`SLH-DSA-SHAKE-128s`) with classical encryption
    /// subkeys. Signatures are PQ-secure; encryption is classical-only
    /// because librnp does not expose a PQ-only KEM. For users who
    /// distrust lattice-based cryptography.
    case conservative
}

/// Default algorithm pairing for each policy, used by the engine when
/// generating keys. Kept here (not in `MailSecurityEngine`) so the
/// algorithm catalog has one authoritative home.
public extension PostQuantumPolicy {
    /// Signing algorithm for this policy; `nil` for classical (the
    /// existing `KeyAlgorithm` enum covers that path).
    var signingAlgorithm: PostQuantumSigningAlgorithm? {
        switch self {
        case .classical: return nil
        case .hybrid: return .mlDsa65Ed25519
        case .conservative: return nil  // conservative uses SLH-DSA, not in this enum
        }
    }

    /// Conservative (SLH-DSA) signing algorithm; non-nil only for the
    /// `.conservative` policy.
    var conservativeSigningAlgorithm: PostQuantumConservativeSigningAlgorithm? {
        switch self {
        case .classical, .hybrid: return nil
        case .conservative: return .slhDsaShake128s
        }
    }

    /// Encryption (KEM) algorithm for this policy; `nil` for classical.
    var kemAlgorithm: PostQuantumKEMAlgorithm? {
        switch self {
        case .classical, .conservative: return nil
        case .hybrid: return .mlKem768X25519
        }
    }
}
