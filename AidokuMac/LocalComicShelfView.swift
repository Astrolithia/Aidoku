import SwiftUI

struct LocalComicShelfView: View {
    @Binding var selection: LocalComicShelf.Entry?
    let onOpenLocalReader: () -> Void

    @EnvironmentObject private var shelf: LocalComicShelf
    @State private var readerSession = LocalReaderView.Session()
    @State private var search = ""
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            shelfList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(selection == nil ? 1 : 0)
                .allowsHitTesting(selection == nil)
                .accessibilityHidden(selection != nil)
                .disabled(selection != nil)
            if let selection {
                LocalReaderView(session: $readerSession, shelfEntry: selection, onBack: closeReader)
            } else if !shelf.entries.isEmpty {
                Color.clear
                    .frame(width: 0, height: 0)
                    .searchable(text: $search, placement: .toolbar, prompt: "搜索本地漫画")
            }
        }
        .toolbar {
            if selection == nil, !shelf.entries.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("前往本地阅读", systemImage: "folder", action: onOpenLocalReader)
                }
            }
        }
        .alert("本地书库", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var shelfList: some View {
        if let error = shelf.loadError {
            ContentUnavailableView("无法读取本地书库", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription))
        } else if shelf.entries.isEmpty {
            ContentUnavailableView {
                Label("还没有收藏本地漫画", systemImage: "folder")
            } description: {
                Text("在「本地阅读」打开 CBZ、ZIP 或漫画图片文件夹，再点「加入书库」。原文件不会被复制或移动。")
            } actions: {
                Button("前往本地阅读", action: onOpenLocalReader)
            }
        } else {
            let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = shelf.entries.filter { keyword.isEmpty || $0.title.localizedCaseInsensitiveContains(keyword) }
            Group {
                if matches.isEmpty {
                    ContentUnavailableView("没有符合条件的本地漫画", systemImage: "magnifyingglass")
                } else {
                    List(matches) { entry in
                        Button {
                            readerSession = LocalReaderView.Session()
                            selection = entry
                        } label: {
                            HStack {
                                Label(entry.title, systemImage: "book.closed")
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(entry.managedArchive == true ? "移除下载" : "移出书库", systemImage: "bookmark.slash", role: .destructive) {
                                do { try shelf.remove(entry.id) }
                                catch { errorMessage = "未能移出书库：\(error.localizedDescription)" }
                            }
                            .help(entry.managedArchive == true ? "从书库移除并删除 App 内的下载副本" : "只会移除书库条目，不会删除本地文件")
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
    }

    private func closeReader() {
        selection = nil
        readerSession = LocalReaderView.Session()
    }
}
