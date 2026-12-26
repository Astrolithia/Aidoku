import SwiftUI
import UIKit

// MARK: - Keyboard Helper

enum MobileKeyboard {
    static func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

// MARK: - Concept C Theme & Pastel Palette

enum ShioriTheme {
    static let padBookColumns = [GridItem(.adaptive(minimum: 145), spacing: 22, alignment: .top)]
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    static var canvas: Color {
        Color(uiColor: .systemGroupedBackground)
    }

    static var card: Color {
        Color(uiColor: .secondarySystemGroupedBackground)
    }

    static var elevatedPill: Color {
        Color(uiColor: .secondarySystemGroupedBackground)
    }

    static func cardBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.045)
    }

    static func cardShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.045)
    }

    static func softCrimsonFill(for scheme: ColorScheme) -> Color {
        Color.accentColor.opacity(scheme == .dark ? 0.22 : 0.11)
    }

    static func activePillFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.11, blue: 0.125)
    }

    static func activePillForeground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.10, green: 0.10, blue: 0.12) : .white
    }
}

struct ShioriPastelTone: Equatable {
    let lightFill: Color
    let lightText: Color
    let darkFill: Color
    let darkText: Color

    func fill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? darkFill : lightFill
    }

    func foreground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? darkText : lightText
    }

    static let amber = ShioriPastelTone(
        lightFill: Color(red: 1.00, green: 0.945, blue: 0.855),
        lightText: Color(red: 0.68, green: 0.40, blue: 0.02),
        darkFill: Color(red: 0.85, green: 0.54, blue: 0.10).opacity(0.24),
        darkText: Color(red: 1.00, green: 0.76, blue: 0.36)
    )

    static let teal = ShioriPastelTone(
        lightFill: Color(red: 0.875, green: 0.965, blue: 0.95),
        lightText: Color(red: 0.06, green: 0.48, blue: 0.42),
        darkFill: Color(red: 0.10, green: 0.68, blue: 0.58).opacity(0.24),
        darkText: Color(red: 0.38, green: 0.88, blue: 0.78)
    )

    static let indigo = ShioriPastelTone(
        lightFill: Color(red: 0.92, green: 0.915, blue: 1.00),
        lightText: Color(red: 0.31, green: 0.27, blue: 0.72),
        darkFill: Color(red: 0.42, green: 0.38, blue: 0.92).opacity(0.26),
        darkText: Color(red: 0.68, green: 0.66, blue: 1.00)
    )

    static let violet = ShioriPastelTone(
        lightFill: Color(red: 0.955, green: 0.91, blue: 1.00),
        lightText: Color(red: 0.49, green: 0.22, blue: 0.88),
        darkFill: Color(red: 0.62, green: 0.32, blue: 0.95).opacity(0.25),
        darkText: Color(red: 0.82, green: 0.64, blue: 1.00)
    )

    static let green = ShioriPastelTone(
        lightFill: Color(red: 0.885, green: 0.97, blue: 0.905),
        lightText: Color(red: 0.10, green: 0.50, blue: 0.24),
        darkFill: Color(red: 0.18, green: 0.72, blue: 0.36).opacity(0.24),
        darkText: Color(red: 0.42, green: 0.90, blue: 0.56)
    )

    static let sky = ShioriPastelTone(
        lightFill: Color(red: 0.895, green: 0.945, blue: 1.00),
        lightText: Color(red: 0.10, green: 0.39, blue: 0.75),
        darkFill: Color(red: 0.20, green: 0.55, blue: 0.95).opacity(0.24),
        darkText: Color(red: 0.52, green: 0.76, blue: 1.00)
    )

    static let slate = ShioriPastelTone(
        lightFill: Color(red: 0.92, green: 0.93, blue: 0.95),
        lightText: Color(red: 0.30, green: 0.34, blue: 0.40),
        darkFill: Color(red: 0.55, green: 0.60, blue: 0.68).opacity(0.22),
        darkText: Color(red: 0.78, green: 0.82, blue: 0.88)
    )

    static let crimson = ShioriPastelTone(
        lightFill: Color(red: 0.99, green: 0.905, blue: 0.92),
        lightText: Color(red: 0.80, green: 0.11, blue: 0.22),
        darkFill: Color(red: 0.90, green: 0.20, blue: 0.31).opacity(0.24),
        darkText: Color(red: 1.00, green: 0.52, blue: 0.60)
    )

    static let sourcePalette: [ShioriPastelTone] = [
        .amber, .teal, .indigo, .violet, .green, .sky
    ]

    static func forSource(id: String, name: String = "") -> ShioriPastelTone {
        let token = (id + " " + name).lowercased()
        if token.contains("copy") || token.contains("拷贝") || token.contains("拷貝") { return .amber }
        if token.contains("wenku") || token.contains("文库") || token.contains("novel") || token.contains("轻小说") {
            if token.contains("bili") || token.contains("哔哩") { return .green }
            return .indigo
        }
        if token.contains("dmzj") || token.contains("zaimanhua") || token.contains("动漫之家") || token.contains("再漫画") {
            return .teal
        }
        if token.contains("manwa") || token.contains("漫蛙") || token.contains("webtoon") { return .violet }
        if token.contains("bili") || token.contains("哔哩") { return .green }
        if token.contains("zero") || token.contains("local") || token.contains("本地") || token.contains("opds") {
            return .sky
        }
        var hash: UInt64 = 5381
        for byte in id.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return sourcePalette[Int(hash % UInt64(sourcePalette.count))]
    }
}

