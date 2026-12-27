import SwiftUI
import UniformTypeIdentifiers

struct CommunityOfflineDictionaryView: View {
    typealias DictionaryStore = CommunityOfflineDictionary
    var term: String = ""
    var actionTitle: String = "填入释义"
    var onSelect: ((DictionaryStore.Match) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var books: [DictionaryStore.Book] = []
    @State private var matches: [DictionaryStore.Match] = []
    @State private var showingImporter = false
    @State private var removal: DictionaryStore.Book?
    @State private var operation: Task<Void, Never>?
    @State private var importing = false
    @State private var errorMessage: String?
    @State private var loaded = false
    @State private var revision = 0

    private var query: String {
        (onSelect == nil ? search : term).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if onSelect == nil {
                        TextField("输入词条或读音", text: $search)
                            .autocorrectionDisabled()
                            .disabled(operation != nil)
                    } else {
                        Text(term).font(.title3.bold()).textSelection(.enabled)
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    if operation != nil {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(importing ? "正在建立离线索引…" : "正在移除…")
                            Spacer()
                            if importing {
                                Button("取消导入") { operation?.cancel() }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                if !query.isEmpty && !books.isEmpty && operation == nil {
                    Section("释义") {
                        if !loaded {
                            ProgressView()
                        } else if matches.isEmpty {
                            Text("没有匹配项。请尝试原形或完整读音，也可返回使用系统词典。")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(matches) { result in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(result.dictionary).font(.caption).foregroundStyle(.secondary)
                                Text(result.reading.isEmpty || result.reading == result.term
                                     ? result.term : "\(result.term) · \(result.reading)")
                                    .font(.headline)
                                Text(result.meaning).textSelection(.enabled)
                                if let onSelect {
                                    Button(actionTitle, systemImage: "text.badge.plus") {
                                        onSelect(result)
                                        dismiss()
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        if matches.count == 50 {
                            Text("最多显示前 50 条匹配结果").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    ForEach(books) { book in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(book.title)
                                Text("\(book.count) 条 · \(book.revision)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("移除", role: .destructive) { removal = book }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("导入 Yomitan 词典", systemImage: "square.and.arrow.down") { showingImporter = true }
                } header: {
                    Text("本机词典")
                } footer: {
                    Text("选择 Yomitan 格式 3 词条 ZIP。仅索引文字释义，不联网，不参与 WebDAV 同步。")
                }
                .disabled(operation != nil)
            }
            .navigationTitle("离线查词")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(operation != nil)
                }
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let url):
                    perform(importing: true) { try await DictionaryStore.shared.install(from: url) }
                case .failure:
                    errorMessage = "无法打开文件，请重新选择词典 ZIP。"
                }
            }
            .confirmationDialog("移除「\(removal?.title ?? "")」？", isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), titleVisibility: .visible, presenting: removal) { book in
                Button("移除词典", role: .destructive) {
                    perform(importing: false) { try await DictionaryStore.shared.remove(book) }
                }
            } message: { _ in
                Text("已填入生词本的释义不会被删除。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 510, minHeight: 380, idealHeight: 540)
        #endif
        .interactiveDismissDisabled(operation != nil)
        .task(id: "\(revision):\(query)") {
            loaded = false
            matches = []
            guard operation == nil else { return }
            if onSelect == nil && !query.isEmpty { try? await Task.sleep(for: .milliseconds(180)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    private func perform(importing: Bool, work: @escaping @MainActor () async throws -> Void) {
        errorMessage = nil
        self.importing = importing
        operation = Task {
            do { try await work() }
            catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
            operation = nil
            revision += 1
        }
    }

    private func reload() async {
        let requested = query
        do {
            let catalog = try await DictionaryStore.shared.books()
            let results = try await DictionaryStore.shared.lookup(requested)
            guard !Task.isCancelled, requested == query else { return }
            books = catalog
            matches = results
            loaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
