import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MobileCoverEditorSheet: View {
    let title: String
    let workID: CommunityLibraryEntry.ID
    let remoteCoverURL: String?
    let fallbackCoverURL: String?

    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @Environment(\.dismiss) private var dismiss

    @State private var asset: CommunityCoverAsset?
    @State private var isLoading = true
    @State private var feedback: String?
    @State private var isError = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showsFileImporter = false

    private var hasCustomCover: Bool {
        coverOverrides.customURL(for: workID) != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Group {
                    if let asset {
                        Image(decorative: asset.preview, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(radius: 10)
                    } else if isLoading {
                        ProgressView("正在加载高清封面…")
                    } else {
                        ContentUnavailableView(
                            "暂无可预览封面",
                            systemImage: "photo",
                            description: Text("你可以从相册或文件选择图片设为本机自定义封面。")
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal)

                if let feedback {
                    Text(feedback)
                        .font(.footnote)
                        .foregroundStyle(isError ? .red : .secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label("从相册替换", systemImage: "photo.on.rectangle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)

                        Button {
                            showsFileImporter = true
                        } label: {
                            Label("从文件替换", systemImage: "folder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                    }

                    HStack(spacing: 10) {
                        if let asset, let uiImage = UIImage(data: asset.data) {
                            ShareLink(
                                item: Image(uiImage: uiImage),
                                preview: SharePreview(title, image: Image(uiImage: uiImage))
                            ) {
                                Label("保存 / 分享封面", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                        }

                        if hasCustomCover {
                            Button(role: .destructive) {
                                restoreOriginalCover()
                            } label: {
                                Label("恢复原封面", systemImage: "arrow.uturn.backward")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("封面预览与替换")
            .navigationBarTitleDisplayMode(.inline)
            .presentationDragIndicator(.visible)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task(id: coverOverrides.customURL(for: workID)) {
                await loadOriginalCover()
            }
            .onChange(of: selectedPhotoItem) { _, item in
                guard let item else { return }
                Task { await replaceWithPhoto(item) }
            }
            .mobileDocumentCopyImporter(
                isPresented: $showsFileImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { urls in
                guard let url = urls.first else { return }
                Task { await replaceWithFile(url) }
            }
        }
    }

    private func loadOriginalCover() async {
        isLoading = true
        defer { isLoading = false }
        let urls: [URL]
        if let custom = coverOverrides.customURL(for: workID) {
            urls = [custom]
        } else {
            urls = [remoteCoverURL, fallbackCoverURL].compactMap(CommunityImageURL.coverAddress)
        }
        for url in urls {
            if let loaded = try? await CommunityCoverImages.original(at: url) {
                guard !Task.isCancelled else { return }
                asset = loaded
                return
            }
        }
        asset = nil
    }

    private func replaceWithPhoto(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                setFeedback("未能读取所选相册图片。", error: true)
                return
            }
            try applyReplacement(data: data)
        } catch {
            setFeedback(error.localizedDescription, error: true)
        }
        selectedPhotoItem = nil
    }

    private func replaceWithFile(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try CommunityCoverAsset.readFile(url)
            try applyReplacement(data: data)
        } catch {
            setFeedback(error.localizedDescription, error: true)
        }
    }

    private func applyReplacement(data: Data) throws {
        let validated = try CommunityCoverAsset(data: data)
        try coverOverrides.replace(workID, with: validated)
        asset = validated
        setFeedback("已替换为本机自定义封面（导出 .aib 时将自动携带）。", error: false)
    }

    private func restoreOriginalCover() {
        do {
            try coverOverrides.restore(workID)
            setFeedback("已恢复为图源原封面。", error: false)
            Task { await loadOriginalCover() }
        } catch {
            setFeedback(error.localizedDescription, error: true)
        }
    }

    private func setFeedback(_ text: String, error: Bool) {
        isError = error
        feedback = text
    }
}
