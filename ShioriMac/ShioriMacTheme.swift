import SwiftUI

enum ShioriMacPosterGrid {
    static let spacing: CGFloat = 24
    static let rowSpacing: CGFloat = 24
    static let columns = [
        GridItem(.adaptive(minimum: 248, maximum: 320), spacing: spacing, alignment: .top)
    ]
}

/// Editorial hardcover shelf grid used by the main Library (both Community and Local).
enum ShioriMacShelfGrid {
    static let spacing: CGFloat = 18
    static let rowSpacing: CGFloat = 26
    static let columns = [
        GridItem(.adaptive(minimum: 156, maximum: 204), spacing: spacing, alignment: .top)
    ]
}

enum ShioriMacPalette {
    /// Foreground / accent crimson (WCAG AA ≥ 5.7:1 on light & dark card surfaces).
    static func crimson(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        switch (scheme, contrast == .increased) {
        case (.dark, true):
            Color(red: 1.000, green: 0.580, blue: 0.647) // #FF94A5
        case (.dark, false):
            Color(red: 1.000, green: 0.435, blue: 0.522) // #FF6F85
        case (_, true):
            Color(red: 0.620, green: 0.067, blue: 0.153) // #9E1127
        case (_, false):
            Color(red: 0.788, green: 0.102, blue: 0.204) // #C91A34
        }
    }

    /// Background crimson for prominent controls & badges carrying white text (WCAG AA ≥ 5.7:1, HC ≥ 7.0:1).
    static func prominentCrimson(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        switch (scheme, contrast == .increased) {
        case (.dark, true):
            Color(red: 0.690, green: 0.082, blue: 0.176) // #B0152D
        case (.dark, false):
            Color(red: 0.776, green: 0.110, blue: 0.212) // #C61C36
        case (_, true):
            Color(red: 0.620, green: 0.067, blue: 0.153) // #9E1127
        case (_, false):
            Color(red: 0.788, green: 0.102, blue: 0.204) // #C91A34
        }
    }

    /// Foreground crimson for tinted glass pills (WCAG AA ≥ 5.1:1 in both appearances).
    static func tintedCrimsonForeground(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        switch (scheme, contrast == .increased) {
        case (.dark, true):
            Color(red: 1.000, green: 0.580, blue: 0.647) // #FF94A5
        case (.dark, false):
            Color(red: 1.000, green: 0.435, blue: 0.522) // #FF6F85
        case (_, true):
            Color(red: 0.478, green: 0.043, blue: 0.114) // #7A0B1D
        case (_, false):
            Color(red: 0.640, green: 0.075, blue: 0.160) // #A31329
        }
    }

    static func softCrimson(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        prominentCrimson(for: scheme, contrast: contrast).opacity(scheme == .dark ? 0.24 : 0.14)
    }

