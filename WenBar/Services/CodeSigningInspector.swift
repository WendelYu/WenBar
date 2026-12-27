import Foundation
import Security
import CryptoKit

enum AppSigningStatus: Sendable, Equatable {
    case developerID(teamID: String, commonName: String)
    case persistentSelfSigned(commonName: String)
    case adHoc
    case unsignedOrUnknown

    var isPersistentIdentity: Bool {
        switch self {
        case .developerID, .persistentSelfSigned:
            return true
        case .adHoc, .unsignedOrUnknown:
            return false
        }
    }

    var shortDescription: String {
        switch self {
        case let .developerID(teamID, name):
            return "Developer ID（\(name) · \(teamID)）— 权限跨更新永久保留"
        case let .persistentSelfSigned(name):
            return "持久证书（\(name)）— 权限跨更新保留"
        case .adHoc:
            return "临时 Ad-Hoc 签名 — 重新编译/更新后系统可能重置录屏权限"
        case .unsignedOrUnknown:
            return "未检测到有效代码签名"
        }
    }
}

enum CodeSigningInspector {
    static func currentAppSigningStatus() -> AppSigningStatus {
        inspect(url: Bundle.main.bundleURL)
    }

    static func inspect(url: URL) -> AppSigningStatus {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else {
            return .unsignedOrUnknown
        }

        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else {
            return .unsignedOrUnknown
        }

        let csFlags = (info[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        if (csFlags & SecCodeSignatureFlags.adhoc.rawValue) != 0 {
            return .adHoc
        }

        let teamID = (info[kSecCodeInfoTeamIdentifier as String] as? String) ?? ""
        let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        var commonName = ""
        if let leaf = certs.first {
            var nameCF: CFString?
            if SecCertificateCopyCommonName(leaf, &nameCF) == errSecSuccess, let name = nameCF as String? {
                commonName = name
            }
        }

        if !teamID.isEmpty {
            return .developerID(teamID: teamID, commonName: commonName.isEmpty ? "Apple Developer" : commonName)
        }
        if !commonName.isEmpty {
            return .persistentSelfSigned(commonName: commonName)
        }
        return .adHoc
    }

    static func leafCertificateFingerprint(for url: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else {
            return nil
        }

        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certs.first else {
            return nil
        }

        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }
}
