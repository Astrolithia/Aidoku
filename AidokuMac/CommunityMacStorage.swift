import Foundation

nonisolated enum CommunityMacStorage {
    static func root() throws -> URL {
#if DEBUG
        if CommunityShelfFixture.isActive { return CommunityShelfFixture.root }
#endif
        return try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("AidokuMac", isDirectory: true)
    }
}
