import AppKit
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct CommunitySavePageImageButton: View {
    let image: NSImage
    let pageNumber: Int

    var body: some View {
        Button("保存图片…", systemImage: "square.and.arrow.down") { save() }
    }

    private func save() {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.title = "保存漫画图片"
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "page-\(pageNumber).png"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let destination = panel.url else { return }
            Task { @MainActor in
                do {
                    guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                          let png = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try png.write(to: destination, options: .atomic)
                } catch {
                    let alert = NSAlert(error: error)
                    alert.messageText = "无法保存漫画图片"
                    if window.attachedSheet == nil { alert.beginSheetModal(for: window) }
                    else { alert.runModal() }
                }
            }
        }
    }
}
