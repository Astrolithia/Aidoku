import SwiftUI
import UIKit

// MARK: - Keyboard Helper

@MainActor
enum MobileKeyboard {
    static func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    static func activeKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
    }

    static func hasActiveTextInput(in window: UIWindow? = nil) -> Bool {
        guard let root = window ?? activeKeyWindow() else { return false }
        return findFirstResponderTextInput(in: root) != nil
    }

    static func isTextInputOrSearchChrome(_ view: UIView?) -> Bool {
        var cursor = view
        while let current = cursor {
            if current is UISearchBar
                || current is UISearchTextField
                || current is UITextField
                || current is UITextView
                || current is UITabBar {
                return true
            }
            let typeName = String(describing: type(of: current))
            if typeName.contains("SearchBar") || typeName.contains("SearchField") {
                return true
            }
            cursor = current.superview
        }
        return false
    }

    static func isSearchBarArea(_ view: UIView?) -> Bool {
        var cursor = view
        while let current = cursor {
            if current is UISearchBar || current is UISearchTextField {
                return true
            }
            let typeName = String(describing: type(of: current))
            if typeName.contains("SearchBar") || typeName.contains("SearchField") {
                return true
            }
            cursor = current.superview
        }
        return false
    }

    @discardableResult
    static func focusVisibleSearchField(in window: UIWindow? = nil, preferredView: UIView? = nil) -> Bool {
        if let preferredField = findSearchField(near: preferredView), isVisibleInWindow(preferredField) {
            return activate(searchField: preferredField, searchController: nil)
        }

        guard let targetWindow = window ?? preferredView?.window ?? activeKeyWindow() else {
            return false
        }

        if let rootVC = targetWindow.rootViewController,
           let controller = findActiveSearchController(from: rootVC) {
            if !controller.isActive {
                controller.isActive = true
            }
            if activate(searchField: controller.searchBar.searchTextField, searchController: controller) {
                return true
            }
        }

        if let visibleField = findVisibleSearchField(in: targetWindow) {
            return activate(searchField: visibleField, searchController: nil)
        }
        return false
    }

    private static func activate(searchField: UISearchTextField, searchController: UISearchController?) -> Bool {
        if searchField.isFirstResponder {
            return true
        }
        if let searchController, !searchController.isActive {
            searchController.isActive = true
        }
        if searchField.becomeFirstResponder() {
            return true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            if let searchController, !searchController.isActive {
                searchController.isActive = true
            }
            if !searchField.isFirstResponder {
                _ = searchField.becomeFirstResponder()
            }
        }
        return true
    }

    private static func findFirstResponderTextInput(in view: UIView) -> UIView? {
        if view.isFirstResponder, (view is UITextField || view is UITextView) {
            return view
        }
        for subview in view.subviews {
            if let hit = findFirstResponderTextInput(in: subview) {
                return hit
            }
        }
        return nil
    }

    private static func findSearchField(near view: UIView?) -> UISearchTextField? {
        var cursor = view
        while let current = cursor {
            if let field = current as? UISearchTextField {
                return field
            }
            if let bar = current as? UISearchBar {
                return bar.searchTextField
            }
            cursor = current.superview
        }
        if let view {
            return findVisibleSearchField(in: view)
        }
        return nil
    }

    private static func findActiveSearchController(from controller: UIViewController) -> UISearchController? {
        if let presented = controller.presentedViewController, !presented.isBeingDismissed {
            if let hit = findActiveSearchController(from: presented) {
                return hit
            }
        }
        if let tbc = controller as? UITabBarController, let selected = tbc.selectedViewController {
            if let hit = findActiveSearchController(from: selected) {
                return hit
            }
        }
        if let nav = controller as? UINavigationController, let top = nav.topViewController {
            if let hit = findActiveSearchController(from: top) {
                return hit
            }
        }
        if let split = controller as? UISplitViewController {
            for child in split.viewControllers.reversed() {
                if let hit = findActiveSearchController(from: child) {
                    return hit
                }
            }
        }
        if let search = controller.navigationItem.searchController,
           isVisibleInWindow(search.searchBar) {
            return search
        }
        for child in controller.children.reversed() {
            if let hit = findActiveSearchController(from: child) {
                return hit
            }
        }
        return nil
    }

    private static func findVisibleSearchField(in root: UIView) -> UISearchTextField? {
        var best: UISearchTextField?
        var queue: [UIView] = [root]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            guard !current.isHidden, current.alpha > 0.01 else { continue }
            if let field = current as? UISearchTextField, isVisibleInWindow(field) {
                best = field
            } else if let bar = current as? UISearchBar, isVisibleInWindow(bar) {
                best = bar.searchTextField
            }
            queue.append(contentsOf: current.subviews)
        }
        return best
    }

    private static func isVisibleInWindow(_ view: UIView) -> Bool {
        guard let window = view.window, !view.isHidden, view.alpha > 0.01 else { return false }
        let frame = view.convert(view.bounds, to: window)
        guard frame.width > 1, frame.height > 1 else { return false }
        return window.bounds.intersects(frame)
    }
}

