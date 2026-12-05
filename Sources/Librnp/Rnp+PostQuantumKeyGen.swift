//
//  Rnp+PostQuantumKeyGen.swift
//  Librnp
//
//  JSON templates for post-quantum hybrid key generation. Mirrors the
//  shape of `rsaKeyGenJSON`, `ecdsaP256KeyGenJSON`, and
//  `ed25519KeyGenJSON`. The algorithm strings are the ones librnp 0.19.0
//  accepts, catalogued in `PostQuantum/PostQuantumAlgorithm.swift` and
//  declared in `Sources/CRnp/rnp/rnp.h` (`RNP_ALGNAME_*`).
//
//  `Librnp` does not depend on the `PostQuantum` module, so these helpers
//  take plain strings. Pass `PostQuantumAlgorithm.name` to them.
//

import Foundation

public extension Rnp {
    /// JSON description of a post-quantum primary signing key with a
    /// post-quantum hybrid encryption subkey.
    ///
    /// - Parameters:
    ///   - userid: user ID for the primary.
    ///   - signingAlgorithm: librnp primary algorithm string, for example
    ///     `"ML-DSA-65+ED25519"`, or a conservative `"SLH-DSA-SHAKE-128s"`.
    ///   - encryptionAlgorithm: librnp subkey algorithm string, for example
    ///     `"ML-KEM-768+X25519"`.
    ///   - expirationSeconds: 0 for no expiry.
    static func postQuantumKeyGenJSON(
        userid: String,
        signingAlgorithm: String,
        encryptionAlgorithm: String,
        expirationSeconds: UInt32 = 0
    ) -> String {
        """
        {
            "primary": {
                "type": "\(signingAlgorithm)",
                "userid": "\(userid)",
                "usage": ["sign"],
                "expiration": \(expirationSeconds),
                "protection": { "cipher": "AES256", "hash": "SHA256" }
            },
            "sub": {
                "type": "\(encryptionAlgorithm)",
                "usage": ["encrypt"],
                "expiration": \(expirationSeconds),
                "protection": { "cipher": "AES256", "hash": "SHA256" }
            }
        }
        """
    }

    /// Hybrid PQ primary (`ML-DSA-65+ED25519`) with hybrid PQ encryption
    /// subkey (`ML-KEM-768+X25519`). Recommended for long-term
    /// confidentiality; both halves are classical+PQ.
    static func hybridPQKeyGenJSON(userid: String, expirationSeconds: UInt32 = 0) -> String {
        postQuantumKeyGenJSON(
            userid: userid,
            signingAlgorithm: "ML-DSA-65+ED25519",
            encryptionAlgorithm: "ML-KEM-768+X25519",
            expirationSeconds: expirationSeconds
        )
    }

    /// Conservative hash-based PQ primary (`SLH-DSA-SHAKE-128s`) with a
    /// classical ECDH-Curve25519 encryption subkey. For users who
    /// explicitly distrust lattice-based cryptography. Large signatures.
    static func conservativePQKeyGenJSON(userid: String, expirationSeconds: UInt32 = 0) -> String {
        """
        {
            "primary": {
                "type": "SLH-DSA-SHAKE-128s",
                "userid": "\(userid)",
                "usage": ["sign"],
                "expiration": \(expirationSeconds),
                "protection": { "cipher": "AES256", "hash": "SHA256" }
            },
            "sub": {
                "type": "ECDH",
                "curve": "Curve25519",
                "usage": ["encrypt"],
                "expiration": \(expirationSeconds),
                "protection": { "cipher": "AES256", "hash": "SHA256" }
            }
        }
        """
    }
}
