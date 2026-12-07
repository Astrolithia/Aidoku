import AppKit
import SwiftUI

struct CommunityNovelReaderView: View {
    private enum Mode: String {
        case paged
        case scroll
    }

    let text: NSAttributedString
    let onRead: (Int, Bool) -> Void

    @AppStorage("reader.community.novelLayout") private var mode = Mode.scroll
    @State private var offset: Int

    init(text: NSAttributedString, startingOffset: Int, onRead: @escaping (Int, Bool) -> Void) {
        self.text = text
        self.onRead = onRead
        _offset = State(initialValue: min(max(0, startingOffset), max(0, text.length - 1)))
    }

    var body: some View {
        VStack(spacing: 8) {
            Picker("小说阅读方式", selection: $mode) {
                Text("分页").tag(Mode.paged)
                Text("滚动").tag(Mode.scroll)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)

            if mode == .paged {
                CommunityNovelPagedView(text: text, offset: $offset, onRead: onRead)
            } else {
                GeometryReader { geometry in
                    CommunityNovelScrollView(text: text, startingOffset: offset, onRead: reportScroll)
                        .frame(width: min(geometry.size.width, 752))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reportScroll(_ location: Int, _ reachedEnd: Bool) {
        guard mode == .scroll else { return }
        offset = location
        onRead(location, reachedEnd)
    }
}

private struct CommunityNovelPagedView: View {
    let text: NSAttributedString
    @Binding var offset: Int
    let onRead: (Int, Bool) -> Void

    @State private var ranges: [NSRange] = []
    @State private var focusRequest = 0

    var body: some View {
        GeometryReader { geometry in
            let size = CGSize(
                width: max(1, min(720, floor(geometry.size.width - 32))),
                height: max(1, floor(geometry.size.height - 48))
            )
            paginatedBody(size: size)
                .onChange(of: size, initial: true) { _, newSize in
                    ranges = CommunityNovelTextLayout.pageRanges(in: text, size: newSize)
                    reportPage()
                }
        }
    }

    private var pageIndex: Int? {
        ranges.lastIndex { $0.location <= offset }
    }

    @ViewBuilder
    private func paginatedBody(size: CGSize) -> some View {
        if let index = pageIndex {
            VStack(spacing: 8) {
                pageControls(index)
                    .frame(height: 28)
                CommunityNovelPageSurface(text: text, range: ranges[index])
                    .frame(width: size.width, height: size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .contentShape(Rectangle())
            .background(alignment: .topLeading) {
                CommunityReaderKeyInput(focusRequest: focusRequest, onKeyDown: handleKey)
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
            .simultaneousGesture(TapGesture().onEnded { focusRequest &+= 1 })
        } else {
            ProgressView("正在分页…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pageControls(_ index: Int) -> some View {
        HStack(spacing: 12) {
            Button("上一页", systemImage: "chevron.left") { turn(by: -1) }
                .disabled(index == 0)
            Text("\(index + 1) / \(ranges.count)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("下一页", systemImage: "chevron.right") { turn(by: 1) }
                .disabled(index == ranges.count - 1)
        }
        .buttonStyle(.bordered)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let motion = CommunityReaderKeyboard.motion(for: event) else { return false }
        if event.isARepeat { return true }
        switch motion {
        case .left, .up, .screenUp: turn(by: -1)
        case .right, .down, .screenDown: turn(by: 1)
        }
        return true
    }

    private func turn(by delta: Int) {
        guard let pageIndex, ranges.indices.contains(pageIndex + delta) else { return }
        offset = ranges[pageIndex + delta].location
        focusRequest &+= 1
        reportPage()
    }

    private func reportPage() {
        guard let pageIndex else { return }
        onRead(offset, pageIndex == ranges.count - 1)
    }
}

@MainActor
enum CommunityNovelTextLayout {
    static func styledText(_ string: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 5
        return NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: 17),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ])
    }

    static func pageRanges(in text: NSAttributedString, size: CGSize) -> [NSRange] {
        guard text.length > 0 else { return [] }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: size.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        let glyphs = manager.glyphRange(for: container)
        var ranges: [NSRange] = []
        var start = 0
        var top: CGFloat = 0

        manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, glyphRange, _ in
            guard glyphRange.length > 0 else { return }
            let location = manager.characterIndexForGlyph(at: glyphRange.location)
            if rect.maxY - top > size.height, location > start {
                ranges.append(NSRange(location: start, length: location - start))
                start = location
                top = rect.minY
            }
        }
        ranges.append(NSRange(location: start, length: text.length - start))
        return ranges
    }

    static func makeTextView(inset: NSSize) -> NSTextView {
        // TextKit 1 also calculates the page ranges, so wrapping matches the renderer.
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = inset
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        return view
    }
}

private struct CommunityNovelPageSurface: NSViewRepresentable {
    let text: NSAttributedString
    let range: NSRange

    final class Coordinator {
        var displayedRange: NSRange?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        CommunityNovelTextLayout.makeTextView(inset: .zero)
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        guard context.coordinator.displayedRange != range else { return }
        context.coordinator.displayedRange = range
        view.textStorage?.setAttributedString(text.attributedSubstring(from: range))
    }
}

private struct CommunityNovelScrollView: NSViewRepresentable {
    let text: NSAttributedString
    let startingOffset: Int
    let onRead: (Int, Bool) -> Void

    func makeNSView(context: Context) -> ScrollSurface {
        let view = ScrollSurface(frame: .zero)
        view.initialOffset = startingOffset
        view.reader.textStorage?.setAttributedString(text)
        view.onRead = onRead
        return view
    }

    func updateNSView(_ view: ScrollSurface, context: Context) {
        view.onRead = onRead
    }

    final class ScrollSurface: NSScrollView {
        let reader = CommunityNovelTextLayout.makeTextView(inset: NSSize(width: 16, height: 12))
        var initialOffset: Int?
        var onRead: ((Int, Bool) -> Void)?
        private var laidOutSize = CGSize.zero
        private var reportedOffset: Int?
        private var reportedEnd = false
        private var reportPending = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            drawsBackground = false
            hasVerticalScroller = true
            documentView = reader
            contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(boundsChanged),
                name: NSView.boundsDidChangeNotification,
                object: contentView
            )
        }

        required init?(coder: NSCoder) { return nil }

        override func layout() {
            super.layout()
            let size = contentView.bounds.size
            guard size.width > 32, size.height > 0, size != laidOutSize || initialOffset != nil,
                  let manager = reader.layoutManager, let container = reader.textContainer else { return }

            let restoreOffset = initialOffset ?? (laidOutSize.width == size.width ? nil : reportedOffset)
            laidOutSize = size
            reader.setFrameSize(NSSize(width: size.width, height: max(size.height, reader.frame.height)))
            manager.ensureLayout(for: container)
            let inset = reader.textContainerOrigin.y
            let height = max(size.height, ceil(manager.usedRect(for: container).maxY + inset + reader.textContainerInset.height))
            reader.setFrameSize(NSSize(width: size.width, height: height))

            if let restoreOffset, manager.numberOfGlyphs > 0, let length = reader.textStorage?.length, length > 0 {
                let glyph = manager.glyphIndexForCharacter(at: min(max(0, restoreOffset), length - 1))
                if glyph < manager.numberOfGlyphs {
                    let y = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + inset
                    contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y - inset), height - size.height)))
                    reflectScrolledClipView(contentView)
                }
            }
            initialOffset = nil
            scheduleReport()
        }

        @objc private func boundsChanged() { scheduleReport() }

        private func scheduleReport() {
            guard !reportPending else { return }
            reportPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reportPending = false
                self.reportPosition()
            }
        }

        private func reportPosition() {
            guard window != nil, initialOffset == nil, laidOutSize.width > 0,
                  let manager = reader.layoutManager, let container = reader.textContainer,
                  manager.numberOfGlyphs > 0 else { return }
            let origin = reader.textContainerOrigin
            let y = max(0, contentView.bounds.minY - origin.y)
            let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
            guard glyph < manager.numberOfGlyphs else { return }
            let offset = manager.characterIndexForGlyph(at: glyph)
            let end = contentView.bounds.maxY >= origin.y + manager.usedRect(for: container).maxY - 2
            guard offset != reportedOffset || end != reportedEnd else { return }
            reportedOffset = offset
            reportedEnd = end
            onRead?(offset, end)
        }
    }
}
