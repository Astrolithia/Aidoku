import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class ShioriIngestHub {
    static let shared = ShioriIngestHub()
    private(set) var controllers: [UUID: ShioriIngestController] = [:]

    func controller(for session: OPDSWindowSession, client: OPDSClient, store: ShioriIngestStore) -> ShioriIngestController {
        if let existing = controllers[session.id], existing.client === client {
            existing.refreshExternalState()
            return existing
        }
        controllers[session.id]?.cancelActiveWork()
        let created = ShioriIngestController(session: session, client: client, store: store)
        controllers[session.id] = created
        return created
    }

    func existing(for session: OPDSWindowSession) -> ShioriIngestController? {
        guard let currentClient = session.client else {
            if let stale = controllers.removeValue(forKey: session.id) {
                stale.cancelActiveWork()
            }
            return nil
        }
        guard let existing = controllers[session.id] else { return nil }
        guard existing.client === currentClient else {
            existing.cancelActiveWork()
            controllers.removeValue(forKey: session.id)
            return nil
        }
        return existing
    }

    func reset(for session: OPDSWindowSession) {
        if let removed = controllers.removeValue(forKey: session.id) {
            removed.cancelActiveWork()
        }
    }
}

/// Window-scoped ingest queue and serial uploader bound to an `OPDSWindowSession` + `OPDSClient`.
/// Closing the ingest sheet only hides the UI; active uploads and queue state survive until
/// explicitly cancelled, cleared, or the OPDS connection is disconnected.
@MainActor
@Observable
final class ShioriIngestController {
    struct QueueItem: Identifiable {
        let inspection: ShioriCBZInspection
        var draft: ShioriIngest.BatchDraft
        var job: ShioriIngest.Job?
        var awaitingRemoteObject = false
        var itemError: String?
        var manualTitle = false
        var manualPath = false

        var query: ShioriIngest.TargetQuery { .init(draft) }
        var id: UUID { draft.id }
    }

    struct SerialBatchProgress {
        let total: Int
        var current: Int
        var activeItemID: UUID?
        var published = 0
        var waiting = 0
        var failed = 0
        var rateLimited = false

        var completed: Int { published + waiting + failed }
    }

    struct LookupTask: Equatable {
        let queries: [ShioriIngest.TargetQuery]
        let retry: Int
    }

    static func controller(for session: OPDSWindowSession, client: OPDSClient, store: ShioriIngestStore) -> ShioriIngestController {
        ShioriIngestHub.shared.controller(for: session, client: client, store: store)
    }

    static func existing(for session: OPDSWindowSession) -> ShioriIngestController? {
        ShioriIngestHub.shared.existing(for: session)
    }

    static func reset(for session: OPDSWindowSession) {
        ShioriIngestHub.shared.reset(for: session)
    }

    let session: OPDSWindowSession
    let client: OPDSClient
    let store: ShioriIngestStore

    var queue: [QueueItem] = []
    var selectedID: UUID?
    var targets: [ShioriIngest.TargetQuery: ShioriIngest.TargetLookup] = [:]
    var choices: [ShioriIngest.TargetQuery: ShioriIngest.ImportTarget] = [:]
    var retryLookup = 0
    var confirmedLegacy = Set<ShioriIngest.TargetQuery>()

    var batchSeriesTitle = ""
    var batchWriter = ""
    var batchCategory = ""
    var batchBackend = ShioriIngest.defaultBackend

    var isWorking = false
    var statusMessage: String?
    var noticeMessage: String?
    var errorMessage: String?
    var records: [ShioriIngestRecord] = []
    var publishedAny = false
    var transferProgress: Double?
    var transferLabel = ""
    var directEnabled = false
    var namingFormat = ShioriIngestNaming.Format.load()
    var serialCooldown = ShioriIngest.SerialCooldown.load()
    var batchProgress: SerialBatchProgress?

    private var workerTask: Task<Void, Never>?
    private var activeUpload: UUID?
    private var transferStart: ContinuousClock.Instant?
    private var queuedPendingURLs: [URL] = []

    init(session: OPDSWindowSession, client: OPDSClient, store: ShioriIngestStore) {
        self.session = session
        self.client = client
        self.store = store
        self.records = store.records
        self.directEnabled = uploadSettings?.enabled == true
    }

    var uploadSettings: OpenListUploadSettings? {
        client.uploadProfileScope.map { OpenListUploadSettings(scope: $0) }
    }

    var targetQueries: [ShioriIngest.TargetQuery] {
        guard client.access.canWrite else { return [] }
        var seen = Set<ShioriIngest.TargetQuery>()
        return queue.filter { $0.job == nil }.map(\.query).filter {
            !$0.series_title.isEmpty && !$0.backend.isEmpty && seen.insert($0).inserted
        }
    }

    var lookupTask: LookupTask {
        LookupTask(queries: targetQueries, retry: retryLookup)
    }

    var conflicts: [ShioriIngest.BatchConflict] {
        ShioriIngest.BatchPlan.detectConflicts(in: queue.map { resolvedDraft($0) })
    }

