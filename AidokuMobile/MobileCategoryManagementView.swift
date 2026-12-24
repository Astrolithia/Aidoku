import SwiftUI

struct MobileCategoryManagementView: View {
    @EnvironmentObject private var library: CommunityLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var newCategoryName = ""
    @State private var renamingCategory: CommunityLibraryCategories.Category?
    @State private var renameText = ""
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            List {
                Section("新建分类") {
                    HStack {
                        TextField("分类名称", text: $newCategoryName)
                            .submitLabel(.done)
                            .onSubmit(createCategory)
                        Button("添加", action: createCategory)
                            .disabled(newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("已有分类") {
                    if library.categoryIndex.categories.isEmpty {
                        Text("还没有自定义分类。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(library.categoryIndex.categories) { category in
                            HStack {
                                Text(category.name)
                                Spacer()
                                Text("\(category.members.count) 部")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("删除", role: .destructive) {
                                    deleteCategory(category.id)
                                }
                                Button("重命名") {
                                    renamingCategory = category
                                    renameText = category.name
                                }
                                .tint(.blue)
                            }
                        }
                    }
                }

                if let feedback {
                    Section {
                        Text(feedback)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("书库分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("重命名分类", isPresented: Binding(
                get: { renamingCategory != nil },
                set: { if !$0 { renamingCategory = nil } }
            )) {
                TextField("分类名称", text: $renameText)
                Button("取消", role: .cancel) { renamingCategory = nil }
                Button("保存") { commitRename() }
            }
        }
    }

    private func createCategory() {
        feedback = nil
        do {
            _ = try library.createCategory(named: newCategoryName)
            newCategoryName = ""
        } catch {
            feedback = error.localizedDescription
        }
    }

    private func commitRename() {
        guard let category = renamingCategory else { return }
        feedback = nil
        do {
            try library.renameCategory(category.id, to: renameText)
            renamingCategory = nil
        } catch {
            feedback = error.localizedDescription
        }
    }

    private func deleteCategory(_ id: UUID) {
        feedback = nil
        do {
            try library.deleteCategory(id)
        } catch {
            feedback = error.localizedDescription
        }
    }
}

struct MobileCategoryAssignmentSheet: View {
    let entry: CommunityLibraryEntry
    @EnvironmentObject private var library: CommunityLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UUID> = []
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            List {
                if library.categoryIndex.categories.isEmpty {
                    ContentUnavailableView(
                        "还没有分类",
                        systemImage: "folder",
                        description: Text("请先在书库右上角的「管理分类」中新建分类。")
                    )
                } else {
                    Section(entry.title) {
                        ForEach(library.categoryIndex.categories) { category in
                            Button {
                                toggle(category.id)
                            } label: {
                                HStack {
                                    Text(category.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if selected.contains(category.id) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                            .fontWeight(.semibold)
                                    }
                                }
                            }
                        }
                    }
                }

                if let feedback {
                    Section {
                        Text(feedback)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("设置分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(library.categoryIndex.categories.isEmpty)
                }
            }
            .onAppear {
                selected = library.categoryIndex.categoryIDs(for: entry.id)
            }
        }
    }

    private func toggle(_ id: UUID) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }

    private func save() {
        do {
            try library.assignCategories(selected, to: entry.id)
            dismiss()
        } catch {
            feedback = error.localizedDescription
        }
    }
}