    static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.black // #000000 pure OLED cinema gallery canvas
            : Color(red: 0.969, green: 0.973, blue: 0.980) // #F7F8FA adaptive cool-white gallery canvas
    }

    static func cardSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.055, green: 0.055, blue: 0.063) // #0E0E10 deep cinema surface
            : Color.white
    }

    static func cardBorder(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? Color.white.opacity(0.30) : Color.black.opacity(0.24)
        }
        return scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
    }

    static func hoverBorder(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? Color.white.opacity(0.65) : Color.black.opacity(0.45)
        }
        return scheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.24)
    }

    struct SourceTone: Equatable {
        let lightFill: Color
        let lightText: Color
        let darkFill: Color
        let darkText: Color
        let darkGlassBase: Color
        let lightGlow: Color
        let darkGlow: Color

        func fill(for scheme: ColorScheme) -> Color { scheme == .dark ? darkFill : lightFill }
        func foreground(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
            if contrast == .increased {
                return scheme == .dark ? Color.white : Color.black
            }
            return scheme == .dark ? darkText : lightText
        }
        func glow(for scheme: ColorScheme) -> Color { scheme == .dark ? darkGlow : lightGlow }
        func glassTint(for scheme: ColorScheme) -> Color {
            scheme == .dark
                ? darkGlassBase.opacity(0.24)
                : lightText.opacity(0.14)
        }
        func opaqueFallbackFill(for scheme: ColorScheme) -> Color {
            scheme == .dark
                ? ShioriMacPalette.cardSurface(for: .dark)
                : lightFill
        }

        static let amber = SourceTone(
            lightFill: Color(red: 0.996, green: 0.953, blue: 0.863),
            lightText: Color(red: 0.510, green: 0.290, blue: 0.015), // ≥ 5.78:1 on glassTint & 6.51:1 on lightFill
            darkFill: Color(red: 0.961, green: 0.690, blue: 0.255).opacity(0.20),
            darkText: Color(red: 0.969, green: 0.788, blue: 0.463),
            darkGlassBase: Color(red: 0.860, green: 0.580, blue: 0.140),
            lightGlow: Color(red: 0.960, green: 0.720, blue: 0.280).opacity(0.14),
            darkGlow: Color(red: 0.920, green: 0.600, blue: 0.180).opacity(0.16)
        )
        static let teal = SourceTone(
            lightFill: Color(red: 0.875, green: 0.957, blue: 0.949),
            lightText: Color(red: 0.055, green: 0.412, blue: 0.388),
            darkFill: Color(red: 0.176, green: 0.784, blue: 0.725).opacity(0.20),
            darkText: Color(red: 0.447, green: 0.867, blue: 0.824),
            darkGlassBase: Color(red: 0.140, green: 0.640, blue: 0.590),
            lightGlow: Color(red: 0.176, green: 0.680, blue: 0.620).opacity(0.13),
            darkGlow: Color(red: 0.160, green: 0.650, blue: 0.590).opacity(0.16)
        )
        static let indigo = SourceTone(
            lightFill: Color(red: 0.906, green: 0.922, blue: 0.988),
            lightText: Color(red: 0.231, green: 0.290, blue: 0.659),
            darkFill: Color(red: 0.447, green: 0.537, blue: 0.961).opacity(0.22),
            darkText: Color(red: 0.663, green: 0.722, blue: 1.000),
            darkGlassBase: Color(red: 0.380, green: 0.470, blue: 0.900),
            lightGlow: Color(red: 0.380, green: 0.470, blue: 0.920).opacity(0.13),
            darkGlow: Color(red: 0.360, green: 0.450, blue: 0.900).opacity(0.17)
        )
        static let violet = SourceTone(
            lightFill: Color(red: 0.945, green: 0.910, blue: 0.988),
            lightText: Color(red: 0.420, green: 0.220, blue: 0.651),
            darkFill: Color(red: 0.698, green: 0.486, blue: 0.961).opacity(0.22),
            darkText: Color(red: 0.831, green: 0.686, blue: 1.000),
            darkGlassBase: Color(red: 0.580, green: 0.360, blue: 0.880),
            lightGlow: Color(red: 0.620, green: 0.380, blue: 0.920).opacity(0.13),
            darkGlow: Color(red: 0.580, green: 0.340, blue: 0.880).opacity(0.17)
        )
        static let sky = SourceTone(
            lightFill: Color(red: 0.890, green: 0.945, blue: 0.996),
            lightText: Color(red: 0.100, green: 0.390, blue: 0.720),
            darkFill: Color(red: 0.240, green: 0.580, blue: 0.960).opacity(0.22),
            darkText: Color(red: 0.540, green: 0.780, blue: 1.000),
            darkGlassBase: Color(red: 0.200, green: 0.520, blue: 0.880),
            lightGlow: Color(red: 0.250, green: 0.580, blue: 0.920).opacity(0.13),
            darkGlow: Color(red: 0.220, green: 0.520, blue: 0.880).opacity(0.17)
        )
        static let rose = SourceTone(
            lightFill: Color(red: 0.992, green: 0.906, blue: 0.925),
            lightText: Color(red: 0.722, green: 0.114, blue: 0.220),
            darkFill: Color(red: 0.776, green: 0.110, blue: 0.212).opacity(0.22),
            darkText: Color(red: 1.000, green: 0.584, blue: 0.647), // ≥ 6.54:1 on glassTint & 6.64:1 on darkFill
            darkGlassBase: Color(red: 0.776, green: 0.110, blue: 0.212),
            lightGlow: Color(red: 0.880, green: 0.200, blue: 0.320).opacity(0.12),
            darkGlow: Color(red: 0.860, green: 0.200, blue: 0.320).opacity(0.16)
        )

        static let palette: [SourceTone] = [.amber, .teal, .indigo, .violet, .sky, .rose]

        static func forSource(id: String, name: String) -> SourceTone {
            let token = (id + " " + name).lowercased()
            if token.contains("copy") || token.contains("拷贝") || token.contains("拷貝") { return .rose }
            if token.contains("baozi") || token.contains("包子") { return .amber }
            if token.contains("wenku") || token.contains("文库") || token.contains("novel") || token.contains("轻小说") { return .indigo }
            if token.contains("zero") { return .teal }
            if token.contains("dmzj") || token.contains("zaimanhua") || token.contains("再漫画") || token.contains("动漫之家") { return .violet }
            if token.contains("bili") || token.contains("哔哩") { return .sky }
            var hash: UInt64 = 5381
            for byte in id.utf8 { hash = ((hash << 5) &+ hash) &+ UInt64(byte) }
            return palette[Int(hash % UInt64(palette.count))]
        }
    }
}

