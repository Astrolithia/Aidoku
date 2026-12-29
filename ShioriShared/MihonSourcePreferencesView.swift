import Foundation
import SwiftUI

struct MihonSourcePreferencesSheet: View, Identifiable {
    let rawSourceID: String
    let sourceName: String
    var onChanged: (() -> Void)? = nil

    var id: String { rawSourceID }

    @Environment(\.dismiss) private var dismiss
#if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
#endif

    var body: some View {
#if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                VStack(spacing: 2) {
                    Text("\(sourceName) · 扩展偏好")
                        .font(.headline)
                    Text("修改将实时写回 Mihon 运行时")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .shioriMacGlassCircle()
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("关闭")
                    .help("关闭偏好设置")
                    Spacer()
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            ScrollView {
                MihonSourcePreferencesView(
                    rawSourceID: rawSourceID,
                    sourceName: sourceName,
                    onChanged: onChanged
                )
                .padding(20)
            }
        }
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .frame(minWidth: 500, idealWidth: 540, minHeight: 380, idealHeight: 480)
#else
        NavigationStack {
            ScrollView {
                MihonSourcePreferencesView(
                    rawSourceID: rawSourceID,
                    sourceName: sourceName,
                    onChanged: onChanged
                )
                .padding(16)
            }
            .background(ShioriTheme.canvas)
            .navigationTitle("\(sourceName) · 偏好")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
#endif
    }
}

/// Reusable Mihon `ConfigurableSource` preferences editor supporting all 5 Android preference types
/// (`SwitchPreferenceCompat`, `CheckBoxPreference`, `ListPreference`, `MultiSelectListPreference`, `EditTextPreference`).
struct MihonSourcePreferencesView: View {
    let rawSourceID: String
    let sourceName: String
    var onChanged: (() -> Void)? = nil

#if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
#endif

    @State private var items: [MihonExtensionClient.PreferenceItem] = []
    @State private var textDrafts: [Int: String] = [:]
    @State private var isLoading = false
    @State private var savingPosition: Int?
    @State private var errorMessage: String?
    @State private var statusNotice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let errorMessage {
                noticeBanner(errorMessage, isError: true)
            } else if let statusNotice {
                noticeBanner(statusNotice, isError: false)
            }

            if isLoading && items.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取「\(sourceName)」的 Mihon 偏好项…")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
            } else {
                let visibleItems = items.filter(\.visible)
                if visibleItems.isEmpty {
                    Text("此 Mihon 图源未提供可调整的偏好项。")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(visibleItems) { item in
                        preferenceCard(item)
                            .disabled(!item.enabled || savingPosition != nil)
                            .opacity(item.enabled ? 1 : 0.55)
                    }
                }
            }
        }
        .task(id: rawSourceID) {
            await reloadPreferences()
        }
    }

    @ViewBuilder
    private func noticeBanner(_ text: String, isError: Bool) -> some View {
#if os(macOS)
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .secondary)
            Text(text)
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .foregroundStyle(isError ? .red : .primary)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .shioriMacGlassPanel(
            cornerRadius: 12,
            tint: isError ? .red.opacity(0.16) : nil,
            fallbackBorder: isError ? .red.opacity(0.45) : nil
        )
#else
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(text)
                .font(.footnote)
                .foregroundStyle(isError ? .red : .primary)
            Spacer(minLength: 4)
        }
        .padding(12)
        .shioriCardTray(cornerRadius: 14)
