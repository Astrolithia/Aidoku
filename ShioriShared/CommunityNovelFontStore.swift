import Combine
import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

nonisolated struct CommunityNovelFontRecord: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let fileName: String
    let originalFileName: String
    let postScriptName: String
    let displayName: String
    let sha256: String
    let importedAt: Date
}

extension UTType {
    nonisolated static var communityOpenTypeFont: UTType {
        .init(filenameExtension: "otf") ?? .font
    }

    nonisolated static var communityTrueTypeFont: UTType {
        .init(filenameExtension: "ttf") ?? .font
    }

    nonisolated static var communityTrueTypeCollectionFont: UTType {
        .init(filenameExtension: "ttc") ?? .font
    }

    nonisolated static var communityOpenTypeCollectionFont: UTType {
        .init(filenameExtension: "otc") ?? .font
    }

    nonisolated static var communityNovelFontTypes: [UTType] {
        [
            .communityOpenTypeFont,
            .communityTrueTypeFont,
            .communityTrueTypeCollectionFont,
            .communityOpenTypeCollectionFont,
            .font
        ]
    }
}

@MainActor
final class CommunityNovelFontStore: ObservableObject {
    enum Failure: LocalizedError, Equatable {
        case unsupportedFormat(String)
        case unreadableFile
        case fileTooLarge
        case invalidFontFile
        case registrationFailed(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let ext):
                return "不支持 .\(ext) 格式，请选择 .otf、.ttf 字体或 .ttc、.otc 字体集。"
            case .unreadableFile:
                return "无法读取所选字体文件。"
            case .fileTooLarge:
                return "字体文件超过 128 MB 限制，无法载入。"
            case .invalidFontFile:
                return "所选文件不是有效的 OpenType / TrueType 字体文件。"
            case .registrationFailed(let detail):
                return "字体注册失败：\(detail)"
            }
        }
    }

    nonisolated struct InspectedFont: Sendable, Equatable {
        let postScriptName: String
        let displayName: String
    }

    nonisolated private struct StagedFontFile: Sendable {
        let tempURL: URL
        let fileExtension: String
        let originalFileName: String
        let postScriptName: String
        let displayName: String
        let sha256: String
    }

    nonisolated static let supportedExtensions: Set<String> = ["otf", "ttf", "ttc", "otc"]
    nonisolated static let maxFontFileBytes = 128 * 1024 * 1024

    static let shared = CommunityNovelFontStore()

    @Published private(set) var fonts: [CommunityNovelFontRecord] = []

    private let directory: URL
    private var registeredFileNames: Set<String> = []
    private var descriptorCache: [String: CTFontDescriptor] = [:]

    private var manifestURL: URL {
        directory.appendingPathComponent("manifest.json", isDirectory: false)
    }

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let root = (try? CommunityAppStorage.root()) ?? FileManager.default.temporaryDirectory
            self.directory = root.appendingPathComponent("Fonts", isDirectory: true)
        }
        loadManifest()
        registerAllStoredFonts()
    }

    func fontURL(for record: CommunityNovelFontRecord) -> URL {
        directory.appendingPathComponent(record.fileName, isDirectory: false)
    }

    func record(customFontID: String, fontName: String) -> CommunityNovelFontRecord? {
        if !customFontID.isEmpty, let match = fonts.first(where: { $0.id == customFontID }) {
            return match
        }
        if !fontName.isEmpty, let match = fonts.first(where: { $0.postScriptName == fontName }) {
            return match
        }
        return nil
    }

    func displayName(customFontID: String, fontName: String) -> String {
        if let record = record(customFontID: customFontID, fontName: fontName) {
            return record.displayName
        }
        if !fontName.isEmpty {
            return fontName
        }
        return "系统默认"
    }

    func registerAllStoredFonts() {
        for record in fonts {
            ensureRegistered(record)
        }
    }

    func resolveFont(customFontID: String, fontName: String, size: CGFloat) -> PlatformFont {
        if let record = record(customFontID: customFontID, fontName: fontName) {
            ensureRegistered(record)
            if registeredFileNames.contains(record.fileName),
               let font = PlatformFont(name: record.postScriptName, size: size) {
                return font
            }
            if let fallback = fallbackFont(for: record, size: size) {
                return fallback
            }
            if let font = PlatformFont(name: record.postScriptName, size: size) {
                return font
            }
        }
        if !fontName.isEmpty, let font = PlatformFont(name: fontName, size: size) {
            return font
        }
        return .systemFont(ofSize: size)
    }

    func importFont(from sourceURL: URL) async throws -> CommunityNovelFontRecord {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stagingDirectory = directory
        let staged = try await Self.stageFontFile(from: sourceURL, in: stagingDirectory)
        var shouldCleanupTemp = true
        defer {
            if shouldCleanupTemp {
                try? FileManager.default.removeItem(at: staged.tempURL)
            }
        }

        if let existing = fonts.first(where: { $0.sha256 == staged.sha256 }),
           FileManager.default.fileExists(atPath: fontURL(for: existing).path) {
            ensureRegistered(existing)
            return existing
        }

        // If an older file shares the same PostScript name, unregister and replace it so CoreText serves the new file.
        if let colliding = fonts.first(where: { $0.postScriptName == staged.postScriptName }) {
            unregisterAndRemoveFiles(for: colliding)
            fonts.removeAll { $0.id == colliding.id }
        }

        let id = UUID().uuidString
        let fileName = "\(id).\(staged.fileExtension)"
        let destination = directory.appendingPathComponent(fileName, isDirectory: false)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: staged.tempURL, to: destination)
        shouldCleanupTemp = false

        let registeredInProcess: Bool
        do {
            registeredInProcess = try Self.registerFontURL(destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }

        let record = CommunityNovelFontRecord(
            id: id,
            fileName: fileName,
            originalFileName: staged.originalFileName,
            postScriptName: staged.postScriptName,
            displayName: staged.displayName,
            sha256: staged.sha256,
            importedAt: Date()
        )
        if registeredInProcess {
            registeredFileNames.insert(fileName)
        }
        descriptorCache[id] = try? Self.loadPrimaryDescriptor(at: destination)
        fonts.insert(record, at: 0)
        try saveManifest()
        return record
    }

    func removeFont(id: String) throws {
        guard let index = fonts.firstIndex(where: { $0.id == id }) else { return }
        let record = fonts[index]
        unregisterAndRemoveFiles(for: record)
        fonts.remove(at: index)
        try saveManifest()
    }

    nonisolated static func discoverFontFiles(in directories: [URL]) -> [URL] {
        let fm = FileManager.default
        var seenPaths: Set<String> = []
        var found: [URL] = []
        for directory in directories {
            guard let items = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in items {
                let ext = url.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else { continue }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
                guard values?.isRegularFile != false else { continue }
                let canonical = url.standardizedFileURL.path
                if seenPaths.insert(canonical).inserted {
                    found.append(url)
                }
            }
        }
        return found.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

#if os(iOS)
    @discardableResult
    static func ensureDropInFontsDirectory() -> URL? {
        guard let docs = try? CommunityAppStorage.documentsRoot() else { return nil }
        let fontsDir = docs.appendingPathComponent("Fonts", isDirectory: true)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
            let readmeURL = fontsDir.appendingPathComponent("README.txt", isDirectory: false)
            if !fm.fileExists(atPath: readmeURL.path) {
                let note = "将 .otf、.ttf、.ttc 或 .otc 字体文件放到此目录，然后在 Shiori 的「阅读设置 → 小说字体」中点击「从 Shiori/Fonts 文件夹导入」。\n"
                try? Data(note.utf8).write(to: readmeURL, options: .atomic)
            }
            return fontsDir
        } catch {
            return nil
        }
    }

    static var dropInSearchDirectories: [URL] {
        guard let docs = try? CommunityAppStorage.documentsRoot() else { return [] }
        let fontsDir = ensureDropInFontsDirectory() ?? docs.appendingPathComponent("Fonts", isDirectory: true)
        return [fontsDir, docs]
    }