struct ShioriMacCornerBadge: View {
    enum Style {
        case crimson
        case darkGlass
    }

    let text: String
    var systemImage: String? = nil
    var style: Style = .darkGlass

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let crimsonBg = ShioriMacPalette.prominentCrimson(for: colorScheme, contrast: colorSchemeContrast)
        let content = HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .bold))
            }
            Text(text)
                .font(.caption2.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .fixedSize(horizontal: true, vertical: false)

        if reduceTransparency {
            content
                .background(style == .crimson ? crimsonBg : Color(red: 0.12, green: 0.12, blue: 0.14), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(.white.opacity(colorSchemeContrast == .increased ? 0.45 : 0.20), lineWidth: 0.75)
                }
        } else {
            content
                .glassEffect(
                    style == .crimson
                        ? .regular.tint(crimsonBg)
                        : .regular.tint(Color.black.opacity(0.55)),
                    in: Capsule()
                )
        }
    }
}

enum ShioriMacGlass {
    static let controlHeight: CGFloat = 32
    static let controlFontSize: CGFloat = 13
    static let horizontalPadding: CGFloat = 14
    static let tagHeight: CGFloat = 32
    static let tagFontSize: CGFloat = 13

    static func controlFont(weight: Font.Weight = .medium) -> Font {
        .system(size: controlFontSize, weight: weight)
    }

    static var tagFont: Font {
        .system(size: tagFontSize, weight: .medium)
    }
}

enum ShioriMacGlassPillTone {
    case regular
    case tinted
    case prominent
}

private struct ShioriMacGlassPillModifier: ViewModifier {
    let tone: ShioriMacGlassPillTone
    let horizontalPadding: CGFloat
    let minWidth: CGFloat?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let weight: Font.Weight = tone == .regular ? .medium : .semibold
        let prominentFill: Color = isDark
            ? Color.white.opacity(0.94)
            : Color(red: 0.08, green: 0.08, blue: 0.10)
        let foreground: Color = switch tone {
        case .regular: .primary
        case .tinted: .primary
        case .prominent: isDark ? .black : .white
        }
        let tintedGlassFill: Color = isDark
            ? Color.white.opacity(0.22)
            : Color.black.opacity(0.11)
        let effect: Glass = switch tone {
        case .regular: .regular.interactive()
        case .tinted: .regular.tint(tintedGlassFill).interactive()
        case .prominent: .regular.tint(prominentFill).interactive()
        }

        let base = content
            .font(ShioriMacGlass.controlFont(weight: weight))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minWidth, minHeight: ShioriMacGlass.controlHeight, maxHeight: ShioriMacGlass.controlHeight)
            .contentShape(Capsule())

        if reduceTransparency {
            let fill: Color = switch tone {
            case .regular: ShioriMacPalette.cardSurface(for: colorScheme)
            case .tinted: isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.08)
            case .prominent: prominentFill
            }
            let border: Color = switch tone {
            case .regular: ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast)
            case .tinted: ShioriMacPalette.hoverBorder(for: colorScheme, contrast: colorSchemeContrast)
            case .prominent: isDark ? .black.opacity(0.12) : .white.opacity(0.18)
            }
            base
                .background(fill, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(border, lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75)
                }
        } else {
            base
                .glassEffect(effect, in: Capsule())
                .overlay {
                    if tone == .tinted || colorSchemeContrast == .increased {
                        Capsule().strokeBorder(
                            tone == .prominent
                                ? (isDark ? Color.white.opacity(0.65) : Color.black.opacity(0.25))
                                : ShioriMacPalette.hoverBorder(for: colorScheme, contrast: colorSchemeContrast),
                            lineWidth: colorSchemeContrast == .increased ? 1 : 0.5
                        )
                    }
                }
        }
    }
}

