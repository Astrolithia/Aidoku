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

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .environmentObject(history)
        }
    }
}