// MARK: - Concept C Header & Action Controls

struct ShioriPageHeader<Trailing: View>: View {
    let title: String
    var eyebrow: String = "SHIORI · 栞"
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(eyebrow)
                    .font(.caption2.weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 32, weight: .bold, design: .default))
                    .foregroundStyle(.primary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                trailing()
            }
            .padding(.bottom, 2)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

extension ShioriPageHeader where Trailing == EmptyView {
    init(title: String, eyebrow: String = "SHIORI · 栞") {
        self.title = title
        self.eyebrow = eyebrow
        self.trailing = { EmptyView() }
    }
}

struct ShioriCircleIconButton: View {
    let systemImage: String
    var isActive: Bool = false
    var isLoading: Bool = false
    var accessibilityLabel: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            ZStack {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isActive ? Color.white : Color.primary)
                }
            }
            .frame(width: 38, height: 38)
            .background(
                Circle()
                    .fill(isActive ? Color.accentColor : ShioriTheme.card)
            )
            .overlay(
                Circle()
                    .strokeBorder(ShioriTheme.cardBorder(for: colorScheme), lineWidth: 0.5)
            )
            .shadow(color: ShioriTheme.cardShadow(for: colorScheme), radius: 6, x: 0, y: 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct ShioriCircleMenuLabel: View {
    let systemImage: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
            .frame(width: 38, height: 38)
            .background(Circle().fill(ShioriTheme.card))
            .overlay(
                Circle()
                    .strokeBorder(ShioriTheme.cardBorder(for: colorScheme), lineWidth: 0.5)
            )
            .shadow(color: ShioriTheme.cardShadow(for: colorScheme), radius: 6, x: 0, y: 2)
            .contentShape(Circle())
    }
}

// MARK: - Smart Filter Pills & Pastel Tags

struct ShioriSmartPill: View {
    enum Style: Equatable {
        case neutral
        case alertDot
        case pastel(ShioriPastelTone)
    }

    let title: String
    var isSelected: Bool
    var style: Style = .neutral
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if style == .alertDot {
                    Circle()
                        .fill(isSelected ? Color.white : Color.accentColor)
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 13)
            .frame(height: 32)
            .foregroundStyle(foregroundColor)
            .background(Capsule().fill(backgroundColor))
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? Color.clear : ShioriTheme.cardBorder(for: colorScheme),
                        lineWidth: 0.5
                    )
            )
            .shadow(
                color: isSelected ? Color.clear : ShioriTheme.cardShadow(for: colorScheme).opacity(0.6),
                radius: 4,
                x: 0,
                y: 1
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var backgroundColor: Color {
        if isSelected {
            switch style {
            case .alertDot:
                return Color.accentColor
            case .neutral, .pastel:
                return ShioriTheme.activePillFill(for: colorScheme)
            }
        }
        switch style {
        case .neutral:
            return ShioriTheme.elevatedPill
        case .alertDot:
            return ShioriPastelTone.crimson.fill(for: colorScheme)
        case .pastel(let tone):
            return tone.fill(for: colorScheme)
        }
    }

    private var foregroundColor: Color {
        if isSelected {
            switch style {
            case .alertDot:
                return .white
            case .neutral, .pastel:
                return ShioriTheme.activePillForeground(for: colorScheme)
            }
        }
        switch style {
        case .neutral:
            return .primary
        case .alertDot:
            return ShioriPastelTone.crimson.foreground(for: colorScheme)
        case .pastel(let tone):
            return tone.foreground(for: colorScheme)
        }
    }
}

struct ShioriTagPill: View {
    let text: String
    var tone: ShioriPastelTone
    var showDot: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 4) {
            if showDot {
                Circle()
                    .fill(tone.foreground(for: colorScheme))
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground(for: colorScheme))
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(tone.fill(for: colorScheme))
        )
    }
}

// MARK: - Concept C White Card Trays

struct ShioriCardSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(ShioriTheme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(ShioriTheme.cardBorder(for: colorScheme), lineWidth: 0.5)
            )
            .shadow(color: ShioriTheme.cardShadow(for: colorScheme), radius: 10, x: 0, y: 4)
    }
}

extension View {
    func shioriCardTray(cornerRadius: CGFloat = 18) -> some View {
        modifier(ShioriCardSurfaceModifier(cornerRadius: cornerRadius))
    }
}

