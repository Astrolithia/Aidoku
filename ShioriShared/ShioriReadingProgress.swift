import Foundation

/// A comparison is only valid for the exact download and local page the reader saw.
nonisolated struct ShioriReadingProgress: Equatable, Sendable {
    enum Failure: LocalizedError {
        case edition, invalid, changed, permission, privacy

        var errorDescription: String? {
            switch self {
            case .edition: "无法确认文件版本。请刷新系列并重新下载这一卷。"
            case .invalid: "服务器返回的阅读进度无效，请检查服务端版本。"
            case .changed: "书籍或阅读进度已变化，请重新比较。"
            case .permission: "无法提交进度。请检查设备令牌是否具有写入权限。"
            case .privacy: "无痕阅读期间暂停比较和提交进度。"
            }
        }
    }

    struct Remote: Decodable, Equatable, Sendable {
        enum Status: String, Decodable, Sendable { case empty = "", reading, completed }
        let book_id: String
        let asset_version: Int
        let page: Int
        let status: Status
        let revision: Int64
    }

    private struct Response: Decodable {
        let stored: Bool
        let progress: Remote
    }

    struct Submission: Encodable, Sendable {
        let asset_version: Int
        let page: Int
        let status: String
        let base_revision: Int64
        let client_updated_at: Int64
        let incognito = false
        let reset = false
    }

    let shelfID: UUID
    let edition: ShioriBookEdition
    let page: Int?
    let displayed: Bool

    init(entry: LocalComicShelfIndex.Entry, edition: ShioriBookEdition, isPrivate: Bool, defaults: UserDefaults = .standard) throws {
        guard !isPrivate else { throw Failure.privacy }
        guard entry.shioriEdition == edition, entry.managedArchive == true, entry.managedExtension == "cbz",
              entry.opdsAcquisitionKey != nil, (1...10_000).contains(edition.pages), edition.version > 0 else { throw Failure.edition }
        shelfID = entry.id
        self.edition = edition
        page = LocalComicReadingPosition.shelfPage(entry.id, defaults: defaults)
        displayed = LocalComicReadingPosition.displayedEdition(entry.id, defaults: defaults) == edition
        if let page, !(0..<edition.pages).contains(page) { throw Failure.edition }
    }

    func endpoint(in library: ShioriServerLibrary) throws -> URL {
        guard library.validID(edition.id) else { throw Failure.edition }
        return library.base.appendingPathComponent("api/v1/books/\(edition.id)/progress")
    }

    func response(_ data: Data, submitted: Submission? = nil) throws -> Remote {
        guard let envelope = try? JSONDecoder().decode(Response.self, from: data), envelope.stored else { throw Failure.invalid }
        let remote = envelope.progress
        guard remote.book_id == edition.id, remote.asset_version == edition.version else { throw Failure.edition }
        guard remote.revision >= 0, (0..<edition.pages).contains(remote.page),
              (remote.revision == 0 && remote.page == 0 && (remote.status == .empty || remote.status == .reading)) ||
              (remote.revision > 0 && remote.status != .empty) else { throw Failure.invalid }
        if let submitted {
            guard remote.revision > submitted.base_revision, remote.page == submitted.page,
                  remote.status.rawValue == submitted.status else { throw Failure.changed }
        }
        return remote
    }

    func canAdopt(_ remote: Remote) -> Bool {
        remote.revision > 0 && remote.page > (page ?? -1)
    }

    func canSubmit(to remote: Remote) -> Bool {
        guard displayed, let page, remote.status != .completed else { return false }
        return remote.revision == 0 || page > remote.page
    }

    enum Action { case adopt, submit }

    /// No background writes or force resets. Re-read both sides after the confirmation dialog.
    @MainActor
    func apply(_ action: Action, comparedWith remote: Remote,
               current: () throws -> Self, exchange: (Self, Submission?) async throws -> Remote,
               defaults: UserDefaults = .standard) async throws {
        try Task.checkCancellation()
        guard try current() == self, action == .adopt ? canAdopt(remote) : canSubmit(to: remote) else { throw Failure.changed }
        let latest = try await exchange(self, nil)
        try Task.checkCancellation()
        guard try current() == self, latest == remote else { throw Failure.changed }
        switch action {
        case .adopt:
            guard LocalComicReadingPosition.adopt(remote.page, for: shelfID, replacing: page, defaults: defaults) else { throw Failure.changed }
        case .submit:
            _ = try await exchange(self, submission(to: latest))
        }
    }

    func submission(to remote: Remote, now: Date = Date()) throws -> Submission {
        guard canSubmit(to: remote), let page else { throw Failure.changed }
        return Submission(asset_version: edition.version, page: page, status: page == edition.pages - 1 ? "completed" : "reading",
                          base_revision: remote.revision, client_updated_at: Int64(now.timeIntervalSince1970 * 1000))
    }
}
