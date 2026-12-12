import CryptoKit
import Foundation

/// Store a directory/account fingerprint, never a catalogue address, token-bearing query or account name.
nonisolated struct OPDSDirectoryIdentity: Equatable, Sendable {
    let key: String
    let title: String

    init?(url: URL, account: String, title: String) {
        guard let key = OPDSLocalIdentity.directoryKey(url: url, account: account) else { return nil }
        self.key = key
        self.title = title
    }
}

nonisolated enum OPDSLocalIdentity {
    static func directoryKey(url: URL, account: String) -> String? {
        fingerprint("opds-directory-v1", url: url, account: account)
    }

    static func acquisitionKey(url: URL, account: String, format: OPDSAcquisition.Format = .cbz) -> String? {
        // CBZ keeps its original fingerprint. Format variants of one endpoint never replace one another.
        fingerprint(format == .cbz ? "opds-acquisition-v1" : "opds-acquisition-epub-v1", url: url, account: account)
    }

    private static func fingerprint(_ namespace: String, url: URL, account: String) -> String? {
        guard let origin = OPDSOrigin(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        parts.scheme = "https"
        parts.host = origin.host
        parts.port = origin.port == 443 ? nil : origin.port
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        guard let address = parts.string else { return nil }
        let identity = "\(namespace)\n\(account.utf8.count):\(account)\n\(address)"
        return Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }
}
