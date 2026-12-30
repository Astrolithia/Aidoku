import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ShioriIngestSheet: View {
    @Bindable var controller: ShioriIngestController
    @Binding var pendingURLs: [URL]

    @Environment(\.dismiss) private var dismiss

    @State private var isDropTargeted = false
    @State private var editingUpload = false
    @State private var editingNaming = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(controller.queue.count > 1 ? "批量入库队列（\(controller.queue.count) 册）" : "漫画与轻小说入库")
                    .font(.headline)
                Spacer()
                if controller.convertedItemsCount > 0 {
                    Button("导出转换后的 CBZ（\(controller.convertedItemsCount)）…", systemImage: "square.and.arrow.up", action: controller.exportConvertedArchives)
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking)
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
        .task(id: controller.lookupTask) { await controller.loadTargets() }
        .dropDestination(for: URL.self) { items, _ in
            let files = items.filter(\.isFileURL)
            guard !controller.isWorking, !files.isEmpty else { return false }
            controller.startTask { await controller.inspectURLs(files, append: !controller.queue.isEmpty) }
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
            controller.refreshExternalState()
            if !pendingURLs.isEmpty {
                let urls = pendingURLs
                pendingURLs = []
                controller.enqueueIncomingURLs(urls)
            }
        }
        .onChange(of: controller.selectedID) { _, _ in
            controller.syncBatchFieldsFromSelection()
        }
        .sheet(isPresented: $editingUpload) {
            if let uploadSettings = controller.uploadSettings {
                OpenListUploadEditor(settings: uploadSettings) { controller.directEnabled = $0 }
            }
        }
        .sheet(isPresented: $editingNaming) {
            let selected = controller.selectedQueueIndex.map { controller.queue[$0] }
            ShioriIngestNamingEditor(
                initialFormat: controller.namingFormat,
                sampleSeries: selected?.draft.seriesTitle ?? "幼女战记",
                sampleVolume: selected?.draft.volume ?? "1",
                sampleRawVolume: selected?.draft.rawVolumeLabel ?? "卷一",
                sampleFilename: selected?.draft.originalFilename ?? "【Kmoe】幼女战记[卷一].cbz",
                sampleMediaFormat: selected?.draft.format ?? .cbz
            ) { updated in
                controller.applyNamingFormatToQueue(updated)
            }
        }
        .onChange(of: pendingURLs) { _, urls in
            guard !urls.isEmpty else { return }
            pendingURLs = []
            controller.enqueueIncomingURLs(urls)
        }
    }

    private var sheetFooterBar: some View {
        HStack(spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button(controller.isWorking ? "后台运行（隐藏）" : "关闭") {
                        // Never cancel in-flight uploads when hiding the sheet; the controller owns them.
                        if controller.publishedAny && !controller.isWorking {
                            controller.session.refresh()
                        }
                        dismiss()
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .frame(height: 32)
                    .keyboardShortcut(.cancelAction)

                    Button("选择文件或文件夹…", systemImage: "folder.badge.plus", action: controller.pickArchives)
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking)

                    if !controller.queue.isEmpty || controller.records.contains(where: { $0.status == .pending }) {
                        Menu("手动入库", systemImage: "ellipsis.circle") {
                            Button("仅登记未登记的卷（\(controller.unregisteredCountInQueue)）") {
                                controller.startTask { await controller.registerAll() }
                            }
                            .disabled(controller.unregisteredCountInQueue == 0 || !controller.queue.allSatisfy { controller.ready($0) } || !controller.conflicts.isEmpty)

                            Button("全部核验并发布") {
                                controller.startTask { await controller.completeAllPending() }
                            }
                            .disabled(controller.pendingJobCountInQueue == 0 && !controller.records.contains(where: { $0.status == .pending }))
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(!controller.client.access.canWrite || controller.isWorking)
                    }
                }
            }

            Spacer(minLength: 12)

            if let blocked = controller.primaryUploadBlockedReason, !controller.isWorking {
                Text(blocked)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !controller.queue.isEmpty {
                Button(controller.primaryUploadButtonTitle, systemImage: "icloud.and.arrow.up") {
                    let ids = controller.actionableQueueIDs
                    controller.startTask { await controller.uploadQueue(ids: ids) }
                }
                .buttonStyle(.glassProminent)
                .font(.callout)
                .frame(height: 32)
                .disabled(controller.isWorking || controller.primaryUploadBlockedReason != nil)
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
                    if !controller.queue.isEmpty {
                        GlassEffectContainer(spacing: 6) {
                            HStack(spacing: 6) {
                                if controller.publishedCountInQueue > 0 {
                                    Button("清除已发布", action: controller.clearPublishedItems)
                                        .buttonStyle(.glass)
                                        .font(.callout)
                                        .frame(height: 32)
                                        .disabled(controller.isWorking)
                                }
                                Button("清空", action: controller.clearQueue)
                                    .buttonStyle(.glass)
                                    .font(.callout)
                                    .frame(height: 32)
                                    .disabled(controller.isWorking)
                            }
                        }
                    }
                }
                if controller.queue.count > 1 {
                    Text("共 \(controller.queue.count) 册 · \(max(1, controller.distinctSeriesCount)) 个系列 · 待发布 \(controller.actionableQueueIDs.count) · 已发布 \(controller.publishedCountInQueue)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                GlassEffectContainer(spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        Button(controller.directEnabled ? "直传 OpenList · 设置…" : "服务器中转 · 配置直传…", systemImage: "arrow.up.to.line") {
                            editingUpload = true
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking || controller.uploadSettings == nil)

                        Button("命名格式 · \(controller.namingFormatSummary)…", systemImage: "textformat") {
                            editingNaming = true
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking)
                    }
                }

                Text("支持拖入多卷 CBZ、图片型 EPUB（自动无损转 CBZ）、轻小说 EPUB 或整个系列文件夹。上传过程中可点左下角「后台运行（隐藏）」，队列会在后台继续执行。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("添加文件…", systemImage: "plus", action: controller.pickArchives)
                            .buttonStyle(.glass)
                            .font(.callout)
                            .disabled(controller.isWorking)

                        Button("Finder 快速操作…", systemImage: "bolt.horizontal", action: controller.installQuickAction)
                            .buttonStyle(.glass)
                            .font(.callout)
                            .disabled(controller.isWorking)
                    }
                }
            }
            .padding(14)

            Divider()

            if controller.queue.isEmpty {
                ContentUnavailableView {
                    Label("拖入文件或系列文件夹", systemImage: "arrow.down.doc")
                } description: {
                    Text(controller.historicalPendingRecordsCount > 0
                         ? "右侧「已保存的任务记录」中有 \(controller.historicalPendingRecordsCount) 条未完成任务可补传或核验。"
                         : "只读预检页序、提取封面并计算 SHA-256，绝不修改本地原件。")
                } actions: {
                    Button("选择本地 CBZ / EPUB 或文件夹…", action: controller.pickArchives)
                        .buttonStyle(.glassProminent)
                        .font(.callout)
                        .disabled(controller.isWorking)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $controller.selectedID) {
                    ForEach(controller.queue) { item in
                        queueRow(item)
                            .tag(item.id)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder
    private func targetControls(_ item: ShioriIngestController.QueueItem) -> some View {
        let query = item.query
        switch controller.targets[query] {
        case nil:
            Text(query.series_title.isEmpty || query.backend.isEmpty ? "请填写系列名称和存储后端。" : "正在识别已有卷的目录…")
                .foregroundStyle(.secondary)
        case .failed:
            HStack {
                Text("目录查询失败，未改用新目录。")
                Button("重新识别") {
                    controller.targets[query] = nil
                    controller.retryLookup += 1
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
                Button(controller.confirmedLegacy.contains(query) ? "已确认" : "确认本系列路径") {
                    controller.confirmedLegacy.insert(query)
                }
                .buttonStyle(.glass)
                .font(.callout)
                .frame(height: 32)
                .disabled(controller.confirmedLegacy.contains(query))
            }
        case .found(let options):
            if options.count > 1 {
                Menu("选择已有目录（同系列全部未登记卷）") {
                    ForEach(options.indices, id: \.self) { index in
                        let target = options[index]
                        Button("\(target.directory.isEmpty ? "书库根目录" : target.directory) · \(target.series_id)") {
                            controller.choices[query] = target
                        }
                    }
                }
                .buttonStyle(.glass)
                .font(.callout)
                .frame(height: 32)
            }
            if let target = controller.targets[query]?.selected(controller.choices[query]) {
                let folder = target.directory.isEmpty ? "书库根目录" : target.directory
                Text(item.manualPath ? "手动路径 · 已有目录：\(folder)" : "沿用已有目录：\(folder)")
                    .foregroundStyle(.secondary)
            } else {
                Text(options.isEmpty ? "未找到已发布的同名系列，按下方路径入库。" : "匹配到多个目录或系列，请先选择。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func queueRow(_ item: ShioriIngestController.QueueItem) -> some View {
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
                    if controller.distinctSeriesCount > 1, !item.draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
                if controller.batchProgress?.activeItemID == item.id {
                    HStack(spacing: 6) {
                        ProgressView()
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                        Text("串行发布中…")
                            .font(.callout)
                            .foregroundStyle(Color.accentColor)
                    }
                } else if let job = item.job {
                    Text(item.itemError != nil ? "操作失败，点选查看" : item.awaitingRemoteObject ? "待远端文件可见" : controller.statusLabel(job.status))
                        .font(.callout)
                        .foregroundStyle(item.itemError == nil ? controller.statusColor(job.status) : .red)
                } else if !controller.ready(item) {
                    Text(controller.targets[item.query] == nil ? "等待识别目录" : "请确认目标目录")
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
                controller.removeQueueItem(item.id)
            }
            .disabled(controller.isWorking)
        }
    }

    private var detailInspector: some View {
        Form {
            if !controller.isWorking { statusBannerSection }

            if controller.historicalPendingRecordsCount > 0 && controller.queue.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        Label("检测到 \(controller.historicalPendingRecordsCount) 条未完成的入库记录，可点下方「核验并发布」或「补传…」。", systemImage: "clock.badge.exclamationmark")
                            .font(.callout)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("全部核验并发布") {
                            controller.startTask { await controller.completeAllPending() }
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(!controller.client.access.canWrite || controller.isWorking)
                    }
                }
            }

            if controller.queue.count > 1 {
                batchOverrideSection
            }

            if !controller.conflicts.isEmpty {
                conflictSection
            }

            if let index = controller.selectedQueueIndex {
                selectedItemSection(index: index)
            }

            if !controller.records.isEmpty {
                persistedJobsSection
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            if controller.isWorking {
                VStack(alignment: .leading, spacing: 8) {
                    if let bp = controller.batchProgress, bp.total > 1 {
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
                    if let transferProgress = controller.transferProgress {
                        ProgressView(value: transferProgress)
                        Text(controller.transferLabel).font(.callout).monospacedDigit()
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
        if controller.isWorking || controller.statusMessage != nil || controller.noticeMessage != nil || controller.errorMessage != nil {
            Section {
                if let statusMessage = controller.statusMessage {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(statusMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if controller.isWorking {
                            Button("停止上传", role: .destructive) {
                                controller.cancelActiveWork()
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                            .frame(height: 32)
                        }
                    }
                }
                if let noticeMessage = controller.noticeMessage {
                    Label(noticeMessage, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage = controller.errorMessage {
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
                                if controller.serialCooldown == option {
                                    Button(option.label) {
                                        controller.serialCooldown = option
                                        option.save()
                                    }
                                    .buttonStyle(.glassProminent)
                                    .font(.callout)
                                    .frame(height: 32)
                                } else {
                                    Button(option.label) {
                                        controller.serialCooldown = option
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
            TextField("系列名称", text: $controller.batchSeriesTitle)
            TextField("作者（可选）", text: $controller.batchWriter)
            TextField("系列分类（可选，如 奇幻 / 科幻 / 轻小说）", text: $controller.batchCategory)
            TextField("存储后端", text: $controller.batchBackend)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if controller.distinctSeriesCount > 1, !controller.selectedSeriesTitle.isEmpty {
                        Button("仅应用到当前系列（\(controller.selectedSeriesCountInQueue) 册）") {
                            controller.applyBatchOverrides(matchingSeries: controller.selectedSeriesTitle)
                        }
                        .buttonStyle(.glassProminent)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking)

                        Button("应用到全部队列（\(controller.queue.count) 册）") {
                            controller.applyBatchOverrides(matchingSeries: nil)
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking)
                    } else {
                        Button("应用到全部队列（\(controller.queue.count) 册）") {
                            controller.applyBatchOverrides(matchingSeries: nil)
                        }
                        .buttonStyle(.glassProminent)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking)
                    }

                    if controller.convertedItemsCount > 0 {
                        Button("导出全部转换后的 CBZ…", action: controller.exportConvertedArchives)
                            .buttonStyle(.glass)
                            .font(.callout)
                            .frame(height: 32)
                            .disabled(controller.isWorking)
                    }
                }
            }
        } header: {
            Text("批量编辑与串行发布设置")
        } footer: {
            Text("多本漫画可先逐本或按系列改好名称，再点右下角「\(controller.primaryUploadButtonTitle)」按顺序逐册上传至 OpenList 并核验发布；开始后可点「后台运行（隐藏）」切回书库继续浏览。若遇到 429 限流会自动等待 \(ShioriIngest.SerialCooldown.rateLimitBackoffSeconds) 秒重试一次，仍限流时暂停剩余队列。")
        }
    }

    private var conflictSection: some View {
        Section("检测到批内路径或卷号冲突（解决后才允许批量登记）") {
            ForEach(Array(controller.conflicts.enumerated()), id: \.offset) { _, conflict in
                Label(conflict.message, systemImage: "exclamationmark.octagon.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private func selectedItemSection(index: Int) -> some View {
        let item = controller.queue[index]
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
                            controller.exportSingleStagedCBZ(stagedURL: stagedURL, filename: item.inspection.filename)
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .disabled(controller.isWorking)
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
                                if controller.namingFormat == preset.format {
                                    Button(preset.label) {
                                        controller.applyNamingFormatToQueue(preset.format)
                                    }
                                    .buttonStyle(.glassProminent)
                                    .font(.callout)
                                    .frame(height: 32)
                                } else {
                                    Button(preset.label) {
                                        controller.applyNamingFormatToQueue(preset.format)
                                    }
                                    .buttonStyle(.glass)
                                    .font(.callout)
                                    .frame(height: 32)
                                }
                            }
                            if controller.namingFormat.matchingPreset == nil {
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
                get: { controller.queue[index].draft.seriesTitle },
                set: { value in
                    controller.queue[index].draft.seriesTitle = value
                    controller.syncAutoFields(at: index)
                }
            ))
            TextField("系列分类（可选）", text: $controller.queue[index].draft.seriesCategory)
            HStack(spacing: 8) {
                TextField("单卷标题", text: Binding(
                    get: { controller.queue[index].draft.title },
                    set: { value in
                        controller.queue[index].manualTitle = true
                        controller.queue[index].draft.title = value
                        if !controller.queue[index].manualPath {
                            controller.syncAutoFields(at: index)
                        }
                    }
                ))
                if controller.queue[index].manualTitle {
                    Button("按格式生成") {
                        controller.queue[index].manualTitle = false
                        controller.syncAutoFields(at: index)
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .frame(height: 32)
                    .disabled(controller.isWorking)
                }
            }
            TextField("作者（可选）", text: $controller.queue[index].draft.writer)
            TextField("卷号 / 话号（缺失请留空）", text: Binding(
                get: { controller.queue[index].draft.volume },
                set: { value in
                    controller.queue[index].draft.volume = value
                    controller.syncAutoFields(at: index)
                }
            ))
            if controller.queue[index].draft.volume.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("未识别到卷号或话号，已按规范保留为空；如需指定请手动填写（如 1、卷一、話044-050）。", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Stepper("系列排序：\(controller.queue[index].draft.seriesPosition)", value: $controller.queue[index].draft.seriesPosition, in: 1...99999)
            Stepper("卷内排序：\(controller.queue[index].draft.bookPosition)", value: $controller.queue[index].draft.bookPosition, in: 1...99999)
            TextField("存储后端", text: $controller.queue[index].draft.backend)
            if item.job == nil { targetControls(item) }
            HStack(spacing: 8) {
                TextField("目标相对路径", text: Binding(
                    get: { controller.resolvedDraft(controller.queue[index]).relativePath },
                    set: { value in
                        controller.queue[index].manualPath = true
                        controller.queue[index].draft.relativePath = value
                    }
                ))
                .font(.system(.callout, design: .monospaced))
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("自动路径") {
                            controller.queue[index].manualPath = false
                            controller.syncAutoFields(at: index)
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking)

                        Button("仅文件名") {
                            controller.queue[index].manualPath = true
                            controller.queue[index].draft.relativePath = item.inspection.filename
                        }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(controller.isWorking)
                    }
                }
            }
        } header: {
            Text("2. 书目信息与远端对象路径")
        } footer: {
            Text("修改系列名、卷号或命名格式会自动联动单卷标题与目录相对路径；手动编辑后可随时恢复自动。已登记的路径不能直接修改。")
        }
        .disabled(controller.isWorking || item.job != nil)

        Section("3. 单卷操作与状态") {
            if let job = item.job {
                LabeledContent("任务 ID", value: job.id)
                LabeledContent("状态", value: item.awaitingRemoteObject ? "待核验（远端暂未可见）" : controller.statusLabel(job.status))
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
                            controller.startTask { await controller.uploadQueue(ids: [item.id]) }
                        }
                        .buttonStyle(.glassProminent)
                        .font(.callout)
                        .frame(height: 32)
                        .disabled(!controller.client.access.canWrite || controller.isWorking || !controller.ready(item))
                    }
                    Menu("更多操作") {
                        if let job = item.job {
                            if job.status == .pending {
                                Button("仅核验并发布") { controller.startTask { await controller.completeSingle(jobID: job.id) } }
                                    .disabled(!controller.client.access.canWrite)
                            }
                            Button("查询服务端状态") { controller.startTask { await controller.refreshJob(jobID: job.id) } }
                            Button("作为新任务编辑") {
                                controller.queue[index].job = nil
                                controller.queue[index].itemError = nil
                                controller.queue[index].awaitingRemoteObject = false
                            }
                        } else {
                            Button("仅登记此卷任务") { controller.startTask { await controller.registerSingle(id: item.id) } }
                                .disabled(!controller.client.access.canWrite || !controller.ready(item))
                        }
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .frame(height: 32)
                    .disabled(controller.isWorking)

                    Button("移出队列", role: .destructive) {
                        controller.removeQueueItem(item.id)
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .disabled(controller.isWorking)
                }
            }
        }
    }

    private var persistedJobsSection: some View {
        Section("已保存的任务记录（断网或重启后可恢复核验）") {
            ForEach(controller.records) { record in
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
                        Text(controller.statusLabel(record.status))
                            .font(.callout)
                            .foregroundStyle(controller.statusColor(record.status))
                    }
                    Text(record.relativePath)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if record.status == .pending {
                                Button("补传…") { controller.resumeUpload(record) }
                                    .buttonStyle(.glassProminent)
                                    .font(.callout)
                                    .frame(height: 32)
                                    .disabled(!controller.client.access.canWrite || controller.isWorking)
                                Button("核验并发布") {
                                    controller.startTask { await controller.completeSingle(jobID: record.id) }
                                }
                                .buttonStyle(.glassProminent)
                                .font(.callout)
                                .frame(height: 32)
                                .disabled(!controller.client.access.canWrite || controller.isWorking)
                            }
                            Button("查询状态") {
                                controller.startTask { await controller.refreshJob(jobID: record.id) }
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                            .frame(height: 32)
                            .disabled(controller.isWorking)
                            Spacer()
                            Button("移除记录", role: .destructive) {
                                controller.store.remove(id: record.id)
                                controller.records = controller.store.records
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                            .frame(height: 32)
                            .disabled(controller.isWorking)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}
