import Foundation

/// In-memory WebDAV resource. No URLSession, real credentials, home directory or application defaults.
private actor TestDAV: DAVTransport {
    enum Mode { case normal, ignoreConditions, ignoreMatch, weakTag, offline, redirect, unauthorized, lostAck }
    private var resources: [URL: DAVResponse] = [:]
    private var number = 0
    private var mode = Mode.normal
    private(set) var writes = 0
    private(set) var requests = 0
    var count: Int { resources.count }
    func setMode(_ mode: Mode) { self.mode = mode }

    func send(_ request: URLRequest) throws -> DAVResponse {
        requests += 1
        let url = request.url!
        precondition(url.host == "example.invalid" && (url.path == "/dav/private" || url.path.hasPrefix("/dav/private/")))
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("test:fixture".utf8).base64EncodedString())
        func status(_ code: Int) -> DAVResponse { .init(status: code, tag: nil, data: Data()) }
        switch mode {
        case .offline: throw URLError(.notConnectedToInternet)
        case .redirect: return status(307)
        case .unauthorized: return status(401)
        default: break
        }
        let previous = resources[url]
        switch request.httpMethod {
        case "PROPFIND":
            precondition(request.value(forHTTPHeaderField: "Depth") == "0")
            return status(207)
        case "GET": return previous ?? status(404)
        case "PUT", "DELETE":
            let match = request.value(forHTTPHeaderField: "If-Match")
            let create = request.value(forHTTPHeaderField: "If-None-Match") == "*"
            precondition(create != (match != nil))
            if mode != .ignoreConditions && (create ? previous != nil : mode != .ignoreMatch && previous?.tag != match) { return status(412) }
            if request.httpMethod == "DELETE" {
                precondition(url.lastPathComponent.hasPrefix("AidokuProbe-"))
                resources[url] = nil
                return status(204)
            }
            if url.lastPathComponent == DAVEndpoint.filename { writes += 1 }
            number += 1
            let tag = (mode == .weakTag ? "W/" : "") + "\"v\(number)\""
            resources[url] = .init(status: 200, tag: tag, data: request.httpBody!)
            if mode == .lostAck && url.lastPathComponent == DAVEndpoint.filename { throw URLError(.timedOut) }
            return status(previous == nil ? 201 : 204)
        default: fatalError("Unexpected method")
        }
    }
}

/// Simulates the vendor hostname with no network access. No strong GET ETags.
private actor LockDAV: DAVTransport {
    enum Mode {
        case normal, ignoreLock, invalidToken, unsafeReplay, noLocks, busy, expired, denied, limited
        case createdOnUpdate, falseSuccess, droppedLock, falseReject, falseBypass, conflictWithoutFile
        case existingOnly, ignoresOverwrite, falseMoveReject, fakeMove, badStaging, existingLock404, moveDenied, lostMoveAck
        case conflict412, brokenRace, rejectBoth, deniedLock
    }
    var mode: Mode = .normal
    private var files: [URL: Data] = [:]
    private var locks: [URL: String] = [:]
    private var race: Data?
    private var moveRace: Data?
    private var moved: Set<URL> = []
    private(set) var probes = 0
    func replaceOnMove(_ data: Data) { moveRace = data }
    func uploadSeed(_ data: Data) {
        precondition(files.isEmpty)
        files[URL(string: "https://dav.jianguoyun.com/dav/aidoku/AidokuSync-v1.plist")!] = data
    }
    private(set) var writes = 0
    var count: Int { files.count }
    var held: Int { locks.count }
    func setMode(_ value: Mode) { mode = value }
    func replaceOnLock(_ data: Data) { race = data }

    func send(_ request: URLRequest) throws -> DAVResponse {
        let url = request.url!
        precondition(url.host == "dav.jianguoyun.com" && (url.path == "/dav/aidoku" || url.path.hasPrefix("/dav/aidoku/")))
        let isDocument = url.lastPathComponent == DAVEndpoint.filename
        if url.lastPathComponent.hasPrefix("AidokuProbe-") { probes += 1 }
        precondition(request.value(forHTTPHeaderField: "If-None-Match") == nil)
        precondition(request.value(forHTTPHeaderField: "If-Match") == nil)
        let previous = files[url]
        func response(_ status: Int, _ data: Data = Data(), token: String? = nil) -> DAVResponse {
            .init(status: status, tag: "bareVersion", data: data, lockToken: token)
        }
        switch request.httpMethod {
        case "PROPFIND": return response(207)
        case "GET": return response(previous == nil ? 404 : 200, previous ?? Data())
        case "LOCK":
            precondition(request.value(forHTTPHeaderField: "Depth") == "0")
            precondition(String(decoding: request.httpBody!, as: UTF8.self).contains("exclusive"))
            if mode == .existingLock404 || previous == nil { return response(404) }
            if mode == .deniedLock { return response(403) }
            if mode == .noLocks { return response(405) }
            if mode == .busy || locks[url] != nil { return response(423) }
            if mode == .invalidToken { return response(200, token: "<opaque:test> (<opaque:injected>)") }
            if isDocument, let replacement = race {
                files[url] = replacement
                race = nil
            }
            let created = files[url] == nil
            if created { files[url] = Data() }
            let token = "<opaquelocktoken:\(UUID().uuidString)>"
            locks[url] = token
            return response(created ? 201 : 200, token: token)
        case "UNLOCK":
            guard let token = locks[url], request.value(forHTTPHeaderField: "Lock-Token") == token else { return response(409) }
            locks[url] = nil
            return response(204)
        case "MOVE":
            precondition(!isDocument && locks[url] == nil)
            precondition(request.value(forHTTPHeaderField: "Overwrite") == "F")
            let destination = URL(string: request.value(forHTTPHeaderField: "Destination")!)!
            precondition(destination.deletingLastPathComponent() == url.deletingLastPathComponent())
            if mode == .moveDenied { return response(403) }
            let creatingDocument = destination.lastPathComponent == DAVEndpoint.filename
            if creatingDocument, let competing = moveRace {
                files[destination] = competing
                moveRace = nil
            }
            guard let previous else { return response(404) }
            if creatingDocument && mode == .conflictWithoutFile { return response(409) }
            if mode == .rejectBoth { return response(409) }
            if files[destination] != nil && mode != .ignoresOverwrite {
                if mode == .falseMoveReject { files[destination] = previous }
                if mode == .brokenRace && moved.contains(destination) { files[url] = nil }
                return response(mode == .conflict412 ? 412 : 409)
            }
            if creatingDocument { writes += 1 }
            if mode == .fakeMove { return response(201) }
            moved.insert(destination)
            files[destination] = previous
            files[url] = nil
            if creatingDocument && mode == .lostMoveAck { throw URLError(.timedOut) }
            return response(201)
        case "DELETE":
            precondition(!isDocument && locks[url] == nil)
            files[url] = nil
            return response(204)
        case "PUT":
            if mode == .denied { return response(403) }
            if mode == .limited { return response(429) }
            let condition = request.value(forHTTPHeaderField: "If")
            if mode == .expired && isDocument { locks[url] = nil }
            if let token = locks[url] {
                if mode != .ignoreLock && condition != "(\(token))" {
                    if mode == .falseBypass { files[url] = request.httpBody! }
                    return response(condition == nil ? 423 : 412)
                }
            } else if condition != nil && mode != .unsafeReplay {
                if mode == .falseReject { files[url] = request.httpBody! }
                return response(412)
            }
            if isDocument {
                precondition(locks[url] != nil)
                writes += 1
            }
            if mode == .falseSuccess && locks[url] != nil { return response(201) }
            if mode == .droppedLock && locks[url] != nil { locks[url] = nil }
            if mode == .badStaging && url.lastPathComponent.hasPrefix("AidokuStage-") { return response(201) }
            files[url] = request.httpBody!
            return response(previous == nil || mode == .createdOnUpdate || mode == .unsafeReplay ? 201 : 204)
        default: fatalError("Unexpected method")
        }
    }
}