// MARK: - Shiori 3.0 Unified Theme & Accessible Palette

enum ShioriTheme {
    static let padBookColumns = [GridItem(.adaptive(minimum: 145), spacing: 22, alignment: .top)]
    /// Retained only for physical reader layout/paper-turn helpers and legacy unit tests;
    /// top-level navigation and screens adapt via Size Class and available width.
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Adaptive cool-white minimal gallery (#F7F8FA) in Light Mode; pure OLED cinema black (#000000) in Dark Mode.
    static var canvas: Color {
        Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor.black // #000000 pure OLED cinema canvas
            }
            return UIColor(red: 0.969, green: 0.973, blue: 0.980, alpha: 1) // #F7F8FA cool-white gallery
        })
    }

    static var card: Color {
        Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.055, green: 0.055, blue: 0.063, alpha: 1) // #0E0E10 deep cinema surface
            }
            return UIColor.white
        })
    }

    static var elevatedPill: Color { card }

    /// Foreground crimson for text/icons on canvas & cards (WCAG AA ≥ 5.28:1 Light, ≥ 6.36:1 Dark).
    static func crimsonForeground(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        switch (scheme, contrast == .increased) {
        case (.dark, true): Color(red: 1.000, green: 0.580, blue: 0.647) // #FF94A5
        case (.dark, false): Color(red: 1.000, green: 0.435, blue: 0.522) // #FF6F85
        case (_, true): Color(red: 0.620, green: 0.067, blue: 0.153) // #9E1127
        case (_, false): Color(red: 0.788, green: 0.102, blue: 0.204) // #C91A34
        }
    }

    /// Prominent crimson background carrying white text (WCAG AA ≥ 5.71:1, HC ≥ 7.03:1).
    static func prominentCrimson(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        switch (scheme, contrast == .increased) {
        case (.dark, true): Color(red: 0.690, green: 0.082, blue: 0.176) // #B0152D
        case (.dark, false): Color(red: 0.776, green: 0.110, blue: 0.212) // #C61C36
        case (_, true): Color(red: 0.620, green: 0.067, blue: 0.153) // #9E1127
        case (_, false): Color(red: 0.788, green: 0.102, blue: 0.204) // #C91A34
        }
    }

    /// High-contrast warning badge fill carrying white text (WCAG AA ≥ 5.8:1, replaces 2.31:1 orange).
    static func warningBadgeFill(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return Color(red: 0.480, green: 0.240, blue: 0.000) // #7A3D00
        }
        return scheme == .dark
            ? Color(red: 0.640, green: 0.330, blue: 0.000) // #A35400
            : Color(red: 0.620, green: 0.325, blue: 0.000) // #9E5300
    }

    static func cardBorder(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? Color.white.opacity(0.30) : Color.black.opacity(0.24)
        }
        return scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07)
    }

    static func cardShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.50) : Color.black.opacity(0.08)
    }

    static func softCrimsonFill(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        prominentCrimson(for: scheme, contrast: contrast).opacity(scheme == .dark ? 0.24 : 0.13)
    }

    static func activePillFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.11, blue: 0.125)
    }

    static func activePillForeground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.10, green: 0.10, blue: 0.12) : .white
    }

    /// Gallery column counts: 3-column cinema shelf on iPhone, even 4/6 columns on iPhone Duo & iPad widths.
    static func evenShelfColumns(for width: CGFloat, spacing: CGFloat = 12) -> [GridItem] {
        let count: Int
        if width >= 1040 {
            count = 6
        } else if width >= 620 {
            count = 4
        } else {
            count = 3
        }
        return Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: count)
    }
}