    var convertedItemsCount: Int {
        queue.filter { $0.inspection.kind.stagedCBZURL != nil }.count
    }

    var actionableQueueIDs: [UUID] {
        queue.filter { $0.job == nil || $0.job?.status == .pending }.map(\.id)
    }

    var publishedCountInQueue: Int {
        queue.filter { $0.job?.status == .published }.count
    }

    var failedCountInQueue: Int {
        queue.filter { $0.itemError != nil || $0.job?.status == .failed || $0.job?.status == .conflict }.count
    }

    var pendingJobCountInQueue: Int {
        queue.filter { $0.job?.status == .pending }.count
    }

    var unregisteredCountInQueue: Int {
        queue.filter { $0.job == nil }.count
    }

    var historicalPendingRecordsCount: Int {
        let activeJobIDs = Set(queue.compactMap { $0.job?.id })
        return records.filter { $0.status == .pending && !activeJobIDs.contains($0.id) }.count
    }

    var distinctSeriesCount: Int {
        Set(queue.map { $0.draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }).count
    }

    var selectedQueueIndex: Int? {
        if let selectedID, let idx = queue.firstIndex(where: { $0.id == selectedID }) {
            return idx
        }
        return queue.indices.first
    }

    var selectedSeriesTitle: String {
        guard let index = selectedQueueIndex else { return "" }
        return queue[index].draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var selectedSeriesCountInQueue: Int {
        let target = selectedSeriesTitle
        guard !target.isEmpty else { return 0 }
        return queue.filter { $0.draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines) == target }.count
    }

    var namingFormatSummary: String {
        namingFormat.matchingPreset?.label ?? "自定义"
    }

    var primaryUploadButtonTitle: String {
        let count = actionableQueueIDs.count
        if queue.count <= 1 { return "上传并入库" }
        if publishedCountInQueue > 0 && count > 0 { return "继续串行发布（\(count) 册）" }
        return "串行发布全部（\(count) 册）"
    }

    var primaryUploadBlockedReason: String? {
        guard !queue.isEmpty else { return nil }
        if !client.access.canWrite { return "当前令牌无写入权限" }
        if !conflicts.isEmpty { return "请先解决路径或卷号冲突" }
        if actionableQueueIDs.isEmpty { return "队列中全部卷已发布" }
        if !queue.allSatisfy({ ready($0) }) {
            let waitingLookup = queue.contains { $0.job == nil && targets[$0.query] == nil }
            return waitingLookup ? "正在识别目标目录…" : "请先在右侧确认目标目录"
        }
        return nil
    }

    // MARK: - Toolbar Status Capsule (visible even when sheet is closed)

    var toolbarBadgeTitle: String {
        if isWorking {
            if let bp = batchProgress, bp.total > 1 {
                if let p = transferProgress {
                    return "入库中 \(bp.current)/\(bp.total) · \(Int(p * 100))%"
                }
                return "入库中 \(bp.current)/\(bp.total)"
            }
            if let p = transferProgress {
                return "上传中 \(Int(p * 100))%"
            }
            return "入库处理中…"
        }
        if !queue.isEmpty {
            if failedCountInQueue > 0 {
                return "入库异常（\(failedCountInQueue)）"
            }
            if actionableQueueIDs.isEmpty && publishedCountInQueue > 0 {
                return "入库完成（\(publishedCountInQueue) 册）"
            }
            if !actionableQueueIDs.isEmpty {
                return "待入库（\(actionableQueueIDs.count) 册）"
            }
        }
        if historicalPendingRecordsCount > 0 {
            return "待核验（\(historicalPendingRecordsCount)）"
        }
        return "入库…"
    }

    var toolbarBadgeIcon: String {
        if isWorking { return "arrow.up.circle" }
        if failedCountInQueue > 0 { return "exclamationmark.circle" }
        if !queue.isEmpty && actionableQueueIDs.isEmpty && publishedCountInQueue > 0 { return "checkmark.circle" }
        return "doc.badge.plus"
    }

    var toolbarHelpText: String {
        if isWorking {
            let parts = [statusMessage, transferLabel.isEmpty ? nil : transferLabel].compactMap { $0 }
            return parts.isEmpty ? "正在后台执行入库任务，点击展开进度窗口" : parts.joined(separator: " · ")
        }
        if let err = errorMessage, !err.isEmpty {
            return "入库提示：\(err)"
        }
        if let notice = noticeMessage, !notice.isEmpty {
            return notice
        }
        return "批量或单卷预检 CBZ / EPUB 并通过 Shiori Server 核验发布（⇧⌘I）"
    }

    // MARK: - State & Queue Mutations

    func refreshExternalState() {
        records = store.records
        directEnabled = uploadSettings?.enabled == true
        namingFormat = ShioriIngestNaming.Format.load()
        serialCooldown = ShioriIngest.SerialCooldown.load()
    }

