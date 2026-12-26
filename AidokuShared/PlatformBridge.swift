import CoreGraphics
import Foundation
import SwiftUI

#if os(macOS)
import AppKit
typealias ReaderPlatformImage = NSImage
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
#elseif os(iOS)
import UIKit
typealias ReaderPlatformImage = UIImage
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
#endif

nonisolated enum CommunityAppIdentity {
    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Shiori"
    }

    static var version: String {
        guard let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return "—" }
        return "\(short) (\(build))"
    }

    // Keep the installed app's data and Keychain namespaces independent of its display name.
#if os(macOS)
    static let defaultBundleIdentifier = "com.astrolithia.AidokuMac"
    static let storageFolderName = "AidokuMac"
#else
    static let defaultBundleIdentifier = "com.astrolithia.AidokuMobile"
    static let storageFolderName = "AidokuMobile"
#endif

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? defaultBundleIdentifier
    }
}

nonisolated enum CommunityAppStorage {
    static func root() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent(CommunityAppIdentity.storageFolderName, isDirectory: true)
    }

    static var coverCacheDirectory: URL {
        URL.cachesDirectory.appending(
            path: "\(CommunityAppIdentity.storageFolderName)/CommunityCovers",
            directoryHint: .isDirectory
        )
    }

#if os(iOS)
    static func documentsRoot() throws -> URL {
        try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
    }
#endif
}

#if os(macOS)
extension NSImage {
    nonisolated convenience init?(imageData: Data) {
        self.init(data: imageData)
    }

    nonisolated var cgImageRepresentation: CGImage? {
        cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    nonisolated var pixelSize: CGSize {
        if let cg = cgImageRepresentation {
            return CGSize(width: cg.width, height: cg.height)
        }
        return size
    }

    nonisolated func pngEncodedData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

extension Image {
    init(platformImage: NSImage) {
        self.init(nsImage: platformImage)
    }
}
#elseif os(iOS)
extension UIImage {
    nonisolated convenience init?(imageData: Data) {
        self.init(data: imageData)
    }

    nonisolated var cgImageRepresentation: CGImage? {
        cgImage
    }

    nonisolated var pixelSize: CGSize {
        if let cg = cgImage {
            return CGSize(width: cg.width, height: cg.height)
        }
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    nonisolated func pngEncodedData() -> Data? {
        pngData()
    }
}

extension Image {
    init(platformImage: UIImage) {
        self.init(uiImage: platformImage)
    }
}
#endif