@main
struct WebDAVSyncChecks {
    typealias Backup = CommunityMacBackup
    static let a = Backup.Work(sourceID: "zh.test", mangaKey: "a")
    static let b = Backup.Work(sourceID: "zh.test", mangaKey: "b")
    static let date = Date(timeIntervalSince1970: 1_800_000_000)
    static func book(_ work: Backup.Work) -> Backup.Book {
        .init(id: work, title: work.mangaKey, sourceName: "Test", viewer: 1)
    }
    static func page(_ index: Int, time: Double) -> Backup.Progress {
        .init(work: a, chapterKey: "1", completed: index == 9, pageIndex: index, pageCount: 10,
              textOffset: nil, dateRead: date.addingTimeInterval(time))
    }
    static func checkGenerationConflicts() throws {
        // Two writers started from the very same revision. A server restoring the other
        // branch later still presents a valid file, library UUID and generation number.
        let history = Backup.Recent(work: a, chapterKey: "1", title: "Chapter", date: date)
        let shelf = DAVShelf(books: [book(a)], progress: [page(1, time: 1)], recent: [history], sources: ["zh.test"])
        let seed = try DAVPlan(local: shelf, base: nil, remote: nil).target
        func branch(_ index: Int) throws -> DAVDocument {
            var updated = shelf
            updated.progress = [page(index, time: Double(index))]
            let target = try DAVPlan(local: updated, base: seed, remote: seed).target
            return try DAVDocument.decode(target.encoded())
        }
        let newer = try branch(9), stale = try branch(2)
        precondition(newer.libraryID == stale.libraryID && newer.generation == stale.generation)
        func reject(_ changed: DAVDocument, base: DAVDocument = newer) throws {
            do {
                let plan = try DAVPlan(local: base.shelf, base: base, remote: changed)
                throw NSError(domain: "AcceptedDivergentRevision.downloads=\(plan.downloads).review=\(plan.needsReview)", code: changed.generation)
            } catch DAVFailure.replaced {}
        }
        try reject(stale)
        var deleted = newer
        deleted.shelf.progress = []
        deleted.clearedProgress.insert(newer.shelf.progress[0].syncID)
        try reject(deleted)
        var changedHistory = newer
        changedHistory.shelf.recent = []
        changedHistory.removedHistory.insert(history.syncID)
        try reject(changedHistory)

        // Pending source installation and private history slots intentionally shorten the local projection.
        var partial = newer
        partial.shelf.sources = []
        partial.shelf.recent = []
        let retry = try DAVPlan(local: partial.shelf, base: partial, remote: newer)
        precondition(!retry.uploads && retry.target == newer && retry.sourcesToInstall == ["zh.test"])
        try reject(stale, base: partial)
        let replay = try DAVPlan(local: newer.shelf, base: newer, remote: newer)
        precondition(!replay.uploads && !replay.downloads && !replay.needsReview)
        deleted.generation += 1
        let legitimate = try DAVPlan(local: newer.shelf, base: newer, remote: deleted)
        precondition(legitimate.downloads && legitimate.target == deleted)
        print("PASS: divergent same-generation progress, tombstones and history rejected; partial baseline, replay and newer revision accepted")
    }

