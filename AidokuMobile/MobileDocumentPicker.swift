import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MobileDocumentCopyPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    var allowsMultipleSelection: Bool = false
    let onPick: ([URL]) -> Void
    var onCancel: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Use asCopy: true so iOS copies external/iCloud items into this app's temporary inbox
        // instead of failing silently when open-in-place URL access is unavailable.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: ([URL]) -> Void
        var onCancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

extension View {
    func mobileDocumentCopyImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void
    ) -> some View {
        background {
            Color.clear
                .sheet(isPresented: isPresented) {
                    MobileDocumentCopyPicker(
                        contentTypes: allowedContentTypes,
                        allowsMultipleSelection: allowsMultipleSelection,
                        onPick: { urls in
                            isPresented.wrappedValue = false
                            onPick(urls)
                        },
                        onCancel: {
                            isPresented.wrappedValue = false
                        }
                    )
                    .ignoresSafeArea()
                }
        }
    }
}
