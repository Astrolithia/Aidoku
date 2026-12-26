import AppKit
import CoreText
import Foundation
import UniformTypeIdentifiers

@main
struct CommunityNovelFontStoreChecks {
    static func main() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("CommunityNovelFontStoreChecks-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        try expect(
            UTType.communityNovelFontTypes.contains(where: { $0.preferredFilenameExtension == "otf" }),
            "UTType list should explicitly allow .otf font files"
        )

        try expect(
            UTType.communityNovelFontTypes.contains(where: { $0.preferredFilenameExtension == "ttf" }),
            "UTType list should explicitly allow .ttf font files"
        )

        let sampleOTF = try locateSystemOTF()
        let storeDir = tempRoot.appendingPathComponent("Fonts", isDirectory: true)

        // 1. Import a real .otf file and verify inspection + registration + resolution.
        let store = CommunityNovelFontStore(directory: storeDir)
        let imported = try await store.importFont(from: sampleOTF)
        try expect(imported.fileName.hasSuffix(".otf"), "stored font preserves .otf extension")
        try expect(imported.originalFileName == sampleOTF.lastPathComponent, "preserves original filename")
        try expect(!imported.postScriptName.isEmpty, "extracts PostScript name from .otf")
        try expect(!imported.displayName.isEmpty, "extracts display name from .otf")
        try expect(fm.fileExists(atPath: store.fontURL(for: imported).path), "copies .otf file into managed Fonts directory")

        let resolved = store.resolveFont(customFontID: imported.id, fontName: imported.postScriptName, size: 21)
        try expect(resolved.fontName == imported.postScriptName, "resolved font uses the loaded .otf PostScript name")
        try expect(abs(resolved.pointSize - 21) < 0.01, "resolved font matches requested point size")
        try expect(
            store.displayName(customFontID: imported.id, fontName: imported.postScriptName) == imported.displayName,
            "displayName resolves to the imported font display name"
        )

        // 2. Re-importing the same .otf file deduplicates by SHA-256.
        let duplicate = try await store.importFont(from: sampleOTF)
        try expect(duplicate.id == imported.id && store.fonts.count == 1, "re-importing identical .otf deduplicates")

        // 3. Reloading store from disk keeps the font registered and resolvable across launches.
        let reloadedStore = CommunityNovelFontStore(directory: storeDir)
        try expect(reloadedStore.fonts.count == 1 && reloadedStore.fonts.first?.id == imported.id, "manifest persists across relaunches")
        let reloadedFont = reloadedStore.resolveFont(customFontID: imported.id, fontName: imported.postScriptName, size: 19)
        try expect(reloadedFont.fontName == imported.postScriptName, "reloaded store still resolves the .otf font")

        // A real TrueType file should coexist with the earlier OpenType import.
        let sampleTTF = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
        let ttf = try await reloadedStore.importFont(from: sampleTTF)
        try expect(ttf.fileName.hasSuffix(".ttf") && ttf.originalFileName == sampleTTF.lastPathComponent,
                   "retain TrueType file extension and name")
        let uppercase = tempRoot.appendingPathComponent("Copy.TTF")
        try fm.copyItem(at: sampleTTF, to: uppercase)
        let secondTTF = try await reloadedStore.importFont(from: uppercase)
        try expect(ttf.id == secondTTF.id && reloadedStore.fonts.count == 2, "deduplicate .ttf and .TTF")
        let reopened = CommunityNovelFontStore(directory: storeDir)
        try expect(reopened.fonts.contains(ttf) && reopened.fonts.contains(imported), "restore both font formats")
        let resolvedTTF = reopened.resolveFont(customFontID: ttf.id, fontName: "", size: 20)
        try expect(resolvedTTF.fontName == ttf.postScriptName, "restore TrueType font by ID")
        try reloadedStore.removeFont(id: ttf.id)
        try expect(reloadedStore.fonts == [imported], "removing TrueType keeps OpenType")