struct ShioriPastelTone: Equatable {
    let lightFill: Color
    let lightText: Color
    let darkFill: Color
    let darkText: Color
    let lightGlow: Color
    let darkGlow: Color

    func fill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? darkFill : lightFill
    }

    func foreground(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? .white : .black
        }
        return scheme == .dark ? darkText : lightText
    }

    func glow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? darkGlow : lightGlow
    }

    static let amber = ShioriPastelTone(
        lightFill: Color(red: 0.996, green: 0.953, blue: 0.863),
        lightText: Color(red: 0.510, green: 0.290, blue: 0.015), // 6.51:1
        darkFill: Color(red: 0.85, green: 0.54, blue: 0.10).opacity(0.24),
        darkText: Color(red: 1.00, green: 0.76, blue: 0.36),
        lightGlow: Color(red: 0.96, green: 0.72, blue: 0.28).opacity(0.14),
        darkGlow: Color(red: 0.92, green: 0.60, blue: 0.18).opacity(0.16)
    )

    static let teal = ShioriPastelTone(
        lightFill: Color(red: 0.875, green: 0.965, blue: 0.95),
        lightText: Color(red: 0.055, green: 0.412, blue: 0.388), // 5.70:1
        darkFill: Color(red: 0.10, green: 0.68, blue: 0.58).opacity(0.24),
        darkText: Color(red: 0.38, green: 0.88, blue: 0.78),
        lightGlow: Color(red: 0.176, green: 0.68, blue: 0.62).opacity(0.13),
        darkGlow: Color(red: 0.16, green: 0.65, blue: 0.59).opacity(0.16)
    )

    static let indigo = ShioriPastelTone(
        lightFill: Color(red: 0.92, green: 0.915, blue: 1.00),
        lightText: Color(red: 0.26, green: 0.23, blue: 0.66), // 6.8:1
        darkFill: Color(red: 0.42, green: 0.38, blue: 0.92).opacity(0.26),
        darkText: Color(red: 0.70, green: 0.68, blue: 1.00),
        lightGlow: Color(red: 0.38, green: 0.47, blue: 0.92).opacity(0.13),
        darkGlow: Color(red: 0.36, green: 0.45, blue: 0.90).opacity(0.17)
    )

    static let violet = ShioriPastelTone(
        lightFill: Color(red: 0.955, green: 0.91, blue: 1.00),
        lightText: Color(red: 0.42, green: 0.20, blue: 0.72), // 6.4:1
        darkFill: Color(red: 0.62, green: 0.32, blue: 0.95).opacity(0.25),
        darkText: Color(red: 0.84, green: 0.68, blue: 1.00),
        lightGlow: Color(red: 0.62, green: 0.38, blue: 0.92).opacity(0.13),
        darkGlow: Color(red: 0.58, green: 0.34, blue: 0.88).opacity(0.17)
    )

    static let green = ShioriPastelTone(
        lightFill: Color(red: 0.885, green: 0.97, blue: 0.905),
        lightText: Color(red: 0.065, green: 0.425, blue: 0.195), // 5.75:1
        darkFill: Color(red: 0.18, green: 0.72, blue: 0.36).opacity(0.24),
        darkText: Color(red: 0.44, green: 0.92, blue: 0.58),
        lightGlow: Color(red: 0.18, green: 0.68, blue: 0.34).opacity(0.13),
        darkGlow: Color(red: 0.18, green: 0.68, blue: 0.34).opacity(0.16)
    )

    static let sky = ShioriPastelTone(
        lightFill: Color(red: 0.895, green: 0.945, blue: 1.00),
        lightText: Color(red: 0.09, green: 0.37, blue: 0.71), // 5.4:1
        darkFill: Color(red: 0.20, green: 0.55, blue: 0.95).opacity(0.24),
        darkText: Color(red: 0.56, green: 0.79, blue: 1.00),
        lightGlow: Color(red: 0.25, green: 0.58, blue: 0.92).opacity(0.13),
        darkGlow: Color(red: 0.22, green: 0.52, blue: 0.88).opacity(0.17)
    )

    static let slate = ShioriPastelTone(
        lightFill: Color(red: 0.92, green: 0.93, blue: 0.95),
        lightText: Color(red: 0.27, green: 0.31, blue: 0.37),
        darkFill: Color(red: 0.55, green: 0.60, blue: 0.68).opacity(0.22),
        darkText: Color(red: 0.80, green: 0.84, blue: 0.90),
        lightGlow: Color(red: 0.45, green: 0.50, blue: 0.58).opacity(0.10),
        darkGlow: Color(red: 0.45, green: 0.50, blue: 0.58).opacity(0.14)
    )

    static let crimson = ShioriPastelTone(
        lightFill: Color(red: 0.99, green: 0.905, blue: 0.92),
        lightText: Color(red: 0.72, green: 0.10, blue: 0.20), // 5.6:1
        darkFill: Color(red: 0.776, green: 0.110, blue: 0.212).opacity(0.24),
        darkText: Color(red: 1.00, green: 0.58, blue: 0.65), // 6.5:1
        lightGlow: Color(red: 0.88, green: 0.20, blue: 0.32).opacity(0.12),
        darkGlow: Color(red: 0.86, green: 0.20, blue: 0.32).opacity(0.16)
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

// MARK: - Signature Elements ("栞" Ribbon & Hardcover Spine)

struct ShioriMobileBookmarkRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.34))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct ShioriMobileBookmarkRibbon: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let base = ShioriTheme.prominentCrimson(for: colorScheme, contrast: colorSchemeContrast)
        ShioriMobileBookmarkRibbonShape()
            .fill(
                LinearGradient(
                    colors: [base, base.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                ShioriMobileBookmarkRibbonShape()
                    .stroke(.white.opacity(colorScheme == .dark ? 0.22 : 0.28), lineWidth: 0.6)
            }
            .frame(width: 16, height: 24)
            .shadow(color: base.opacity(colorScheme == .dark ? 0.42 : 0.26), radius: 4, y: 2)
            .accessibilityHidden(true)
    }
}

