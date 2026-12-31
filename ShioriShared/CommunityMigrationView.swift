import AidokuMacRunner
import SwiftUI

struct CommunityMigrationScope: Identifiable {
    let id = UUID()
    let books: [CommunityLibraryEntry]
}

struct CommunityMigrationMenu: View {
    let entries: [CommunityLibraryEntry]
    var precomputedSources: [CommunityLibraryQuery.SourceOption]?
    var precomputedCounts: [String: Int]?
    @Binding var scope: CommunityMigrationScope?

    var body: some View {
        let sources = precomputedSources ?? CommunityLibraryQuery.sourceOptions(from: entries.map { ($0.sourceID, $0.sourceName) })
        let groupedCounts = precomputedCounts ?? Dictionary(grouping: entries, by: \.sourceID).mapValues(\.count)
        Menu("批量迁移书源", systemImage: "arrow.triangle.2.circlepath") {
            ForEach(sources) { source in
                let count = groupedCounts[source.id] ?? 0
                Button("\(source.title)（\(count) 部）") {
                    scope = .init(books: entries.filter { $0.sourceID == source.id })
                }
            }
        }.disabled(entries.isEmpty)
    }
}

struct CommunityMigrationView: View {
    private typealias Work = CommunityLibraryEntry.ID
    private typealias Preview = CommunityMigration.Preview

    private enum QueueFilter: String, CaseIterable {
        case all = "全部"
        case staged = "已匹配"
        case pending = "待处理"
        case completed = "已完成"
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory

    let scope: CommunityMigrationScope

    @State private var selected: CommunityLibraryEntry?
    @State private var staged: [Work: Preview] = [:]
    @State private var completed: Set<Work> = []
    @State private var failures: [Work: String] = [:]
    @State private var confirming = false
    @State private var message: String?

    @State private var targetSources: [InstalledCommunitySource] = []
    @State private var batchTargetSourceID = ""
    @State private var replaceOriginalByDefault = true
    @State private var autoMatching = false
    @State private var autoMatchProgress: (done: Int, total: Int)?
    @State private var autoMatchTask: Task<Void, Never>?
    @State private var queueFilter: QueueFilter = .all

    private var service: CommunityMigration { .init(library: library, history: history) }
    private var single: Bool { scope.books.count == 1 }
    private var focused: CommunityLibraryEntry? { single ? scope.books.first : selected }
    private var originSourceID: String? { scope.books.first?.sourceID }

    private var unstagedBooks: [CommunityLibraryEntry] {
        scope.books.filter { !completed.contains($0.id) && staged[$0.id] == nil }
    }

