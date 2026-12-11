import Foundation

@main
struct CoverLoadQueueChecks {
    @MainActor
    static func main() async throws {
        let queue = CoverLoadQueue(limit: 1)
        var started = 0
        func waiter() -> Task<Bool, Never> {
            Task { @MainActor in
                started += 1
                return await queue.acquire()
            }
        }

        try expect(await queue.acquire(), "admit an available slot")
        let cancelled = waiter()
        let next = waiter()
        while started < 2 { await Task.yield() }
        cancelled.cancel()
        try expect(await !cancelled.value, "cancellation frees the waiter even without a permit release")
        queue.release()
        try expect(await next.value, "release grants the next waiter")

        let disconnected = waiter()
        while started < 3 { await Task.yield() }
        queue.close()
        try expect(await !disconnected.value, "closing the session immediately clears queued work")
        queue.release()
        try expect(await !queue.acquire(), "a closed session cannot start new cover work")
        print("Cover load queue checks passed")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }
}
