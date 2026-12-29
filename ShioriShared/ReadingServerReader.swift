import SwiftUI

struct ReadingServerReader: View {
    let client: ReadingServerClient
    let series: ReadingServerClient.Series
    let book: ReadingServerClient.Book
    @Environment(\.dismiss) private var dismiss
    @StateObject private var writer = ReadingServerProgressWriter()
    @State private var policy = CommunityReadingPolicy()
    @State private var current: ReadingServerClient.Book?
    @State private var image: ReaderPlatformImage?
    @State private var page = 1
    @State private var displayedPage: Int?
    @State private var failure: String?
    @State private var revision = 0
    @State private var confirmExit = false
    @State private var rightToLeft = false
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    private var count: Int { max(1, current?.media.pagesCount ?? book.media.pagesCount) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("完成") {
                    if writer.failed { confirmExit = true } else { dismiss() }
                }
                .disabled(writer.syncing)
                Spacer()
                Text(book.title).font(.headline).lineLimit(1)
                Spacer()
                if policy.isPrivate { Image(systemName: "eye.slash").accessibilityLabel("无痕阅读") }
                Menu {
                    Toggle("从右向左翻页", isOn: $rightToLeft)
                    if let image, displayedPage == page {
                        CommunityPageOCRButton(image: image, pageNumber: page)
                        Button(zoom > 1 ? "适应窗口" : "放大") { toggleZoom() }
                    }
                } label: { Label("阅读选项", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                .fixedSize()
            }
            .padding()
            ZStack {
                Color.black
                if let failure {
                    VStack {
                        Text(failure).foregroundStyle(.white)
                        Button("重新加载") { revision += 1 }.buttonStyle(.borderedProminent)
                    }
                } else if let image, displayedPage == page {
                    Image(platformImage: image).resizable().scaledToFit()
                        .scaleEffect(max(1, min(5, zoom * magnification)))
                        .offset(x: offset.width + drag.width, y: offset.height + drag.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(turnOrPan)
                        .simultaneousGesture(pinch)
                        .onTapGesture(count: 2) { toggleZoom() }
                        .contextMenu { CommunityPageOCRButton(image: image, pageNumber: page) }
                } else { ProgressView().tint(.white) }
            }
            .clipped()
            .layoutPriority(-1)
            if writer.failed {
                HStack {
                    Text("进度未同步").foregroundStyle(.orange)
                    Button("重试") {
                        if let current, let displayedPage { writer.show(displayedPage, book: current, client: client, policy: policy) }
                    }
                }.padding(.top, 8)
            }
            HStack(spacing: 16) {
                arrow(left: true)
                if count > 1 {
                    Slider(value: Binding(get: { Double(page) }, set: { page = Int($0) }), in: 1...Double(count), step: 1)
                        .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
                        .accessibilityLabel("页码")
                }
                Text(current == nil && !book.readable ? "—" : "\(page) / \(count)").font(.callout.monospacedDigit()).fixedSize()
                if writer.syncing { ProgressView().controlSize(.small) }
                arrow(left: false)
            }
            .disabled(current == nil)
            .padding()
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 850, minHeight: 480, idealHeight: 820)
        #endif
        .interactiveDismissDisabled(writer.syncing || writer.failed)
        .confirmationDialog("进度尚未同步，仍要退出吗？", isPresented: $confirmExit, titleVisibility: .visible) {
            Button("退出", role: .destructive) { dismiss() }
        }
        .modifier(CommunityPageOCRPresenter(chapter: book.id, pageIndex: page, sourceContext: .init(
            sourceID: client.service.identifier + ":" + client.root.absoluteString, mangaKey: series.id, workTitle: series.title,
            chapterTitle: book.title, isPrivate: policy.isPrivate
        )))
        .task(id: "\(page):\(revision)") { await load() }
    }

    private func load() async {
        failure = nil
        image = nil
        zoom = 1
        offset = .zero
        do {
            if current == nil {
                let latest = try await client.refresh(book, policy: policy)
                try Task.checkCancellation()
                guard latest.readable else { throw ReadingServerClient.Failure.unavailable }
                current = latest
                rightToLeft = series.metadata.readingDirection == "RIGHT_TO_LEFT"
                if page != latest.startPage {
                    page = latest.startPage
                    return
                }
            }
            guard let current else { return }
            let requested = page
            let data = try await client.image(current, page: requested)
            try Task.checkCancellation()
            guard requested == page else { return }
            guard let decoded = ReaderPlatformImage(imageData: data) else { throw ReadingServerClient.Failure.invalid }
            let opening = displayedPage == nil
            image = decoded
            displayedPage = requested
            if !opening || requested != current.readProgress?.page || requested == count {
                writer.show(requested, book: current, client: client, policy: policy)
            }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }

    private func arrow(left: Bool) -> some View {
        let delta = left == rightToLeft ? 1 : -1
        return Button(delta < 0 ? "上一页" : "下一页", systemImage: left ? "chevron.left" : "chevron.right") {
            page += delta
        }
        .labelStyle(.iconOnly)
        .keyboardShortcut(left ? .leftArrow : .rightArrow, modifiers: [])
        .disabled(!(1...count).contains(page + delta))
    }

    private func toggleZoom() {
        zoom = zoom > 1 ? 1 : 2
        offset = .zero
    }

    private var pinch: some Gesture {
        MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
            .onEnded { value in
                zoom = max(1, min(5, zoom * value.magnification))
                if zoom == 1 { offset = .zero }
            }
    }

    private var turnOrPan: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($drag) { value, state, _ in if zoom > 1 { state = value.translation } }
            .onEnded { value in
                if zoom > 1 {
                    offset.width += value.translation.width
                    offset.height += value.translation.height
                } else if abs(value.translation.width) > max(35, abs(value.translation.height)) {
                    let delta = (value.translation.width > 0) == rightToLeft ? 1 : -1
                    page = min(count, max(1, page + delta))
                }
            }
    }
}
