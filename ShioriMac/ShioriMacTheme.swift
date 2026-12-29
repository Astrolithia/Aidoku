import SwiftUI

enum ShioriMacPosterGrid {
    static let spacing: CGFloat = 24
    static let rowSpacing: CGFloat = 24
    static let columns = [
        GridItem(.adaptive(minimum: 248, maximum: 320), spacing: spacing, alignment: .top)
    ]
}

enum ShioriMacPalette {
    static func crimson(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.918, green: 0.200, blue: 0.306) // #EA334E
            : Color(red: 0.835, green: 0.125, blue: 0.231) // #D5203B
    }

    static func softCrimson(for scheme: ColorScheme) -> Color {
        crimson(for: scheme).opacity(scheme == .dark ? 0.22 : 0.12)
    }

    static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.086, green: 0.088, blue: 0.098)
            : Color(red: 0.960, green: 0.962, blue: 0.970)
    }

    static func cardSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.135, green: 0.137, blue: 0.152)
            : Color.white
    }

    static func cardBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    struct SourceTone: Equatable {
        let lightFill: Color
        let lightText: Color
        let darkFill: Color
        let darkText: Color
        let lightGlow: Color
        let darkGlow: Color

        func fill(for scheme: ColorScheme) -> Color { scheme == .dark ? darkFill : lightFill }
        func foreground(for scheme: ColorScheme) -> Color { scheme == .dark ? darkText : lightText }
        func glow(for scheme: ColorScheme) -> Color { scheme == .dark ? darkGlow : lightGlow }
        func glassTint(for scheme: ColorScheme) -> Color {
            foreground(for: scheme).opacity(scheme == .dark ? 0.24 : 0.14)
        }

        static let amber = SourceTone(
            lightFill: Color(red: 0.996, green: 0.953, blue: 0.863),
            lightText: Color(red: 0.604, green: 0.357, blue: 0.031),
            darkFill: Color(red: 0.961, green: 0.690, blue: 0.255).opacity(0.20),
            darkText: Color(red: 0.969, green: 0.788, blue: 0.463),
            lightGlow: Color(red: 0.960, green: 0.720, blue: 0.280).opacity(0.14),
            darkGlow: Color(red: 0.920, green: 0.600, blue: 0.180).opacity(0.16)
        )
        static let teal = SourceTone(
            lightFill: Color(red: 0.875, green: 0.957, blue: 0.949),
            lightText: Color(red: 0.055, green: 0.412, blue: 0.388),
            darkFill: Color(red: 0.176, green: 0.784, blue: 0.725).opacity(0.20),
            darkText: Color(red: 0.447, green: 0.867, blue: 0.824),
            lightGlow: Color(red: 0.176, green: 0.680, blue: 0.620).opacity(0.13),
            darkGlow: Color(red: 0.160, green: 0.650, blue: 0.590).opacity(0.16)
        )
        static let indigo = SourceTone(
            lightFill: Color(red: 0.906, green: 0.922, blue: 0.988),
            lightText: Color(red: 0.231, green: 0.290, blue: 0.659),
            darkFill: Color(red: 0.447, green: 0.537, blue: 0.961).opacity(0.22),
            darkText: Color(red: 0.663, green: 0.722, blue: 1.000),
            lightGlow: Color(red: 0.380, green: 0.470, blue: 0.920).opacity(0.13),
            darkGlow: Color(red: 0.360, green: 0.450, blue: 0.900).opacity(0.17)
        )
        static let violet = SourceTone(
            lightFill: Color(red: 0.945, green: 0.910, blue: 0.988),
            lightText: Color(red: 0.420, green: 0.220, blue: 0.651),
            darkFill: Color(red: 0.698, green: 0.486, blue: 0.961).opacity(0.22),
            darkText: Color(red: 0.831, green: 0.686, blue: 1.000),
            lightGlow: Color(red: 0.620, green: 0.380, blue: 0.920).opacity(0.13),
            darkGlow: Color(red: 0.580, green: 0.340, blue: 0.880).opacity(0.17)
        )
        static let sky = SourceTone(
            lightFill: Color(red: 0.890, green: 0.945, blue: 0.996),
            lightText: Color(red: 0.100, green: 0.390, blue: 0.720),
            darkFill: Color(red: 0.240, green: 0.580, blue: 0.960).opacity(0.22),
            darkText: Color(red: 0.540, green: 0.780, blue: 1.000),
            lightGlow: Color(red: 0.250, green: 0.580, blue: 0.920).opacity(0.13),
            darkGlow: Color(red: 0.220, green: 0.520, blue: 0.880).opacity(0.17)
        )
        static let rose = SourceTone(
            lightFill: Color(red: 0.992, green: 0.906, blue: 0.925),
            lightText: Color(red: 0.722, green: 0.114, blue: 0.220),
            darkFill: Color(red: 0.918, green: 0.200, blue: 0.306).opacity(0.22),
            darkText: Color(red: 1.000, green: 0.510, blue: 0.584),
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

    var body: some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .bold))
            }
            Text(text)
                .font(.caption2.weight(.bold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .glassEffect(
            style == .crimson
                ? .regular.tint(crimson)
                : .regular.tint(Color.black.opacity(0.45)),
            in: Capsule()
        )
    }
}

