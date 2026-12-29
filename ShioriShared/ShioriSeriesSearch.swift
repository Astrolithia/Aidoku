import SwiftUI

/// Only submitting this field sends text to the server. The ordinary OPDS search stays on device.
struct ShioriSeriesSearch: View {
    let session: OPDSWindowSession
    @State private var query = ""
    @State private var showsUpdates = false
    @FocusState private var focused: Bool

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 10) {
                TextField("全库搜索系列", text: $query)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassEffect(.regular, in: Capsule())
                    .focused($focused)
                    .onSubmit(submit)
#if os(iOS)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
#endif
                Button("搜索", action: submit)
                    .buttonStyle(.glassProminent)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("书库更新", systemImage: "clock.arrow.circlepath") { showsUpdates = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .help("查看书库更新")
                if session.route.last?.url.query != nil {
                    Button("全部系列") {
                        focused = false
                        session.searchLibrary("")
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .disabled(session.isWorking)
        .sheet(isPresented: $showsUpdates) {
            if let client = session.client, let library = client.library, let bookmark = ShioriUpdateBookmark(library: library) {
                ShioriUpdatesView(session: session, client: client, bookmark: bookmark)
            }
        }
        .onChange(of: session.route.last?.id, initial: true) { _, _ in
            guard let url = session.route.last?.url else { return }
            query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
        }
    }

    private func submit() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        focused = false
        session.searchLibrary(query)
    }
}

extension View {
    @ViewBuilder
    func opdsPageSearch(_ session: OPDSWindowSession) -> some View {
        @Bindable var session = session
        if session.canSearchLibrary {
            self
        } else {
#if os(macOS)
            searchable(text: $session.searchText, placement: .toolbar, prompt: "搜索本页书目")
#else
            searchable(text: $session.searchText, prompt: "搜索本页书目")
#endif
        }
    }
}
