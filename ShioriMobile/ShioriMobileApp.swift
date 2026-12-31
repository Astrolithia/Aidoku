import SwiftUI
import UIKit

@main
struct ShioriMobileApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var library: CommunityLibrary
    @StateObject private var history = CommunityReadingHistory()
    @StateObject private var libraryUpdates: CommunityLibraryUpdates
    @StateObject private var downloads = CommunityDownloads()
    @StateObject private var coverOverrides = CommunityCoverOverrides()
    @StateObject private var localShelf = LocalComicShelf()
    @StateObject private var opdsServers = OPDSServerStore()
    @State private var incomingFontAlertTitle = ""
    @State private var incomingFontAlertMessage: String?

    init() {
        // Register before launch completes, even for a cold start without a window.
        let library = CommunityLibrary()
        let updates = CommunityLibraryUpdates()
        _library = StateObject(wrappedValue: library)
        _libraryUpdates = StateObject(wrappedValue: updates)
        updates.automation.register(library: library, updates: updates)
        _ = MobilePrivacyShield.shared
    }

    var body: some Scene {
        WindowGroup {
            CommunityPrivacyGate { unlockedContent }
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { CommunityPrivacy.shared.lock() }
        }
    }

    private var unlockedContent: some View {
        MobileRootView()
            .modifier(DAVTriggers())
            .environmentObject(library)
            .environmentObject(history)
            .environmentObject(libraryUpdates)
            .environmentObject(downloads)
            .environmentObject(coverOverrides)
            .environmentObject(localShelf)
            .environmentObject(opdsServers)
            .task { await MihonSourceStore.bootstrapActiveOrigin() }
            .onAppear {
                CommunityNovelFontStore.ensureDropInFontsDirectory()
                if UIApplication.shared.applicationState != .background {
                    libraryUpdates.scheduleStartupCheck(in: library)
                    libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                    libraryUpdates.automation.activate(library: library, updates: libraryUpdates)
                }
                CommunityLocalBackups.shared.check(library: library, history: history, covers: coverOverrides)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                coverOverrides.reload()
                libraryUpdates.scheduleStartupCheck(in: library)
                libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                libraryUpdates.automation.activate(library: library, updates: libraryUpdates)
                CommunityLocalBackups.shared.check(library: library, history: history, covers: coverOverrides)
            }
            .onOpenURL { url in
                Task { await handleIncomingURL(url) }
            }
            .alert(incomingFontAlertTitle, isPresented: Binding(
                get: { incomingFontAlertMessage != nil },
                set: { if !$0 { incomingFontAlertMessage = nil } }
            )) {
                Button("好", role: .cancel) { incomingFontAlertMessage = nil }
            } message: {
                Text(incomingFontAlertMessage ?? "")
            }
    }

    private func handleIncomingURL(_ url: URL) async {
        guard url.isFileURL else { return }
        let ext = url.pathExtension.lowercased()
        guard CommunityNovelFontStore.supportedExtensions.contains(ext) else { return }
        defer { cleanupInboxCopyIfNeeded(url) }
        do {
            let record = try await CommunityNovelFontStore.shared.importFont(from: url)
            UserDefaults.standard.set(record.id, forKey: "reader.mobile.novelCustomFontID")
            UserDefaults.standard.set(record.postScriptName, forKey: "reader.community.novelFontName")
            incomingFontAlertTitle = "小说字体已导入"
            incomingFontAlertMessage = "已载入并启用「\(record.displayName)」（\(record.originalFileName)）。"
        } catch {
            incomingFontAlertTitle = "字体载入失败"
            incomingFontAlertMessage = error.localizedDescription
        }
    }

    private func cleanupInboxCopyIfNeeded(_ url: URL) {
        guard let docs = try? CommunityAppStorage.documentsRoot() else { return }
        let inboxPath = docs.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path + "/"
        if url.standardizedFileURL.path.hasPrefix(inboxPath) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
