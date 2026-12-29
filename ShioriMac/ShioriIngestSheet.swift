import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ShioriIngestSheet: View {
    let session: OPDSWindowSession
    let client: OPDSClient
    let store: ShioriIngestStore
    @Environment(\.dismiss) private var dismiss

    @State private var inspection: ShioriCBZInspection?
    @State private var seriesTitle = ""
    @State private var title = ""
    @State private var writer = ""
    @State private var volume = ""
    @State private var seriesPosition = 1
    @State private var bookPosition = 1
    @State private var backend = ShioriIngest.defaultBackend
    @State private var relativePath = ""
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var noticeMessage: String?
    @State private var errorMessage: String?
    @State private var activeJob: ShioriIngest.Job?
    @State private var records: [ShioriIngestRecord] = []
    @State private var publishedAny = false

    var body: some View {
        NavigationStack {
            Form {
                sourceSection
                if let inspection {
                    metadataSection(inspection)
                    registerSection(inspection)
                }
                if let activeJob {
                    activeJobSection(activeJob)
                }
                if !records.isEmpty {
                    persistedJobsSection
                }
            }
            .formStyle(.grouped)
            .navigationTitle("单卷 CBZ 入库")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if publishedAny { session.refresh() }
                        dismiss()
                    }
                    .disabled(isWorking)
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 520, idealHeight: 620)
        .interactiveDismissDisabled(isWorking)
        .onAppear { records = store.records }
    }

    private var sourceSection: some View {
        Section {
            HStack(spacing: 14) {
                if let inspection, let image = NSImage(data: inspection.coverJPEG) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator, lineWidth: 0.5))
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.quaternary)
                        .frame(width: 64, height: 96)
                        .overlay(Image(systemName: "doc.zipper").font(.title2).foregroundStyle(.secondary))
                }
                VStack(alignment: .leading, spacing: 6) {
                    if let inspection {
                        Text(inspection.filename).font(.headline).lineLimit(2)
                        Text("\(inspection.pages) 页 · \(ByteCountFormatter.string(fromByteCount: inspection.fileSize, countStyle: .file)) · SHA-256 \(inspection.sha256.prefix(12))…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(inspection.hasComicInfo ? "已读取 ComicInfo.xml 元数据" : "未包含 ComicInfo.xml，已按文件名推断元数据")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("选择本地 CBZ 漫画进行预检与入库登记")
                            .font(.headline)
                        Text("只读检查页序、提取 JPEG 封面并计算 SHA-256，不会修改或删除本地原件。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(inspection == nil ? "选择 CBZ 文件…" : "重新选择 CBZ…", action: pickCBZ)
                        .disabled(isWorking)
                }
            }
            if let statusMessage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(statusMessage).foregroundStyle(.secondary)
                }
            }
            if let noticeMessage {
                Label(noticeMessage, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        } header: {
            Text("1. 本地整理与预检")
        }
    }

    private func metadataSection(_ inspection: ShioriCBZInspection) -> some View {
        Section {
            TextField("系列名称", text: $seriesTitle)
            TextField("单卷标题", text: $title)
            TextField("作者（可选）", text: $writer)
            TextField("卷号（缺失请留空）", text: $volume)
            if inspection.missingVolume && volume.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("未识别到卷号，已保留为空；如需指定卷号请手动填写。", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Stepper("系列排序：\(seriesPosition)", value: $seriesPosition, in: 1...99999)
            Stepper("卷内排序：\(bookPosition)", value: $bookPosition, in: 1...99999)
            TextField("存储后端", text: $backend)
            HStack {
                TextField("目标相对路径", text: $relativePath)
                    .font(.system(.body, design: .monospaced))
                Button("按规范生成") {
                    relativePath = ShioriIngest.suggestedRelativePath(
                        seriesTitle: seriesTitle,
                        volume: volume,
                        originalFilename: inspection.filename
                    )
                }
                .disabled(isWorking)
                Button("仅文件名") {
                    relativePath = inspection.filename
                }
                .disabled(isWorking)
                .help("文件直接位于存储根目录下时使用")
            }
        } header: {
            Text("2. 书目信息与远端对象路径")
        } footer: {
            Text("请将该 CBZ 上传到网盘/存储根下与「目标相对路径」完全一致的位置（例如通过 115 桌面端上传），再点击下方核验并发布。")
        }
    }

    private func registerSection(_ inspection: ShioriCBZInspection) -> some View {
        Section {
            HStack {
                Button("登记入库任务") {
                    Task { await register(inspection) }
                }
                .buttonStyle(.glassProminent)
                .disabled(isWorking)

                if let activeJob, activeJob.status == .pending {
                    Button("核验并发布") {
                        Task { await complete(jobID: activeJob.id) }
                    }
                    .disabled(isWorking)
                }
            }
        } footer: {
            Text("使用按文件内容与路径生成的幂等键登记：重复点击不会创建第二本书；上传完成不等于发布完成，服务端核验大小与 SHA-256 后才会发布。")
        }
    }

    private func activeJobSection(_ job: ShioriIngest.Job) -> some View {
        Section("3. 当前任务状态") {
            LabeledContent("任务 ID", value: job.id)
            LabeledContent("状态", value: statusLabel(job.status))
            if let bookID = job.book_id, !bookID.isEmpty {
                LabeledContent("已发布书籍 ID", value: bookID)
            }
            if let code = job.error_code, !code.isEmpty {
                LabeledContent("错误码", value: code)
            }
            HStack {
                if job.status == .pending {
                    Button("核验并发布") {
                        Task { await complete(jobID: job.id) }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(isWorking)
                }
                Button("查询服务端状态") {
                    Task { await refreshJob(jobID: job.id) }
                }
                .disabled(isWorking)
                if job.status == .published {
                    Button("刷新书库") {
                        session.refresh()
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(isWorking)
                }
            }
        }
    }

    private var persistedJobsSection: some View {
        Section("已保存的任务（断网或重启后可恢复核验）") {
            ForEach(records) { record in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(record.title).font(.headline).lineLimit(1)
                        Spacer()
                        Text(statusLabel(record.status))
                            .font(.caption)
                            .foregroundStyle(statusColor(record.status))
                    }
                    Text(record.relativePath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 10) {
                        if record.status == .pending {
                            Button("核验并发布") {
                                Task { await complete(jobID: record.id) }
                            }
                            .disabled(isWorking)
                        }
                        Button("查询状态") {
                            Task { await refreshJob(jobID: record.id) }
                        }
                        .disabled(isWorking)
                        Spacer()
                        Button("移除记录", role: .destructive) {
                            store.remove(id: record.id)
                            records = store.records
                        }
                        .disabled(isWorking)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func pickCBZ() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let cbzType = UTType(filenameExtension: "cbz") ?? .zip
        panel.allowedContentTypes = [cbzType, .zip]
        panel.message = "选择一本本地 CBZ 漫画（只读检查，不会修改原文件）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await inspect(url: url) }
    }

    private func inspect(url: URL) async {
        isWorking = true
        statusMessage = "正在检查 CBZ 页序、提取封面并计算 SHA-256…"
        noticeMessage = nil
        errorMessage = nil
        activeJob = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        do {
            let result = try await ShioriCBZInspection.inspect(url: url)
            inspection = result
            seriesTitle = result.seriesTitle
            title = result.title
            writer = result.writer
            volume = result.volume
            bookPosition = result.suggestedPosition
            relativePath = result.suggestedRelativePath
            noticeMessage = "本地 CBZ 完整可读，请确认信息后登记任务。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func register(_ inspection: ShioriCBZInspection) async {
        isWorking = true
        statusMessage = "正在向服务端登记入库任务…"
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        let cleanSeries = seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWriter = writer.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVolume = volume.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBackend = backend.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPath = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)

        let identity = ShioriIngest.seriesIdentity(for: cleanSeries)
        let matchedSeriesID = await findExistingSeriesID(matching: cleanSeries)
        let payload = ShioriIngest.Request(
            series_id: matchedSeriesID,
            series_legacy_id: identity.legacyID,
            series_feed: identity.feed,
            series_title: cleanSeries,
            series_position: seriesPosition,
            book_legacy_id: nil,
            title: cleanTitle,
            writer: cleanWriter,
            volume: cleanVolume,
            position: bookPosition,
            source_mtime: inspection.sourceMTime,
            backend: cleanBackend,
            relative_path: cleanPath,
            pages: inspection.pages,
            expected_size: inspection.fileSize,
            expected_digest: inspection.sha256,
            cover_jpeg: inspection.coverJPEG
        )
        let key = ShioriIngest.idempotencyKey(sha256: inspection.sha256, relativePath: cleanPath)
        do {
            let job = try await client.createIngestJob(payload, idempotencyKey: key)
            activeJob = job
            store.upsert(ShioriIngestRecord(
                id: job.id,
                idempotencyKey: job.idempotency_key,
                title: cleanTitle,
                seriesTitle: cleanSeries,
                relativePath: cleanPath,
                backend: cleanBackend,
                expectedSize: inspection.fileSize,
                sha256Prefix: String(inspection.sha256.prefix(12)),
                status: job.status,
                errorCode: job.error_code,
                bookID: job.book_id,
                updatedAt: job.updated_at
            ))
            records = store.records
            if job.status == .published {
                publishedAny = true
                noticeMessage = "该任务此前已发布，幂等重放返回同一书籍记录。"
            } else {
                noticeMessage = "任务已登记（状态：待核验）。请确认文件已上传至目标相对路径，然后点击「核验并发布」。"
            }
        } catch {
            errorMessage = OPDSClient.failureMessage(for: error)
        }
    }

    private func complete(jobID: String) async {
        isWorking = true
        statusMessage = "正在通知服务端核验远端对象并发布…"
        noticeMessage = nil
        errorMessage = nil
        defer {
            isWorking = false
            statusMessage = nil
        }
        do {
            let (job, awaitingObject) = try await client.completeIngestJob(id: jobID)
            activeJob = job
            store.update(job: job)
            records = store.records
            if awaitingObject {
                noticeMessage = "服务端存储中暂未看到该文件，任务保持待核验。请确认上传完成后再点「核验并发布」。"
            } else if job.status == .published {
                publishedAny = true
                noticeMessage = "核验通过并已原子发布！原生 API 与 OPDS 现已同步可见。"
            }
        } catch {
            errorMessage = OPDSClient.failureMessage(for: error)
            if let refreshed = try? await client.ingestJob(id: jobID) {
                activeJob = refreshed
                store.update(job: refreshed)
                records = store.records
            }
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
            activeJob = job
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
