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

    var body: some Scene {
        WindowGroup {
            ContentView()
                // Content rows opt out with .plain; native toolbars use their own backgrounds.
                .buttonStyle(.glass)
                .environmentObject(library)
                .environmentObject(history)
                .environmentObject(libraryUpdates)
                .environmentObject(downloads)
        }
        .windowToolbarStyle(UnifiedWindowToolbarStyle(showsTitle: true))
    }
}