        // 4. Reject unsupported file extensions.
        let txtFile = tempRoot.appendingPathComponent("not-a-font.txt")
        try Data("hello".utf8).write(to: txtFile)
        do {
            _ = try await reloadedStore.importFont(from: txtFile)
            throw CheckFailure("expected unsupportedFormat for .txt file")
        } catch let error as CommunityNovelFontStore.Failure {
            try expect(error == .unsupportedFormat("txt"), "rejects .txt with unsupportedFormat")
        }

        // 5. A valid extension does not make corrupt data a font.
        for ext in ["otf", "ttf"] {
            let corrupt = tempRoot.appendingPathComponent("corrupt.\(ext)")
            try Data("not really font data".utf8).write(to: corrupt)
            do {
                _ = try await reloadedStore.importFont(from: corrupt)
                throw CheckFailure("expected invalidFontFile for corrupt .\(ext)")
            } catch let error as CommunityNovelFontStore.Failure {
                try expect(error == .invalidFontFile, "rejects corrupt .\(ext) with invalidFontFile")
            }
        }

        // 6. Reject empty .otf files.
        let emptyOTF = tempRoot.appendingPathComponent("empty.otf")
        try Data().write(to: emptyOTF)
        do {
            _ = try await reloadedStore.importFont(from: emptyOTF)
            throw CheckFailure("expected invalidFontFile for empty .otf")
        } catch let error as CommunityNovelFontStore.Failure {
            try expect(error == .invalidFontFile, "rejects empty .otf with invalidFontFile")
        }

        let dirItems = try fm.contentsOfDirectory(atPath: storeDir.path)
        try expect(
            !dirItems.contains(where: { $0.hasPrefix(".import-") }),
            "failed imports clean up temporary staging files"
        )

        // 6b. Drop-in folder discovery finds supported fonts, ignores non-font files and duplicates.
        let dropInDir = tempRoot.appendingPathComponent("DropInFonts", isDirectory: true)
        try fm.createDirectory(at: dropInDir, withIntermediateDirectories: true)
        try Data("readme".utf8).write(to: dropInDir.appendingPathComponent("README.txt"))
        try Data("woff".utf8).write(to: dropInDir.appendingPathComponent("ignored.woff"))
        let dropOTF = dropInDir.appendingPathComponent("b-sample.otf")
        let dropTTF = dropInDir.appendingPathComponent("a-sample.TTF")
        try fm.copyItem(at: sampleOTF, to: dropOTF)
        try fm.copyItem(at: sampleTTF, to: dropTTF)
        let discovered = CommunityNovelFontStore.discoverFontFiles(in: [dropInDir, dropInDir])
        try expect(
            discovered.map(\.lastPathComponent) == ["a-sample.TTF", "b-sample.otf"],
            "discoverFontFiles returns sorted unique font files and ignores README.txt / .woff"
        )

        // 7. Remove the imported font and verify fallback to system font.
        try reloadedStore.removeFont(id: imported.id)
        try expect(reloadedStore.fonts.isEmpty, "removeFont clears record")
        try expect(!fm.fileExists(atPath: reloadedStore.fontURL(for: imported).path), "removeFont deletes stored .otf file")
        try expect(reloadedStore.displayName(customFontID: "", fontName: "") == "系统默认", "empty preference reports system default")

        print("CommunityNovelFontStoreChecks passed (.ttf / .TTF -> \(ttf.postScriptName), \(imported.originalFileName) -> \(imported.postScriptName))")
    }

    private static func locateSystemOTF() throws -> URL {
        let candidates = [
            "/System/Library/Fonts/Supplemental/STIXGeneral.otf",
            "/System/Library/Fonts/Supplemental/NotoSansJavanese-Regular.otf",
            "/System/Library/Fonts/LastResort.otf"
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        throw CheckFailure("could not find a system .otf font for testing")
    }

    private struct CheckFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckFailure(message) }
    }
}
