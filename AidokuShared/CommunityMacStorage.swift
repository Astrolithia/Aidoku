import Foundation

nonisolated enum CommunityMacStorage {
    static func root() throws -> URL {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return CommunityShelfFixture.root }
#endif
        return try CommunityAppStorage.root()
    }
}