    private var filteredBooks: [CommunityLibraryEntry] {
        switch queueFilter {
        case .all:
            scope.books
        case .staged:
            scope.books.filter { staged[$0.id] != nil && !completed.contains($0.id) }
        case .pending:
            unstagedBooks
        case .completed:
            scope.books.filter { completed.contains($0.id) }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let book = focused {
                    CommunityMigrationPicker(
                        original: book,
                        service: service,
                        single: single,
                        preferredSourceID: batchTargetSourceID,
                        defaultReplaceOriginal: replaceOriginalByDefault
                    ) { preview in
                        if single {
                            try service.commit(preview)
                            dismiss()
                        } else {
                            guard !staged.values.contains(where: { $0.original.id != book.id && $0.target.id == preview.target.id })
                            else { throw CommunityMigrationPlan.Failure.duplicate }
                            staged[book.id] = preview
                            failures[book.id] = nil
                            selected = nil
                            message = nil
                        }
                    }
                    .id(book.id)
                } else {
                    queue
                }
            }
            .navigationTitle(focused == nil ? "批量迁移书源" : "迁移到其他图源")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(selected != nil ? "返回清单" : "关闭") {
                        if selected != nil {
                            selected = nil
                        } else {
                            stopAutoMatch()
                            dismiss()
                        }
                    }
                }
            }
        }
        .task {
            loadTargetSources()
        }
        .onDisappear {
            stopAutoMatch()
        }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 640, minHeight: 500, idealHeight: 660)
        #endif
    }

    private var queue: some View {
        List {
            Section {
                if targetSources.isEmpty {
                    Label("暂无其他已启用的目标图源，请先到「浏览」安装其他图源。", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("目标图源", selection: $batchTargetSourceID) {
                        ForEach(targetSources) { source in
                            Text(source.name).tag(source.id)
                        }
                    }
                    .disabled(autoMatching)

                    Toggle("迁移后移出原收藏（仅安全项）", isOn: $replaceOriginalByDefault)
                        .onChange(of: replaceOriginalByDefault) { _, shouldReplace in
                            for key in staged.keys {
                                guard var item = staged[key], item.plan.canReplace else { continue }
                                item.replacing = shouldReplace
                                staged[key] = item
                            }
                        }

                    HStack(spacing: 10) {
                        if autoMatching {
                            ProgressView()
                                .controlSize(.small)
                            if let progress = autoMatchProgress {
                                Text("正在自动匹配 \(progress.done) / \(progress.total)…")
                                    .font(.subheadline)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button("停止") { stopAutoMatch() }
                                .buttonStyle(.glass)
                        } else {
                            Button {
                                startAutoMatch()
                            } label: {
                                Label(
                                    unstagedBooks.isEmpty ? "已全部匹配" : "一键自动匹配（\(unstagedBooks.count) 部）",
                                    systemImage: "sparkles"
                                )
                            }
                            .buttonStyle(.glass)
                            .disabled(batchTargetSourceID.isEmpty || unstagedBooks.isEmpty)

                            Spacer(minLength: 8)

                            if !staged.isEmpty {
                                Button("确认迁移 \(staged.count) 部…") {
                                    confirming = true
                                }
                                .buttonStyle(.glassProminent)
                            }
                        }
                    }
                }

                if let message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Picker("状态筛选", selection: $queueFilter) {
                    Text("全部 \(scope.books.count)").tag(QueueFilter.all)
                    Text("已匹配 \(staged.count)").tag(QueueFilter.staged)
                    Text("待处理 \(unstagedBooks.count)").tag(QueueFilter.pending)
                    Text("已完成 \(completed.count)").tag(QueueFilter.completed)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("\(scope.books.first?.sourceName ?? "原图源") · 共 \(scope.books.count) 部作品")
            } footer: {
                Text("一键自动匹配会按作品标题在所选目标图源搜索并核对章节进度；未命中的作品可随时点「手动选择」换词查找。")
            }

            if filteredBooks.isEmpty {
                ContentUnavailableView(
                    "当前筛选下没有作品",
                    systemImage: "checkmark.circle",
                    description: Text("可切换上方状态筛选查看其他作品。")
                )
            } else {
                ForEach(filteredBooks) { book in
                    batchBookRow(book)
                }
            }
        }
        .confirmationDialog("迁移清单中的 \(staged.count) 部作品？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认迁移") { applyQueue() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("其中 \(staged.values.filter(\.replacing).count) 部将同时移出原收藏；章节进度、分类与阅读历史将安全迁移，已成功的作品不会重复执行。")
        }
    }

    private func batchBookRow(_ book: CommunityLibraryEntry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            CommunityLibraryCover(entry: book, cornerRadius: 6, placeholderFont: .caption)
                .frame(width: 42, height: 63)

            VStack(alignment: .leading, spacing: 6) {
                Text(book.title)
                    .font(.headline)
                    .lineLimit(2)

                if completed.contains(book.id) {
                    Label("已完成迁移", systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else if let item = staged[book.id] {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        CommunityMangaCover(
                            cover: item.target.cover,
                            cornerRadius: 4,
                            placeholderFont: .caption2,
                            workID: item.target.id
                        )
                        .frame(width: 24, height: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(item.target.sourceName) · \(item.target.title)")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text("匹配进度 \(item.plan.matched.count)/\(item.plan.rows.count) · \(item.replacing ? "移出原收藏" : "保留原收藏")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Button("更换目标") { selected = book }
                        if item.plan.canReplace {
                            Button(item.replacing ? "改为保留原收藏" : "改为移出原收藏") {
                                var updated = item
                                updated.replacing.toggle()
                                staged[book.id] = updated
                            }
                        }
                        Button("移出清单", role: .destructive) {
                            staged[book.id] = nil
                            failures[book.id] = nil
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.glass)
                } else {
                    if let error = failures[book.id] {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Button("手动选择目标") {
                        selected = book
                    }
                    .font(.caption)
                    .buttonStyle(.glass)
                    .disabled(autoMatching)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func loadTargetSources() {
        let excluded = originSourceID
        let available = (try? CommunitySourceLoader.enabledSources().filter { $0.id != excluded }) ?? []
        targetSources = available
        if batchTargetSourceID.isEmpty || !available.contains(where: { $0.id == batchTargetSourceID }) {
            batchTargetSourceID = available.first?.id ?? ""
        }
    }

    private func stopAutoMatch() {
        autoMatchTask?.cancel()
        autoMatchTask = nil
        autoMatching = false
        autoMatchProgress = nil
    }

    private func startAutoMatch() {
        guard !autoMatching,
              let targetInfo = targetSources.first(where: { $0.id == batchTargetSourceID }) else { return }
        let pending = unstagedBooks
        guard !pending.isEmpty else { return }

        autoMatching = true
        autoMatchProgress = (0, pending.count)
        message = nil

        autoMatchTask = Task {
            defer {
                autoMatching = false
                autoMatchProgress = nil
                autoMatchTask = nil
            }
            let loaded: LoadedCommunitySource
            do {
                loaded = try await CommunitySourceLoader.openInstalled(targetInfo.id)
            } catch {
                message = "无法打开目标图源「\(targetInfo.name)」：\(error.localizedDescription)"
                return
            }

            var matchedInRun = 0
            var missedInRun = 0
            for (index, book) in pending.enumerated() {
                guard !Task.isCancelled else { break }
                let keyword = CommunityWorkRecovery.suggestedSearch(book.title, from: book.sourceID)
                do {
                    let page = try await loaded.source.getSearchMangaList(query: keyword, page: 1, filters: [])
                    try Task.checkCancellation()
                    if let best = Self.bestMatch(for: book.title, in: page.entries, sourceID: targetInfo.id) {
                        let candidateEntry = CommunityLibraryEntry(source: loaded.source, manga: best)
                        let alreadyClaimed = staged.values.contains { $0.original.id != book.id && $0.target.id == candidateEntry.id }
                        if alreadyClaimed {
                            failures[book.id] = "目标「\(candidateEntry.title)」已被本批另一部作品占用，请手动选择。"
                            missedInRun += 1
                        } else {
                            var preview = try await service.preview(book, target: candidateEntry, version: targetInfo.version)
                            try Task.checkCancellation()
                            preview.replacing = replaceOriginalByDefault && preview.plan.canReplace
                            staged[book.id] = preview
                            failures[book.id] = nil
                            matchedInRun += 1
                        }
                    } else {
                        failures[book.id] = "未在「\(targetInfo.name)」找到高置信匹配，可点击手动选择换词搜索。"
                        missedInRun += 1
                    }
                } catch is CancellationError {
                    break
                } catch {
                    failures[book.id] = "匹配失败：\(error.localizedDescription)"
                    missedInRun += 1
                }
                autoMatchProgress = (index + 1, pending.count)
                if index + 1 < pending.count {
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            if !Task.isCancelled {
                message = "自动匹配完成：新匹配 \(matchedInRun) 部" + (missedInRun > 0 ? "，未命中 \(missedInRun) 部（可手动选择）。" : "，可核对后确认迁移。")
            }
        }
    }

    private static func normalizeTitle(_ raw: String) -> String {
        let folded = raw.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: .current)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func bestMatch(
        for originalTitle: String,
        in entries: [AidokuMacRunner.Manga],
        sourceID: String
    ) -> AidokuMacRunner.Manga? {
        let valid = entries.filter { $0.sourceKey == sourceID && !$0.key.isEmpty }
        guard !valid.isEmpty else { return nil }
        let targetNorm = normalizeTitle(originalTitle)
        guard !targetNorm.isEmpty else { return valid.count == 1 ? valid.first : nil }

        if let exact = valid.first(where: { normalizeTitle(CommunityMangaTitle.cleaned($0.title, sourceID: sourceID)) == targetNorm }) {
            return exact
        }
        let contained = valid.filter {
            let norm = normalizeTitle(CommunityMangaTitle.cleaned($0.title, sourceID: sourceID))
            guard !norm.isEmpty else { return false }
            return norm.contains(targetNorm) || targetNorm.contains(norm)
        }
        if let bestContained = contained.min(by: {
            abs(normalizeTitle($0.title).count - targetNorm.count) < abs(normalizeTitle($1.title).count - targetNorm.count)
        }) {
            return bestContained
        }
        return valid.count == 1 ? valid.first : nil
    }

    private func applyQueue() {
        for book in scope.books {
            guard let preview = staged[book.id] else { continue }
            do {
                try service.commit(preview)
                completed.insert(book.id)
                staged[book.id] = nil
                failures[book.id] = nil
            } catch {
                failures[book.id] = error.localizedDescription
            }
        }
        message = "累计完成迁移 \(completed.count) 部。" + (failures.isEmpty ? "" : "仍有 \(failures.count) 部未完成，请查看原因后重试。")
    }
}

private struct CommunityMigrationPicker: View {
    private nonisolated struct Results: Sendable {
        let source: LoadedCommunitySource
        let books: [AidokuMacRunner.Manga]
    }
    private struct Candidate: Identifiable {
        let book: CommunityLibraryEntry
        let version: Int
        var id: CommunityLibraryEntry.ID { book.id }
    }

    let original: CommunityLibraryEntry
    let service: CommunityMigration
    let single: Bool
    var preferredSourceID: String = ""
    var defaultReplaceOriginal: Bool = true
    let confirm: (CommunityMigration.Preview) throws -> Void

    @State private var query = ""
    @State private var sources: [InstalledCommunitySource] = []
    @State private var sourceID = ""
    @State private var results: [Candidate] = []
    @State private var failedSources: [String] = []
    @State private var request: UUID?
    @State private var loading: Candidate?
    @State private var preview: CommunityMigration.Preview?
    @State private var message: String?
    @State private var searching = false
    @State private var searched = false

    var body: some View {
        List {
            Section("原收藏") {
                HStack(spacing: 12) {
                    CommunityLibraryCover(entry: original, cornerRadius: 6, placeholderFont: .caption)
                        .frame(width: 44, height: 66)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(original.title).font(.headline)
                        Text(original.sourceName).foregroundStyle(.secondary)
                    }
                }
            }
            if let message { Text(message).foregroundStyle(.red) }
            if let value = preview {
                review(value)
            } else if let loading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在核对「\(loading.book.title)」的章节与进度…")
                }
                Button("取消预览") { self.loading = nil }
            } else {
                searchForm
            }
        }
        .task {
            query = CommunityWorkRecovery.suggestedSearch(original.title, from: original.sourceID)
            do {
                sources = try CommunitySourceLoader.enabledSources().filter { $0.id != original.sourceID }
                if !preferredSourceID.isEmpty && sources.contains(where: { $0.id == preferredSourceID }) {
                    sourceID = preferredSourceID
                }
                if !sources.isEmpty, CommunitySearchBatch.keyword(query) != nil {
                    startSearch()
                }
            } catch {
                message = error.localizedDescription
            }
        }
        .task(id: request) {
            guard let request else { return }
            await search(request)
        }
        .task(id: loading?.id) {
            guard let item = loading else { return }
            do {
                var value = try await service.preview(original, target: item.book, version: item.version)
                guard !Task.isCancelled else { return }
                value.replacing = defaultReplaceOriginal && value.plan.canReplace
                preview = value
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            loading = nil
        }
    }

    @ViewBuilder private var searchForm: some View {
        if sources.isEmpty {
            ContentUnavailableView("没有其他可用书源", systemImage: "books.vertical", description: Text("请先在「浏览」页面安装其他书源。"))
        } else {
            Section {
                Picker("目标书源", selection: $sourceID) {
                    Text("所有其他书源").tag("")
                    ForEach(sources) { Text($0.name).tag($0.id) }
                }
                .disabled(searching)

                TextField("搜索作品名", text: $query)
                    .disabled(searching)
                    .onSubmit { startSearch() }

                if searching {
                    HStack {
                        ProgressView()
                        Text("正在搜索目标书源…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("停止") { request = nil; searching = false }
                    }
                } else {
                    Button("搜索目标书源", systemImage: "magnifyingglass") { startSearch() }
                        .disabled(CommunitySearchBatch.keyword(query) == nil)
                }
            } footer: {
                Text("搜索会把关键词发送到所选已安装书源，展示每个书源的首批匹配结果。")
            }
            .onChange(of: sourceID) { resetResults() }
            .onChange(of: query) { resetResults() }

            if !failedSources.isEmpty {
                Text("搜索失败或不支持关键词：" + failedSources.joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if searched && !searching && results.isEmpty {
                Text("没有找到作品，试试缩短标题、改用原名或切换目标书源。")
                    .foregroundStyle(.secondary)
            }

            ForEach(results) { item in
                Button {
                    request = nil
                    searching = false
                    message = nil
                    loading = item
                } label: {
                    HStack(spacing: 12) {
                        CommunityMangaCover(
                            cover: item.book.cover,
                            cornerRadius: 6,
                            placeholderFont: .caption,
                            workID: item.book.id,
                            fallbackCover: CommunityWenkuCover.canonical(
                                sourceID: item.book.sourceID,
                                mangaKey: item.book.mangaKey
                            )?.absoluteString
                        )
                        .frame(width: 44, height: 66)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.book.title)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            HStack(spacing: 6) {
                                Text(item.book.sourceName)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                if service.library.contains(item.id) {
                                    Text("已在书库")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                                }
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func resetResults() {
        results = []; failedSources = []; searched = false; message = nil
    }

    private func startSearch() {
        guard !searching, CommunitySearchBatch.keyword(query) != nil else { return }
        resetResults()
        searching = true
        request = UUID()
    }

    private func search(_ token: UUID) async {
        guard let keyword = CommunitySearchBatch.keyword(query) else { searching = false; return }
        let selected = sources.filter { sourceID.isEmpty || $0.id == sourceID }
        await CommunitySearchBatch.run(selected) { source -> Results? in
            do {
                let loaded = try await CommunitySourceLoader.openInstalled(source.id)
                try Task.checkCancellation()
                let page = try await loaded.source.getSearchMangaList(query: keyword, page: 1, filters: [])
                return Results(source: loaded, books: page.entries)
            } catch { return nil }
        } receive: { source, result in
            guard request == token else { return }
            guard let result else { failedSources.append(source.name); return }
            var seen = Set<String>()
            for manga in result.books where manga.sourceKey == source.id && !manga.key.isEmpty && seen.insert(manga.key).inserted {
                results.append(.init(book: .init(source: result.source.source, manga: manga), version: source.version))
            }
        }
        guard request == token, !Task.isCancelled else { return }
        searching = false; searched = true
    }

    @ViewBuilder private func review(_ value: CommunityMigration.Preview) -> some View {
        let plan = value.plan
        let matches = plan.matched
        Section("目标收藏") {
            HStack(spacing: 12) {
                CommunityMangaCover(
                    cover: value.target.cover,
                    cornerRadius: 6,
                    placeholderFont: .caption,
                    workID: value.target.id
                )
                .frame(width: 44, height: 66)
                VStack(alignment: .leading, spacing: 4) {
                    Text(value.target.title).font(.headline)
                    Text(value.target.sourceName + (plan.snapshot.targetExists ? " · 合并到已有收藏" : ""))
                        .foregroundStyle(.secondary)
                }
            }
            if value.offline { Text("原书源目录不可用，仅按本地历史标题匹配。") }
            Text("合并 \(plan.snapshot.categories.count) 个原分类，迁移 \(plan.additions.count) 条进度，将 \(matches.filter { $0.history != nil }.count) 条历史转到目标。")
            Text("原进度保留。漫画总页数一致才续读；小说沿用原偏移，排版或正文变化可能影响位置。下载和自定义封面不会迁移。")
                .font(.caption).foregroundStyle(.secondary)
            if plan.canReplace {
                Toggle("同时将原作品移出书库", isOn: Binding(get: { preview?.replacing ?? false }, set: { preview?.replacing = $0 }))
            } else {
                Text("部分章节无法安全迁移，将保留原收藏和未匹配的记录。")
            }
            HStack(spacing: 10) {
                Button(single ? "确认迁移" : "加入迁移清单") {
                    do { try confirm(value) } catch { message = error.localizedDescription }
                }
                .buttonStyle(.glassProminent)

                Button("返回搜索结果") { preview = nil; message = nil }
                    .buttonStyle(.glass)
            }
        }
        Section("本地阅读记录 · 匹配 \(matches.count)/\(plan.rows.count)") {
            if plan.rows.isEmpty { Text("没有已保存的章节进度或历史。") }
            ForEach(plan.rows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title)
                    if let reason = row.reason { Text(reason).foregroundStyle(.orange) }
                    else if let chapter = row.destination {
                        Text("→ \(chapter.title) · \(status(row))").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func status(_ row: CommunityMigrationPlan.Row) -> String {
        guard let saved = row.progress else { return "历史记录" }
        if saved.completed { return "已读" }
        if let offset = saved.textOffset { return "文字位置 \(offset)" }
        if let page = saved.pageIndex { return "第 \(page + 1) 页" }
        return "进度"
    }
}
