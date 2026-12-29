import Foundation

/// Bounded search fan-out. Deliver each finished source immediately without waiting for slower sources.
nonisolated enum CommunitySearchBatch {
    static func keyword(_ text: String) -> String? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? nil : query
    }

    static func uniqueResults<Result>(
        _ entries: [Result], excluding seenKeys: Set<String> = [], key: (Result) -> String
    ) -> [Result] {
        var keys = seenKeys
        return entries.filter { entry in
            let id = key(entry)
            return !id.isEmpty && keys.insert(id).inserted
        }
    }

    static func run<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], maximumConcurrent: Int = 3,
        search: @escaping @Sendable (Input) async -> Output,
        receive: @MainActor (Input, Output) -> Void
    ) async {
        guard !inputs.isEmpty, !Task.isCancelled else { return }
        await withTaskGroup(of: (Input, Output).self) { group in
            var pending = inputs.makeIterator()
            for _ in 0..<min(max(maximumConcurrent, 1), inputs.count) {
                if let input = pending.next() {
                    _ = group.addTaskUnlessCancelled { (input, await search(input)) }
                }
            }
            while let (input, result) = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                await receive(input, result)
                if let next = pending.next() {
                    _ = group.addTaskUnlessCancelled { (next, await search(next)) }
                }
            }
        }
    }
}
