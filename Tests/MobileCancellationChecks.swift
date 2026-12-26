import Foundation

@main
struct MobileCancellationChecks {
    static func main() async {
        precondition(MobileCancellation.isCancelled(CancellationError()))
        precondition(MobileCancellation.isCancelled(URLError(.cancelled)))
        precondition(
            MobileCancellation.isCancelled(
                NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
            )
        )
        precondition(!MobileCancellation.isCancelled(URLError(.notConnectedToInternet)))
        precondition(!MobileCancellation.isCancelled(URLError(.badServerResponse)))
        precondition(!MobileCancellation.isCancelled(CocoaError(.fileNoSuchFile)))

        let cancelledFromTask = Task<Bool, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return MobileCancellation.isCancelled(URLError(.timedOut))
        }
        let isTaskCancelled = await cancelledFromTask.value
        precondition(isTaskCancelled)

        print("Mobile cancellation checks passed: CancellationError, URLError.cancelled, NSURLErrorCancelled, and Task.isCancelled")
    }
}
