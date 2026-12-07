import AidokuRunner
import SwiftUI

struct CommunityDownloadSelectionView: View {
    let chapters: [AidokuRunner.Chapter]
    let onDownload: ([AidokuRunner.Chapter]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedKeys: Set<String> = []

    var body: some View {
        let selected = chapters.filter { selectedKeys.contains($0.key) }
        VStack(alignment: .leading, spacing: 12) {
            Text("选择要下载的章节").font(.headline)
            if chapters.isEmpty {
                ContentUnavailableView("没有可下载的章节", systemImage: "arrow.down.circle")
            } else {
                List(chapters) { chapter in
                    Toggle(chapter.communityDisplayTitle, isOn: selection(for: chapter.key))
                        .toggleStyle(.checkbox)
                }
                .listStyle(.inset)
            }
            HStack {
                Text("已选 \(selected.count) 话").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("加入下载") {
                    onDownload(Array(selected.reversed()))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
            }
        }
        .padding()
        .frame(minWidth: 380, minHeight: 350)
    }

    private func selection(for key: String) -> Binding<Bool> {
        Binding {
            selectedKeys.contains(key)
        } set: { isSelected in
            if isSelected {
                selectedKeys.insert(key)
            } else {
                selectedKeys.remove(key)
            }
        }
    }
}
