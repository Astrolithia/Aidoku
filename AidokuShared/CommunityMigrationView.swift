import AidokuMacRunner
import SwiftUI

struct CommunityMigrationScope: Identifiable {
    let id = UUID()
    let books: [CommunityLibraryEntry]
}

struct CommunityMigrationMenu: View {
    let entries: [CommunityLibraryEntry]
    @Binding var scope: CommunityMigrationScope?

    var body: some View {
        Menu("批量换源", systemImage: "arrow.triangle.2.circlepath") {
            ForEach(CommunityLibraryQuery.sourceOptions(from: entries.map { ($0.sourceID, $0.sourceName) })) { source in
                Button(source.title) { scope = .init(books: entries.filter { $0.sourceID == source.id }) }
            }
        }.disabled(entries.isEmpty)
    }
}

struct CommunityMigrationView: View {
    private typealias Work = CommunityLibraryEntry.ID
    private typealias Preview = CommunityMigration.Preview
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

    private var service: CommunityMigration { .init(library: library, history: history) }
    private var single: Bool { scope.books.count == 1 }
    private var focused: CommunityLibraryEntry? { single ? scope.books.first : selected }

    var body: some View {
        NavigationStack {
            Group {
                if let book = focused {
                    CommunityMigrationPicker(original: book, service: service, single: single) { preview in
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
                    }.id(book.id)
                } else { queue }
            }
            .navigationTitle(focused == nil ? "批量换源" : "更换书源")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(selected != nil ? "返回清单" : "关闭") {
                        if selected != nil { selected = nil } else { dismiss() }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 570, minHeight: 460, idealHeight: 600)
        #endif
    }

    private var queue: some View {
        List {
            Section {
                Text("逐本选择目标并预览。只有加入清单的作品才会迁移。")
                if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
                if !staged.isEmpty {
                    Button("确认迁移 \(staged.count) 本…") { confirming = true }.buttonStyle(.borderedProminent)
                }
            } header: { Text(scope.books.first?.sourceName ?? "原书源") }
            ForEach(scope.books) { book in
                VStack(alignment: .leading, spacing: 6) {
                    Text(book.title).font(.headline)
                    if completed.contains(book.id) {
                        Label("已迁移", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    } else {
                        if let item = staged[book.id] {
                            Text("→ \(item.target.sourceName) · \(item.target.title)")
                            Text("匹配 \(item.plan.matched.count)/\(item.plan.rows.count) · \(item.replacing ? "移出原收藏" : "保留原收藏")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let error = failures[book.id] { Text(error).foregroundStyle(.red) }
                        HStack {
                            Button(staged[book.id] == nil ? "选择书源" : "重新选择") { selected = book }
                            if staged[book.id] != nil { Button("移出清单") { staged[book.id] = nil; failures[book.id] = nil } }
                        }.buttonStyle(.borderless)
                    }
                }.padding(.vertical, 4)
            }
        }
        .confirmationDialog("迁移清单中的 \(staged.count) 本作品？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认迁移") { applyQueue() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("其中 \(staged.values.filter(\.replacing).count) 本将移出原收藏。已成功的作品不会重复执行。")
        }
    }

    private func applyQueue() {
        for book in scope.books {
            guard let preview = staged[book.id] else { continue }
            do {
                try service.commit(preview)
                completed.insert(book.id)
                staged[book.id] = nil
                failures[book.id] = nil
            } catch { failures[book.id] = error.localizedDescription }
        }
        message = "累计完成 \(completed.count) 本。" + (failures.isEmpty ? "" : "失败 \(failures.count) 本，请查看原因后重试。")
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
                Text(original.title).font(.headline)
                Text(original.sourceName).foregroundStyle(.secondary)
            }
            if let message { Text(message).foregroundStyle(.red) }
            if let value = preview {
                review(value)
            } else if let loading {
                ProgressView("正在核对「\(loading.book.title)」的章节…")
                Button("取消预览") { self.loading = nil }
            } else { searchForm }
        }
        .task {
            query = original.title
            do { sources = try CommunitySourceLoader.installedSources().filter { $0.id != original.sourceID } }
            catch { message = error.localizedDescription }
        }
        .task(id: request) {
            guard let request else { return }
            await search(request)
        }
        .task(id: loading?.id) {
            guard let item = loading else { return }
            do {
                let value = try await service.preview(original, target: item.book, version: item.version)
                guard !Task.isCancelled else { return }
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
            ContentUnavailableView("没有其他可用书源", systemImage: "books.vertical", description: Text("请先在书源页面安装其他书源。"))
        } else {
            Section {
                Picker("目标书源", selection: $sourceID) {
                    Text("所有其他书源").tag("")
                    ForEach(sources) { Text($0.name).tag($0.id) }
                }.disabled(searching)
                TextField("作品名", text: $query).disabled(searching).onSubmit { startSearch() }
                if searching {
                    HStack { ProgressView(); Button("停止搜索") { request = nil; searching = false } }
                } else {
                    Button("搜索其他书源", systemImage: "magnifyingglass") { startSearch() }
                        .disabled(CommunitySearchBatch.keyword(query) == nil)
                }
            } footer: { Text("搜索会把关键词发送到所选的已安装书源。仅展示每个书源的首页结果。") }
            .onChange(of: sourceID) { resetResults() }
            .onChange(of: query) { resetResults() }
            if !failedSources.isEmpty {
                Text("搜索失败或不支持关键词：" + failedSources.joined(separator: "、")).font(.caption).foregroundStyle(.secondary)
            }
            if searched && !searching && results.isEmpty { Text("没有找到作品，试试缩短标题或更换书源。") }
            ForEach(results) { item in
                Button {
                    request = nil
                    searching = false
                    message = nil
                    loading = item
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.book.title).font(.headline)
                        Text(item.book.sourceName + (service.library.contains(item.id) ? " · 已收藏" : ""))
                        Text(item.book.mangaKey).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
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
            Text(value.target.title).font(.headline)
            Text(value.target.sourceName + (plan.snapshot.targetExists ? " · 合并到已有收藏" : ""))
            if value.offline { Text("原书源目录不可用，仅按本地历史标题匹配。") }
            Text("合并 \(plan.snapshot.categories.count) 个原分类，迁移 \(plan.additions.count) 条进度，将 \(matches.filter { $0.history != nil }.count) 条历史转到目标。")
            Text("原进度保留。漫画总页数一致才续读；小说沿用原偏移，排版或正文变化可能影响位置。下载和自定义封面不会迁移。")
                .font(.caption).foregroundStyle(.secondary)
            if plan.canReplace {
                Toggle("同时将原作品移出书库", isOn: Binding(get: { preview?.replacing ?? false }, set: { preview?.replacing = $0 }))
            } else {
                Text("部分章节无法安全迁移，将保留原收藏和未匹配的记录。")
            }
            Button(single ? "确认迁移" : "加入迁移清单") {
                do { try confirm(value) } catch { message = error.localizedDescription }
            }.buttonStyle(.borderedProminent)
            Button("返回搜索结果") { preview = nil; message = nil }.buttonStyle(.borderless)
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
