import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct CommunityCoverExportRequest: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
    var asset: CommunityCoverAsset? = nil
}

private nonisolated struct CommunityCoverDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        // SwiftUI falls back to another type unless the exact chosen type is advertised.
        (CGImageSourceCopyTypeIdentifiers() as? [String] ?? []).compactMap { UTType($0) }
            .filter { $0.conforms(to: .image) && $0.preferredFilenameExtension != nil }
    }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Attach the file panel to the shelf or viewer, not the transient context-menu button.
struct CommunityCoverExport: ViewModifier {
    @Binding var request: CommunityCoverExportRequest?
    @State private var document: CommunityCoverDocument?
    @State private var contentType: UTType = .image
    @State private var name = "cover"
    @State private var isExporting = false
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if request != nil, !isExporting {
                    ProgressView("正在准备封面原图…")
                        .controlSize(.small)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .task(id: request?.id) {
                if let request { await prepare(request) }
            }
            .fileExporter(isPresented: $isExporting, document: document, contentType: contentType, defaultFilename: name) { result in
                if case .failure = result { failure = "无法写入所选位置，请检查文件权限后重试。" }
            }
            .onChange(of: isExporting) { _, showing in
                if !showing {
                    document = nil
                    request = nil
                }
            }
            .alert("保存封面失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好") { failure = nil }
            } message: {
                Text(failure ?? "")
            }
    }

    private func prepare(_ requested: CommunityCoverExportRequest) async {
        do {
            let asset: CommunityCoverAsset
            if let cached = requested.asset { asset = cached }
            else { asset = try await CommunityCoverImages.original(at: requested.url) }
            guard !Task.isCancelled, request?.id == requested.id else { return }
            guard CommunityCoverDocument.writableContentTypes.contains(asset.type) else { throw CommunityCoverAsset.Failure.invalidImage }
            let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
            let title = String(requested.title.components(separatedBy: invalid).joined(separator: " ").prefix(72))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            name = (title.isEmpty || title.hasPrefix(".") ? "封面" : "\(title) - 封面") + "." + (asset.type.preferredFilenameExtension ?? "img")
            contentType = asset.type
            document = .init(data: asset.data)
            isExporting = true
        } catch {
            guard !Task.isCancelled, request?.id == requested.id else { return }
            failure = (error as? CommunityCoverAsset.Failure)?.localizedDescription ?? "无法取得封面原图，请稍后重试。"
            request = nil
        }
    }
}
