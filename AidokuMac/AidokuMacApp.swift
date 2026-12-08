//
//  AidokuMacApp.swift
//  AidokuMac
//
//  Created by Shiro on 12/7/26.
//

import SwiftUI

@main
struct AidokuMacApp: App {
    @StateObject private var library = CommunityLibrary()
    @StateObject private var history = CommunityReadingHistory()
    @StateObject private var libraryUpdates = CommunityLibraryUpdates()
    @StateObject private var downloads = CommunityDownloads()
    @State private var readerSessions = CommunityReaderSessions()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .environmentObject(history)
                .environmentObject(libraryUpdates)
                .environmentObject(downloads)
                .environment(readerSessions)
        }
        .windowToolbarStyle(UnifiedWindowToolbarStyle(showsTitle: true))

        WindowGroup("阅读", id: CommunityReaderWindow.sceneID, for: UUID.self) { $id in
            if let id, let session = readerSessions.sessions[id] {
                CommunityReaderWindow(id: id, session: session)
                    .environmentObject(history)
                    .onDisappear { readerSessions.close(id) }
            } else {
                ContentUnavailableView("阅读会话已结束", systemImage: "book")
            }
        }
        .defaultSize(width: 960, height: 720)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands { CommunityReaderCommands() }
    }
}