struct ShioriMobileBookSpineCrease: View {
    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.22), .black.opacity(0.04), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 4)

            Rectangle()
                .fill(.white.opacity(0.24))
                .frame(width: 1)

            LinearGradient(
                colors: [.black.opacity(0.09), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 3)

            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Editorial Artwork-First Hardcover Tile (Library)

struct ShioriMobileHardcoverTile<Artwork: View, Badges: View>: View {
    let title: String
    var tagText: String? = nil
    var tagTone: ShioriPastelTone = .slate
    var subtitle: String? = nil
    var progressFraction: Double? = nil
    @ViewBuilder let artwork: () -> Artwork
    @ViewBuilder let topTrailingBadges: () -> Badges

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let coverShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let border = ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast)

        VStack(alignment: .leading, spacing: 7) {
            artwork()
                .frame(maxWidth: .infinity)
                .overlay { ShioriMobileBookSpineCrease() }
                .overlay(alignment: .topTrailing) {
                    GlassEffectContainer(spacing: 4) {
                        topTrailingBadges()
                    }
                    .padding(6)
                }
                .overlay(alignment: .bottom) {
                    if let progressFraction, progressFraction > 0 {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.black.opacity(0.42))
                                Rectangle()
                                    .fill(Color.white.opacity(0.92))
                                    .frame(width: max(5, proxy.size.width * min(max(progressFraction, 0), 1)))
                            }
                        }
                        .frame(height: 2.5)
                        .accessibilityHidden(true)
                    }
                }
                .clipShape(coverShape)
                .overlay {
                    coverShape.strokeBorder(border, lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5)
                }
                .shadow(color: ShioriTheme.cardShadow(for: colorScheme), radius: 9, y: 4)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let tagText, !tagText.isEmpty {
                    HStack(spacing: 5) {
                        ShioriTagPill(text: tagText, tone: tagTone)
                        if let subtitle, !subtitle.isEmpty {
                            Spacer(minLength: 2)
                            Text(subtitle)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } else if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 1)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Smart Filter Pills & Pastel Tags (44pt Accessible Touch Targets)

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
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Button(action: action) {
            let pill = HStack(spacing: 5) {
                if style == .alertDot {
                    Circle()
                        .fill(isSelected ? Color.white : ShioriTheme.crimsonForeground(for: colorScheme, contrast: colorSchemeContrast))
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .foregroundStyle(foregroundColor)

            Group {
                if reduceTransparency {
                    pill
                        .background(Capsule().fill(opaqueFill))
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected
                                        ? Color.white.opacity(colorSchemeContrast == .increased ? 0.45 : 0.12)
                                        : ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                    lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                                )
                        )
                } else {
                    pill
                        .glassEffect(glassStyle, in: .capsule)
                        .overlay {
                            if colorSchemeContrast == .increased {
                                Capsule().strokeBorder(
                                    isSelected ? Color.white.opacity(0.45) : ShioriTheme.cardBorder(for: colorScheme, contrast: .increased),
                                    lineWidth: 1
                                )
                            }
                        }
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var glassStyle: Glass {
        let isDark = colorScheme == .dark
        let selectedFill: Color = isDark ? Color.white.opacity(0.92) : Color(red: 0.08, green: 0.08, blue: 0.10)
        if isSelected {
            return .regular.tint(selectedFill).interactive()
        }
        switch style {
        case .neutral, .alertDot:
            return .regular.interactive()
        case .pastel(let tone):
            return .regular.tint(tone.fill(for: colorScheme)).interactive()
        }
    }

    private var opaqueFill: Color {
        if isSelected {
            return ShioriTheme.activePillFill(for: colorScheme)
        }
        switch style {
        case .neutral, .alertDot:
            return ShioriTheme.card
        case .pastel(let tone):
            return tone.fill(for: colorScheme)
        }
    }

    private var foregroundColor: Color {
        if isSelected {
            return ShioriTheme.activePillForeground(for: colorScheme)
        }
        switch style {
        case .neutral, .alertDot:
            return .primary
        case .pastel(let tone):
            return tone.foreground(for: colorScheme, contrast: colorSchemeContrast)
        }
    }
}

struct ShioriTagPill: View {
    let text: String
    var tone: ShioriPastelTone
    var showDot: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        HStack(spacing: 4) {
            if showDot {
                Circle()
                    .fill(tone.foreground(for: colorScheme, contrast: colorSchemeContrast))
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground(for: colorScheme, contrast: colorSchemeContrast))
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(tone.fill(for: colorScheme))
        )
        .overlay {
            if colorSchemeContrast == .increased {
                Capsule().strokeBorder(ShioriTheme.cardBorder(for: colorScheme, contrast: .increased), lineWidth: 0.75)
            }
        }
    }
}

// MARK: - Card Surface & Badges

struct ShioriCardSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(ShioriTheme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.6
                    )
            )
            .shadow(color: ShioriTheme.cardShadow(for: colorScheme), radius: 10, x: 0, y: 4)
    }
}

