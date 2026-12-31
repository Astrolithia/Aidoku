//
//  ShioriMacApp.swift
//  ShioriMac
//
//  Created by Shiro on 12/7/26.
//

import AppKit
import Combine
import SwiftUI

enum ShioriMacAppearance: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@main
struct ShioriMacApp: App {
    @AppStorage("appearance.mac.mode") private var appearance = ShioriMacAppearance.system
    @StateObject private var library: CommunityLibrary
    @StateObject private var history: CommunityReadingHistory
    @StateObject private var libraryUpdates: CommunityLibraryUpdates
    @StateObject private var downloads: CommunityDownloads
    @StateObject private var coverOverrides: CommunityCoverOverrides
    @StateObject private var localShelf: LocalComicShelf
    @StateObject private var opdsServers: OPDSServerStore
#if DEBUG
    private var acceptanceError: String?
#endif

    init() {
#if DEBUG
        if CommunityShelfFixture.isActive {
            do {
                try CommunityShelfAcceptance.seed()
            } catch {
                acceptanceError = "无法准备离线验收样例：\(error.localizedDescription)"
            }
        }
#endif
        _library = StateObject(wrappedValue: CommunityLibrary())
        _history = StateObject(wrappedValue: CommunityReadingHistory())
        _libraryUpdates = StateObject(wrappedValue: CommunityLibraryUpdates())
        _downloads = StateObject(wrappedValue: CommunityDownloads())
        _coverOverrides = StateObject(wrappedValue: CommunityCoverOverrides())
        _localShelf = StateObject(wrappedValue: LocalComicShelf())
        _opdsServers = StateObject(wrappedValue: OPDSServerStore())
    }

    var body: some Scene {
        WindowGroup {
            CommunityPrivacyGate { windowContent }
                .preferredColorScheme(appearance.colorScheme)
        }
            .windowToolbarStyle(UnifiedWindowToolbarStyle(showsTitle: true))
            .commands {
                ShioriMacMenuCommands(library: library, updates: libraryUpdates, downloads: downloads)
                CommunityReaderCommands()
#if DEBUG
                if CommunityShelfFixture.isActive { CommunityShelfAcceptanceCommands() }
#endif
            }

        Settings {
            CommunityReadingSettingsView {
                NotificationCenter.default.post(name: .shioriOpenDownloads, object: nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            .preferredColorScheme(appearance.colorScheme)
            .environmentObject(library)
            .environmentObject(history)
            .environmentObject(libraryUpdates)
            .environmentObject(downloads)
            .environmentObject(coverOverrides)
            .environmentObject(localShelf)
            .environmentObject(opdsServers)
        }
    }

    @ViewBuilder
    private var windowContent: some View {
#if DEBUG
        if let acceptanceError {
            ContentUnavailableView("验收版未就绪", systemImage: "exclamationmark.triangle", description: Text(acceptanceError))
        } else {
            mainContent
        }
#else
        mainContent
#endif
    }

    private var mainContent: some View {
        ContentView()
            .modifier(DAVTriggers())
            .environmentObject(library)
            .environmentObject(history)
            .environmentObject(libraryUpdates)
            .environmentObject(downloads)
            .environmentObject(coverOverrides)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                coverOverrides.reload()
                libraryUpdates.automation.activate(library: library, updates: libraryUpdates)
                libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                CommunityLocalBackups.shared.check(library: library, history: history, covers: coverOverrides)
            }
            .environmentObject(localShelf)
            .environmentObject(opdsServers)
            .task {
                await MihonSourceStore.bootstrapActiveOrigin()
            }
            .onAppear {
                libraryUpdates.scheduleStartupCheck(in: library)
                libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                libraryUpdates.automation.activate(library: library, updates: libraryUpdates)
                CommunityLocalBackups.shared.check(library: library, history: history, covers: coverOverrides)
            }
    }
}