    static func checkMoveCreation(_ first: DAVPlan, endpoint: DAVEndpoint) async throws {
        let seed = try DAVDocument.initializationFile()
        let empty = try DAVDocument.decode(seed)
        let another = try DAVDocument.decode(DAVDocument.initializationFile())
        precondition(empty.shelf == DAVShelf() && empty.libraryID != another.libraryID && empty.generation == 1)
        for mode in [LockDAV.Mode.ignoresOverwrite, .falseMoveReject, .fakeMove, .moveDenied, .badStaging, .existingLock404, .brokenRace, .rejectBoth] {
            let service = LockDAV()
            await service.setMode(mode)
            let client = try DAVClient(endpoint, password: "fixture", transport: service)
            do { try await client.publish(first, against: nil); fatalError("unsafe first creation") }
            catch DAVWriteFailure.initialization(let reason) {
                precondition([.ignoresOverwrite, .falseMoveReject, .fakeMove, .moveDenied, .brokenRace, .rejectBoth].contains(mode))
                precondition(reason.contains("MOVE") || reason.contains("回读"))
            } catch DAVFailure.unsafe(let reason) {
                precondition(mode == .badStaging && reason.contains("暂存") || mode == .existingLock404 && reason.contains("已有测试文件"))
            }
            let writes = await service.writes
            let files = await service.count
            let held = await service.held
            precondition(writes == 0 && files == 0 && held == 0)
            if mode == .moveDenied {
                await service.uploadSeed(seed)
                var report = DAVClient.Diagnostics()
                let proof = try await client.diagnose(&report)!
                precondition(report.text.contains("首建未通过") && !proof.creation)
                let current = try await client.read()!
                let upload = try DAVPlan(local: first.local, base: nil, remote: current.document)
                precondition(upload.needsReview && upload.target.libraryID == empty.libraryID)
                try await client.publish(upload, against: current)
                let result = try await client.read()!
                precondition(result.document.shelf == first.local)
            }
        }
        let missing = LockDAV()
        await missing.setMode(.conflictWithoutFile)
        let absent = try DAVClient(endpoint, password: "fixture", transport: missing)
        do { try await absent.publish(first, against: nil); fatalError("409 without a document") }
        catch DAVFailure.status(409) {}
        let racing = LockDAV()
        await racing.setMode(.existingOnly)
        await racing.replaceOnMove(seed)
        let contender = try DAVClient(endpoint, password: "fixture", transport: racing)
        do { try await contender.publish(first, against: nil); fatalError("overwrote a competing first sync") }
        catch DAVFailure.changed {}
        let preserved = try await contender.read()!
        let writes = await racing.writes
        let remaining = await racing.count
        precondition(preserved.document == empty && writes == 0 && remaining == 1)
        let refreshed = try DAVPlan(local: first.local, base: nil, remote: preserved.document)
        precondition(refreshed.needsReview && refreshed.target.libraryID == empty.libraryID)
        let timeout = LockDAV()
        await timeout.setMode(.lostMoveAck)
        let original = try DAVClient(endpoint, password: "fixture", transport: timeout)
        do { try await original.publish(first, against: nil); fatalError("missing MOVE acknowledgement") } catch is URLError {}
        let stored = try await original.read()!
        let retry = try DAVPlan(local: first.local, base: nil, remote: stored.document)
        try await original.publish(retry, against: stored)
        let commits = await timeout.writes
        precondition(stored.document == first.target && !retry.uploads && commits == 1)
        print("MOVE checks passed: no-overwrite MOVE, races, lost acknowledgement, unsafe servers, manual initialization")
    }