extension View {
    func shioriCardTray(cornerRadius: CGFloat = 18) -> some View {
        modifier(ShioriCardSurfaceModifier(cornerRadius: cornerRadius))
    }

    func shioriMobileGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false,
        prominent: Bool = false
    ) -> some View {
        modifier(ShioriMobileGlassCapsuleModifier(tint: tint, interactive: interactive, prominent: prominent))
    }

    func shioriMobileGlassCircle(
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        modifier(ShioriMobileGlassCircleModifier(tint: tint, interactive: interactive))
    }

    func shioriMobileGlassPanel(cornerRadius: CGFloat = 22) -> some View {
        modifier(ShioriMobileGlassPanelModifier(cornerRadius: cornerRadius))
    }
}

private struct ShioriMobileGlassCapsuleModifier: ViewModifier {
    let tint: Color?
    let interactive: Bool
    let prominent: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let resolvedFill: Color = if prominent {
            tint ?? ShioriTheme.activePillFill(for: colorScheme)
        } else {
            tint ?? ShioriTheme.card
        }

        if reduceTransparency {
            let strokeColor: Color = if prominent {
                isDark
                    ? Color.black.opacity(colorSchemeContrast == .increased ? 0.35 : 0.14)
                    : Color.white.opacity(colorSchemeContrast == .increased ? 0.45 : 0.18)
            } else {
                ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast)
            }
            content
                .background(Capsule().fill(resolvedFill))
                .overlay {
                    Capsule().strokeBorder(
                        strokeColor,
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            let glass: Glass = if prominent {
                interactive ? .regular.tint(resolvedFill).interactive() : .regular.tint(resolvedFill)
            } else if let tint {
                interactive ? .regular.tint(tint).interactive() : .regular.tint(tint)
            } else {
                interactive ? .regular.interactive() : .regular
            }
            content
                .glassEffect(glass, in: Capsule())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Capsule().strokeBorder(
                            prominent
                                ? (isDark ? Color.white.opacity(0.6) : Color.black.opacity(0.28))
                                : ShioriTheme.cardBorder(for: colorScheme, contrast: .increased),
                            lineWidth: 1
                        )
                    }
                }
        }
    }
}