#endif
    }

    @ViewBuilder
    private func preferenceCard(_ item: MihonExtensionClient.PreferenceItem) -> some View {
        let content = VStack(alignment: .leading, spacing: 10) {
            switch item.kind {
            case .toggle(let current, _):
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.callout.weight(.semibold))
                        if let summary = item.summary, !summary.isEmpty {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if savingPosition == item.position {
                        ProgressView().controlSize(.small)
                    }
                    Toggle(
                        item.title,
                        isOn: Binding(
                            get: { current },
                            set: { newValue in
                                Task { await applyValue(position: item.position, rawValue: newValue ? "true" : "false") }
                            }
                        )
                    )
                    .labelsHidden()
                }

            case .select(let entries, let values, let current):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.callout.weight(.semibold))
                            if let summary = item.summary, !summary.isEmpty {
                                Text(summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if savingPosition == item.position {
                            ProgressView().controlSize(.small)
                        }
                    }

                    let count = min(entries.count, values.count)
                    if count > 0 {
                        Picker(
                            item.title,
                            selection: Binding(
                                get: { values.contains(current) ? current : values[0] },
                                set: { newValue in
                                    Task { await applyValue(position: item.position, rawValue: newValue) }
                                }
                            )
                        ) {
                            ForEach(0..<count, id: \.self) { idx in
                                Text(entries[idx]).tag(values[idx])
                            }
                        }
                        .pickerStyle(.menu)
                    }
                }

            case .multiSelect(let entries, let values, let current):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.callout.weight(.semibold))
                            if let summary = item.summary, !summary.isEmpty {
                                Text(summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if savingPosition == item.position {
                            ProgressView().controlSize(.small)
                        }
                    }

                    let count = min(entries.count, values.count)
                    let selectedSet = Set(current)
                    if count > 0 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            GlassEffectContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    ForEach(0..<count, id: \.self) { idx in
                                        let val = values[idx]
                                        let isSelected = selectedSet.contains(val)
                                        Button {
                                            var updated = selectedSet
                                            if isSelected {
                                                updated.remove(val)
                                            } else {
                                                updated.insert(val)
                                            }
                                            let ordered = values.filter { updated.contains($0) }
                                            if let encoded = try? JSONEncoder().encode(ordered),
                                               let jsonStr = String(data: encoded, encoding: .utf8) {
                                                Task { await applyValue(position: item.position, rawValue: jsonStr) }
                                            }
                                        } label: {
#if os(macOS)
                                            Label(entries[idx], systemImage: isSelected ? "checkmark.circle.fill" : "circle")
                                                .shioriMacGlassPill(isSelected ? .prominent : .regular)
#else
                                            Label(entries[idx], systemImage: isSelected ? "checkmark.circle.fill" : "circle")
                                                .font(.footnote.weight(.medium))
#endif
                                        }
#if os(macOS)
                                        .buttonStyle(.plain)
#else
                                        .buttonStyle(.glass)
#endif
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

            case .text(let current, let defaultValue):
                let draft = textDrafts[item.position] ?? current
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.callout.weight(.semibold))
                        if let summary = item.summary, !summary.isEmpty {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    TextField(
                        defaultValue.isEmpty ? "输入配置值" : defaultValue,
                        text: Binding(
                            get: { textDrafts[item.position] ?? current },
                            set: { textDrafts[item.position] = $0 }
                        )
                    )
                    .autocorrectionDisabled()
#if os(macOS)
                    .textFieldStyle(.plain)
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .padding(.horizontal, 12)
                    .frame(height: ShioriMacGlass.controlHeight)
                    .shioriMacGlassPanel(cornerRadius: 10)
#else
                    .textInputAutocapitalization(.never)
                    .padding(10)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
#endif

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                Task { await applyValue(position: item.position, rawValue: draft) }
                            } label: {
#if os(macOS)
                                Text("保存")
                                    .shioriMacGlassPill(draft != current ? .prominent : .regular)
#else
                                Text("保存")
#endif
                            }
#if os(macOS)
                            .buttonStyle(.plain)
#else
                            .buttonStyle(.glassProminent)
#endif
                            .disabled(draft == current)

                            if !defaultValue.isEmpty && current != defaultValue {
                                Button {
                                    textDrafts[item.position] = defaultValue
                                    Task { await applyValue(position: item.position, rawValue: defaultValue) }
                                } label: {
#if os(macOS)
                                    Text("恢复默认")
                                        .shioriMacGlassPill(.regular)
#else
                                    Text("恢复默认")
#endif
                                }
#if os(macOS)
                                .buttonStyle(.plain)
#else
                                .buttonStyle(.glass)
#endif
                            }

                            if savingPosition == item.position {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)

#if os(macOS)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .background(ShioriMacPalette.cardSurface(for: colorScheme), in: shape)
            .overlay {
                shape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75)
            }
#else
        content
            .shioriCardTray(cornerRadius: 16)
#endif
    }

    private func reloadPreferences() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let client = try await MihonSourceStore.resolveActiveClient()
            let fetched = try await client.preferences(sourceID: rawSourceID)
            items = fetched
            var drafts: [Int: String] = [:]
            for item in fetched {
                if case .text(let current, _) = item.kind {
                    drafts[item.position] = current
                }
            }
            textDrafts = drafts
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "读取偏好失败：\(error.localizedDescription)"
        }
    }

    private func applyValue(position: Int, rawValue: String) async {
        savingPosition = position
        errorMessage = nil
        statusNotice = nil
        defer { savingPosition = nil }
        do {
            let client = try await MihonSourceStore.resolveActiveClient()
            try await client.setPreference(sourceID: rawSourceID, position: position, value: rawValue)
            let refreshed = try await client.preferences(sourceID: rawSourceID)
            items = refreshed
            for item in refreshed {
                if case .text(let current, _) = item.kind {
                    textDrafts[item.position] = current
                }
            }
            statusNotice = "偏好已保存并同步到 Mihon 运行时。"
            onChanged?()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "保存偏好失败：\(error.localizedDescription)"
        }
    }
}