private struct ShioriMacGlassCircleModifier: ViewModifier {
    let size: CGFloat
    let tone: ShioriMacGlassPillTone

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let prominentFill: Color = isDark
            ? Color.white.opacity(0.94)
            : Color(red: 0.08, green: 0.08, blue: 0.10)
        let tintedGlassFill: Color = isDark
            ? Color.white.opacity(0.22)
            : Color.black.opacity(0.11)
        let foreground: Color = switch tone {
        case .regular: .primary
        case .tinted: .primary
        case .prominent: isDark ? .black : .white
        }
        let effect: Glass = switch tone {
        case .regular: .regular.interactive()
        case .tinted: .regular.tint(tintedGlassFill).interactive()
        case .prominent: .regular.tint(prominentFill).interactive()
        }

        let base = content
            .font(ShioriMacGlass.controlFont(weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .contentShape(Circle())

        if reduceTransparency {
            let fill: Color = switch tone {
            case .regular: ShioriMacPalette.cardSurface(for: colorScheme)
            case .tinted: isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.08)
            case .prominent: prominentFill
            }
            base
                .background(fill, in: Circle())
                .overlay {
                    Circle().strokeBorder(
                        tone == .tinted
                            ? ShioriMacPalette.hoverBorder(for: colorScheme, contrast: colorSchemeContrast)
                            : ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            base
                .glassEffect(effect, in: Circle())
                .overlay {
                    if tone == .tinted || colorSchemeContrast == .increased {
                        Circle().strokeBorder(
                            tone == .prominent
                                ? (isDark ? Color.white.opacity(0.65) : Color.black.opacity(0.25))
                                : ShioriMacPalette.hoverBorder(for: colorScheme, contrast: colorSchemeContrast),
                            lineWidth: colorSchemeContrast == .increased ? 1 : 0.5
                        )
                    }
                }
        }
    }
}

private struct ShioriMacGlassPanelModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let fallbackBorder: Color?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: shape)
                .overlay {
                    shape.strokeBorder(
                        fallbackBorder ?? ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            let effect: Glass = if let tint {
                .regular.tint(tint)
            } else {
                .regular
            }
            content
                .glassEffect(effect, in: shape)
                .overlay {
                    if colorSchemeContrast == .increased || fallbackBorder != nil {
                        shape.strokeBorder(
                            fallbackBorder ?? ShioriMacPalette.cardBorder(for: colorScheme, contrast: .increased),
                            lineWidth: colorSchemeContrast == .increased ? 1 : 0.75
                        )
                    }
                }
        }
    }
}

extension View {
    func shioriMacGlassPill(
        _ tone: ShioriMacGlassPillTone = .regular,
        horizontalPadding: CGFloat = ShioriMacGlass.horizontalPadding,
        minWidth: CGFloat? = nil
    ) -> some View {
        modifier(ShioriMacGlassPillModifier(tone: tone, horizontalPadding: horizontalPadding, minWidth: minWidth))
    }

    func shioriMacGlassCircle(
        size: CGFloat = ShioriMacGlass.controlHeight,
        tone: ShioriMacGlassPillTone = .regular
    ) -> some View {
        modifier(ShioriMacGlassCircleModifier(size: size, tone: tone))
    }

    func shioriMacGlassPanel(
        cornerRadius: CGFloat = 16,
        tint: Color? = nil,
        fallbackBorder: Color? = nil
    ) -> some View {
        modifier(ShioriMacGlassPanelModifier(cornerRadius: cornerRadius, tint: tint, fallbackBorder: fallbackBorder))
    }
}

struct ShioriMacGlassTag: View {
    enum Size {
        case compact
        case regular
    }

    let text: String
    var systemImage: String? = nil
    var tone: ShioriMacPalette.SourceTone? = nil
    var size: Size = .compact

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let foreground = tone?.foreground(for: colorScheme, contrast: colorSchemeContrast) ?? (colorSchemeContrast == .increased ? Color.primary : Color.secondary)
        let effect: Glass = if let tone {
            .regular.tint(tone.glassTint(for: colorScheme))
        } else {
            .regular
        }
        let content = HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(size == .regular ? ShioriMacGlass.controlFont(weight: .semibold) : ShioriMacGlass.tagFont)
            }
            Text(text)
                .font(size == .regular ? ShioriMacGlass.controlFont(weight: .semibold) : ShioriMacGlass.tagFont)
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, size == .regular ? 13 : 10)
        .frame(height: size == .regular ? ShioriMacGlass.controlHeight : ShioriMacGlass.tagHeight)

        if reduceTransparency {
            content
                .background(tone?.opaqueFallbackFill(for: colorScheme) ?? ShioriMacPalette.cardSurface(for: colorScheme), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.75
                    )
                }
        } else {
            content
                .glassEffect(effect, in: Capsule())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Capsule().strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme, contrast: .increased), lineWidth: 1)
                    }
                }
        }
    }
}