#endif

    private func unregisterAndRemoveFiles(for record: CommunityNovelFontRecord) {
        let url = fontURL(for: record)
        Self.unregisterFontURL(url)
        registeredFileNames.remove(record.fileName)
        descriptorCache.removeValue(forKey: record.id)
        try? FileManager.default.removeItem(at: url)
    }

    private func ensureRegistered(_ record: CommunityNovelFontRecord) {
        guard !registeredFileNames.contains(record.fileName) else { return }
        let url = fontURL(for: record)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if (try? Self.registerFontURL(url)) == true {
            registeredFileNames.insert(record.fileName)
        }
    }

    private func fallbackFont(for record: CommunityNovelFontRecord, size: CGFloat) -> PlatformFont? {
        let descriptor: CTFontDescriptor?
        if let cached = descriptorCache[record.id] {
            descriptor = cached
        } else if let loaded = try? Self.loadPrimaryDescriptor(at: fontURL(for: record)) {
            descriptorCache[record.id] = loaded
            descriptor = loaded
        } else {
            descriptor = nil
        }
        guard let descriptor else { return nil }
        let ctFont = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        return ctFont as PlatformFont
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([CommunityNovelFontRecord].self, from: data) else {
            fonts = []
            return
        }
        let valid = decoded.filter { FileManager.default.fileExists(atPath: fontURL(for: $0).path) }
        fonts = valid
        if valid.count != decoded.count {
            try? saveManifest()
        }
    }

    private func saveManifest() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(fonts)
        try data.write(to: manifestURL, options: .atomic)
    }

    @concurrent
    private static func stageFontFile(from sourceURL: URL, in stagingDirectory: URL) async throws -> StagedFontFile {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var innerError: Error?
        var staged: StagedFontFile?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordinationError) { coordinatedURL in
            do {
                staged = try copyAndInspectFont(
                    from: coordinatedURL,
                    originalFileName: sourceURL.lastPathComponent,
                    stagingDirectory: stagingDirectory
                )
            } catch {
                innerError = error
            }
        }
        if let innerError { throw innerError }
        if let coordinationError { throw coordinationError }
        guard let staged else { throw Failure.unreadableFile }
        return staged
    }

    nonisolated private static func copyAndInspectFont(
        from sourceURL: URL,
        originalFileName: String,
        stagingDirectory: URL
    ) throws -> StagedFontFile {
        let ext = sourceURL.pathExtension.lowercased()
        let resolvedExt: String
        if ext.isEmpty {
            resolvedExt = "otf"
        } else if supportedExtensions.contains(ext) {
            resolvedExt = ext
        } else {
            throw Failure.unsupportedFormat(ext)
        }

        let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile != false else { throw Failure.unreadableFile }
        if let size = values.fileSize {
            guard size > 0 else { throw Failure.invalidFontFile }
            guard size <= maxFontFileBytes else { throw Failure.fileTooLarge }
        }

        let tempURL = stagingDirectory.appendingPathComponent(".import-\(UUID().uuidString).\(resolvedExt)", isDirectory: false)
        var keepTemp = false
        defer {
            if !keepTemp {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        let sha256 = try streamCopyAndHash(from: sourceURL, to: tempURL, maxBytes: maxFontFileBytes)
        let inspected = try inspectFontFile(at: tempURL)
        keepTemp = true

        let displayOriginalName = originalFileName.isEmpty ? sourceURL.lastPathComponent : originalFileName
        return StagedFontFile(
            tempURL: tempURL,
            fileExtension: resolvedExt,
            originalFileName: displayOriginalName,
            postScriptName: inspected.postScriptName,
            displayName: inspected.displayName,
            sha256: sha256
        )
    }

    nonisolated private static func streamCopyAndHash(from sourceURL: URL, to destinationURL: URL, maxBytes: Int) throws -> String {
        let reader = try FileHandle(forReadingFrom: sourceURL)
        defer { try? reader.close() }

        guard FileManager.default.createFile(atPath: destinationURL.path, contents: nil) else {
            throw Failure.unreadableFile
        }
        let writer = try FileHandle(forWritingTo: destinationURL)
        defer { try? writer.close() }

        var hasher = SHA256()
        var totalBytes = 0
        let chunkSize = 256 * 1024

        while true {
            guard let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }
            totalBytes += chunk.count
            if totalBytes > maxBytes {
                throw Failure.fileTooLarge
            }
            hasher.update(data: chunk)
            try writer.write(contentsOf: chunk)
        }
        guard totalBytes > 0 else { throw Failure.invalidFontFile }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func inspectFontFile(at url: URL) throws -> InspectedFont {
        let descriptor = try loadPrimaryDescriptor(at: url)
        guard let postScriptName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
              !postScriptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.invalidFontFile
        }
        let rawDisplay = (CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String)
            ?? (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String)
            ?? postScriptName
        let displayName = rawDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        // Verify CoreText can instantiate a CTFont from the file's descriptor.
        _ = CTFontCreateWithFontDescriptor(descriptor, 17, nil)
        return InspectedFont(
            postScriptName: postScriptName,
            displayName: displayName.isEmpty ? postScriptName : displayName
        )
    }

    nonisolated private static func loadPrimaryDescriptor(at url: URL) throws -> CTFontDescriptor {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              !descriptors.isEmpty else {
            throw Failure.invalidFontFile
        }
        if descriptors.count == 1 {
            return descriptors[0]
        }

        let regularNames: Set<String> = ["regular", "normal", "book", "standard", "roman", "plain"]
        if let regular = descriptors.first(where: { descriptor in
            let style = (CTFontDescriptorCopyAttribute(descriptor, kCTFontStyleNameAttribute) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            return isPlainFace(descriptor) && regularNames.contains(style)
        }) {
            return regular
        }
        if let plain = descriptors.first(where: isPlainFace) {
            return plain
        }
        return descriptors[0]
    }

    nonisolated private static func isPlainFace(_ descriptor: CTFontDescriptor) -> Bool {
        guard let traits = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute) as? [CFString: Any],
              let rawSymbolic = traits[kCTFontSymbolicTrait] as? UInt32 else {
            return true
        }
        let symbolic = CTFontSymbolicTraits(rawValue: rawSymbolic)
        return !symbolic.contains(.traitBold) && !symbolic.contains(.traitItalic)
    }

    nonisolated private static func registerFontURL(_ url: URL) throws -> Bool {
        var cfError: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &cfError) {
            return true
        }
        if let error = cfError?.takeRetainedValue() {
            let domain = CFErrorGetDomain(error) as String
            let code = CFErrorGetCode(error)
            if domain == (kCTFontManagerErrorDomain as String) {
                if code == CTFontManagerError.alreadyRegistered.rawValue {
                    return true
                }
                if code == CTFontManagerError.duplicatedName.rawValue {
                    return false
                }
            }
            throw Failure.registrationFailed((error as Error).localizedDescription)
        }
        throw Failure.registrationFailed("CoreText 注册失败")
    }

    nonisolated private static func unregisterFontURL(_ url: URL) {
        var cfError: Unmanaged<CFError>?
        _ = CTFontManagerUnregisterFontsForURL(url as CFURL, .process, &cfError)
        _ = cfError?.takeRetainedValue()
    }
}
