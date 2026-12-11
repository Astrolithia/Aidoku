import Foundation

/// Limit speculative cover work independently of explicit catalogue navigation and downloads.
@MainActor
final class CoverLoadQueue {
    private let limit: Int
    private var active = 0
    private var closed = false
    private var waiting: [(UUID, CheckedContinuation<Bool, Never>)] = []

    init(limit: Int = 3) { self.limit = max(1, limit) }

    func acquire() async -> Bool {
        guard !closed, !Task.isCancelled else { return false }
        if active < limit {
            active += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || closed { continuation.resume(returning: false) }
                else { waiting.append((id, continuation)) }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    func release() {
        if waiting.isEmpty { active -= 1 }
        else { waiting.removeFirst().1.resume(returning: true) }
    }

    func close() {
        closed = true
        let pending = waiting
        waiting.removeAll()
        for (_, continuation) in pending { continuation.resume(returning: false) }
    }

    private func cancel(_ id: UUID) {
        if let index = waiting.firstIndex(where: { $0.0 == id }) {
            waiting.remove(at: index).1.resume(returning: false)
        }
    }
}