    func enqueueIncomingURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        queuedPendingURLs.append(contentsOf: urls)
        if workerTask == nil {
            startTask {}
        }
    }

    func cancelActiveWork() {
        workerTask?.cancel()
    }

    func ready(_ item: QueueItem) -> Bool {
        if item.job != nil { return true }
        if targets[item.query] == .legacy { return confirmedLegacy.contains(item.query) }
        return targets[item.query]?.ready(choices[item.query]) == true
    }

    func resolvedDraft(_ item: QueueItem) -> ShioriIngest.BatchDraft {
        guard item.job == nil else { return item.draft }
        let target = targets[item.query]?.selected(choices[item.query])
        return item.draft.applyingDirectory(target, manual: item.manualPath, namingFormat: namingFormat)
    }

    func loadTargets() async {
        let queries = targetQueries
        let active = Set(queries)
        targets = targets.filter { active.contains($0.key) }
        choices = choices.filter { active.contains($0.key) }
        confirmedLegacy.formIntersection(active)
        guard queries.contains(where: { targets[$0] == nil }) else { return }
        try? await Task.sleep(for: .milliseconds(300))
        for query in queries where targets[query] == nil {
            guard !Task.isCancelled, session.client === client else { return }
            let result: ShioriIngest.TargetLookup
            do { result = try await client.importTargets(query) }
            catch { result = .failed }
            guard !Task.isCancelled, session.client === client else { return }
            targets[query] = result
        }
    }

    func syncAutoFields(at index: Int) {
        guard queue.indices.contains(index), queue[index].job == nil else { return }
        let vol = queue[index].draft.volume
        if let parsed = ShioriIngestNaming.parseVolumeInput(vol) {
            queue[index].draft.bookPosition = parsed
        }
        if !queue[index].manualTitle {
            queue[index].draft.title = ShioriIngestNaming.renderTitle(
                format: namingFormat,
                seriesTitle: queue[index].draft.seriesTitle,
                volume: queue[index].draft.volume,
                rawVolumeLabel: queue[index].draft.rawVolumeLabel,
                originalFilename: queue[index].draft.originalFilename,
                mediaFormat: queue[index].draft.format
            )
        }
        if !queue[index].manualPath {
            queue[index].draft.relativePath = ShioriIngest.suggestedRelativePath(
                seriesTitle: queue[index].draft.seriesTitle,
                volume: queue[index].draft.volume,
                rawVolumeLabel: queue[index].draft.rawVolumeLabel,
                title: queue[index].draft.title,
                originalFilename: queue[index].draft.originalFilename,
                format: queue[index].draft.format,
                namingFormat: namingFormat
            )
        }
    }

    func syncBatchFieldsFromSelection() {
        guard let index = selectedQueueIndex else { return }
        let draft = queue[index].draft
        batchSeriesTitle = draft.seriesTitle
        batchWriter = draft.writer
        batchCategory = draft.seriesCategory
        batchBackend = draft.backend
    }

    func applyNamingFormatToQueue(_ newFormat: ShioriIngestNaming.Format) {
        namingFormat = newFormat
        newFormat.save()
        for idx in queue.indices where queue[idx].job == nil {
            syncAutoFields(at: idx)
        }
    }

    func clearPublishedItems() {
        queue.removeAll { $0.job?.status == .published }
        if let sel = selectedID, !queue.contains(where: { $0.id == sel }) {
            selectedID = queue.first?.id
        }
    }

    func clearQueue() {
        queue.removeAll()
        selectedID = nil
        noticeMessage = nil
        errorMessage = nil
    }

    func removeQueueItem(_ id: UUID) {
        queue.removeAll { $0.id == id }
        if selectedID == id {
            selectedID = queue.first?.id
        }
    }

    func applyBatchOverrides(matchingSeries: String? = nil) {
        let drafts = ShioriIngest.BatchPlan.applyOverrides(
            to: queue.map(\.draft),
            seriesTitle: batchSeriesTitle,
            writer: batchWriter,
            category: batchCategory,
            backend: batchBackend,
            regeneratePaths: true,
            namingFormat: namingFormat,
            regenerateTitles: true,
            matchingSeries: matchingSeries
        )
        var updatedCount = 0
        for idx in queue.indices where idx < drafts.count && queue[idx].job == nil {
            if let matchingSeries,
               queue[idx].draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines) != matchingSeries {
                continue
            }
            let manualTitleValue = queue[idx].manualTitle ? queue[idx].draft.title : nil
            let manualPathValue = queue[idx].manualPath ? queue[idx].draft.relativePath : nil
            queue[idx].draft = drafts[idx]
            if let manualTitleValue { queue[idx].draft.title = manualTitleValue }
            if let manualPathValue { queue[idx].draft.relativePath = manualPathValue }
            updatedCount += 1
        }
        if let matchingSeries {
            noticeMessage = "已更新「\(matchingSeries)」系列下 \(updatedCount) 册未登记卷（含单卷标题与目录相对路径）。"
        } else {
            noticeMessage = "已更新全部队列中 \(updatedCount) 册未登记卷（含单卷标题与目录相对路径），已登记任务保持不变。"
        }
    }

    // MARK: - Actions & Background Worker

    func startTask(_ operation: @escaping @MainActor () async -> Void) {
        guard workerTask == nil else { return }
        workerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.workerTask = nil }
            await operation()
            while !Task.isCancelled, !self.queuedPendingURLs.isEmpty, self.session.client === self.client {
                let files = self.queuedPendingURLs
                self.queuedPendingURLs.removeAll()
                await self.inspectURLs(files, append: !self.queue.isEmpty)
            }
        }
    }

    func pickArchives() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let cbzType = UTType(filenameExtension: "cbz") ?? .zip
        panel.allowedContentTypes = [cbzType, .zip, .epub, .folder]
        panel.message = "选择一卷或多卷 CBZ / EPUB，或直接选择整个系列文件夹（只读预检，不修改原件）"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        startTask { await self.inspectURLs(urls, append: !self.queue.isEmpty) }
    }

    func inspectURLs(_ urls: [URL], append: Bool) async {
        isWorking = true
        statusMessage = "正在扫描并预检归档文件…"
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        do {
            let candidates = try await ShioriCBZInspection.discoverCandidateFiles(in: urls)
            var addedItems: [QueueItem] = []
            var failures: [String] = []
            let existingPaths = Set(append ? queue.map { $0.inspection.sourceURL.standardizedFileURL.path } : [])

            for (idx, candidate) in candidates.enumerated() {
                try Task.checkCancellation()
                if existingPaths.contains(candidate.standardizedFileURL.path) { continue }
                statusMessage = "正在预检（\(idx + 1)/\(candidates.count)）：\(candidate.lastPathComponent)…"
                do {
                    let result = try await ShioriCBZInspection.inspect(url: candidate)
                    let activeFormat = namingFormat
                    let formattedTitle = result.missingVolume
                        ? result.title
                        : ShioriIngestNaming.renderTitle(
                            format: activeFormat,
                            seriesTitle: result.seriesTitle,
                            volume: result.volume,
                            rawVolumeLabel: result.rawVolumeLabel,
                            originalFilename: result.filename,
                            mediaFormat: result.format
                        )
                    let draft = ShioriIngest.BatchDraft(
                        originalFilename: result.filename,
                        format: result.format,
                        sha256: result.sha256,
                        seriesTitle: result.seriesTitle,
                        seriesCategory: batchCategory,
                        seriesPosition: 1,
                        title: formattedTitle,
                        writer: result.writer,
                        volume: result.volume,
                        rawVolumeLabel: result.rawVolumeLabel,
                        bookPosition: result.suggestedPosition,
                        backend: batchBackend,
                        namingFormat: activeFormat
                    )
                    addedItems.append(QueueItem(inspection: result, draft: draft))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failures.append("\(candidate.lastPathComponent)：\(error.localizedDescription)")
                }
            }

            if !append {
                queue = addedItems
            } else {
                queue.append(contentsOf: addedItems)
            }
            if selectedID == nil || !queue.contains(where: { $0.id == selectedID }) {
                selectedID = queue.first?.id
            }
            if let first = queue.first {
                if batchSeriesTitle.isEmpty { batchSeriesTitle = first.draft.seriesTitle }
                if batchWriter.isEmpty { batchWriter = first.draft.writer }
            }
            let converted = addedItems.filter { $0.inspection.kind.stagedCBZURL != nil }.count
            if !addedItems.isEmpty {
                var summary = "已加入 \(addedItems.count) 册待入库文件。"
                if converted > 0 {
                    summary += "其中 \(converted) 册图片型 EPUB 已无损生成标准 CBZ，上传时会自动使用转换后的文件。"
                }
                noticeMessage = summary
            }
            if !failures.isEmpty {
                errorMessage = failures.prefix(4).joined(separator: "\n")
            }
        } catch is CancellationError {
            noticeMessage = "已取消文件预检。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportSingleStagedCBZ(stagedURL: URL, filename: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "导出到此文件夹"
        panel.message = "选择导出目录（不会覆盖同名异内容文件）"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        startTask {
            self.isWorking = true
            self.statusMessage = "正在导出转换后的 CBZ…"
            defer {
                self.isWorking = false
                self.statusMessage = nil
            }
            do {
                let out = try await ShioriCBZInspection.exportStagedCBZ(from: stagedURL, preferredFilename: filename, to: folder)
                self.noticeMessage = "已导出 CBZ 至：\(out.lastPathComponent)"
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func exportConvertedArchives() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "批量导出 CBZ"
        panel.message = "选择导出目录以保存无损转换的 CBZ 文件（用于上传网盘）"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let targets = queue.compactMap { item -> (URL, String)? in
            guard let staged = item.inspection.kind.stagedCBZURL else { return nil }
            let targetName = (resolvedDraft(item).relativePath as NSString).lastPathComponent
            return (staged, targetName.isEmpty ? item.inspection.filename : targetName)
        }
        startTask {
            self.isWorking = true
            self.statusMessage = "正在批量导出 \(targets.count) 册 CBZ…"
            self.errorMessage = nil
            defer {
                self.isWorking = false
                self.statusMessage = nil
            }
            var exported = 0
            var failures: [String] = []
            for (staged, name) in targets {
                do {
                    try Task.checkCancellation()
                    _ = try await ShioriCBZInspection.exportStagedCBZ(from: staged, preferredFilename: name, to: folder)
                    exported += 1
                } catch is CancellationError {
                    break
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            self.noticeMessage = "成功导出 \(exported) 册转换后的 CBZ。"
            if !failures.isEmpty {
                self.errorMessage = failures.prefix(3).joined(separator: "\n")
            }
        }
    }

    func installQuickAction() {
        do {
            if let installed = try ShioriFinderQuickAction.installInteractively() {
                noticeMessage = "已安装 Finder 快速操作：\(installed.lastPathComponent)。现在可在 Finder 右键文件或文件夹选择「快速操作 → 用 Shiori 预检入库」。"
            }
        } catch {
            errorMessage = "安装 Finder 快速操作失败：\(error.localizedDescription)"
        }
    }

    func resumeUpload(_ record: ShioriIngestRecord) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cbz") ?? .zip, .zip, .epub]
        panel.message = "选择「\(record.title)」登记时的文件或导出的 CBZ，核对内容后补传。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startTask {
            self.isWorking = true
            self.noticeMessage = nil
            self.errorMessage = nil
            self.statusMessage = "正在核对补传文件…"
            defer { self.isWorking = false; self.statusMessage = nil }
            do {
                let file = try await ShioriCBZInspection.inspect(url: url)
                guard file.fileSize == record.expectedSize,
                      ShioriIngest.idempotencyKey(sha256: file.sha256, relativePath: record.relativePath, format: file.format) == record.idempotencyKey else {
                    throw ShioriIngest.Failure.invalidRequest("文件与登记内容不一致，未上传。旧版转换任务请选当时导出的 CBZ，若没有请重新添加原 EPUB 登记入库。")
                }
                let outcome = await self.transferAndPublish(file, jobID: record.id)
                if outcome == .published {
                    self.session.refresh()
                }
            } catch {
                self.errorMessage = Task.isCancelled ? "已取消补传。" : OPDSClient.failureMessage(for: error)
            }
        }
    }

    func uploadQueue(ids: [UUID]) async {
        guard client.access.canWrite, session.client === client else { return }
        let targetIDs = ids.filter { id in
            guard let item = queue.first(where: { $0.id == id }) else { return false }
            return item.job == nil || item.job?.status == .pending
        }
        guard !targetIDs.isEmpty else { return }
        isWorking = true
        noticeMessage = nil
        errorMessage = nil
        batchProgress = SerialBatchProgress(total: targetIDs.count, current: 0, activeItemID: nil)
        defer {
            isWorking = false
            statusMessage = nil
            batchProgress = nil
        }
        var seriesCache: [String: String] = [:]
        for item in queue {
            if let sid = item.job?.series_id, !sid.isEmpty {
                let key = "\(item.draft.format.rawValue):\(item.draft.backend.trimmingCharacters(in: .whitespacesAndNewlines)):\(item.draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines))"
                seriesCache[key] = sid
            }
        }
        var published = 0, waiting = 0, failed = 0
        var stoppedByRateLimit = false

        for (offset, id) in targetIDs.enumerated() {
            guard !Task.isCancelled, session.client === client, client.access.canWrite else { break }
            guard let idx = queue.firstIndex(where: { $0.id == id }) else { continue }
            if let job = queue[idx].job, job.status != .pending { continue }

            if offset > 0, serialCooldown.rawValue > 0 {
                batchProgress?.current = offset + 1
                batchProgress?.activeItemID = id
                for remaining in stride(from: serialCooldown.rawValue, through: 1, by: -1) {
                    if Task.isCancelled { break }
                    statusMessage = "防 115 风控间隔：\(remaining) 秒后开始第 \(offset + 1)/\(targetIDs.count) 册「\(queue[idx].draft.title)」…"
                    try? await Task.sleep(for: .seconds(1))
                }
                if Task.isCancelled { break }
            }

            batchProgress?.current = offset + 1
            batchProgress?.activeItemID = id
            selectedID = id
            queue[idx].itemError = nil
            queue[idx].awaitingRemoteObject = false
            let batchTag = targetIDs.count > 1 ? "（\(offset + 1)/\(targetIDs.count)）" : ""
            statusMessage = "正在登记\(batchTag)：\(queue[idx].draft.title)…"
            if queue[idx].job == nil {
                guard await registerQueueIndex(idx, seriesCache: &seriesCache) else {
                    failed += 1
                    batchProgress?.failed = failed
                    continue
                }
            }
            guard let job = queue[idx].job else {
                failed += 1
                batchProgress?.failed = failed
                continue
            }
            if job.status == .published {
                published += 1
                batchProgress?.published = published
                continue
            }
            guard job.status == .pending else {
                queue[idx].itemError = "该任务已失败或冲突，请修改后重新登记。"
                failed += 1
                batchProgress?.failed = failed
                continue
            }

            var outcome = await transferAndPublish(queue[idx].inspection, jobID: job.id, batchTag: batchTag)
            if outcome == .rateLimited && !Task.isCancelled {
                let backoff = ShioriIngest.SerialCooldown.rateLimitBackoffSeconds
                for remaining in stride(from: backoff, through: 1, by: -1) {
                    if Task.isCancelled { break }
                    statusMessage = "触发 OpenList / 115 限流（429），\(remaining) 秒后自动重试\(batchTag)…"
                    try? await Task.sleep(for: .seconds(1))
                }
                if !Task.isCancelled {
                    queue[idx].itemError = nil
                    outcome = await transferAndPublish(queue[idx].inspection, jobID: job.id, batchTag: batchTag)
                }
            }

            switch outcome {
            case .published:
                published += 1
                batchProgress?.published = published
                if let sid = queue[idx].job?.series_id, !sid.isEmpty {
                    let key = "\(queue[idx].draft.format.rawValue):\(queue[idx].draft.backend.trimmingCharacters(in: .whitespacesAndNewlines)):\(queue[idx].draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines))"
                    seriesCache[key] = sid
                }
            case .waiting:
                waiting += 1
                batchProgress?.waiting = waiting
            case .failed:
                failed += 1
                batchProgress?.failed = failed
            case .rateLimited:
                failed += 1
                batchProgress?.failed = failed
                batchProgress?.rateLimited = true
                stoppedByRateLimit = true
            }
            if stoppedByRateLimit { break }
        }

        if published > 0 {
            session.refresh()
        }
        if Task.isCancelled {
            noticeMessage = "已手动停止上传。已发布 \(published) 册，剩余已登记任务可继续补传或核验。"
        } else if stoppedByRateLimit {
            let remaining = max(0, targetIDs.count - published - waiting - failed)
            noticeMessage = "已发布 \(published) 册，因触发 429 限流已暂停剩余 \(remaining) 册。建议将串行间隔调大至 5–10 秒后点击「继续串行发布」。"
        } else if targetIDs.count > 1 || published > 0 {
            noticeMessage = "串行发布完成：已发布 \(published) 册" + (waiting > 0 ? "，待核验 \(waiting) 册" : "") + (failed > 0 ? "，失败 \(failed) 册（可修改后继续重试）。" : "，书库已自动刷新。")
        }
    }

    private enum CompleteOutcome { case published, waiting, failed, rateLimited }

    private func transferAndPublish(_ file: ShioriCBZInspection, jobID: String, batchTag: String = "") async -> CompleteOutcome {
        defer { withExtendedLifetime(file) {} }
        let token = UUID()
        activeUpload = token
        defer { activeUpload = nil; transferProgress = nil; transferLabel = "" }
        do {
            try Task.checkCancellation()
            guard session.client === client else { throw CancellationError() }
            statusMessage = "正在检查远端\(batchTag)：\(file.filename)…"
            guard let record = records.first(where: { $0.id == jobID }), record.expectedSize == file.fileSize,
                  record.idempotencyKey == ShioriIngest.idempotencyKey(sha256: file.sha256, relativePath: record.relativePath, format: file.format),
                  let uploadSettings, directEnabled == uploadSettings.enabled else {
                throw ShioriIngest.Failure.invalidRequest("任务或上传配置已变化，请重新打开入库窗口核对。")
            }
            let direct: OpenListUpload?
            do { direct = try await uploadSettings.load() }
            catch { throw ShioriIngest.Failure.invalidRequest("无法读取直传配置，请检查钥匙串权限或重新配置。未改走中转。") }
            guard directEnabled == (direct != nil), direct == nil || record.backend == ShioriIngest.defaultBackend else {
                throw ShioriIngest.Failure.invalidRequest("直传仅支持 openlist-115 存储，请核对任务和直传设置。")
            }
            guard session.client === client else { throw CancellationError() }
            let destination = direct == nil ? "Shiori Server" : "OpenList"
            transferStart = nil
            try await client.uploadIngestFile(id: jobID, file: file.uploadURL, size: file.fileSize,
                                              relativePath: record.relativePath, direct: direct) { [weak self] sent in
                let now = ContinuousClock.now
                Task { @MainActor [weak self] in
                    guard let self, self.activeUpload == token else { return }
                    if sent == 0 { self.transferStart = now }
                    let fraction = min(1, Double(sent) / Double(file.fileSize))
                    guard fraction >= (self.transferProgress ?? 0) else { return }
                    self.transferProgress = fraction
                    let elapsed = (self.transferStart ?? now).duration(to: now).components
                    let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                    let speed = Int64(Double(sent) / max(0.001, seconds))
                    self.statusMessage = fraction < 1 ? "正在上传至 \(destination)\(batchTag)：\(file.filename)" :
                        (direct == nil ? "服务端正在转存至 OpenList\(batchTag)…" : "本机已发完，等待 OpenList 确认写入\(batchTag)…")
                    let rate = ByteCountFormatter.string(fromByteCount: speed, countStyle: .file)
                    self.transferLabel = "\(Int(fraction * 100))% · \(rate)/秒（本机 → \(destination)）"
                }
            }
            activeUpload = nil
            transferProgress = nil
            transferLabel = ""
            for delay in [0, 2, 5, 10] {
                if delay > 0 {
                    statusMessage = "等待 OpenList 文件可见\(batchTag)，\(delay) 秒后重新核验…"
                    try await Task.sleep(for: .seconds(delay))
                }
                try Task.checkCancellation()
                guard session.client === client else { throw CancellationError() }
                statusMessage = "正在核验远端内容并发布\(batchTag)：\(file.filename)…"
                let outcome = await performComplete(jobID: jobID)
                if outcome != .waiting { return outcome }
            }
            noticeMessage = "远端文件暂不可见，任务已保留。请稍后点击「核验并发布」，无需重复上传。"
            return .waiting
        } catch ShioriIngest.Failure.rateLimited {
            let message = ShioriIngest.Failure.rateLimited.localizedDescription
            errorMessage = message
            if let index = queue.firstIndex(where: { $0.job?.id == jobID }) { queue[index].itemError = message }
            return .rateLimited
        } catch {
            let message = Task.isCancelled ? "上传已停止，任务已保留。请先核验再决定是否补传。" : OPDSClient.failureMessage(for: error)
            errorMessage = message
            if let index = queue.firstIndex(where: { $0.job?.id == jobID }) { queue[index].itemError = message }
            return .failed
        }
    }

    func registerSingle(id: UUID) async {
        guard let idx = queue.firstIndex(where: { $0.id == id }) else { return }
        isWorking = true
        statusMessage = "正在登记入库任务：\(queue[idx].draft.title)…"
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        var seriesCache: [String: String] = [:]
        await registerQueueIndex(idx, seriesCache: &seriesCache)
    }

    func registerAll() async {
        guard conflicts.isEmpty else {
            errorMessage = "请先解决批内路径或卷号冲突后再批量登记。"
            return
        }
        isWorking = true
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        var seriesCache: [String: String] = [:]
        var registeredCount = 0
        var failedCount = 0
        for idx in queue.indices {
            if Task.isCancelled { break }
            if queue[idx].job != nil { continue }
            statusMessage = "正在批量登记（\(idx + 1)/\(queue.count)）：\(queue[idx].draft.title)…"
            let ok = await registerQueueIndex(idx, seriesCache: &seriesCache)
            if ok { registeredCount += 1 } else { failedCount += 1 }
        }
        noticeMessage = "批量登记完成：成功 \(registeredCount) 册" + (failedCount > 0 ? "，失败 \(failedCount) 册（已保留可单独重试）。" : "。请确认网盘文件就位后点击「全部核验并发布」。")
    }

    @discardableResult
    private func registerQueueIndex(_ idx: Int, seriesCache: inout [String: String]) async -> Bool {
        let item = queue[idx]
        guard ready(item), let lookup = targets[item.query] else {
            queue[idx].itemError = "请先确认目标目录。"
            return false
        }
        let draft = resolvedDraft(item)
        let cleanSeries = draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCategory = draft.seriesCategory.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWriter = draft.writer.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVolume = draft.volume.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBackend = draft.backend.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPath = draft.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)

        let identity = ShioriIngest.seriesIdentity(for: cleanSeries, format: draft.format)
        let cacheKey = "\(draft.format.rawValue):\(cleanBackend):\(cleanSeries)"
        let matchedSeriesID: String?
        if case .legacy = lookup, seriesCache[cacheKey] == nil {
            matchedSeriesID = await findExistingSeriesID(matching: cleanSeries)
            seriesCache[cacheKey] = matchedSeriesID
        } else {
            matchedSeriesID = lookup.selected(choices[item.query])?.series_id ?? seriesCache[cacheKey]
        }

        let payload = ShioriIngest.Request(
            series_id: matchedSeriesID,
            series_legacy_id: identity.legacyID,
            series_feed: identity.feed,
            series_title: cleanSeries,
            series_position: draft.seriesPosition,
            series_category: cleanCategory.isEmpty ? nil : cleanCategory,
            book_legacy_id: nil,
            title: cleanTitle,
            writer: cleanWriter,
            volume: cleanVolume,
            position: draft.bookPosition,
            source_mtime: item.inspection.sourceMTime,
            backend: cleanBackend,
            relative_path: cleanPath,
            format: draft.format == .cbz ? nil : draft.format.rawValue,
            pages: item.inspection.pages,
            characters: item.inspection.characters > 0 ? item.inspection.characters : nil,
            expected_size: item.inspection.fileSize,
            expected_digest: item.inspection.sha256,
            cover_jpeg: item.inspection.coverJPEG
        )
        let key = ShioriIngest.idempotencyKey(sha256: item.inspection.sha256, relativePath: cleanPath, format: draft.format)
        do {
            try Task.checkCancellation()
            guard session.client === client else { throw CancellationError() }
            let job = try await client.createIngestJob(payload, idempotencyKey: key)
            queue[idx].draft = draft
            queue[idx].job = job
            queue[idx].itemError = nil
            if let sid = job.series_id, !sid.isEmpty {
                seriesCache[cacheKey] = sid
            }
            store.upsert(ShioriIngestRecord(
                id: job.id,
                idempotencyKey: job.idempotency_key,
                title: cleanTitle,
                seriesTitle: cleanSeries,
                relativePath: cleanPath,
                backend: cleanBackend,
                expectedSize: item.inspection.fileSize,
                sha256Prefix: String(item.inspection.sha256.prefix(12)),
                status: job.status,
                errorCode: job.error_code,
                bookID: job.book_id,
                updatedAt: job.updated_at,
                format: draft.format,
                category: cleanCategory.isEmpty ? nil : cleanCategory
            ))
            records = store.records
            if job.status == .published {
                publishedAny = true
            }
            return true
        } catch {
            let msg = OPDSClient.failureMessage(for: error)
            queue[idx].itemError = msg
            errorMessage = msg
            return false
        }
    }

    func completeSingle(jobID: String) async {
        isWorking = true
        statusMessage = "正在通知服务端核验远端对象并发布…"
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        let outcome = await performComplete(jobID: jobID)
        if outcome == .published {
            session.refresh()
        }
    }

    func completeAllPending() async {
        isWorking = true
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        var targetIDs: [String] = []
        var seen: Set<String> = []
        for item in queue {
            if let job = item.job, job.status == .pending, seen.insert(job.id).inserted {
                targetIDs.append(job.id)
            }
        }
        for record in records where record.status == .pending {
            if seen.insert(record.id).inserted {
                targetIDs.append(record.id)
            }
        }
        var published = 0
        var waiting = 0
        var failed = 0
        for (idx, jobID) in targetIDs.enumerated() {
            if Task.isCancelled { break }
            statusMessage = "正在核验并发布（\(idx + 1)/\(targetIDs.count)）…"
            let outcome = await performComplete(jobID: jobID)
            switch outcome {
            case .published: published += 1
            case .waiting: waiting += 1
            case .failed, .rateLimited: failed += 1
            }
        }
        if published > 0 {
            session.refresh()
        }
        noticeMessage = "批量核验结束：已发布 \(published) 册"
            + (waiting > 0 ? "，待远端可见 \(waiting) 册" : "")
            + (failed > 0 ? "，核验失败 \(failed) 册" : "") + "。"
    }

    private func performComplete(jobID: String) async -> CompleteOutcome {
        do {
            let (job, awaitingObject) = try await client.completeIngestJob(id: jobID)
            syncJobToQueue(job, awaiting: awaitingObject, error: nil)
            store.update(job: job)
            records = store.records
            if awaitingObject {
                noticeMessage = "服务端存储中暂未看到该文件，任务保持待核验。"
                return .waiting
            } else if job.status == .published {
                publishedAny = true
                noticeMessage = "核验通过并已原子发布！原生 API 与 OPDS 现已同步可见。"
                return .published
            }
            return .failed
        } catch {
            let msg = OPDSClient.failureMessage(for: error)
            errorMessage = msg
            if let refreshed = try? await client.ingestJob(id: jobID) {
                syncJobToQueue(refreshed, awaiting: false, error: msg)
                store.update(job: refreshed)
                records = store.records
            }
            return .failed
        }
    }

    private func syncJobToQueue(_ job: ShioriIngest.Job, awaiting: Bool, error: String?) {
        for idx in queue.indices where queue[idx].job?.id == job.id {
            queue[idx].job = job
            queue[idx].awaitingRemoteObject = awaiting
            queue[idx].itemError = error
        }
    }

    func refreshJob(jobID: String) async {
        isWorking = true
        statusMessage = "正在查询服务端任务状态…"
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        do {
            let job = try await client.ingestJob(id: jobID)
            syncJobToQueue(job, awaiting: false, error: nil)
            store.update(job: job)
            records = store.records
            if job.status == .published {
                publishedAny = true
                noticeMessage = "该任务已在服务端发布完成。"
            } else {
                noticeMessage = "当前状态：\(statusLabel(job.status))。"
            }
        } catch {
            errorMessage = OPDSClient.failureMessage(for: error)
        }
    }

    private func findExistingSeriesID(matching title: String) async -> String? {
        guard let library = client.library,
              let url = try? library.series(matching: title),
              let feed = try? await client.catalogue(at: url) else {
            return nil
        }
        for entry in feed.entries where entry.title == title {
            if let dir = entry.directory, let id = library.seriesID(from: dir) {
                return id
            }
        }
        return nil
    }

    func statusLabel(_ status: ShioriIngest.Job.Status) -> String {
        switch status {
        case .pending: "待核验"
        case .published: "已发布"
        case .failed: "核验失败"
        case .conflict: "冲突"
        }
    }

    func statusColor(_ status: ShioriIngest.Job.Status) -> Color {
        switch status {
        case .pending: .orange
        case .published: .green
        case .failed, .conflict: .red
        }
    }
}
