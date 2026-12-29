import Foundation
import Observation

/// Sidebar navigation and server selection do not own the network connections.
@MainActor @Observable
final class OPDSWorkspace {
    private var sessions: [OPDSWindowSession]
    private(set) var current: OPDSWindowSession
    private var didRestorePrevious = false
    private weak var pendingIngestClient: OPDSClient?
    private(set) var pendingIngestURLs: [URL] = []
    private(set) var pendingIngestRevision: UUID?

    init() {
        let first = OPDSWindowSession()
        current = first
        sessions = [first]
    }

    var openSessions: [OPDSWindowSession] {
        sessions.filter { $0.client != nil || $0.isWorking || $0 === current }
    }

    /// Never redirect a Finder action on a read-only library to a different server.
    var writableIngestSession: OPDSWindowSession? {
        if current.client?.library != nil { return current.client?.access.canWrite == true ? current : nil }
        return sessions.first { $0.client?.library != nil && $0.client?.access.canWrite == true }
    }

    func enqueueIngestURLs(_ urls: [URL]) {
        guard !urls.isEmpty, let target = writableIngestSession, let client = target.client else { return }
        if target !== current { show(target) }
        if pendingIngestClient !== client { pendingIngestURLs.removeAll() }
        pendingIngestClient = client
        pendingIngestURLs.append(contentsOf: urls)
        pendingIngestRevision = UUID()
    }

    func consumePendingIngestURLs(for client: OPDSClient) -> [URL] {
        guard pendingIngestClient === client, current.client === client, !pendingIngestURLs.isEmpty else { return [] }
        pendingIngestClient = nil
        let items = pendingIngestURLs
        pendingIngestURLs.removeAll()
        pendingIngestRevision = nil
        return client.access.canWrite ? items : []
    }

    func restorePreviousConnection(using store: OPDSServerStore) {
        guard !didRestorePrevious else { return }
        didRestorePrevious = true
        guard current.client == nil, !current.isWorking, current.address.isEmpty,
              let previous = store.previousServer else { return }
        current.selectServer(previous)
        if previous.remembersPassword { current.connect(using: store, restoring: true) }
    }

    func show(_ session: OPDSWindowSession) {
        guard sessions.contains(where: { $0 === session }) else { return }
        current = session
        removeUnusedSessions()
    }

    func selectServer(_ server: OPDSSavedServer) {
        if let open = sessions.first(where: { $0.isUsing(server) }) {
            show(open)
        } else {
            editableSession().selectServer(server)
        }
    }

    func newConnection() { editableSession().newServer() }

    func close() {
        didRestorePrevious = false
        pendingIngestClient = nil
        pendingIngestURLs.removeAll()
        pendingIngestRevision = nil
        for session in sessions { session.disconnect() }
        let first = OPDSWindowSession()
        current = first
        sessions = [first]
    }

    private func editableSession() -> OPDSWindowSession {
        if current.client == nil, !current.isWorking { return current }
        let session = OPDSWindowSession()
        sessions.append(session)
        show(session)
        return session
    }

    private func removeUnusedSessions() {
        sessions.removeAll { $0 !== current && $0.client == nil && !$0.isWorking }
    }
}
