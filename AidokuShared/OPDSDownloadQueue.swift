import Foundation
import Observation

/// The OPDS connection is window-scoped. Pending jobs are not persisted with URLs or credentials.
@MainActor @Observable
final class OPDSDownloadQueue {
    struct Job: Identifiable {
        let id = UUID()
        let acquisition: OPDSAcquisition
        let acquisitionKey: String
        let title: String
        let directoryKey: String?
        let inferredSeries: OPDSDirectoryIdentity?
    }

    struct Failed: Identifiable {
        let job: Job
        let reason: String
        var id: UUID { job.id }
    }

    enum State {
        case available, waiting(Job), active(Job), cancelling, complete, failed(Failed, downloaded: Bool)
    }

    private(set) var active: Job?
    private(set) var pending: [Job] = []
    private(set) var failures: [Failed] = []
    private(set) var lastCompletedTitle: String?
    private(set) var isCancelling = false
    private var task: Task<Void, Never>?

    var scheduledCount: Int { pending.count + (active == nil ? 0 : 1) }

    func state(for key: String, shelf: LocalComicShelf) -> State {
        if let active, active.acquisitionKey == key { return isCancelling ? .cancelling : .active(active) }
        if let job = pending.first(where: { $0.acquisitionKey == key }) { return .waiting(job) }
        let downloaded = shelf.hasOPDSDownload(for: key)
        if let failure = failures.first(where: { $0.job.acquisitionKey == key }) { return .failed(failure, downloaded: downloaded) }
        return downloaded ? .complete : .available
    }

    func enqueue(
        _ acquisition: OPDSAcquisition, acquisitionKey: String, title: String, directoryKey: String?, inferredSeries: OPDSDirectoryIdentity?,
        client: OPDSClient, shelf: LocalComicShelf
    ) {
        switch state(for: acquisitionKey, shelf: shelf) {
        case .available, .complete:
            pending.append(Job(acquisition: acquisition, acquisitionKey: acquisitionKey, title: title, directoryKey: directoryKey,
                               inferredSeries: inferredSeries))
            startNext(client: client, shelf: shelf)
        case .failed(let failure, _):
            retry(failure.id, client: client, shelf: shelf)
        case .waiting, .active, .cancelling:
            return
        }
    }

    func retry(_ id: Failed.ID, client: OPDSClient, shelf: LocalComicShelf) {
        guard let failed = failures.firstIndex(where: { $0.id == id }) else { return }
        let job = failures.remove(at: failed).job
        // Give each attempt its own identity so a stale cancel action cannot cancel a retry.
        pending.append(Job(acquisition: job.acquisition, acquisitionKey: job.acquisitionKey, title: job.title, directoryKey: job.directoryKey,
                           inferredSeries: job.inferredSeries))
        startNext(client: client, shelf: shelf)
    }

    func cancel(_ id: Job.ID) {
        if active?.id == id {
            guard !isCancelling else { return }
            isCancelling = true
            task?.cancel()
        } else {
            pending.removeAll { $0.id == id }
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        active = nil
        pending.removeAll()
        failures.removeAll()
        lastCompletedTitle = nil
        isCancelling = false
    }

    private func startNext(client: OPDSClient, shelf: LocalComicShelf) {
        guard task == nil, !pending.isEmpty else { return }
        let job = pending.removeFirst()
        active = job
        isCancelling = false
        task = Task { @MainActor [weak self] in
            defer { self?.finish(job, client: client, shelf: shelf) }
            do {
                try Task.checkCancellation()
                let file = try await client.download(job.acquisition)
                defer { try? FileManager.default.removeItem(at: file) }
                let archive = try await ValidatedOPDSArchive.open(file, format: job.acquisition.format)
                try Task.checkCancellation()
                guard let self, self.active?.id == job.id else { return }
                try shelf.importOPDSArchive(archive, title: job.title, directoryKey: job.directoryKey,
                                            acquisitionKey: job.acquisitionKey, inferredSeries: job.inferredSeries,
                                            edition: job.acquisition.edition)
                self.lastCompletedTitle = job.title
            } catch {
                guard !Task.isCancelled, let self, self.active?.id == job.id else { return }
                self.failures.append(Failed(job: job, reason: OPDSClient.failureMessage(for: error)))
            }
        }
    }

    private func finish(_ job: Job, client: OPDSClient, shelf: LocalComicShelf) {
        // The detached old attempt cannot change a new queue after disconnect/reconnect.
        guard active?.id == job.id else { return }
        active = nil
        task = nil
        isCancelling = false
        startNext(client: client, shelf: shelf)
    }
}
