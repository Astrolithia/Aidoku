import SwiftUI

struct CommunitySearchScopeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var original = CommunitySearchScope()
    @State private var draft = CommunitySearchScope()
    @State private var policy = CommunitySourcePolicy()
    @State private var sources: [InstalledCommunitySource] = []
    @State private var loadFailed = false

    private var selectedCount: Int {
        draft.sources(from: sources, policy: policy, ratingKeyPath: \.defaultAdultRating).count
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            Text("搜索范围").font(.headline).padding(.top)
            form.font(ShioriMacGlass.controlFont())
            HStack {
                Spacer()
                Button(action: { dismiss() }) {
                    Text("取消").shioriMacGlassPill(.regular)
                }
                .keyboardShortcut(.cancelAction)
                Button(action: apply) {
                    Text("完成").shioriMacGlassPill(.prominent)
                }
                .keyboardShortcut(.defaultAction)
            }
            .buttonStyle(.plain)
            .padding()
        }
        .frame(width: 480, height: 560)
        #else
        NavigationStack {
            form
                .navigationTitle("搜索范围")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("完成", action: apply) }
                }
        }
        #endif
    }

    private var form: some View {
        Form {
            Section {
                Toggle("仅搜索置顶图源", isOn: $draft.pinnedOnly)
                #if os(macOS)
                LabeledContent("内容分级") {
                    Menu {
                        ratingPicker.pickerStyle(.inline)
                    } label: {
                        HStack {
                            Text(draft.rating.title)
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .shioriMacGlassPill(.regular)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                #else
                ratingPicker.pickerStyle(.menu)
                #endif
            } footer: {
                Text("按图源分级筛选，不检查单部作品。若要排除混合分级图源，请选「仅无成人内容」。")
            }

            Section {
                if loadFailed {
                    Text("读取已安装图源失败，请稍后重试。")
                } else if sources.isEmpty {
                    Text("请先在「浏览」安装或启用图源。")
                } else {
                    ForEach(sources) { source in
                        sourceRow(source)
                    }
                }
            } header: {
                Text("参与跨图源搜索 · \(selectedCount) / \(sources.count)")
            } footer: {
                Text("只搜索已勾选且符合上方条件的图源。更改仅保存在本机，不影响单图源搜索。")
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reloadSources)
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourcePolicy.changed)) { _ in reloadSources() }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { _ in reloadSources() }
    }

    private var ratingPicker: some View {
        Picker("内容分级", selection: $draft.rating) {
            ForEach(CommunitySearchScope.Rating.allCases, id: \.self) { rating in
                Text(rating.title).tag(rating)
            }
        }
    }

    private func sourceRow(_ source: InstalledCommunitySource) -> some View {
        let rating = policy.effectiveRating(for: source.id, defaultRating: source.defaultAdultRating)
        let pinned = policy.pinned.contains(source.id)
        let eligible = draft.matchesFilters(pinned: pinned, effectiveRating: rating)
        return Toggle(isOn: Binding(
            get: { eligible && !draft.excluded.contains(source.id) },
            set: { included in
                if included { draft.excluded.remove(source.id) } else { draft.excluded.insert(source.id) }
            }
        )) {
            HStack {
                if pinned { Image(systemName: "pin.fill").accessibilityLabel("已置顶") }
                Text(source.name)
                Spacer()
                Text(eligible ? rating.shortTitle : "已过滤")
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!eligible)
    }

    private func reloadSources() {
        policy = CommunitySourcePolicy()
        do {
            sources = policy.ordered(try CommunitySourceLoader.installedSources(), enabledOnly: true)
            loadFailed = false
        } catch {
            sources = []
            loadFailed = true
        }
    }

    private func apply() {
        draft.save(comparedTo: original)
        dismiss()
    }
}
