import SwiftUI
import UIKit

@main
struct AidokuMobileApp: App {
    @StateObject private var library = CommunityLibrary()
    @StateObject private var history = CommunityReadingHistory()
    @StateObject private var libraryUpdates = CommunityLibraryUpdates()
    @StateObject private var downloads = CommunityDownloads()
    @StateObject private var coverOverrides = CommunityCoverOverrides()
    @StateObject private var localShelf = LocalComicShelf()
    @StateObject private var opdsServers = OPDSServerStore()

    var body: some Scene {
        WindowGroup {
            MobileRootView()
                .modifier(DAVTriggers())
                .environmentObject(library)
                .environmentObject(history)
                .environmentObject(libraryUpdates)
                .environmentObject(downloads)
                .environmentObject(coverOverrides)
                .environmentObject(localShelf)
                .environmentObject(opdsServers)
                .onAppear {
                    libraryUpdates.scheduleStartupCheck(in: library)
                    CommunityLocalBackups.shared.check(library: library, history: history, covers: coverOverrides)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    coverOverrides.reload()
                    CommunityLocalBackups.shared.check(library: library, history: history, covers: coverOverrides)
                }
        }
    }
}
