import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ShioriIngestSheet: View {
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

    let session: OPDSWindowSession
    let client: OPDSClient
    let store: ShioriIngestStore
    @Binding var pendingURLs: [URL]

    @Environment(\.dismiss) private var dismiss

    @State private var queue: [QueueItem] = []
    @State private var selectedID: UUID?
    @State private var targets: [ShioriIngest.TargetQuery: ShioriIngest.TargetLookup] = [:]
    @State private var choices: [ShioriIngest.TargetQuery: ShioriIngest.ImportTarget] = [:]
    @State private var retryLookup = 0
    @State private var confirmedLegacy = Set<ShioriIngest.TargetQuery>()

    private struct LookupTask: Equatable {
        let queries: [ShioriIngest.TargetQuery]
        let retry: Int
    }
    @State private var batchSeriesTitle = ""
    @State private var batchWriter = ""
    @State private var batchCategory = ""
    @State private var batchBackend = ShioriIngest.defaultBackend

    @State private var isWorking = false
    @State private var workerTask: Task<Void, Never>?
    @State private var statusMessage: String?
    @State private var noticeMessage: String?
    @State private var errorMessage: String?
    @State private var isDropTargeted = false
    @State private var records: [ShioriIngestRecord] = []
    @State private var publishedAny = false
    @State private var activeUpload: UUID?
    @State private var transferProgress: Double?
    @State private var transferLabel = ""
    private struct SerialBatchProgress {
        let total: Int
        var current: Int
        var activeItemID: UUID?
        var published = 0
        var waiting = 0
        var failed = 0
        var rateLimited = false

        var completed: Int { published + waiting + failed }
    }

    @State private var editingUpload = false
    @State private var directEnabled = false
    @State private var transferStart: ContinuousClock.Instant?
    @State private var namingFormat = ShioriIngestNaming.Format.load()
    @State private var editingNaming = false
    @State private var serialCooldown = ShioriIngest.SerialCooldown.load()
    @State private var batchProgress: SerialBatchProgress?

    private var uploadSettings: OpenListUploadSettings? {
        client.uploadProfileScope.map { OpenListUploadSettings(scope: $0) }
    }

    private var targetQueries: [ShioriIngest.TargetQuery] {
        guard client.access.canWrite else { return [] }
        var seen = Set<ShioriIngest.TargetQuery>()
        return queue.filter { $0.job == nil }.map(\.query).filter {
            !$0.series_title.isEmpty && !$0.backend.isEmpty && seen.insert($0).inserted
        }
    }

    private func loadTargets() async {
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

    private func ready(_ item: QueueItem) -> Bool {
        if item.job != nil { return true }
        if targets[item.query] == .legacy { return confirmedLegacy.contains(item.query) }
        return targets[item.query]?.ready(choices[item.query]) == true
    }

    private func resolvedDraft(_ item: QueueItem) -> ShioriIngest.BatchDraft {
        guard item.job == nil else { return item.draft }
        let target = targets[item.query]?.selected(choices[item.query])
        return item.draft.applyingDirectory(target, manual: item.manualPath, namingFormat: namingFormat)
    }

    private func syncAutoFields(at index: Int) {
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

    private func applyNamingFormatToQueue(_ newFormat: ShioriIngestNaming.Format) {
        namingFormat = newFormat
        newFormat.save()
        for idx in queue.indices where queue[idx].job == nil {
            syncAutoFields(at: idx)
        }
    }

    private var namingFormatSummary: String {
        namingFormat.matchingPreset?.label ?? "自定义"
    }

    private var conflicts: [ShioriIngest.BatchConflict] {
        ShioriIngest.BatchPlan.detectConflicts(in: queue.map { resolvedDraft($0) })
    }

    private var convertedItemsCount: Int {
        queue.filter { $0.inspection.kind.stagedCBZURL != nil }.count
    }

    private var actionableQueueIDs: [UUID] {
        queue.filter { $0.job == nil || $0.job?.status == .pending }.map(\.id)
    }

    private var publishedCountInQueue: Int {
        queue.filter { $0.job?.status == .published }.count
    }

    private var distinctSeriesCount: Int {
        Set(queue.map { $0.draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }).count
    }

    private var selectedSeriesTitle: String {
        guard let index = selectedQueueIndex else { return "" }
        return queue[index].draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedSeriesCountInQueue: Int {
        let target = selectedSeriesTitle
        guard !target.isEmpty else { return 0 }
        return queue.filter { $0.draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines) == target }.count
    }

    private var pendingJobCountInQueue: Int {
        queue.filter { $0.job?.status == .pending }.count
    }

    private var unregisteredCountInQueue: Int {
        queue.filter { $0.job == nil }.count
    }

    private var primaryUploadButtonTitle: String {
        let count = actionableQueueIDs.count
        if queue.count <= 1 { return "上传并入库" }
        if publishedCountInQueue > 0 && count > 0 { return "继续串行发布（\(count) 册）" }
        return "串行发布全部（\(count) 册）"
    }

    private var primaryUploadBlockedReason: String? {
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(queue.count > 1 ? "批量入库队列（\(queue.count) 册）" : "漫画与轻小说入库")
                    .font(.headline)
                Spacer()
                if convertedItemsCount > 0 {
                    Button("导出转换后的 CBZ（\(convertedItemsCount)）…", systemImage: "square.and.arrow.up", action: exportConvertedArchives)
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            HSplitView {
                queueSidebar
                    .frame(minWidth: 270, idealWidth: 300, maxWidth: 360)
                detailInspector
                    .frame(minWidth: 460, maxWidth: .infinity)
            }

            Divider()

            sheetFooterBar
        }
        .frame(minWidth: 820, idealWidth: 920, minHeight: 580, idealHeight: 680)
        .interactiveDismissDisabled(isWorking)
        .task(id: LookupTask(queries: targetQueries, retry: retryLookup)) { await loadTargets() }
        .dropDestination(for: URL.self) { items, _ in
            let files = items.filter(\.isFileURL)
            guard !isWorking, !files.isEmpty else { return false }
            startTask { await inspectURLs(files, append: !queue.isEmpty) }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            records = store.records
            directEnabled = uploadSettings?.enabled == true
            namingFormat = ShioriIngestNaming.Format.load()
            serialCooldown = ShioriIngest.SerialCooldown.load()
        }
        .onChange(of: selectedID) { _, _ in
            guard let index = selectedQueueIndex else { return }
            let draft = queue[index].draft
            batchSeriesTitle = draft.seriesTitle
            batchWriter = draft.writer
            batchCategory = draft.seriesCategory
            batchBackend = draft.backend
        }
        .sheet(isPresented: $editingUpload) {
            if let uploadSettings {
                OpenListUploadEditor(settings: uploadSettings) { directEnabled = $0 }
            }
        }
        .sheet(isPresented: $editingNaming) {
            let selected = selectedQueueIndex.map { queue[$0] }
            ShioriIngestNamingEditor(
                initialFormat: namingFormat,
                sampleSeries: selected?.draft.seriesTitle ?? "幼女战记",
                sampleVolume: selected?.draft.volume ?? "1",
                sampleRawVolume: selected?.draft.rawVolumeLabel ?? "卷一",
                sampleFilename: selected?.draft.originalFilename ?? "【Kmoe】幼女战记[卷一].cbz",
                sampleMediaFormat: selected?.draft.format ?? .cbz
            ) { updated in
                applyNamingFormatToQueue(updated)
            }
        }
        .onChange(of: pendingURLs, initial: true) { _, urls in
            if !urls.isEmpty && workerTask == nil { startTask {} }
        }
        .onDisappear {
            workerTask?.cancel()
        }
    }

    private var sheetFooterBar: some View {
        HStack(spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button("关闭") {
                        workerTask?.cancel()
                        if publishedAny { session.refresh() }
                        dismiss()
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .frame(height: 32)
                    .keyboardShortcut(.cancelAction)

                    Button("选择文件或文件夹…", systemImage: "folder.badge.plus", action: pickArchives)
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking)

                    if !queue.isEmpty || records.contains(where: { $0.status == .pending }) {
                        Menu("手动入库", systemImage: "ellipsis.circle") {
                            Button("仅登记未登记的卷（\(unregisteredCountInQueue)）") { startTask { await registerAll() } }
                                .disabled(unregisteredCountInQueue == 0 || !queue.allSatisfy { ready($0) } || !conflicts.isEmpty)
                            Button("全部核验并发布") { startTask { await completeAllPending() } }
                                .disabled(pendingJobCountInQueue == 0 && !records.contains(where: { $0.status == .pending }))
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(!client.access.canWrite || isWorking)
                    }
                }
            }

            Spacer(minLength: 12)

            if let blocked = primaryUploadBlockedReason, !isWorking {
                Text(blocked)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !queue.isEmpty {
                Button(primaryUploadButtonTitle, systemImage: "icloud.and.arrow.up") {
                    let ids = actionableQueueIDs
                    startTask { await uploadQueue(ids: ids) }
                }
                .buttonStyle(.glassProminent)
                .font(.callout)
                .frame(height: 32)
                .disabled(isWorking || primaryUploadBlockedReason != nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var queueSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("待入库队列", systemImage: "books.vertical")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    if !queue.isEmpty {
                        GlassEffectContainer(spacing: 6) {
                            HStack(spacing: 6) {
                                if publishedCountInQueue > 0 {
                                    Button("清除已发布") {
                                        queue.removeAll { $0.job?.status == .published }
                                        if let sel = selectedID, !queue.contains(where: { $0.id == sel }) {
                                            selectedID = queue.first?.id
                                        }
                                    }
                                    .buttonStyle(.glass)
                                    .font(.callout)
                                    .frame(height: 32)
                                    .disabled(isWorking)
                                }
                                Button("清空") {
                                    queue.removeAll()
                                    selectedID = nil
                                    noticeMessage = nil
                                    errorMessage = nil
                                }
                                .buttonStyle(.glass)
                                .font(.callout)
                                .frame(height: 32)
                                .disabled(isWorking)
                            }
                        }
                    }
                }
                if queue.count > 1 {
                    Text("共 \(queue.count) 册 · \(max(1, distinctSeriesCount)) 个系列 · 待发布 \(actionableQueueIDs.count) · 已发布 \(publishedCountInQueue)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                GlassEffectContainer(spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        Button(directEnabled ? "直传 OpenList · 设置…" : "服务器中转 · 配置直传…", systemImage: "arrow.up.to.line") {
                            editingUpload = true
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking || uploadSettings == nil)

                        Button("命名格式 · \(namingFormatSummary)…", systemImage: "textformat") {
                            editingNaming = true
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking)
                    }
                }

                Text("支持拖入多卷 CBZ、图片型 EPUB（自动无损转 CBZ）、轻小说 EPUB 或整个系列文件夹。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("添加文件…", systemImage: "plus", action: pickArchives)
                            .buttonStyle(.glass)
                            .font(.callout)
                            .disabled(isWorking)

                        Button("Finder 快速操作…", systemImage: "bolt.horizontal") {
                            installQuickAction()
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .disabled(isWorking)
                    }
                }
            }
            .padding(14)

            Divider()

            if queue.isEmpty {
                ContentUnavailableView {
                    Label("拖入文件或系列文件夹", systemImage: "arrow.down.doc")
                } description: {
                    Text("只读预检页序、提取封面并计算 SHA-256，绝不修改本地原件。")
                } actions: {
                    Button("选择本地 CBZ / EPUB 或文件夹…", action: pickArchives)
                        .buttonStyle(.glassProminent)
                        .font(.callout)
                        .disabled(isWorking)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selectedID) {
                    ForEach(queue) { item in
                        queueRow(item)
                            .tag(item.id)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder
    private func targetControls(_ item: QueueItem) -> some View {
        let query = item.query
        switch targets[query] {
        case nil:
            Text(query.series_title.isEmpty || query.backend.isEmpty ? "请填写系列名称和存储后端。" : "正在识别已有卷的目录…")
                .foregroundStyle(.secondary)
        case .failed:
            HStack {
                Text("目录查询失败，未改用新目录。")
                Button("重新识别") {
                    targets[query] = nil
                    retryLookup += 1
                }
                .buttonStyle(.glass)
                .font(.callout)
                .frame(height: 32)
            }
        case .incompatible:
            Text("无法安全沿用目录，请核对同名系列的格式、后端和已登记路径。")
                .foregroundStyle(.orange)
        case .legacy:
            HStack {
                Text("服务端不支持目录识别，请手动核对本系列的路径。")
                    .foregroundStyle(.orange)
                Button(confirmedLegacy.contains(query) ? "已确认" : "确认本系列路径") {
                    confirmedLegacy.insert(query)
                }
                .buttonStyle(.glass)
                .font(.callout)
                .frame(height: 32)
                .disabled(confirmedLegacy.contains(query))
            }
        case .found(let options):
            if options.count > 1 {
                Menu("选择已有目录（同系列全部未登记卷）") {
                    ForEach(options.indices, id: \.self) { index in
                        let target = options[index]
                        Button("\(target.directory.isEmpty ? "书库根目录" : target.directory) · \(target.series_id)") {
                            choices[query] = target
                        }
                    }
                }
                .buttonStyle(.glass)
                .font(.callout)
                .frame(height: 32)
            }
            if let target = targets[query]?.selected(choices[query]) {
                let folder = target.directory.isEmpty ? "书库根目录" : target.directory
                Text(item.manualPath ? "手动路径 · 已有目录：\(folder)" : "沿用已有目录：\(folder)")
                    .foregroundStyle(.secondary)
            } else {
                Text(options.isEmpty ? "未找到已发布的同名系列，按下方路径入库。" : "匹配到多个目录或系列，请先选择。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func queueRow(_ item: QueueItem) -> some View {
        HStack(spacing: 10) {
            if let image = NSImage(data: item.inspection.coverJPEG) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.draft.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if distinctSeriesCount > 1, !item.draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(item.draft.seriesTitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("·")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Text(item.inspection.kind.badgeTitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if !item.draft.volume.isEmpty {
                        let volText = ShioriIngestNaming.displayVolumeBadge(
                            volume: item.draft.volume,
                            rawVolumeLabel: item.draft.rawVolumeLabel
                        )
                        Text("· \(volText)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("· 无卷号")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if batchProgress?.activeItemID == item.id {
                    HStack(spacing: 6) {
                        ProgressView()
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                        Text("串行发布中…")
                            .font(.callout)
                            .foregroundStyle(Color.accentColor)
                    }
                } else if let job = item.job {
                    Text(item.itemError != nil ? "操作失败，点选查看" : item.awaitingRemoteObject ? "待远端文件可见" : statusLabel(job.status))
                        .font(.callout)
                        .foregroundStyle(item.itemError == nil ? statusColor(job.status) : .red)
                } else if !ready(item) {
                    Text(targets[item.query] == nil ? "等待识别目录" : "请确认目标目录")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if let err = item.itemError {
                    Text(err)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else {
                    Text("待发布")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("从队列移除", role: .destructive) {
                removeQueueItem(item.id)
            }
            .disabled(isWorking)
        }
    }

    private var detailInspector: some View {
        Form {
            if !isWorking { statusBannerSection }

            if queue.count > 1 {
                batchOverrideSection
            }

            if !conflicts.isEmpty {
                conflictSection
            }

            if let index = selectedQueueIndex {
                selectedItemSection(index: index)
            }

            if !records.isEmpty {
                persistedJobsSection
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            if isWorking {
                VStack(alignment: .leading, spacing: 8) {
                    if let bp = batchProgress, bp.total > 1 {
                        HStack {
                            Text("串行发布队列：第 \(bp.current) / \(bp.total) 册")
                                .font(.callout.weight(.semibold))
                                .monospacedDigit()
                            Spacer()
                            Text("已发布 \(bp.published)" + (bp.waiting > 0 ? " · 待核验 \(bp.waiting)" : "") + (bp.failed > 0 ? " · 失败 \(bp.failed)" : ""))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        ProgressView(value: Double(bp.completed), total: Double(bp.total))
                    }
                    statusBannerSection
                    if let transferProgress {
                        ProgressView(value: transferProgress)
                        Text(transferLabel).font(.callout).monospacedDigit()
                    }
                }
                .padding(12)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)
            }
        }
    }

    @ViewBuilder
    private var statusBannerSection: some View {
        if isWorking || statusMessage != nil || noticeMessage != nil || errorMessage != nil {
            Section {
                if let statusMessage {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(statusMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if isWorking {
                            Button("取消") {
                                workerTask?.cancel()
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                        }
                    }
                }
                if let noticeMessage {
                    Label(noticeMessage, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var batchOverrideSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("串行间隔（防 115 限速风控）")
                    .font(.callout)
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            ForEach(ShioriIngest.SerialCooldown.allCases) { option in
                                if serialCooldown == option {
                                    Button(option.label) {
                                        serialCooldown = option
                                        option.save()
                                    }
                                    .buttonStyle(.glassProminent)
                                    .font(.callout)
                                    .frame(height: 32)
                                } else {
                                    Button(option.label) {
                                        serialCooldown = option
                                        option.save()
                                    }
                                    .buttonStyle(.glass)
                                    .font(.callout)
                                    .frame(height: 32)
                                }
                            }
                        }
                    }
                }
            }
            TextField("系列名称", text: $batchSeriesTitle)
            TextField("作者（可选）", text: $batchWriter)
            TextField("系列分类（可选，如 奇幻 / 科幻 / 轻小说）", text: $batchCategory)
            TextField("存储后端", text: $batchBackend)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if distinctSeriesCount > 1, !selectedSeriesTitle.isEmpty {
                        Button("仅应用到当前系列（\(selectedSeriesCountInQueue) 册）") {
                            applyBatchOverrides(matchingSeries: selectedSeriesTitle)
                        }
                        .buttonStyle(.glassProminent)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking)

                        Button("应用到全部队列（\(queue.count) 册）") {
                            applyBatchOverrides(matchingSeries: nil)
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking)
                    } else {
                        Button("应用到全部队列（\(queue.count) 册）") {
                            applyBatchOverrides(matchingSeries: nil)
                        }
                        .buttonStyle(.glassProminent)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking)
                    }

                    if convertedItemsCount > 0 {
                        Button("导出全部转换后的 CBZ…", action: exportConvertedArchives)
                            .buttonStyle(.glass)
                            .font(.callout)
                            .frame(height: 32)
                            .disabled(isWorking)
                    }
                }
            }
        } header: {
            Text("批量编辑与串行发布设置")
        } footer: {
            Text("多本漫画可先逐本或按系列改好名称，再点右下角「\(primaryUploadButtonTitle)」按顺序逐册上传至 OpenList 并核验发布；若遇到 429 限流会自动等待 \(ShioriIngest.SerialCooldown.rateLimitBackoffSeconds) 秒重试一次，仍限流时暂停剩余队列。批量应用绝不自动补写缺失卷号。")
        }
    }

    private var conflictSection: some View {
        Section("检测到批内路径或卷号冲突（解决后才允许批量登记）") {
            ForEach(Array(conflicts.enumerated()), id: \.offset) { _, conflict in
                Label(conflict.message, systemImage: "exclamationmark.octagon.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }

    private var selectedQueueIndex: Int? {
        if let selectedID, let idx = queue.firstIndex(where: { $0.id == selectedID }) {
            return idx
        }
        return queue.indices.first
    }

    @ViewBuilder
    private func selectedItemSection(index: Int) -> some View {
        let item = queue[index]
        Section("1. 当前选中卷预检摘要") {
            HStack(spacing: 14) {
                if let image = NSImage(data: item.inspection.coverJPEG) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 68, height: 100)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.separator, lineWidth: 0.5))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.inspection.filename)
                        .font(.callout.weight(.semibold))
                        .lineLimit(2)
                    let metricText = item.inspection.format == .epub
                        ? "轻小说 EPUB · \(item.inspection.characters.formatted()) 字 · \(ByteCountFormatter.string(fromByteCount: item.inspection.fileSize, countStyle: .file))"
                        : "\(item.inspection.pages) 页 · \(ByteCountFormatter.string(fromByteCount: item.inspection.fileSize, countStyle: .file)) · SHA-256 \(item.inspection.sha256.prefix(12))…"
                    Text(metricText)
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    switch item.inspection.kind {
                    case .cbz:
                        Text(item.inspection.hasComicInfo ? "已读取 ComicInfo.xml 元数据" : "未包含 ComicInfo.xml，已按文件名推断")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    case .convertedImageEPUB(let originalName, let stagedURL):
                        Text("已从图片型 EPUB「\(originalName)」无损提取原图生成标准 CBZ（原文件未改动）")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("导出此转换后的 CBZ…") {
                            exportSingleStagedCBZ(stagedURL: stagedURL, filename: item.inspection.filename)
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .disabled(isWorking)
                    case .novelEPUB:
                        Text("识别为文字型轻小说 EPUB，作为独立媒体类型直接入库，不转换为 CBZ")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("命名格式")
                    .font(.callout)
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            ForEach(ShioriIngestNaming.Preset.allCases) { preset in
                                if namingFormat == preset.format {
                                    Button(preset.label) {
                                        applyNamingFormatToQueue(preset.format)
                                    }
                                    .buttonStyle(.glassProminent)
                                    .font(.callout)
                                    .frame(height: 32)
                                } else {
                                    Button(preset.label) {
                                        applyNamingFormatToQueue(preset.format)
                                    }
                                    .buttonStyle(.glass)
                                    .font(.callout)
                                    .frame(height: 32)
                                }
                            }
                            if namingFormat.matchingPreset == nil {
                                Button("自定义…") {
                                    editingNaming = true
                                }
                                .buttonStyle(.glassProminent)
                                .font(.callout)
                                .frame(height: 32)
                            } else {
                                Button("自定义…") {
                                    editingNaming = true
                                }
                                .buttonStyle(.glass)
                                .font(.callout)
                                .frame(height: 32)
                            }
                        }
                    }
                }
            }
            TextField("系列名称", text: Binding(
                get: { queue[index].draft.seriesTitle },
                set: { value in
                    queue[index].draft.seriesTitle = value
                    syncAutoFields(at: index)
                }
            ))
            TextField("系列分类（可选）", text: $queue[index].draft.seriesCategory)
            HStack(spacing: 8) {
                TextField("单卷标题", text: Binding(
                    get: { queue[index].draft.title },
                    set: { value in
                        queue[index].manualTitle = true
                        queue[index].draft.title = value
                        if !queue[index].manualPath {
                            syncAutoFields(at: index)
                        }
                    }
                ))
                if queue[index].manualTitle {
                    Button("按格式生成") {
                        queue[index].manualTitle = false
                        syncAutoFields(at: index)
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .frame(height: 32)
                    .disabled(isWorking)
                }
            }
            TextField("作者（可选）", text: $queue[index].draft.writer)
            TextField("卷号 / 话号（缺失请留空）", text: Binding(
                get: { queue[index].draft.volume },
                set: { value in
                    queue[index].draft.volume = value
                    syncAutoFields(at: index)
                }
            ))
            if queue[index].draft.volume.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("未识别到卷号或话号，已按规范保留为空；如需指定请手动填写（如 1、卷一、話044-050）。", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Stepper("系列排序：\(queue[index].draft.seriesPosition)", value: $queue[index].draft.seriesPosition, in: 1...99999)
            Stepper("卷内排序：\(queue[index].draft.bookPosition)", value: $queue[index].draft.bookPosition, in: 1...99999)
            TextField("存储后端", text: $queue[index].draft.backend)
            if item.job == nil { targetControls(item) }
            HStack(spacing: 8) {
                TextField("目标相对路径", text: Binding(
                    get: { resolvedDraft(queue[index]).relativePath },
                    set: { value in
                        queue[index].manualPath = true
                        queue[index].draft.relativePath = value
                    }
                ))
                    .font(.system(.callout, design: .monospaced))
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("自动路径") {
                            queue[index].manualPath = false
                            syncAutoFields(at: index)
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking)

                        Button("仅文件名") {
                            queue[index].manualPath = true
                            queue[index].draft.relativePath = item.inspection.filename
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(isWorking)
                    }
                }
            }
        } header: {
            Text("2. 书目信息与远端对象路径")
        } footer: {
            Text("修改系列名、卷号或命名格式会自动联动单卷标题与目录相对路径；手动编辑后可随时恢复自动。已登记的路径不能直接修改。")
        }
        .disabled(isWorking || item.job != nil)

        Section("3. 单卷操作与状态") {
            if let job = item.job {
                LabeledContent("任务 ID", value: job.id)
                LabeledContent("状态", value: item.awaitingRemoteObject ? "待核验（远端暂未可见）" : statusLabel(job.status))
                if let bookID = job.book_id, !bookID.isEmpty {
                    LabeledContent("已发布书籍 ID", value: bookID)
                }
                if let code = job.error_code, !code.isEmpty {
                    LabeledContent("错误码", value: code)
                }
            }
            if let err = item.itemError {
                Label(err, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    if item.job == nil || item.job?.status == .pending {
                        Button(item.job == nil ? "上传并入库" : "补传并入库", systemImage: "icloud.and.arrow.up") {
                            startTask { await uploadQueue(ids: [item.id]) }
                        }
                        .buttonStyle(.glassProminent)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(!client.access.canWrite || isWorking || !ready(item))
                    }
                    Menu("更多操作") {
                        if let job = item.job {
                            if job.status == .pending {
                                Button("仅核验并发布") { startTask { await completeSingle(jobID: job.id) } }
                                    .disabled(!client.access.canWrite)
                            }
                            Button("查询服务端状态") { startTask { await refreshJob(jobID: job.id) } }
                            Button("作为新任务编辑") {
                                queue[index].job = nil
                                queue[index].itemError = nil
                                queue[index].awaitingRemoteObject = false
                            }
                        } else {
                            Button("仅登记此卷任务") { startTask { await registerSingle(id: item.id) } }
                                .disabled(!client.access.canWrite || !ready(item))
                        }
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .frame(height: 32)
                    .disabled(isWorking)

                    Button("移出队列", role: .destructive) {
                        removeQueueItem(item.id)
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .disabled(isWorking)
                }
            }
        }
    }

    private var persistedJobsSection: some View {
        Section("已保存的任务记录（断网或重启后可恢复核验）") {
            ForEach(records) { record in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(record.title)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        if let format = record.format, format == .epub {
                            Text("EPUB")
                                .shioriMacGlassPill(.regular)
                        }
                        if let category = record.category, !category.isEmpty {
                            Text(category)
                                .shioriMacGlassPill(.regular)
                        }
                        Spacer()
                        Text(statusLabel(record.status))
                            .font(.callout)
                            .foregroundStyle(statusColor(record.status))
                    }
                    Text(record.relativePath)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if record.status == .pending {
                                Button("补传…") { resumeUpload(record) }
                                    .buttonStyle(.glassProminent)
                                    .font(.callout)
                                    .frame(height: 32)
                                    .disabled(!client.access.canWrite || isWorking)
                                Button("核验并发布") {
                                    startTask { await completeSingle(jobID: record.id) }
                                }
                                .buttonStyle(.glassProminent)
                                .font(.callout)
                                .disabled(!client.access.canWrite || isWorking)
                            }
                            Button("查询状态") {
                                startTask { await refreshJob(jobID: record.id) }
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                            .disabled(isWorking)
                            Spacer()
                            Button("移除记录", role: .destructive) {
                                store.remove(id: record.id)
                                records = store.records
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                            .disabled(isWorking)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func startTask(_ operation: @escaping @MainActor () async -> Void) {
        guard workerTask == nil else { return }
        workerTask = Task { @MainActor in
            defer { workerTask = nil }
            await operation()
            // Finder delivers one URL at a time, including while another batch is being inspected.
            while !Task.isCancelled, !pendingURLs.isEmpty, session.client === client {
                let files = pendingURLs
                pendingURLs.removeAll()
                await inspectURLs(files, append: !queue.isEmpty)
            }
        }
    }

    private func pickArchives() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let cbzType = UTType(filenameExtension: "cbz") ?? .zip
        panel.allowedContentTypes = [cbzType, .zip, .epub, .folder]
        panel.message = "选择一卷或多卷 CBZ / EPUB，或直接选择整个系列文件夹（只读预检，不修改原件）"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        startTask { await inspectURLs(urls, append: !queue.isEmpty) }
    }

    private func inspectURLs(_ urls: [URL], append: Bool) async {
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

    private func applyBatchOverrides(matchingSeries: String? = nil) {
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

    private func removeQueueItem(_ id: UUID) {
        queue.removeAll { $0.id == id }
        if selectedID == id {
            selectedID = queue.first?.id
        }
    }

    private func exportSingleStagedCBZ(stagedURL: URL, filename: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "导出到此文件夹"
        panel.message = "选择导出目录（不会覆盖同名异内容文件）"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        startTask {
            isWorking = true
            statusMessage = "正在导出转换后的 CBZ…"
            defer {
                isWorking = false
                statusMessage = nil
            }
            do {
                let out = try await ShioriCBZInspection.exportStagedCBZ(from: stagedURL, preferredFilename: filename, to: folder)
                noticeMessage = "已导出 CBZ 至：\(out.lastPathComponent)"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func exportConvertedArchives() {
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
            isWorking = true
            statusMessage = "正在批量导出 \(targets.count) 册 CBZ…"
            errorMessage = nil
            defer {
                isWorking = false
                statusMessage = nil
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
            noticeMessage = "成功导出 \(exported) 册转换后的 CBZ。"
            if !failures.isEmpty {
                errorMessage = failures.prefix(3).joined(separator: "\n")
            }
        }
    }

    private func installQuickAction() {
        do {
            if let installed = try ShioriFinderQuickAction.installInteractively() {
                noticeMessage = "已安装 Finder 快速操作：\(installed.lastPathComponent)。现在可在 Finder 右键文件或文件夹选择「快速操作 → 用 Shiori 预检入库」。"
            }
        } catch {
            errorMessage = "安装 Finder 快速操作失败：\(error.localizedDescription)"
        }
    }

    private func resumeUpload(_ record: ShioriIngestRecord) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cbz") ?? .zip, .zip, .epub]
        panel.message = "选择「\(record.title)」登记时的文件或导出的 CBZ，核对内容后补传。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startTask {
            isWorking = true
            noticeMessage = nil
            errorMessage = nil
            statusMessage = "正在核对补传文件…"
            defer { isWorking = false; statusMessage = nil }
            do {
                let file = try await ShioriCBZInspection.inspect(url: url)
                guard file.fileSize == record.expectedSize,
                      ShioriIngest.idempotencyKey(sha256: file.sha256, relativePath: record.relativePath, format: file.format) == record.idempotencyKey else {
                    throw ShioriIngest.Failure.invalidRequest("文件与登记内容不一致，未上传。旧版转换任务请选当时导出的 CBZ，若没有请重新添加原 EPUB 登记入库。")
                }
                _ = await transferAndPublish(file, jobID: record.id)
            } catch {
                errorMessage = Task.isCancelled ? "已取消补传。" : OPDSClient.failureMessage(for: error)
            }
        }
    }

    private func uploadQueue(ids: [UUID]) async {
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

            // Inter-volume cooldown in multi-volume serial batches to reduce 115 risk-control / rate limits.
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
                // Back off once on HTTP 429 before giving up and pausing the rest of the batch.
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
            noticeMessage = "已取消。已发布 \(published) 册，剩余已登记任务可继续补传或核验。"
        } else if stoppedByRateLimit {
            let remaining = max(0, targetIDs.count - published - waiting - failed)
            noticeMessage = "已发布 \(published) 册，因触发 429 限流已暂停剩余 \(remaining) 册。建议将串行间隔调大至 5–10 秒后点击「继续串行发布」。"
        } else if targetIDs.count > 1 || published > 0 {
            noticeMessage = "串行发布完成：已发布 \(published) 册" + (waiting > 0 ? "，待核验 \(waiting) 册" : "") + (failed > 0 ? "，失败 \(failed) 册（可修改后继续重试）。" : "，书库已自动刷新。")
        }
    }

    private func transferAndPublish(_ file: ShioriCBZInspection, jobID: String, batchTag: String = "") async -> CompleteOutcome {
        defer { withExtendedLifetime(file) {} }
        let token = UUID()
        activeUpload = token
        defer { activeUpload = nil; transferProgress = nil }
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
                                              relativePath: record.relativePath, direct: direct) { sent in
                let now = ContinuousClock.now
                Task { @MainActor in
                    guard activeUpload == token else { return }
                    if sent == 0 { transferStart = now }
                    let fraction = min(1, Double(sent) / Double(file.fileSize))
                    guard fraction >= (transferProgress ?? 0) else { return }
                    transferProgress = fraction
                    let elapsed = (transferStart ?? now).duration(to: now).components
                    let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                    let speed = Int64(Double(sent) / max(0.001, seconds))
                    statusMessage = fraction < 1 ? "正在上传至 \(destination)\(batchTag)：\(file.filename)" :
                        (direct == nil ? "服务端正在转存至 OpenList\(batchTag)…" : "本机已发完，等待 OpenList 确认写入\(batchTag)…")
                    let rate = ByteCountFormatter.string(fromByteCount: speed, countStyle: .file)
                    transferLabel = "\(Int(fraction * 100))% · \(rate)/秒（本机 → \(destination)）"
                }
            }
            activeUpload = nil
            transferProgress = nil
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
            let message = Task.isCancelled ? "上传已取消，任务已保留。请先核验再决定是否补传。" : OPDSClient.failureMessage(for: error)
            errorMessage = message
            if let index = queue.firstIndex(where: { $0.job?.id == jobID }) { queue[index].itemError = message }
            return .failed
        }
    }

    private func registerSingle(id: UUID) async {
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

    private func registerAll() async {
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

    private func completeSingle(jobID: String) async {
        isWorking = true
        statusMessage = "正在通知服务端核验远端对象并发布…"
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        _ = await performComplete(jobID: jobID)
    }

    private func completeAllPending() async {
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

    private enum CompleteOutcome { case published, waiting, failed, rateLimited }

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

    private func refreshJob(jobID: String) async {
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

    private func statusLabel(_ status: ShioriIngest.Job.Status) -> String {
        switch status {
        case .pending: "待核验"
        case .published: "已发布"
        case .failed: "核验失败"
        case .conflict: "冲突"
        }
    }

    private func statusColor(_ status: ShioriIngest.Job.Status) -> Color {
        switch status {
        case .pending: .orange
        case .published: .green
        case .failed, .conflict: .red
        }
    }
}
