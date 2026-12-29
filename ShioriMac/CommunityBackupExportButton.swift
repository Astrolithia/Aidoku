import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    nonisolated static var aidokuBackup: UTType {
        .init(importedAs: "app.aidoku.Aidoku.aib", conformingTo: .propertyList)
    }
}

private nonisolated struct CommunityBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.aidokuBackup] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct CommunityBackupExportButton: View {
    @EnvironmentObject private var library: CommunityLibrary
    @State private var document: CommunityBackupDocument?
    @State private var suggestedName = "aidoku-mac-library"
    @State private var showsExporter = false
    @State private var includesProgress = true
    @State private var message: String?
    @State private var exportFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("包含已读标记和漫画续读", isOn: $includesProgress)
            Button("导出书库备份…", systemImage: "square.and.arrow.up") { prepare() }
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(exportFailed ? Color.red : Color.secondary)
                    .lineLimit(2)
            }
        }
        .fileExporter(
            isPresented: $showsExporter, document: document, contentType: .aidokuBackup, defaultFilename: suggestedName
        ) { result in
            switch result {
            case .success(let url):
                exportFailed = false
                message = "已导出：\(url.lastPathComponent)"
            case .failure(let error):
                showError(error)
            }
        }
        .onChange(of: showsExporter) { _, presented in
            if !presented { document = nil }
        }
    }

    private func prepare() {
        message = nil
        document = nil
        do {
            let date = Date.now
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let books = try library.backupBooks()
            let progress = includesProgress ? CommunityChapterProgress.backupProgress(for: Set(books.map(\.id))) : []
            let data = try CommunityBackupExport.encode(books: books, date: date, version: version, progress: progress)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            suggestedName = "aidoku-mac-library_\(formatter.string(from: date))"
            document = CommunityBackupDocument(data: data)
            showsExporter = true
        } catch {
            showError(error)
        }
    }

    private func showError(_ error: Error) {
        exportFailed = true
        message = "导出失败：\(error.localizedDescription)"
    }
}
