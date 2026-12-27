import SwiftUI

extension EnvironmentValues {
    @Entry var mangaEnhancement = CommunityImageEnhancement()
}

extension CommunityImageEnhancement {
    @MainActor func apply(to original: ReaderPlatformImage) async -> ReaderPlatformImage {
        guard self != .init(), !Task.isCancelled, let raw = original.cgImageRepresentation,
              let pixels = await CommunityImageProcessor.shared.render(raw, settings: self), !Task.isCancelled else { return original }
        #if os(macOS)
        let size = CGSize(width: original.size.width * CGFloat(pixels.width) / CGFloat(raw.width),
                          height: original.size.height * CGFloat(pixels.height) / CGFloat(raw.height))
        return NSImage(cgImage: pixels, size: size)
        #else
        return UIImage(cgImage: pixels, scale: original.scale, orientation: original.imageOrientation)
        #endif
    }
}

/// Webtoon rows own only their presentation copy. Heights and context menus use the original.
struct CommunityStripImage<Content: View>: View {
    let original: ReaderPlatformImage
    @ViewBuilder let content: (ReaderPlatformImage) -> Content
    @Environment(\.mangaEnhancement) private var settings
    @State private var rendered: (Key, ReaderPlatformImage)?

    private struct Key: Equatable {
        let source: ObjectIdentifier
        let recipe: CommunityImageEnhancement
    }

    var body: some View {
        let key = Key(source: ObjectIdentifier(original), recipe: settings.webtoon)
        content(rendered?.0 == key ? rendered?.1 ?? original : original)
            .task(id: key) {
                rendered = nil
                guard key.recipe != .init() else { return }
                let image = await key.recipe.apply(to: original)
                if !Task.isCancelled { rendered = (key, image) }
            }
            .onDisappear { rendered = nil }
    }
}

struct CommunityImageControls: View {
    @Binding var settings: CommunityImageEnhancement
    var resetOverride: (() -> Void)?
    var isOverride = false

    var body: some View {
        Toggle("自动裁白边（分页）", isOn: $settings.trim)
        Picker("对比度", selection: $settings.contrast) {
            ForEach(-2...3, id: \.self) { level in
                Text(level == 0 ? "原图" : "\(level > 0 ? "+" : "")\(level * 10)%").tag(level)
            }
        }
        Picker("锐化", selection: $settings.sharpness) {
            Text("关闭").tag(0)
            Text("轻微").tag(1)
            Text("适中").tag(2)
            Text("较强").tag(3)
        }
        Button("还原原图", systemImage: "photo") { settings = .init() }
            .disabled(settings == .init())
        if let resetOverride {
            Button("跟随全局图像设置", systemImage: "arrow.counterclockwise", action: resetOverride)
                .disabled(!isOverride)
        }
    }
}

struct CommunityImageDefaultsSection: View {
    private var defaults = CommunityMangaPreferences()

    var body: some View {
        Section {
            CommunityImageControls(settings: defaults.$enhancement)
        } header: {
            Text("图像增强")
        } footer: {
            Text("仅改变阅读画面，不影响保存或分享。条漫保留原有边距，超大图片使用原图。")
        }
    }
}