private struct ShioriMobileGlassCircleModifier: ViewModifier {
    let tint: Color?
    let interactive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Circle().fill(tint ?? ShioriTheme.card))
                .overlay {
                    Circle().strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            let glass: Glass = if let tint {
                interactive ? .regular.tint(tint).interactive() : .regular.tint(tint)
            } else {
                interactive ? .regular.interactive() : .regular
            }
            content
                .glassEffect(glass, in: Circle())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Circle().strokeBorder(
                            ShioriTheme.cardBorder(for: colorScheme, contrast: .increased),
                            lineWidth: 1
                        )
                    }
                }
        }
    }
}

private struct ShioriMobileGlassPanelModifier: ViewModifier {
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(shape.fill(ShioriTheme.card))
                .overlay {
                    shape.strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            content
                .glassEffect(.regular, in: shape)
                .overlay {
                    shape.strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1 : 0.5
                    )
                }
        }
    }
}

struct ShioriQuickPlayButton: View {
    var size: CGFloat = 34
    var isLoading: Bool = false
    var accessibilityLabel: String = "继续阅读"
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "play.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .offset(x: 0.8)
                }
            }
            .frame(width: max(size, 32), height: max(size, 32))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let label = Text(text)
            .font(.caption2.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)

        if reduceTransparency {
            label
                .background(Capsule().fill(opaqueFill))
                .overlay {
                    Capsule().strokeBorder(.white.opacity(colorSchemeContrast == .increased ? 0.45 : 0.2), lineWidth: 0.75)
                }
        } else {
            label
                .glassEffect(.regular.tint(tintFill), in: .capsule)
        }
    }

    private var tintFill: Color {
        switch style {
        case .crimson: ShioriTheme.prominentCrimson(for: colorScheme, contrast: colorSchemeContrast)
        case .warning: ShioriTheme.warningBadgeFill(for: colorScheme, contrast: colorSchemeContrast)
        case .darkGlass: Color.black.opacity(0.60)
        }
    }

    private var opaqueFill: Color {
        switch style {
        case .crimson: ShioriTheme.prominentCrimson(for: colorScheme, contrast: colorSchemeContrast)
        case .warning: ShioriTheme.warningBadgeFill(for: colorScheme, contrast: colorSchemeContrast)
        case .darkGlass: Color(red: 0.12, green: 0.12, blue: 0.14)
        }
    }
}
