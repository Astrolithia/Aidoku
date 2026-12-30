import Foundation

nonisolated struct LocalComicExportTarget: Sendable, Equatable {
    let title: String
    let sourceURL: URL
    let managedExtension: String?
    let requiresSecurityScope: Bool
}

nonisolated struct LocalComicBatchExportFailure: Sendable, Equatable {
    let title: String
    let reason: String
}

nonisolated struct LocalComicBatchExportResult: Sendable, Equatable {
    let exportedURLs: [URL]
    let failures: [LocalComicBatchExportFailure]
}

/// Safe, non-destructive export utilities for local shelf volumes and multi-volume series.
/// Preserves human-readable book titles instead of internal UUID archive names.
nonisolated enum LocalComicExport {
    enum ExportError: LocalizedError, Equatable {
        case sourceMissing(String)
        case sameLocation
        case destinationExists(String)

        var errorDescription: String? {
            switch self {
            case .sourceMissing(let name):
                "找不到原文件「\(name)」，请确认文件位置或重新下载。"
            case .sameLocation:
                "导出目标与原文件相同，请选择其他位置。"
            case .destinationExists(let name):
                "目标目录已存在同名文件「\(name)」。"
            }
        }
    }

    static func sanitizedBasename(_ raw: String, fallback: String = "未命名漫画") -> String {
        let cleaned = sanitizeComponent(raw)
        if !cleaned.isEmpty { return cleaned }
        let fallbackCleaned = sanitizeComponent(fallback)
        return fallbackCleaned.isEmpty ? "未命名漫画" : fallbackCleaned
    }

    static func sanitizedFilename(
        title: String,
        sourceURL: URL,
        managedExtension: String? = nil,
        isDirectory: Bool = false
    ) -> String {
        let fallbackBase = isDirectory
            ? sourceURL.lastPathComponent
            : sourceURL.deletingPathExtension().lastPathComponent
        let base = sanitizedBasename(title, fallback: fallbackBase)
        if isDirectory { return base }

        let ext = resolvedExtension(sourceURL: sourceURL, managedExtension: managedExtension)
        if base.lowercased().hasSuffix(".\(ext.lowercased())") {
            return base
        }
        return "\(base).\(ext)"
    }

    static func resolvedExtension(sourceURL: URL, managedExtension: String? = nil) -> String {
        let candidates = [managedExtension, sourceURL.pathExtension]
        for raw in candidates {
            let trimmed = (raw ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !trimmed.isEmpty {
                return trimmed.lowercased()
            }
        }
        return "cbz"
    }

    /// Avoids double-nesting when the user already picked a folder matching the series title.
    static func resolvedBatchDirectory(baseDirectory: URL, groupTitle: String) -> URL {
        let folderName = sanitizedBasename(groupTitle, fallback: "Shiori 导出")
        if baseDirectory.lastPathComponent.compare(
            folderName,
            options: [.caseInsensitive, .diacriticInsensitive]
        ) == .orderedSame {
            return baseDirectory
        }
        return baseDirectory.appendingPathComponent(folderName, isDirectory: true)
    }

    static func uniqueDestinationURL(
        preferredFilename: String,
        in directory: URL,
        isDirectory: Bool = false,
        reservedNames: inout Set<String>,
        fileManager: FileManager = .default
    ) -> URL {
        let (stem, suffix): (String, String)
        if isDirectory {
            stem = preferredFilename
            suffix = ""
        } else {
            let ext = (preferredFilename as NSString).pathExtension
            if ext.isEmpty {
                stem = preferredFilename
                suffix = ""
            } else {
                stem = (preferredFilename as NSString).deletingPathExtension
                suffix = ".\(ext)"
            }
        }

        var attempt = 1
        while true {
            let candidate = attempt == 1 ? preferredFilename : "\(stem) (\(attempt))\(suffix)"
            let key = candidate.lowercased()
            let url = directory.appendingPathComponent(candidate, isDirectory: isDirectory)
            if !reservedNames.contains(key), !fileManager.fileExists(atPath: url.path) {
                reservedNames.insert(key)
                return url
            }
            attempt += 1
        }
    }

    @discardableResult
    static func exportItem(
        from sourceURL: URL,
        to destinationURL: URL,
        requiresSecurityScope: Bool,
        overwrite: Bool,
        fileManager: FileManager = .default
    ) throws -> URL {
        let accessed = requiresSecurityScope ? sourceURL.startAccessingSecurityScopedResource() : false
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw ExportError.sourceMissing(sourceURL.lastPathComponent)
        }

        let canonicalSource = sourceURL.standardizedFileURL.resolvingSymlinksInPath().path
        let canonicalDestination = destinationURL.standardizedFileURL.resolvingSymlinksInPath().path
        if canonicalSource == canonicalDestination {
            throw ExportError.sameLocation
        }

        let parent = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        let destinationExists = fileManager.fileExists(atPath: destinationURL.path)
        if destinationExists && !overwrite {
            throw ExportError.destinationExists(destinationURL.lastPathComponent)
        }

        // Stage inside the target directory so an interrupted copy never leaves a partial file.
        let staged = parent.appendingPathComponent(".shiori-export-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: staged) }

        try fileManager.copyItem(at: sourceURL, to: staged)
        if destinationExists {
            _ = try fileManager.replaceItemAt(
                destinationURL,
                withItemAt: staged,
                backupItemName: nil,
                options: .usingNewMetadataOnly
            )
        } else {
            try fileManager.moveItem(at: staged, to: destinationURL)
        }
        return destinationURL
    }

    static func batchExport(
        _ targets: [LocalComicExportTarget],
        into directory: URL,
        fileManager: FileManager = .default
    ) -> LocalComicBatchExportResult {
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return LocalComicBatchExportResult(
                exportedURLs: [],
                failures: targets.map {
                    LocalComicBatchExportFailure(title: $0.title, reason: error.localizedDescription)
                }
            )
        }

        var reservedNames: Set<String> = []
        var exportedURLs: [URL] = []
        var failures: [LocalComicBatchExportFailure] = []

        for target in targets {
            let isDir = isDirectoryItem(
                at: target.sourceURL,
                requiresSecurityScope: target.requiresSecurityScope
            )
            let preferred = sanitizedFilename(
                title: target.title,
                sourceURL: target.sourceURL,
                managedExtension: target.managedExtension,
                isDirectory: isDir
            )
            let destination = uniqueDestinationURL(
                preferredFilename: preferred,
                in: directory,
                isDirectory: isDir,
                reservedNames: &reservedNames,
                fileManager: fileManager
            )
            do {
                let saved = try exportItem(
                    from: target.sourceURL,
                    to: destination,
                    requiresSecurityScope: target.requiresSecurityScope,
                    overwrite: false,
                    fileManager: fileManager
                )
                exportedURLs.append(saved)
            } catch {
                failures.append(LocalComicBatchExportFailure(
                    title: target.title,
                    reason: error.localizedDescription
                ))
            }
        }

        return LocalComicBatchExportResult(exportedURLs: exportedURLs, failures: failures)
    }

    private static func isDirectoryItem(at url: URL, requiresSecurityScope: Bool) -> Bool {
        let accessed = requiresSecurityScope ? url.startAccessingSecurityScopedResource() : false
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func sanitizeComponent(_ raw: String) -> String {
        var scalars: [UnicodeScalar] = []
        var previousWasSpace = false
        for scalar in raw.unicodeScalars {
            let replaced: UnicodeScalar
            if scalar == "/" || scalar == "\\" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                replaced = " "
            } else {
                replaced = scalar
            }
            if replaced == " " {
                if !previousWasSpace {
                    scalars.append(" ")
                    previousWasSpace = true
                }
            } else {
                scalars.append(replaced)
                previousWasSpace = false
            }
            if scalars.count >= 180 { break }
        }
        return String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