    static func checkLocks(_ first: DAVPlan, other: DAVShelf) async throws {
        let url = try DAVEndpoint(address: "https://dav.jianguoyun.com/dav/aidoku/", username: "test")
        try await checkMoveCreation(first, endpoint: url)
        for mode in [LockDAV.Mode.existingOnly, .createdOnUpdate, .normal, .conflict412] {
            let service = LockDAV()
            await service.setMode(mode)
            let mac = try DAVClient(url, password: "fixture", transport: service)
            let phone = try DAVClient(url, password: "fixture", transport: service)
            var report = DAVClient.Diagnostics()
            let proof = try await mac.diagnose(&report)!
            precondition(report.text.contains(mode == .conflict412 ? "201 / 412" : "201 / 409"))
            precondition(!report.text.contains("fixture") && !report.text.contains("test") && !report.text.contains("dav/"))
            let otherEndpoint = try DAVEndpoint(address: "https://dav.jianguoyun.com/dav/other/", username: "test")
            let otherUser = try DAVEndpoint(address: url.directory.absoluteString, username: "Test")
            precondition(!proof.valid(for: otherEndpoint, creating: true) && !proof.valid(for: otherUser, creating: false))
            precondition(!proof.valid(for: url, creating: true, now: proof.checked.addingTimeInterval(86400)))
            precondition(!proof.valid(for: url, creating: false, now: proof.checked.addingTimeInterval(-1)))
            let serialized = try PropertyListEncoder().encode(proof)
            let restored = try PropertyListDecoder().decode(DAVClient.Verification.self, from: serialized)
            precondition(restored.valid(for: url, creating: true))
            let requests = await service.probes
            let probes = await service.count
            let testedWrites = await service.writes
            precondition(probes == 0 && testedWrites == 0)
            try await mac.publish(first, against: nil, verified: restored)
            let afterCreate = await service.probes
            precondition(afterCreate == requests)
            let current = try await phone.read()!
            precondition(current.tag == nil && current.document == first.target)
            let next = try DAVPlan(local: other, base: nil, remote: current.document)
            let update = try await phone.publish(next, against: current)!
            precondition(update.valid(for: url, creating: false) && !update.valid(for: url, creating: true))
            let afterUpdate = await service.probes
            do { try await mac.publish(next, against: current, verified: proof); fatalError("stale preview") } catch DAVFailure.changed {}
            let afterCached = await service.probes
            precondition(afterCached == afterUpdate && afterUpdate > afterCreate)
            let final = try await mac.read()!
            let writes = await service.writes
            let held = await service.held
            let files = await service.count
            precondition(final.document == next.target && writes == 2 && held == 0 && files == 1)
        }
        let independent = LockDAV()
        await independent.setMode(.deniedLock)
        var report = DAVClient.Diagnostics()
        do { _ = try await DAVClient(url, password: "fixture", transport: independent).diagnose(&report); fatalError("missing lock") }
        catch DAVWriteFailure.denied("LOCK") { precondition(report.text.contains("并发首建通过")) }
        for mode in [LockDAV.Mode.ignoreLock, .invalidToken, .unsafeReplay, .falseBypass, .noLocks, .busy, .denied, .limited,
                     .falseSuccess, .droppedLock, .falseReject] {
            let service = LockDAV()
            await service.setMode(mode)
            let client = try DAVClient(url, password: "fixture", transport: service)
            do { try await client.publish(first, against: nil); fatalError("accepted unsafe locks \(mode)") }
            catch DAVFailure.unsafe(let detail) {
                precondition(detail.contains("排他锁") || detail.contains("405"))
                if mode == .unsafeReplay { precondition(detail.contains("已释放锁的 PUT 返回 HTTP 201")) }
                if mode == .falseSuccess || mode == .falseReject { precondition(detail.contains("回读")) }
                if mode == .droppedLock { precondition(detail.contains("写入后")) }
            }
            catch DAVWriteFailure.locked where mode == .busy {}
            catch DAVWriteFailure.denied(let method) where mode == .denied { precondition(method == "PUT") }
            catch DAVWriteFailure.rateLimit where mode == .limited {}
            let writes = await service.writes
            precondition(writes == 0)
        }
        let service = LockDAV()
        let client = try DAVClient(url, password: "fixture", transport: service)
        try await client.publish(first, against: nil)
        let rev = try await client.read()!
        let next = try DAVPlan(local: other, base: nil, remote: rev.document)
        await service.setMode(.expired)
        do { try await client.publish(next, against: rev); fatalError("expired lock") } catch DAVFailure.changed {}
        await service.setMode(.normal)
        var competing = rev.document
        competing.generation += 1
        await service.replaceOnLock(try competing.encoded())
        do { try await client.publish(next, against: rev); fatalError("racing update") } catch DAVFailure.changed {}
        let survived = try await client.read()!
        let writes = await service.writes
        let held = await service.held
        precondition(survived.document == competing && writes == 1 && held == 0)
        print("Lock checks passed: diagnostics, cache scope, MOVE 409/412 and locked updates, token enforcement, expiry, concurrent edits and cleanup")
    }

    /// Legacy v1 payload emitted before installed-source sync existed (no sources/removedSources/tracksSources keys).
    private struct LegacyShelfV1: Encodable {
        var books: [Backup.Book] = []
        var categories: [Backup.Category] = []
        var progress: [Backup.Progress] = []
        var recent: [Backup.Recent] = []
    }
    private struct LegacyDocumentV1: Encodable {
        var format = "com.astrolithia.aidoku.sync.v1"
        var libraryID: UUID
        var generation: Int
        var shelf: LegacyShelfV1
        var removedBooks: Set<DAVShelf.Work> = []
        var removedCategories: Set<UUID> = []
        var clearedProgress: Set<DAVShelf.Chapter> = []
        var removedHistory: Set<DAVShelf.Chapter> = []
    }

