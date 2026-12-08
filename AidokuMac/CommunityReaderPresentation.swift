import SwiftUI

@MainActor
@Observable
final class CommunityReaderPresentationState {
    private var activeHosts: Set<UUID> = []

    var isReading: Bool { !activeHosts.isEmpty }

    func setPresented(_ host: UUID, _ presented: Bool) {
        if presented {
            activeHosts.insert(host)
        } else if activeHosts.contains(host) {
            activeHosts.remove(host)
        }
    }
}

/// Leave the entry list mounted so reopening it restores its scroll position.
struct CommunityReaderPresentation<Entry: View, Reader: View>: View {
    let isPresented: Bool
    @ViewBuilder let entry: () -> Entry
    @ViewBuilder let reader: () -> Reader

    @Environment(CommunityReaderPresentationState.self) private var presentation
    @State private var host = UUID()

    var body: some View {
        ZStack {
            entry()
                .opacity(isPresented ? 0 : 1)
                .disabled(isPresented)
                .allowsHitTesting(!isPresented)
                .accessibilityHidden(isPresented)

            if isPresented { reader() }
        }
        .onChange(of: isPresented, initial: true) { _, presented in
            presentation.setPresented(host, presented)
        }
        .onDisappear { presentation.setPresented(host, false) }
    }
}