struct ShioriMacGlassSearchBar: View {
    let prompt: String
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding? = nil
    var onSubmit: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var closeHelp: String = "关闭搜索"

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let content = HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(ShioriMacGlass.controlFont(weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            searchTextField

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Label("清空搜索", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(ShioriMacGlass.controlFont(weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 24, minHeight: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("清空搜索")
            } else if let onClose {
                Button(action: onClose) {
                    Label(closeHelp, systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(ShioriMacGlass.controlFont(weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 24, minHeight: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(closeHelp)
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, 7)
        .frame(height: ShioriMacGlass.controlHeight)

        if reduceTransparency {
            content
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            content
                .glassEffect(.regular.interactive(), in: Capsule())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Capsule().strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme, contrast: .increased), lineWidth: 1)
                    }
                }
        }
    }

    @ViewBuilder
    private var searchTextField: some View {
        let base = TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(ShioriMacGlass.controlFont(weight: .regular))
            .onSubmit { onSubmit?() }
        if let isFocused {
            base.focused(isFocused)
        } else {
            base
        }
    }
}

/// Unified Shiori macOS Plan 3 hardcover poster card used by Library, Sources, and OPDS.
/// Supports optional top stacked spine lips (1-2 layers) for OPDS multi-volume directories.
struct ShioriMacPosterCard<Artwork: View, Badges: View, FooterAccessory: View>: View {
    let title: String
    let tagText: String
    let tagTone: ShioriMacPalette.SourceTone?
    var tagHelp: String? = nil
    var stackDepth: Int = 0
    var reservesStackSpace: Bool = false
    var isHovered: Bool = false
    @ViewBuilder let artwork: () -> Artwork
    @ViewBuilder let topTrailingBadges: () -> Badges
    @ViewBuilder let footerAccessory: () -> FooterAccessory

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clampedDepth: Int { min(max(stackDepth, 0), 2) }

    var body: some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast)
        let surface = ShioriMacPalette.cardSurface(for: colorScheme)
        let border = ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            if reservesStackSpace || clampedDepth > 0 {
                VStack(spacing: 0) {
                    stackLip(inset: 14, opacity: clampedDepth >= 2 ? (colorScheme == .dark ? 0.55 : 0.65) : 0, surface: surface, border: border)
                    stackLip(inset: 7, opacity: clampedDepth >= 1 ? (colorScheme == .dark ? 0.80 : 0.88) : 0, surface: surface, border: border)
                }
                .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 0) {
                artwork()
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)
                    .accessibilityHidden(true)
                    .overlay(alignment: .topTrailing) {
                        GlassEffectContainer(spacing: 6) {
                            topTrailingBadges()
                        }
                        .padding(9)
                    }

                Divider()
                    .opacity(colorScheme == .dark ? 0.55 : 0.45)

                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            ShioriMacGlassTag(text: tagText, tone: tagTone, size: .compact)
                                .help(tagHelp ?? tagText)

                            Spacer(minLength: 4)

                            footerAccessory()
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .background(surface)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(surface)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    isHovered ? crimson.opacity(colorSchemeContrast == .increased ? 0.65 : 0.34) : border,
                    lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                )
            }
            .shadow(
                color: .black.opacity(isHovered ? (colorScheme == .dark ? 0.52 : 0.14) : (colorScheme == .dark ? 0.30 : 0.06)),
                radius: isHovered ? 16 : 7,
                y: isHovered ? 8 : 3
            )
        }
        .offset(y: isHovered && !reduceMotion ? -3 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovered)
        .contentShape(shape)
    }

    private func stackLip(inset: CGFloat, opacity: Double, surface: Color, border: Color) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: 8,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 8,
            style: .continuous
        )
        .fill(surface)
        .overlay {
            UnevenRoundedRectangle(
                topLeadingRadius: 8,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 8,
                style: .continuous
            )
            .strokeBorder(border, lineWidth: 0.75)
        }
        .frame(height: 5)
        .padding(.horizontal, inset)
        .opacity(opacity)
    }
}

