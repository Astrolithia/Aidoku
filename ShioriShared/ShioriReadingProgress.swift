import Foundation

/// A comparison is only valid for the exact download and local page (CBZ) or character offset (EPUB) the reader saw.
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
        let format: ShioriBookEdition.Format?
        let page: Int
        let text_offset: Int?
        let status: Status
        let revision: Int64

        var resolvedTextOffset: Int { text_offset ?? 0 }
    }

    private struct Response: Decodable {
        let stored: Bool
        let progress: Remote
    }

    struct Submission: Encodable, Sendable {
        let asset_version: Int
        let page: Int
        let text_offset: Int?
        let status: String
        let base_revision: Int64
        let client_updated_at: Int64
        let incognito = false
        let reset = false
    }

    let shelfID: UUID
    let edition: ShioriBookEdition
    let page: Int?
    let textOffset: Int?
    let displayed: Bool

    var isNovel: Bool { edition.format == .epub }

    init(entry: LocalComicShelfIndex.Entry, edition: ShioriBookEdition, isPrivate: Bool, defaults: UserDefaults = .standard) throws {
        guard !isPrivate else { throw Failure.privacy }
        guard entry.shioriEdition == edition, entry.managedArchive == true,
              entry.managedExtension == edition.format.rawValue,
              entry.opdsAcquisitionKey != nil, edition.version > 0 else {
            throw Failure.edition
        }
        shelfID = entry.id
        self.edition = edition
        displayed = LocalComicReadingPosition.displayedEdition(entry.id, defaults: defaults) == edition

        switch edition.format {
        case .cbz:
            guard (1...10_000).contains(edition.pages) else { throw Failure.edition }
            let savedPage = LocalComicReadingPosition.shelfPage(entry.id, defaults: defaults)
            if let savedPage, !(0..<edition.pages).contains(savedPage) { throw Failure.edition }
            page = savedPage
            textOffset = nil
        case .epub:
            guard edition.characters >= 1 else { throw Failure.edition }
            let savedOffset = LocalComicReadingPosition.shelfTextOffset(entry.id, defaults: defaults)
            // Older ingests counted grapheme clusters, while readers always saved UTF-16 offsets.
            if let savedOffset, savedOffset < 0 { throw Failure.edition }
            page = nil
            textOffset = savedOffset
        }
    }

    func endpoint(in library: ShioriServerLibrary) throws -> URL {
        guard library.validID(edition.id) else { throw Failure.edition }
        return library.base.appendingPathComponent("api/v1/books/\(edition.id)/progress")
    }

    func response(_ data: Data, submitted: Submission? = nil) throws -> Remote {
        guard let envelope = try? JSONDecoder().decode(Response.self, from: data), envelope.stored else { throw Failure.invalid }
        let remote = envelope.progress
        guard remote.book_id == edition.id, remote.asset_version == edition.version else { throw Failure.edition }
        if let remoteFormat = remote.format, remoteFormat != edition.format {
            throw Failure.edition
        }
        guard remote.revision >= 0 else { throw Failure.invalid }

        switch edition.format {
        case .cbz:
            guard remote.resolvedTextOffset == 0, (0..<edition.pages).contains(remote.page),
                  (remote.revision == 0 && remote.page == 0 && (remote.status == .empty || remote.status == .reading)) ||
                  (remote.revision > 0 && remote.status != .empty) else { throw Failure.invalid }
            if let submitted {
                guard remote.revision > submitted.base_revision, remote.page == submitted.page,
                      remote.status.rawValue == submitted.status else { throw Failure.changed }
            }
        case .epub:
            let offset = remote.resolvedTextOffset
            guard remote.page == 0, (0...edition.characters).contains(offset),
                  (remote.revision == 0 && offset == 0 && (remote.status == .empty || remote.status == .reading)) ||
                  (remote.revision > 0 && remote.status != .empty) else { throw Failure.invalid }
            if let submitted {
                guard remote.revision > submitted.base_revision, offset == (submitted.text_offset ?? 0),
                      remote.status.rawValue == submitted.status else { throw Failure.changed }
            }
        }
        return remote
    }

    func canAdopt(_ remote: Remote) -> Bool {
        guard remote.revision > 0 else { return false }
        if isNovel {
            return remote.resolvedTextOffset > (textOffset ?? -1)
        }
        return remote.page > (page ?? -1)
    }

    var exceedsServerLength: Bool {
        isNovel && (textOffset ?? 0) > edition.characters
    }

    func canSubmit(to remote: Remote) -> Bool {
        guard displayed, !exceedsServerLength, remote.status != .completed else { return false }
        if isNovel {
            guard let textOffset else { return false }
            return remote.revision == 0 || textOffset > remote.resolvedTextOffset
        }
        guard let page else { return false }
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
            if isNovel {
                guard LocalComicReadingPosition.adoptTextOffset(remote.resolvedTextOffset, for: shelfID, replacing: textOffset, defaults: defaults) else {
                    throw Failure.changed
                }
            } else {
                guard LocalComicReadingPosition.adopt(remote.page, for: shelfID, replacing: page, defaults: defaults) else {
                    throw Failure.changed
                }
            }
        case .submit:
            _ = try await exchange(self, submission(to: latest))
        }
    }

    func submission(to remote: Remote, now: Date = Date()) throws -> Submission {
        guard canSubmit(to: remote) else { throw Failure.changed }
        let nowMS = Int64(now.timeIntervalSince1970 * 1000)
        if isNovel {
            guard let textOffset else { throw Failure.changed }
            let completed = edition.characters > 0 && textOffset >= max(1, edition.characters - 120)
            return Submission(
                asset_version: edition.version,
                page: 0,
                text_offset: textOffset,
                status: completed ? "completed" : "reading",
                base_revision: remote.revision,
                client_updated_at: nowMS
            )
        }
        guard let page else { throw Failure.changed }
        return Submission(
            asset_version: edition.version,
            page: page,
            text_offset: nil,
            status: page == edition.pages - 1 ? "completed" : "reading",
            base_revision: remote.revision,
            client_updated_at: nowMS
        )
    }
}
