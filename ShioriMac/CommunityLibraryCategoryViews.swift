import SwiftUI

struct CommunityLibraryCategoryManager: View {
    private enum Edit {
        case create
        case rename(UUID)
    }

    @EnvironmentObject private var library: CommunityLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var edit: Edit?
    @State private var name = ""
    @State private var pendingDeletion: CommunityLibraryCategories.Category?
    @State private var errorMessage: String?

    private var categories: [CommunityLibraryCategories.Category] { library.categoryIndex.categories }
    private var selected: CommunityLibraryCategories.Category? { categories.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("管理分类", systemImage: "tag").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }
            if let error = library.categoryLoadError {
                Text("无法读取分类：\(error.localizedDescription)").foregroundStyle(.red)
            } else {
                categoryList
                HStack {
                    Button("新建分类", systemImage: "plus") { begin(.create, name: "") }
                        .buttonStyle(.glass)
                    Spacer()
                    if let selected {
                        Button("重命名…") { begin(.rename(selected.id), name: selected.name) }
                            .buttonStyle(.glass)
                        Button("删除…", role: .destructive) { pendingDeletion = selected }
                            .buttonStyle(.glass)
                    }
                }
                if let edit {
                    HStack(spacing: 8) {
                        TextField("分类名称", text: $name)
                            .textFieldStyle(.plain)
                            .font(ShioriMacGlass.controlFont())
                            .padding(.horizontal, 12)
                            .frame(height: ShioriMacGlass.controlHeight)
                            .glassEffect(.regular, in: Capsule())
                            .onSubmit(save)
                        Button(editTitle(edit), action: save)
                            .buttonStyle(.glassProminent)
                        Button("取消") { self.edit = nil; errorMessage = nil }
                            .buttonStyle(.glass)
                    }
                }
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
        .alert("删除分类？", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { category in
            Button("删除分类", role: .destructive) { delete(category.id) }
            Button("取消", role: .cancel) {}
        } message: { category in
            Text("「\(category.name)」会被删除，作品仍保留在书库中，阅读进度不变。")
        }
    }

    @ViewBuilder
    private var categoryList: some View {
        if categories.isEmpty {
            Text("还没有分类。新建一个分类后，就能把书库作品归进去。")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
        } else {
            let savedIDs = Set(library.entries.map(\.id))
            List(selection: $selectedID) {
                ForEach(categories) { category in
                    HStack {
                        Text(category.name).lineLimit(1)
                        Spacer()
                        Text("\(category.members.intersection(savedIDs).count) 本")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .tag(category.id)
                }
            }
            .listStyle(.inset)
            .frame(height: 200)
            .accessibilityLabel("书库分类")
        }
    }

    private func editTitle(_ edit: Edit) -> String {
        switch edit {
        case .create: "创建"
        case .rename: "保存名称"
        }
    }

    private func begin(_ edit: Edit, name: String) {
        self.name = name
        self.edit = edit
        errorMessage = nil
    }

    private func save() {
        guard let edit else { return }
        errorMessage = nil
        do {
            switch edit {
            case .create:
                selectedID = try library.createCategory(named: name)
            case .rename(let id):
                try library.renameCategory(id, to: name)
                selectedID = id
            }
            self.edit = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete(_ id: UUID) {
        errorMessage = nil
        do {
            try library.deleteCategory(id)
            if selectedID == id { selectedID = nil }
            if case .rename(let editingID)? = edit, editingID == id { edit = nil }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct CommunityLibraryCategoryAssignment: View {
    let entry: CommunityLibraryEntry
    @EnvironmentObject private var library: CommunityLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var checked: Set<UUID>
    @State private var errorMessage: String?

    init(entry: CommunityLibraryEntry, selected: Set<UUID>) {
        self.entry = entry
        _checked = State(initialValue: selected)
    }

    var body: some View {
        let categories = library.categoryIndex.categories
        VStack(alignment: .leading, spacing: 12) {
            Label("归类作品", systemImage: "tag").font(.headline)
            Text(entry.title).foregroundStyle(.secondary).lineLimit(2)
            if let error = library.categoryLoadError {
                Text("无法读取分类：\(error.localizedDescription)").foregroundStyle(.red)
            } else if categories.isEmpty {
                Text("请先在书库工具栏的分类菜单中创建分类。")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(categories) { category in
                            Toggle(category.name, isOn: binding(for: category.id))
                                .toggleStyle(.checkbox)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 220)
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存分类", action: save)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(categories.isEmpty || library.categoryLoadError != nil)
            }
        }
        .padding(20)
        .frame(width: 390, alignment: .leading)
    }

    private func binding(for id: UUID) -> Binding<Bool> {
        Binding {
            checked.contains(id)
        } set: { on in
            if on { checked.insert(id) } else { checked.remove(id) }
        }
    }

    private func save() {
        do {
            let available = Set(library.categoryIndex.categories.map(\.id))
            try library.assignCategories(checked.intersection(available), to: entry.id)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
