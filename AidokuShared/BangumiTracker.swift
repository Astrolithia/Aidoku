import Combine
import Foundation

@MainActor
final class BangumiTracker: ObservableObject {
    typealias Work = CommunityLibraryCategories.WorkID
    typealias Failure = BangumiClient.Failure
    static let shared = BangumiTracker()

    struct BindingRecord: Codable, Identifiable {
        let id: UUID
        let work: Work
        let book: String
        let subjectID: Int
        let title: String
        var confirmed: Int
        var pending: Int?
        var failure: String?
    }

    struct Account: Codable {
        let key: UUID
        var user: BangumiClient.User
        var books: [BindingRecord] = []
    }

    struct Preview {
        let key: UUID
        let item: BangumiClient.Collection
    }

    private let defaults: UserDefaults
    private let storageKey = "shiori.bangumi.account.v1"
    private let credentials: LocalKeychainStore
    private let client: BangumiClient
    @Published private(set) var account: Account? {
        didSet {
            if let account { defaults.set(try? JSONEncoder().encode(account), forKey: storageKey) }
            else { defaults.removeObject(forKey: storageKey) }
        }
    }
    @Published private(set) var changingAccount = false
    @Published private(set) var sending: Set<UUID> = []
    private var tasks: [UUID: Task<Void, Never>] = [:]

    init(defaults: UserDefaults = .standard, client: BangumiClient = .init(),
         credentials: LocalKeychainStore = .init(service: "Shiori.Bangumi", label: "Shiori · Bangumi")) {
        self.defaults = defaults
        self.client = client
        self.credentials = credentials
        if let data = defaults.data(forKey: storageKey) {
            account = try? JSONDecoder().decode(Account.self, from: data)
        }
    }

    // Only show known messages. URL errors and server responses may include private details.
    static func message(_ error: Error) -> String {
        if let failure = error as? Failure { return failure.localizedDescription }
        if error is LocalKeychainStore.Failure { return "无法访问钥匙串，请检查权限。" }
        return Failure.network.localizedDescription
    }

    func connect(_ input: String) async throws {
        guard !changingAccount else { throw Failure.busy }
        changingAccount = true
        defer { changingAccount = false }
        let token = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = try await client.me(token: token)
        if let account, account.user.id != user.id { throw Failure.account }
        let key = account?.key ?? UUID()
        try await credentials.save(token, for: key)
        account = Account(key: key, user: user, books: account?.books ?? [])
    }

    func disconnect() async throws {
        guard !changingAccount, let key = account?.key else { throw Failure.busy }
        changingAccount = true
        defer { changingAccount = false }
        for task in tasks.values { task.cancel() }
        try await credentials.forget(key)
        account = nil
    }

    private func token(_ key: UUID) async throws -> String {
        guard let value = try await credentials.value(for: key) else { throw Failure.authorization }
        return value
    }

    func preview(_ id: Int) async throws -> Preview {
        guard let account, !changingAccount, id > 0 else { throw Failure.account }
        let item = try await client.collection(id, user: account.user, token: token(account.key))
        guard self.account?.key == account.key else { throw Failure.account }
        return Preview(key: account.key, item: item)
    }

    func bind(_ preview: Preview, work: Work, book: String) throws {
        guard !changingAccount, let account, account.key == preview.key,
              let subject = preview.item.subject else { throw Failure.account }
        guard !account.books.contains(where: { $0.work == work || $0.subjectID == subject.id }) else { throw Failure.duplicate }
        self.account?.books.append(.init(id: UUID(), work: work, book: book, subjectID: subject.id,
                                        title: subject.title, confirmed: preview.item.ep_status))
    }

    func unbind(_ id: UUID) {
        tasks[id]?.cancel()
        account?.books.removeAll { $0.id == id }
    }

    /// No inference from page indices, chapter order, manual marks, imports or local history.
    static func chapterNumber(_ number: Float?, volume: Float?, title: String?) -> Int? {
        guard volume == nil, let number, let chapter = Int(exactly: number), (1...99999).contains(chapter) else { return nil }
        guard let title else { return chapter }
        let special = #"番外|特[典別别]|外[傳传]|附[錄录]|短[篇編编]|加[筆笔更]|序[章話话]|後記|后记|插[圖图]|休刊|公告|分[卷冊册]|第\s*\d+\s*卷|\b(extra|special|bonus|omake|sp|prologue|volume|vol)\b|[（(]\s*[上中下]\s*[）)]|\d[.．]\d|\d\s*[-~～至]\s*\d"#
        guard title.range(of: special, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        // An explicit number in the title can veto metadata, never substitute for it.
        if let range = title.range(of: #"第\s*\d+\s*[话話章回]"#, options: .regularExpression),
           Int(title[range].filter(\.isNumber)) != chapter { return nil }
        return chapter
    }

    func finished(work: Work, number: Float?, volume: Float?, title: String?, policy: CommunityReadingPolicy) {
        guard policy.recordsActivity, CommunityReadingPolicy(defaults: defaults).recordsActivity,
              let i = account?.books.firstIndex(where: { $0.work == work }), let book = account?.books[i],
              let chapter = Self.chapterNumber(number, volume: volume, title: title),
              chapter > (book.pending ?? book.confirmed) else { return }
        account?.books[i].pending = chapter
        retry(book.id)
    }

    func retry(_ id: UUID) {
        guard tasks[id] == nil, let i = index(id), account?.books[i].pending != nil else { return }
        account?.books[i].failure = nil
        sending.insert(id)
        tasks[id] = Task { [weak self] in await self?.drain(id) }
    }

    private func index(_ id: UUID) -> Int? { account?.books.firstIndex { $0.id == id } }

    private func checkAllowed(_ id: UUID) throws {
        try Task.checkCancellation()
        guard index(id) != nil, !changingAccount else { throw Failure.busy }
        guard CommunityReadingPolicy(defaults: defaults).recordsActivity else { throw Failure.paused }
    }

    // Serialize per binding. A newer completion during a request replaces the pending high-water mark.
    private func drain(_ id: UUID) async {
        defer { tasks[id] = nil; sending.remove(id) }
        do {
            while let i = index(id), let current = account, let target = current.books[i].pending {
                try checkAllowed(id)
                let token = try await token(current.key)
                try checkAllowed(id)
                let subjectID = current.books[i].subjectID
                let remote = try await client.collection(subjectID, user: current.user, token: token)
                try checkAllowed(id)
                if remote.ep_status < target {
                    if let total = remote.subject?.eps, total > 0, target > total {
                        // An impossible high-water mark must not mask later valid chapters.
                        if let row = index(id) { account?.books[row].pending = nil }
                        throw Failure.exceedsTotal
                    }
                    try await client.update(subjectID, chapter: target, token: token)
                }
                // Re-find the row after every suspension: another book may have been unbound.
                guard !Task.isCancelled, let row = index(id), var book = account?.books[row] else { return }
                book.confirmed = max(target, remote.ep_status)
                if (book.pending ?? 0) <= book.confirmed { book.pending = nil }
                account?.books[row] = book
            }
        } catch {
            if !Task.isCancelled, let i = index(id) { account?.books[i].failure = Self.message(error) }
        }
    }
}