struct ShioriMacActionCircle: View {
    let systemImage: String
    var fontSize: CGFloat = 10
    var isHovered: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let prominentBg = ShioriMacPalette.prominentCrimson(for: colorScheme, contrast: colorSchemeContrast)
        let tintedFg = ShioriMacPalette.tintedCrimsonForeground(for: colorScheme, contrast: colorSchemeContrast)
        let icon = Image(systemName: systemImage)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(isHovered ? Color.white : tintedFg)
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)

        if reduceTransparency {
            icon
                .background(
                    isHovered ? prominentBg : ShioriMacPalette.cardSurface(for: colorScheme),
                    in: Circle()
                )
                .overlay {
                    Circle().strokeBorder(
                        isHovered ? Color.white.opacity(0.25) : tintedFg.opacity(0.45),
                        lineWidth: 0.75
                    )
                }
        } else {
            icon
                .glassEffect(
                    isHovered ? .regular.tint(prominentBg) : .regular.tint(prominentBg.opacity(0.16)),
                    in: Circle()
                )
        }
    }
}

/// Signature Shiori ("栞" / bookmark) swallowtail ribbon anchored to the active reading hero card.
struct ShioriBookmarkRibbonShape: Shape {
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

struct ShioriBookmarkRibbon: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let base = ShioriMacPalette.prominentCrimson(for: colorScheme, contrast: colorSchemeContrast)
        ShioriBookmarkRibbonShape()
            .fill(
                LinearGradient(
                    colors: [base, base.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                ShioriBookmarkRibbonShape()
                    .stroke(.white.opacity(colorScheme == .dark ? 0.22 : 0.28), lineWidth: 0.6)
            }
            .frame(width: 18, height: 28)
            .shadow(color: base.opacity(colorScheme == .dark ? 0.45 : 0.28), radius: 5, y: 3)
            .accessibilityHidden(true)
    }
}

/// Subtle physical hardcover spine groove along the leading edge of book covers.
struct ShioriBookSpineCrease: View {
    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.24), .black.opacity(0.05), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 5)

            Rectangle()
                .fill(.white.opacity(0.26))
                .frame(width: 1)

            LinearGradient(
                colors: [.black.opacity(0.10), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 4)

            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Editorial artwork-first hardcover book tile for the Shiori macOS Library and Browse views.
struct ShioriMacHardcoverTile<Artwork: View, Badges: View>: View {
    let title: String
    var titleLineLimit: Int = 1
    var tagText: String? = nil
    var tagTone: ShioriMacPalette.SourceTone? = nil
    var tagHelp: String? = nil
    var subtitleText: String? = nil
    var progressFraction: Double? = nil
    var isHovered: Bool = false
    @ViewBuilder let artwork: () -> Artwork
    @ViewBuilder let topTrailingBadges: () -> Badges

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDark = colorScheme == .dark
        let border = ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast)
        let hoverStroke = ShioriMacPalette.hoverBorder(for: colorScheme, contrast: colorSchemeContrast)
        let coverShape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        VStack(alignment: .leading, spacing: 9) {
            artwork()
                .frame(maxWidth: .infinity)
                .overlay { ShioriBookSpineCrease() }
                .overlay(alignment: .topTrailing) {
                    GlassEffectContainer(spacing: 5) {
                        topTrailingBadges()
                    }
                    .padding(8)
                }
                .overlay(alignment: .bottom) {
                    if let progressFraction, progressFraction > 0 {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.black.opacity(0.42))
                                Rectangle()
                                    .fill(Color.white.opacity(0.92))
                                    .frame(width: max(6, proxy.size.width * min(max(progressFraction, 0), 1)))
                            }
                        }
                        .frame(height: 2.5)
                        .accessibilityHidden(true)
                    }
                }
                .clipShape(coverShape)
                .overlay {
                    coverShape.strokeBorder(
                        isHovered ? hoverStroke : border,
                        lineWidth: isHovered || colorSchemeContrast == .increased ? 1.0 : 0.5
                    )
                }
                .shadow(
                    color: .black.opacity(isHovered ? (isDark ? 0.68 : 0.22) : (isDark ? 0.45 : 0.10)),
                    radius: isHovered ? 20 : 10,
                    y: isHovered ? 10 : 5
                )
                .offset(y: isHovered && !reduceMotion ? -4 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovered)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(titleLineLimit)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let tagText, !tagText.isEmpty {
                    ShioriMacGlassTag(text: tagText, tone: tagTone, size: .compact)
                        .help(tagHelp ?? tagText)
                } else if let subtitleText, !subtitleText.isEmpty {
                    Text(subtitleText)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(isDark ? 0.72 : 0.66))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
    }
}
