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

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
        }
    }
}
