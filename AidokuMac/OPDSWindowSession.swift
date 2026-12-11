import Foundation
import Observation

/// A sidebar route is temporary; the authenticated connection belongs to its window.
@MainActor @Observable
final class OPDSWindowSession {
    struct Page: Identifiable {
        let id = UUID()
        let feed: OPDSCatalogue
        let directory: OPDSDirectoryIdentity?
        let isCatalogueRoot: Bool
    }

    var address = ""
    var username = ""
    var password = ""
    private(set) var client: OPDSClient?
    private(set) var route: [Page] = []
    let downloads = OPDSDownloadQueue()
    private var work: Task<Void, Never>?
    private(set) var status: String?
    private(set) var failure: String?

    var isWorking: Bool { work != nil }

    var recognizedSeries: OPDSDirectoryIdentity? {
        guard let directory = route.last?.directory else { return nil }
        // Numbered volumes must be evidenced by acquisitions on pages of the exact same directory.
        var numbers: Set<Int> = []
        var links: Set<URL> = []
        for page in route.reversed() where page.directory?.key == directory.key {
            for entry in page.feed.entries {
                guard let archive = entry.archive, let volume = LocalComicVolumeTitle.number(in: entry.title, work: directory.title),
                      links.insert(archive).inserted else { continue }
                numbers.insert(volume)
                if numbers.count >= 2 { return directory }
            }
        }
        return nil
    }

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
                self.route = [Page(feed: feed, directory: directory, isCatalogueRoot: true)]
                self.password = ""
            } catch {
                candidate.disconnect()
                throw error
            }
        }
    }

    func browseDirectory(_ url: URL, title: String) {
        browse(url, directory: OPDSDirectoryIdentity(url: url, account: username, title: title), isCatalogueRoot: false)
    }

    func browseNext(_ url: URL) {
        // The OPDS `next` link is a page of the current directory, not a new grouping identity.
        browse(url, directory: route.last?.directory, isCatalogueRoot: route.last?.isCatalogueRoot ?? true)
    }

    private func browse(_ url: URL, directory: OPDSDirectoryIdentity?, isCatalogueRoot: Bool) {
        guard let client else { return }
        start("正在读取目录…") { [weak self] in
            let feed = try await client.catalogue(at: url)
            try Task.checkCancellation()
            self?.route.append(Page(feed: feed, directory: directory, isCatalogueRoot: isCatalogueRoot))
        }
    }

    func classifyExistingDownloads(in shelf: LocalComicShelf) {
        guard let series = recognizedSeries else { return }
        do { try shelf.inferOPDSGroup(series) }
        catch { failure = "未能整理本地作品：\(error.localizedDescription)" }
    }

    func group(_ directory: OPDSDirectoryIdentity, into shelf: LocalComicShelf) {
        do { try shelf.groupOPDSDirectory(directory) }
        catch { failure = "未能归组：\(error.localizedDescription)" }
    }

    func dissolve(_ group: LocalComicShelfIndex.Group, in shelf: LocalComicShelf) {
        do { try shelf.dissolveGroup(group.id) }
        catch { failure = "未能解散归组：\(error.localizedDescription)" }
    }

    func acquisitionKey(for url: URL) -> String? {
        OPDSLocalIdentity.acquisitionKey(url: url, account: username)
    }

    func download(_ url: URL, title: String, into shelf: LocalComicShelf) {
        guard let client, let acquisition = acquisitionKey(for: url) else { return }
        downloads.enqueue(url: url, acquisitionKey: acquisition, title: title, directoryKey: route.last?.directory?.key,
                          inferredSeries: recognizedSeries, client: client, shelf: shelf)
    }

    func retryDownload(_ id: OPDSDownloadQueue.Failed.ID, into shelf: LocalComicShelf) {
        guard let client else { return }
        downloads.retry(id, client: client, shelf: shelf)
    }

    private func start(_ message: String, action: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        failure = nil
        status = message
        work = Task { @MainActor [weak self] in
            defer {
                self?.status = nil
                self?.work = nil
            }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    self?.failure = OPDSClient.failureMessage(for: error)
                }
            }
        }
    }

    func cancelWork() { work?.cancel() }

    func disconnect() {
        cancelWork()
        downloads.reset()
        client?.disconnect()
        client = nil
        route = []
        username = ""
        password = ""
        failure = nil
    }
}
