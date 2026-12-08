import SwiftUI

/// For inline action menus. Window-toolbar menus keep their system glass background.
struct CommunityGlassMenuStyle: MenuStyle {
    func makeBody(configuration: Configuration) -> some View {
        Menu(configuration)
            .menuStyle(.borderlessButton)
            .buttonStyle(.borderless)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

extension MenuStyle where Self == CommunityGlassMenuStyle {
    static var communityGlass: Self { .init() }
}
