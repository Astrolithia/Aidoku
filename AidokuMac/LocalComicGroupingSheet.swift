import SwiftUI

struct LocalComicGroupingSheet: View {
    let anchor: LocalComicShelf.Entry
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var shelf: LocalComicShelf
    @State private var selected: Set<LocalComicShelf.Entry.ID>
    @State private var groupID: LocalComicShelfIndex.Group.ID?
    @State private var title = ""
    @State private var search = ""
    @State private var errorMessage: String?

    init(anchor: LocalComicShelf.Entry) {
        self.anchor = anchor
        _selected = State(initialValue: [anchor.id])
        _groupID = State(initialValue: anchor.groupID)
    }

    var body: some View {
        let groups = shelf.index.groups.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let volumes = LocalComicShelfIndex.inVolumeOrder(shelf.entries.filter {
            $0.id == anchor.id || keyword.isEmpty || $0.title.localizedCaseInsensitiveContains(keyword)
        })
        VStack(alignment: .leading, spacing: 12) {
            Text("归入多卷作品").font(.headline)
            Picker("归入", selection: $groupID) {
                Text("新建多卷作品").tag(nil as UUID?)
                ForEach(groups) { group in Text(group.title).tag(Optional(group.id)) }
            }
            if groupID == nil { TextField("作品名称", text: $title) }
            TextField("筛选要归组的卷", text: $search)
            List(volumes) { volume in
                Toggle(isOn: Binding(get: { selected.contains(volume.id) }, set: { include in
                    if include { selected.insert(volume.id) } else { selected.remove(volume.id) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(volume.title)
                        if let current = groups.first(where: { $0.id == volume.groupID }) {
                            Text("当前：\(current.title)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(volume.id == anchor.id)
            }
            .listStyle(.inset)
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            HStack {
                Text("已选 \(selected.count.formatted()) 册").foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("归组") {
                    do {
                        try shelf.groupVolumes(selected, title: title, into: groupID)
                        dismiss()
                    } catch {
                        errorMessage = "未能归组：\(error.localizedDescription)"
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty || (groupID == nil && (selected.count < 2 || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
            }
        }
        .padding(18)
        .frame(width: 475, height: 445)
    }
}
