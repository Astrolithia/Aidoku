import SwiftUI

extension View {
    func localShelfRemoval(_ entry: Binding<LocalComicShelf.Entry?>, errorMessage: Binding<String?>) -> some View {
        modifier(LocalShelfRemoval(entry: entry, errorMessage: errorMessage))
    }
}

private struct LocalShelfRemoval: ViewModifier {
    @EnvironmentObject private var shelf: LocalComicShelf
    @Binding var entry: LocalComicShelf.Entry?
    @Binding var errorMessage: String?

    func body(content: Content) -> some View {
        let presented = Binding(get: { entry != nil }, set: { if !$0 { entry = nil } })
        return content.alert("移除《\(entry?.title ?? "")》？", isPresented: presented, presenting: entry) { book in
            Button(book.managedArchive == true ? "删除本地副本" : "移出书库", role: .destructive) {
                do { try shelf.remove(book.id) }
                catch let error as LocalComicShelf.RemovalError { errorMessage = error.localizedDescription }
                catch { errorMessage = "未能移出书库：\(error.localizedDescription)" }
            }
            Button("取消", role: .cancel) {}
        } message: { book in
            if book.managedArchive == true {
                Text("将删除此设备上的副本、阅读进度、本地书签和本书的阅读设置。未同步的书签无法恢复，服务器上的数据不受影响。")
            } else {
                Text("只移除书库条目，保留原文件、阅读位置和本地书签。")
            }
        }
    }
}
