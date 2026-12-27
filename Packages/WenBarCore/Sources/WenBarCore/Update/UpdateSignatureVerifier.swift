import Foundation
import CryptoKit

public enum UpdateVerificationResult: Sendable, Equatable {
    case verified
    case notConfigured
    case missingSignature
    case invalidPublicKey
    case invalidSignature
}

/// Cryptographic Ed25519 update verifier using Apple CryptoKit (zero third-party dependencies).
/// Supports `SUPublicEDKey` (base64 raw 32-byte Ed25519 public key) and release-note/sidecar signatures.
public enum UpdateSignatureVerifier {
    public static func verify(
        data: Data,
        signatureBase64: String,
        publicKeyBase64: String
    ) -> UpdateVerificationResult {
        let trimmedKey = publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return .notConfigured
        }
        guard let keyData = Data(base64Encoded: trimmedKey),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            return .invalidPublicKey
        }

        let trimmedSig = signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSig.isEmpty,
              let sigData = Data(base64Encoded: trimmedSig) else {
            return .missingSignature
        }

        return publicKey.isValidSignature(sigData, for: data) ? .verified : .invalidSignature
    }

    /// Finds a companion `.sig` / `.ed25519` release asset matching `assetName`, if uploaded alongside the archive.
    public static func selectSignatureAsset(
        for assetName: String,
        from assets: [GitHubReleaseAsset]
    ) -> GitHubReleaseAsset? {
        let lowerTarget = assetName.lowercased()
        let exactCandidates = [
            lowerTarget + ".sig",
            lowerTarget + ".ed25519"
        ]
        return assets.first { exactCandidates.contains($0.name.lowercased()) }
    }

    /// Extracts an Ed25519 base64 signature from GitHub Release body annotations such as:
    /// - `ed25519(WenBar-1.0.7.zip): <base64>`
    /// - `ed25519: <base64>`
    /// - `sparkle:edSignature="<base64>"`
    public static func extractSignatureFromReleaseBody(
        _ body: String,
        forAssetName assetName: String
    ) -> String? {
        let lines = body.components(separatedBy: .newlines)
        let lowerAsset = assetName.lowercased()

        // 1. Prefer asset-specific line: `ed25519(WenBar-1.0.7.zip): <base64>`
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()
            if lower.contains("ed25519(\(lowerAsset))"),
               let colonIdx = trimmed.firstIndex(of: ":") {
                let candidate = trimmed[trimmed.index(after: colonIdx)...]
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "`\"'")))
                if !candidate.isEmpty {
                    return candidate
                }
            }
        }

        // 2. Sparkle-style inline attribute: sparkle:edSignature="<base64>"
        if let range = body.range(of: #"sparkle:edSignature\s*=\s*"([A-Za-z0-9+/=]+)""#, options: .regularExpression) {
            let match = String(body[range])
            if let q1 = match.firstIndex(of: "\""),
               let q2 = match.lastIndex(of: "\""),
               q1 < q2 {
                return String(match[match.index(after: q1)..<q2])
            }
        }

        // 3. Generic single-asset `ed25519: <base64>` line
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("ed25519:"),
               let colonIdx = trimmed.firstIndex(of: ":") {
                let candidate = trimmed[trimmed.index(after: colonIdx)...]
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "`\"'")))
                if !candidate.isEmpty {
                    return candidate
                }
            }
        }
        return nil
    }
}
