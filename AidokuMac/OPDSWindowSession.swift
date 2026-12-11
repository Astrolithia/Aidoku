import Foundation
import Observation

/// A sidebar route is temporary; the authenticated connection belongs to its window.
@MainActor @Observable
final class OPDSWindowSession {
    struct Page: Identifiable {
        let id = UUID()
        let feed: OPDSCatalogue
        let directory: OPDSDirectoryIdentity?
    }

    var address = ""
    var username = ""
    var password = ""
    private(set) var client: OPDSClient?
    private(set) var route: [Page] = []
    private var work: Task<Void, Never>?
    private(set) var status: String?
    private(set) var downloadingCard: Int?
    private(set) var notice: String?
    private(set) var failure: String?

    var isWorking: Bool { work != nil }

    func goBack() {
        guard !isWorking, route.count > 1 else { return }
        _ = route.popLast()
        failure = nil
    }

    func connect() {
        guard work == nil else { return }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let candidate = OPDSClient(url: url, username: username, password: password) else {
            failure = OPDSClient.Failure.address.localizedDescription
            return
        }
        let account = username
        start("正在连接…") { [weak self] in
            do {
                let feed = try await candidate.catalogue(at: url)
                try Task.checkCancellation()
                guard let self else {
                    candidate.disconnect()
                    return
                }
                self.client = candidate
                let directory = OPDSDirectoryIdentity(url: url, account: account, title: feed.title)
                self.route = [Page(feed: feed, directory: directory)]
                self.password = ""
            } catch {
                candidate.disconnect()
                throw error
            }
        }
    }

    func browseDirectory(_ url: URL, title: String) {
        browse(url, directory: OPDSDirectoryIdentity(url: url, account: username, title: title))
    }

    func browseNext(_ url: URL) {
        // The OPDS `next` link is a page of the current directory, not a new grouping identity.
        browse(url, directory: route.last?.directory)
    }

    private func browse(_ url: URL, directory: OPDSDirectoryIdentity?) {
        guard let client else { return }
        start("正在读取目录…") { [weak self] in
            let feed = try await client.catalogue(at: url)
            try Task.checkCancellation()
            self?.route.append(Page(feed: feed, directory: directory))
        }
    }

    func group(_ directory: OPDSDirectoryIdentity, into shelf: LocalComicShelf) {
        do { try shelf.groupOPDSDirectory(directory) }
        catch { failure = "未能归组：\(error.localizedDescription)" }
    }

    func dissolve(_ group: LocalComicShelfIndex.Group, in shelf: LocalComicShelf) {
        do { try shelf.dissolveGroup(group.id) }
        catch { failure = "未能解散归组：\(error.localizedDescription)" }
    }

    func download(_ url: URL, title: String, index: Int, into shelf: LocalComicShelf) {
        guard let client, work == nil else { return }
        downloadingCard = index
        let directoryKey = route.last?.directory?.key
        start("正在下载 CBZ…") { [weak self] in
            let file = try await client.download(url)
            defer { try? FileManager.default.removeItem(at: file) }
            try Task.checkCancellation()
            guard let self else { return }
            try shelf.importOPDSArchive(file, title: title, directoryKey: directoryKey)
            self.notice = "《\(title)》已加入本地书库。"
        }
    }

    private func start(_ message: String, action: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        failure = nil
        notice = nil
        status = message
        work = Task { @MainActor [weak self] in
            defer {
                self?.status = nil
                self?.downloadingCard = nil
                self?.work = nil
            }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    // Foundation transport errors may embed the original URL, so do not display those verbatim.
                    if let error = error as? OPDSClient.Failure { self?.failure = error.localizedDescription }
                    else if let error = error as? OPDSCatalogue.Failure { self?.failure = error.localizedDescription }
                    else if let error = error as? OPDSDownloadRoute.Failure { self?.failure = error.localizedDescription }
                    else { self?.failure = "操作失败。请检查网络、目录地址或本地存储后重试。" }
                }
            }
        }
    }

    func cancelWork() { work?.cancel() }

    func disconnect() {
        cancelWork()
        client?.disconnect()
        client = nil
        route = []
        username = ""
        password = ""
        notice = nil
        failure = nil
    }
}