struct ShioriQuickPlayButton: View {
    var size: CGFloat = 28
    var isLoading: Bool = false
    var accessibilityLabel: String = "继续阅读"
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(ShioriTheme.softCrimsonFill(for: colorScheme))
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.accentColor)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: size * 0.38, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .offset(x: 0.8)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct ShioriCornerBadge: View {
    enum Style {
        case crimson
        case warning
        case darkGlass
    }

    let text: String
    var style: Style = .crimson

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(fillColor)
            )
            .shadow(color: .black.opacity(0.18), radius: 3, x: 0, y: 1)
    }

    private var fillColor: Color {
        switch style {
        case .crimson: Color.accentColor
        case .warning: Color.orange
        case .darkGlass: Color.black.opacity(0.72)
        }
    }
}

// MARK: - Inline & Floating Search Bars with Keyboard Dismiss Support

struct ShioriInlineSearchField: View {
    @Binding var text: String
    let placeholder: String
    var isFocused: FocusState<Bool>.Binding
    var onSubmit: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)

            TextField(placeholder, text: $text)
                .focused(isFocused)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    isFocused.wrappedValue = false
                    MobileKeyboard.dismiss()
                    onSubmit?()
                }

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空输入")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .shioriCardTray(cornerRadius: 20)
    }
}

struct ShioriFloatingSearchCapsule: View {
    @Binding var text: String
    let placeholder: String
    var isFocused: FocusState<Bool>.Binding
    let onDoubleTap: () -> Void
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            TextField(placeholder, text: $text)
                .focused(isFocused)
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    isFocused.wrappedValue = false
                    MobileKeyboard.dismiss()
                    onSubmit()
                }

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索词")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .contentShape(Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onDoubleTap()
            }
        )
    }
}

// MARK: - UIKit Tab Bar Search Double-Tap Observer

struct ShioriSearchTabDoubleTapObserver: UIViewControllerRepresentable {
    let searchTabIndex: Int
    let onSearchTabDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(searchTabIndex: searchTabIndex, onSearchTabDoubleTap: onSearchTabDoubleTap)
    }

    func makeUIViewController(context: Context) -> ObserverViewController {
        let controller = ObserverViewController()
        controller.coordinator = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: ObserverViewController, context: Context) {
        context.coordinator.searchTabIndex = searchTabIndex
        context.coordinator.onSearchTabDoubleTap = onSearchTabDoubleTap
        uiViewController.attachIfNeeded()
    }

    final class ObserverViewController: UIViewController {
        weak var coordinator: Coordinator?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attachIfNeeded()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachIfNeeded()
        }

        func attachIfNeeded() {
            var cursor: UIViewController? = self
            while let current = cursor {
                if let tabBarController = current as? UITabBarController {
                    coordinator?.attach(to: tabBarController)
                    return
                }
                cursor = current.parent
            }
            if let rootTab = view.window?.rootViewController as? UITabBarController {
                coordinator?.attach(to: rootTab)
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private static let recognizerName = "com.astrolithia.Shiori.searchTabDoubleTap"
        var searchTabIndex: Int
        var onSearchTabDoubleTap: () -> Void
        private weak var attachedTabBar: UITabBar?
        private var lastSearchTapTime: TimeInterval = 0

        init(searchTabIndex: Int, onSearchTabDoubleTap: @escaping () -> Void) {
            self.searchTabIndex = searchTabIndex
            self.onSearchTabDoubleTap = onSearchTabDoubleTap
        }

        func attach(to tabBarController: UITabBarController) {
            let tabBar = tabBarController.tabBar
            guard attachedTabBar !== tabBar else { return }
            if let existing = tabBar.gestureRecognizers?.filter({ $0.name == Self.recognizerName }) {
                for gesture in existing {
                    tabBar.removeGestureRecognizer(gesture)
                }
            }
            attachedTabBar = tabBar

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTabBarTap(_:)))
            tap.name = Self.recognizerName
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            tabBar.addGestureRecognizer(tap)
        }

        @objc private func handleTabBarTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tabBar = attachedTabBar else { return }
            let location = recognizer.location(in: tabBar)
            let width = tabBar.bounds.width
            guard width > 0 else { return }

            // On iOS 26 compact TabView, the detached `role: .search` button sits on the
            // trailing side of the tab bar (~rightmost 24% of width). Also check item count.
            let itemsCount = max(tabBar.items?.count ?? 5, 1)
            let isTrailingSearchZone = location.x >= width * 0.76
            let estimatedIndex = Int((location.x / width) * CGFloat(itemsCount))
            guard isTrailingSearchZone || estimatedIndex == searchTabIndex else {
                lastSearchTapTime = 0
                return
            }

            let now = ProcessInfo.processInfo.systemUptime
            if now - lastSearchTapTime <= 0.48 {
                lastSearchTapTime = 0
                onSearchTabDoubleTap()
            } else {
                lastSearchTapTime = now
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
