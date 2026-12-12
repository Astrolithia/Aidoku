import SwiftUI
import UniformTypeIdentifiers

struct CommunityCoverViewer: View {
    private struct LoadKey: Equatable {
        let url: URL?
        let retry: Int
    }

    let work: CommunityLibraryEntry.ID
    let title: String
    let sourceCover: URL?

    @EnvironmentObject private var overrides: CommunityCoverOverrides
    @Environment(\.dismiss) private var dismiss
    @State private var rendered: (url: URL, asset: CommunityCoverAsset)?
    @State private var imageError: String?
    @State private var loadRetry = 0
    @State private var importURL: URL?
    @State private var isImporting = false
    @State private var changeError: String?
    @State private var exportRequest: CommunityCoverExportRequest?

    var body: some View {
        let custom = overrides.customURL(for: work)
        let url = custom ?? sourceCover
        let key = LoadKey(url: url, retry: loadRetry)
        let visible = rendered?.url == url ? rendered?.asset : nil
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).lineLimit(2)
                    Text(custom == nil ? "图源封面" : "本机自定义封面")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            preview(visible, hasCover: url != nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 10) {
                Button("保存原图…", systemImage: "square.and.arrow.down") {
                    if let visible, let url { exportRequest = .init(title: title, url: url, asset: visible) }
                }
                .disabled(visible == nil || exportRequest != nil)
                .help("保存当前封面的原始文件，不重新压缩或裁剪")
                Button("更换漫画封面…", systemImage: "photo.badge.plus") { isImporting = true }
                    .disabled(importURL != nil || exportRequest != nil)
                if custom != nil {
                    Button("恢复图源封面") { restore() }
                        .disabled(importURL != nil || exportRequest != nil)
                }
                Spacer()
            }
            if importURL != nil { ProgressView("正在读取本机图片…").controlSize(.small) }
            if let changeError { Text(changeError).font(.caption).foregroundStyle(.red) }
            else {
                Text("更换封面只影响这台 Mac 上的这部作品。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 515, idealWidth: 620, minHeight: 420, idealHeight: 650)
        .modifier(CommunityCoverExport(request: $exportRequest))
        .task(id: key) { await load(key.url) }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let file): importURL = file
            case .failure: changeError = "无法打开所选的图片。"
            }
        }
        .task(id: importURL) {
            if let importURL { await replace(with: importURL) }
        }
    }

    @ViewBuilder
    private func preview(_ visible: CommunityCoverAsset?, hasCover: Bool) -> some View {
        if let visible {
            Image(decorative: visible.preview, scale: 1)
                .resizable().scaledToFit()
                .padding(10)
                .accessibilityLabel("封面大图")
        } else if let imageError {
            VStack(spacing: 8) {
                Label(imageError, systemImage: "photo")
                Button("重试") { loadRetry &+= 1 }
            }.foregroundStyle(.secondary)
        } else if hasCover {
            ProgressView("正在读取封面原图…")
        } else {
            ContentUnavailableView("这部作品没有封面", systemImage: "photo", description: Text("可从本机选择一张图片。"))
        }
    }

    private func load(_ url: URL?) async {
        rendered = nil
        imageError = nil
        guard let url else { return }
        do {
            let asset = try await CommunityCoverImages.original(at: url)
            guard !Task.isCancelled else { return }
            rendered = (url, asset)
        } catch {
            if !Task.isCancelled {
                imageError = (error as? CommunityCoverAsset.Failure)?.localizedDescription ?? "暂时无法读取封面原图。"
            }
        }
    }

    private func replace(with url: URL) async {
        changeError = nil
        defer { if importURL == url { importURL = nil } }
        do {
            let asset = try await Self.readReplacement(url)
            try Task.checkCancellation()
            try overrides.replace(work, with: asset)
        } catch {
            if !Task.isCancelled {
                changeError = (error as? CommunityCoverAsset.Failure)?.localizedDescription ?? "无法保存这张封面，原有封面未改动。"
            }
        }
    }

    @concurrent private static func readReplacement(_ url: URL) async throws -> CommunityCoverAsset {
        try Task.checkCancellation()
        return try CommunityCoverAsset(data: CommunityCoverAsset.readFile(url))
    }

    private func restore() {
        changeError = nil
        do { try overrides.restore(work) }
        catch { changeError = "无法恢复图源封面，请稍后重试。" }
    }
}