enum ShioriMacGlass {
    static let controlHeight: CGFloat = 32
    static let controlFontSize: CGFloat = 13
    static let horizontalPadding: CGFloat = 14
    static let tagHeight: CGFloat = 26
    static let tagFontSize: CGFloat = 12

    static func controlFont(weight: Font.Weight = .medium) -> Font {
        .system(size: controlFontSize, weight: weight)
    }

    static var tagFont: Font {
        .system(size: tagFontSize, weight: .semibold)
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

    func body(content: Content) -> some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        let weight: Font.Weight = tone == .regular ? .medium : .semibold
        let foreground: Color = switch tone {
        case .regular: .primary
        case .tinted: crimson
        case .prominent: .white
        }
        let effect: Glass = switch tone {
        case .regular: .regular.interactive()
        case .tinted: .regular.tint(crimson.opacity(0.22)).interactive()
        case .prominent: .regular.tint(crimson).interactive()
        }

        content
            .font(ShioriMacGlass.controlFont(weight: weight))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minWidth, minHeight: ShioriMacGlass.controlHeight, maxHeight: ShioriMacGlass.controlHeight)
            .contentShape(Capsule())
            .glassEffect(effect, in: Capsule())
    }
}

private struct ShioriMacGlassCircleModifier: ViewModifier {
    let size: CGFloat
    let tone: ShioriMacGlassPillTone

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        let foreground: Color = switch tone {
        case .regular: .primary
        case .tinted: crimson
        case .prominent: .white
        }
        let effect: Glass = switch tone {
        case .regular: .regular.interactive()
        case .tinted: .regular.tint(crimson.opacity(0.22)).interactive()
        case .prominent: .regular.tint(crimson).interactive()
        }

        content
            .font(ShioriMacGlass.controlFont(weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .contentShape(Circle())
            .glassEffect(effect, in: Circle())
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

    var body: some View {
        let foreground = tone?.foreground(for: colorScheme) ?? Color.secondary
        let effect: Glass = if let tone {
            .regular.tint(tone.glassTint(for: colorScheme))
        } else {
            .regular
        }
        HStack(spacing: 4) {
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
        .glassEffect(effect, in: Capsule())
    }
}

struct ShioriMacGlassSearchBar: View {
    let prompt: String
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding? = nil
    var onSubmit: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var closeHelp: String = "关闭搜索"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(ShioriMacGlass.controlFont(weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            searchTextField

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(ShioriMacGlass.controlFont(weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清空搜索")
            } else if let onClose {
                Button(action: onClose) {
                    Label(closeHelp, systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(ShioriMacGlass.controlFont(weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(closeHelp)
            }
        }
        .padding(.horizontal, 13)
        .frame(height: ShioriMacGlass.controlHeight)
        .glassEffect(.regular.interactive(), in: Capsule())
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clampedDepth: Int { min(max(stackDepth, 0), 2) }

    var body: some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        let surface = ShioriMacPalette.cardSurface(for: colorScheme)
        let border = ShioriMacPalette.cardBorder(for: colorScheme)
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
                        topTrailingBadges()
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

                    HStack(spacing: 6) {
                        ShioriMacGlassTag(text: tagText, tone: tagTone, size: .compact)
                            .help(tagHelp ?? tagText)

                        Spacer(minLength: 4)

                        footerAccessory()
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
                    isHovered ? crimson.opacity(0.34) : border,
                    lineWidth: 0.75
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
    var fontSize: CGFloat = 9.5
    var isHovered: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        Image(systemName: systemImage)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(isHovered ? Color.white : crimson)
            .frame(width: 26, height: 26)
            .glassEffect(
                isHovered ? .regular.tint(crimson) : .regular.tint(crimson.opacity(0.16)),
                in: Circle()
            )
            .accessibilityHidden(true)
    }
}