    static func checkSources() throws {
        // 1. Source ID validation and sources-only shelf support
        for bad in ["", ".", "..", "../escape", "UPPER", "zh/bad", String(repeating: "a", count: 129)] {
            var invalidShelf = DAVShelf(sources: [bad])
            do { try invalidShelf.normalize(); fatalError("accepted bad source id \(bad)") }
            catch DAVFailure.invalid {}
        }
        var duplicateShelf = DAVShelf(sources: ["zh.copy", "zh.copy"])
        do { try duplicateShelf.normalize(); fatalError("accepted duplicate source id") }
        catch DAVFailure.invalid {}

        let sourcesOnly = DAVShelf(sources: ["zh.wenku8", "zh.copymanga"])
        let planA = try DAVPlan(local: sourcesOnly, base: nil, remote: nil)
        precondition(planA.target.shelf.sources == ["zh.copymanga", "zh.wenku8"])
        precondition(planA.target.tracksSources == true && planA.uploads && planA.sourcesToInstall.isEmpty && planA.sourcesToUninstall.isEmpty)

        // 2. Fresh device merges sources without deleting remote ones
        let deviceBLocal = DAVShelf(sources: ["zh.zaimanhua"])
        let planB = try DAVPlan(local: deviceBLocal, base: nil, remote: planA.target)
        let allThree = ["zh.copymanga", "zh.wenku8", "zh.zaimanhua"]
        precondition(planB.target.shelf.sources == allThree)
        precondition(planB.sourcesToInstall == ["zh.copymanga", "zh.wenku8"])
        precondition(planB.sourcesToUninstall.isEmpty && planB.uploads)

        // 3. Failed local install stays out of baseline and must NEVER delete remote source on next sync
        var baselineB = planB.target
        baselineB.shelf.sources = ["zh.copymanga", "zh.zaimanhua"]
        let partialLocal = DAVShelf(sources: ["zh.copymanga", "zh.zaimanhua"])
        let retryB = try DAVPlan(local: partialLocal, base: baselineB, remote: planB.target)
        precondition(retryB.target.shelf.sources == allThree)
        precondition(retryB.target.removedSources.isEmpty)
        precondition(retryB.sourcesToInstall == ["zh.wenku8"] && retryB.sourcesToUninstall.isEmpty)
        precondition(!retryB.uploads && !retryB.downloads && !retryB.needsReview)

        // 4. Adding a new source on another device auto-syncs without requiring manual review
        var addedDoc = planB.target
        addedDoc.shelf.sources.append("zh.zero")
        try addedDoc.shelf.normalize()
        addedDoc.generation += 1
        let pullNewSource = try DAVPlan(local: DAVShelf(sources: allThree), base: planB.target, remote: addedDoc)
        precondition(pullNewSource.sourcesToInstall == ["zh.zero"] && pullNewSource.sourcesToUninstall.isEmpty)
        precondition(!pullNewSource.uploads && !pullNewSource.downloads && !pullNewSource.needsReview)

        // 5. Explicit uninstall creates tombstone and requires review on peers before uninstalling locally
        let afterUninstallA = try DAVPlan(local: DAVShelf(sources: ["zh.copymanga", "zh.zaimanhua"]), base: planB.target, remote: planB.target)
        precondition(afterUninstallA.target.shelf.sources == ["zh.copymanga", "zh.zaimanhua"])
        precondition(afterUninstallA.target.removedSources == ["zh.wenku8"] && afterUninstallA.uploads)

        let peerSeesUninstall = try DAVPlan(local: DAVShelf(sources: allThree), base: planB.target, remote: afterUninstallA.target)
        precondition(peerSeesUninstall.target.shelf.sources == ["zh.copymanga", "zh.zaimanhua"])
        precondition(peerSeesUninstall.sourcesToUninstall == ["zh.wenku8"] && peerSeesUninstall.downloads && peerSeesUninstall.needsReview)

        // 6. Missing source tombstone on a source-tracking remote is rejected
        var untombstoned = afterUninstallA.target
        untombstoned.removedSources = []
        do { _ = try DAVPlan(local: DAVShelf(sources: allThree), base: planB.target, remote: untombstoned); fatalError("missing source tombstone") }
        catch DAVFailure.invalid {}

        // 7. Re-installing a previously uninstalled source clears the tombstone
        let reinstallA = try DAVPlan(local: DAVShelf(sources: allThree), base: afterUninstallA.target, remote: afterUninstallA.target)
        precondition(reinstallA.target.shelf.sources == allThree && reinstallA.target.removedSources.isEmpty && reinstallA.uploads)

        // 8. Emptying all sources requires manual review
        let clearAllSources = try DAVPlan(local: DAVShelf(), base: planA.target, remote: planA.target)
        precondition(clearAllSources.target.shelf.sources.isEmpty && clearAllSources.needsReview)

        // 9. Backward compatibility with legacy v1.7.0 plist lacking source fields (including mixed-version sync)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let legacyData = try encoder.encode(LegacyDocumentV1(
            libraryID: planB.target.libraryID,
            generation: planB.target.generation + 1,
            shelf: LegacyShelfV1(books: [book(a)])
        ))
        let legacyDecoded = try DAVDocument.decode(legacyData)
        precondition(legacyDecoded.tracksSources == nil && legacyDecoded.shelf.sources.isEmpty && legacyDecoded.removedSources.isEmpty)

        let mixedUpgrade = try DAVPlan(
            local: DAVShelf(books: [book(a)], sources: ["zh.copymanga", "zh.wenku8"]),
            base: planB.target,
            remote: legacyDecoded
        )
        precondition(mixedUpgrade.target.tracksSources == true)
        precondition(mixedUpgrade.target.shelf.sources == ["zh.copymanga", "zh.wenku8"])
        precondition(mixedUpgrade.sourcesToUninstall.isEmpty && mixedUpgrade.uploads)

        // 10. Reject overlapping sources and removedSources during decode
        var overlapping = afterUninstallA.target
        overlapping.shelf.sources.append("zh.wenku8")
        do { _ = try DAVDocument.decode(overlapping.encoded()); fatalError("overlapping source tombstone") }
        catch DAVFailure.invalid {}

        print("Source sync checks passed: validation, first union, partial install baseline, auto-install, uninstall review, tombstones, reinstall, legacy v1 compatibility")
    }

    static func checkCatalogues() throws {
        let t1 = date
        let t2 = date.addingTimeInterval(120)
        let t3 = date.addingTimeInterval(240)

        // 1. Validation: orphan catalogue, duplicate work, empty key, duplicate key, catalogue on empty shelf
        var orphan = DAVShelf(books: [book(a)], catalogues: [.init(work: b, chapters: ["1"], updatedAt: t1)])
        do { try orphan.normalize(); fatalError("accepted orphan catalogue") } catch DAVFailure.invalid {}
        var dupWork = DAVShelf(books: [book(a)], catalogues: [
            .init(work: a, chapters: ["1"], updatedAt: t1),
            .init(work: a, chapters: ["2"], updatedAt: t2)
        ])
        do { try dupWork.normalize(); fatalError("accepted duplicate work catalogue") } catch DAVFailure.invalid {}
        var emptyKey = DAVShelf(books: [book(a)], catalogues: [.init(work: a, chapters: [""], updatedAt: t1)])
        do { try emptyKey.normalize(); fatalError("accepted empty chapter key") } catch DAVFailure.invalid {}
        var dupKey = DAVShelf(books: [book(a)], catalogues: [.init(work: a, chapters: ["1", "1"], updatedAt: t1)])
        do { try dupKey.normalize(); fatalError("accepted duplicate chapter key") } catch DAVFailure.invalid {}
        var emptyShelf = DAVShelf(catalogues: [.init(work: a, chapters: ["1"], updatedAt: t1)])
        do { try emptyShelf.normalize(); fatalError("accepted catalogue without books") } catch DAVFailure.invalid {}

        // 2. Device A uploads book + catalogue; Device B without local catalogue downloads it without deleting or conflicting
        let shelfA = DAVShelf(
            books: [book(a)],
            catalogues: [.init(work: a, chapters: ["ch2", "ch1"], updatedAt: t1)]
        )
        let uploadA = try DAVPlan(local: shelfA, base: nil, remote: nil)
        precondition(uploadA.target.shelf.catalogues == [.init(work: a, chapters: ["ch1", "ch2"], updatedAt: t1)])
        let encodedA = try uploadA.target.encoded()
        let decodedA = try DAVDocument.decode(encodedA)
        precondition(decodedA == uploadA.target)

        // Device B already has book(a) synced earlier without catalogue, or joins fresh
        let shelfB = DAVShelf(books: [book(a)], catalogues: [])
        let joinB = try DAVPlan(local: shelfB, base: nil, remote: decodedA)
        precondition(joinB.target.shelf.catalogues == decodedA.shelf.catalogues)
        precondition(!joinB.uploads && joinB.downloads && joinB.downloadsCatalogues && !joinB.downloadsCoreData)
        precondition(joinB.conflicts == 0)

        // Steady-state sync when Device B had no catalogue in baseline pulls remote catalogue without needsReview
        var baselineNoCat = decodedA
        baselineNoCat.shelf.catalogues = []
        let pullCatOnly = try DAVPlan(local: shelfB, base: baselineNoCat, remote: decodedA)
        precondition(!pullCatOnly.uploads && pullCatOnly.downloads && pullCatOnly.downloadsCatalogues && !pullCatOnly.downloadsCoreData)
        precondition(!pullCatOnly.needsReview && pullCatOnly.conflicts == 0)
        precondition(pullCatOnly.target.shelf.catalogues == decodedA.shelf.catalogues)

        // 3. Three-way merge: newer catalogue wins on concurrent refresh without raising conflicts or needsReview
        var localNewer = shelfA
        localNewer.catalogues = [.init(work: a, chapters: ["ch1", "ch2", "ch3"], updatedAt: t3)]
        var remoteOlder = decodedA
        remoteOlder.shelf.catalogues = [.init(work: a, chapters: ["ch1", "ch2", "ch2b"], updatedAt: t2)]
        remoteOlder.generation += 1
        let mergeNewerLocal = try DAVPlan(local: localNewer, base: decodedA, remote: remoteOlder)
        precondition(mergeNewerLocal.conflicts == 0 && !mergeNewerLocal.needsReview && mergeNewerLocal.uploads)
        precondition(mergeNewerLocal.target.shelf.catalogues == [.init(work: a, chapters: ["ch1", "ch2", "ch3"], updatedAt: t3)])

        // Non-empty beats empty when timestamps are nil/equal
        let emptyLocal = DAVShelf(books: [book(a)], catalogues: [.init(work: a, chapters: [], updatedAt: nil)])
        var nonEmptyRemote = decodedA
        nonEmptyRemote.shelf.catalogues = [.init(work: a, chapters: ["ch1"], updatedAt: nil)]
        nonEmptyRemote.generation += 1
        let preferNonEmpty = try DAVPlan(local: emptyLocal, base: nil, remote: nonEmptyRemote)
        precondition(preferNonEmpty.target.shelf.catalogues == [.init(work: a, chapters: ["ch1"], updatedAt: nil)])

        // 4. Removing a book prunes its catalogue cleanly
        let twoBooks = DAVShelf(
            books: [book(a), book(b)],
            catalogues: [
                .init(work: a, chapters: ["ch1"], updatedAt: t1),
                .init(work: b, chapters: ["b1", "b2"], updatedAt: t1)
            ]
        )
        let seedTwo = try DAVPlan(local: twoBooks, base: nil, remote: nil).target
        let removedB = DAVShelf(books: [book(a)], catalogues: [.init(work: a, chapters: ["ch1"], updatedAt: t1)])
        let prunePlan = try DAVPlan(local: removedB, base: seedTwo, remote: seedTwo)
        precondition(prunePlan.target.shelf.catalogues.map(\.work) == [a])

        // 5. Legacy v1 payload lacking catalogues preserves local catalogues on mixed-version sync
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let legacyData = try encoder.encode(LegacyDocumentV1(
            libraryID: decodedA.libraryID,
            generation: decodedA.generation + 1,
            shelf: LegacyShelfV1(books: [book(a)])
        ))
        let legacyDecoded = try DAVDocument.decode(legacyData)
        precondition(legacyDecoded.shelf.catalogues.isEmpty)
        let mixedSync = try DAVPlan(local: shelfA, base: decodedA, remote: legacyDecoded)
        precondition(mixedSync.target.shelf.catalogues == decodedA.shelf.catalogues && mixedSync.uploads && mixedSync.conflicts == 0)

        // 6. Divergent catalogue at the same generation is rejected
        var divergent = decodedA
        divergent.shelf.catalogues = [.init(work: a, chapters: ["ch1", "ch2", "ch9"], updatedAt: t2)]
        do {
            _ = try DAVPlan(local: decodedA.shelf, base: decodedA, remote: divergent)
            fatalError("accepted divergent same-generation catalogue")
        } catch DAVFailure.replaced {}

        print("Catalogue sync checks passed: validation, download-only, three-way merge, pruning, legacy v1 compatibility, generation conflict")
    }

    static func main() async throws {
        for address in ["http://example.invalid", "https://user@example.invalid", "https://example.invalid/dav?key=1", "https://example.invalid/#x"] {
            do { _ = try DAVEndpoint(address: address, username: "test"); fatalError("unsafe endpoint") }
            catch DAVFailure.address {}
        }
        let endpoint = try DAVEndpoint(address: "https://example.invalid/dav/private", username: "test")
        let server = TestDAV()
        let mac = try DAVClient(endpoint, password: "fixture", transport: server)
        let phone = try DAVClient(endpoint, password: "fixture", transport: server)
        try await phone.test()
        var standard = DAVClient.Diagnostics()
        let proof = try await phone.diagnose(&standard)
        precondition(proof == nil && standard.text.contains("强 ETag") && !standard.text.contains("坚果云"))
        let initialWrites = await server.writes
        precondition(initialWrites == 0)
        let category = UUID()
        let text = Backup.Progress(work: a, chapterKey: "2", completed: false, pageIndex: nil, pageCount: nil,
                                   textOffset: 990, dateRead: date)
        let record = Backup.Recent(work: a, chapterKey: "2", title: "阅读", date: date)
        let shelf = DAVShelf(books: [book(a)], categories: [.init(id: category, name: "书架", members: [a])],
                             progress: [page(2, time: 0), text], recent: [record])
        let suite = "AidokuDAVTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for row in shelf.progress {
            let chapter = CommunityChapterProgress(sourceID: a.sourceID, mangaKey: a.mangaKey, chapterKey: row.chapterKey)
            let applied = try chapter.restoreMacProgress(row, in: defaults)
            precondition(applied)
        }
        precondition(CommunityChapterProgress.macBackupProgress(for: [a], in: defaults) == shelf.progress)
        let image = CommunityChapterProgress(sourceID: a.sourceID, mangaKey: a.mangaKey, chapterKey: "1")
        precondition(image.resumePageIndex(pageCount: 10, allowsImportedResume: true, in: defaults) == 2)
        precondition(image.resumePageIndex(pageCount: 12, allowsImportedResume: true, in: defaults) == 0)
        image.markUnread(in: defaults)
        precondition(CommunityChapterProgress.macBackupProgress(for: [a], in: defaults) == [text])
        image.markRead(in: defaults)
        precondition(CommunityChapterProgress.macBackupProgress(for: [a], in: defaults).first?.completed == true)
        let first = try DAVPlan(local: shelf, base: nil, remote: nil)
        precondition(first.needsReview && first.changes.count == 3)
        try await mac.publish(first, against: nil)
        let rev1 = try await phone.read()!
        precondition(rev1.document.shelf == shelf)
        let other = DAVShelf(books: [book(b)], categories: [.init(id: UUID(), name: "书架", members: [b])])
        try await checkLocks(first, other: other)
        let union = try DAVPlan(local: other, base: nil, remote: rev1.document)
        precondition(union.target.shelf.ids == [a,b] && union.target.shelf.categories.count == 1)
        precondition(union.target.shelf.categories[0].members == [a,b])
        try await phone.publish(union, against: rev1)
        let rev2 = try await mac.read()!
        let pull = try DAVPlan(local: shelf, base: rev1.document, remote: rev2.document)
        precondition(!pull.uploads && pull.downloads)
        try await mac.publish(pull, against: rev2)
        let both = rev2.document.shelf
        var offline = both
        offline.progress[0] = page(5, time: 2)
        let stale = try DAVPlan(local: offline, base: rev2.document, remote: rev2.document)
        var newer = both
        newer.progress[0] = page(9, time: 5)
        newer.categories = [.init(id: category, name: "新名称", members: [a])]
        let newPlan = try DAVPlan(local: newer, base: rev2.document, remote: rev2.document)
        try await mac.publish(newPlan, against: rev2)
        do { try await phone.publish(stale, against: rev2); fatalError("stale overwrite") } catch DAVFailure.changed {}
        let rev3 = try await phone.read()!
        let olderImport = try DAVPlan(local: offline, base: rev3.document, remote: rev3.document)
        precondition(olderImport.target.shelf.progress == newer.progress)
        let simultaneous = try DAVPlan(local: DAVShelf(), base: rev2.document, remote: rev3.document)
        precondition(simultaneous.needsReview && simultaneous.conflicts > 0)
        var malformed = rev3.document
        malformed.shelf.progress = []
        do { _ = try DAVPlan(local: both, base: rev2.document, remote: malformed); fatalError("missing tombstone") }
        catch DAVFailure.invalid {}
        let recovered = try DAVPlan(local: offline, base: rev2.document, remote: rev3.document)
        precondition(recovered.conflicts == 1 && recovered.target.shelf == newer && !recovered.uploads)
        var reduced = newer
        reduced.books = [book(a)]
        reduced.progress.removeFirst()
        reduced.categories = []
        reduced.recent = []
        let remove = try DAVPlan(local: reduced, base: rev3.document, remote: rev3.document)
        try await phone.publish(remove, against: rev3)
        let rev4 = try await mac.read()!
        let unmodified = try DAVPlan(local: newer, base: rev3.document, remote: rev4.document)
        precondition(unmodified.target.shelf == reduced && unmodified.removed.map(\.id) == [b])
        let fresh = try DAVPlan(local: newer, base: nil, remote: rev4.document)
        precondition(fresh.target.shelf == reduced && !fresh.uploads)
        let repeatPlan = try DAVPlan(local: reduced, base: rev4.document, remote: rev4.document)
        precondition(!repeatPlan.uploads && !repeatPlan.downloads)
        let readd = try DAVPlan(local: newer, base: rev4.document, remote: rev4.document)
        precondition(readd.target.shelf.books.count == 2 && readd.target.shelf.progress.count == 2)
        do { _ = try DAVPlan(local: reduced, base: rev4.document, remote: nil); fatalError("missing resource") }
        catch DAVFailure.replaced {}
        do { _ = try DAVPlan(local: reduced, base: rev4.document, remote: rev1.document); fatalError("rollback") }
        catch DAVFailure.replaced {}
        do { _ = try DAVDocument.decode(Data("invalid".utf8)); fatalError("bad payload") } catch DAVFailure.invalid {}
        var duplicate = rev4.document
        duplicate.shelf.books.append(book(a))
        do { _ = try DAVDocument.decode(duplicate.encoded()); fatalError("duplicate identity") } catch Backup.Failure.invalid {}
        let resources = await server.count
        precondition(resources == 1)
        let timeout = TestDAV()
        let reconnect = try DAVClient(endpoint, password: "fixture", transport: timeout)
        await timeout.setMode(.lostAck)
        do { try await reconnect.publish(first, against: nil); fatalError("lost acknowledgement") } catch is URLError {}
        await timeout.setMode(.normal)
        let retryRevision = try await reconnect.read()!
        let retry = try DAVPlan(local: shelf, base: nil, remote: retryRevision.document)
        try await reconnect.publish(retry, against: retryRevision)
        let attempts = await timeout.writes
        precondition(attempts == 1 && !retry.uploads)
        for mode in [TestDAV.Mode.ignoreConditions, .ignoreMatch, .weakTag] {
            let unsafe = TestDAV()
            await unsafe.setMode(mode)
            let client = try DAVClient(endpoint, password: "fixture", transport: unsafe)
            do { try await client.publish(first, against: nil); fatalError("unsafe server") } catch DAVFailure.unsafe {}
            let writes = await unsafe.writes
            precondition(writes == 0)
        }
        await server.setMode(.offline)
        do { _ = try await phone.read(); fatalError("offline") } catch is URLError {}
        await server.setMode(.redirect)
        do { _ = try await phone.read(); fatalError("redirect") } catch DAVFailure.redirect {}
        await server.setMode(.unauthorized)
        do { _ = try await phone.read(); fatalError("auth") } catch DAVFailure.auth {}
        await server.setMode(.normal)
        let final = try await phone.read()
        precondition(final == rev4)
        try checkSources()
        try checkCatalogues()
        try checkGenerationConflicts()
        print("WebDAV checks passed: first union, categories, manga/novel, history, sources, catalogues, concurrent 412, deletion, replay, rollback, bad data, unsafe servers, network errors")
    }
}
