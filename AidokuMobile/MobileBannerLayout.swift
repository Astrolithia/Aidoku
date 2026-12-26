import Foundation

/// Size image-scroller artwork from the space available inside the current window.
struct MobileBannerLayout {
    static let spacing: CGFloat = 12
    static let margin: CGFloat = 16
    static let inset: CGFloat = 6
    static let maxPadImageHeight: CGFloat = 224

    let cardWidth: CGFloat
    let imageHeight: CGFloat
    let positions: Int
    let sideMargin: CGFloat

    var imageWidth: CGFloat { cardWidth - Self.inset * 2 }
    var cardHeight: CGFloat { imageHeight + Self.inset * 2 }

    init(width: CGFloat, aspect: CGFloat, count: Int, isPad: Bool) {
        let available = max(0, width - Self.margin * 2)
        let border = Self.inset * 2
        if isPad {
            // Fit whole banners side by side. For short or single-item feeds,
            // center the strip rather than enlarging or cropping the artwork.
            let limit = Self.maxPadImageHeight * aspect + border
            let ideal = min(400, limit)
            let columns = Int(((available + Self.spacing) / (ideal + Self.spacing)).rounded())
            let visible = max(1, min(count, columns))
            let gaps = CGFloat(visible - 1) * Self.spacing
            cardWidth = min(limit, max(border, (available - gaps) / CGFloat(visible)))
            sideMargin = max(Self.margin, (width - cardWidth * CGFloat(visible) - gaps) / 2)
            // Advance one card per tick, stopping at the last complete group.
            positions = max(0, count - visible + 1)
        } else {
            cardWidth = max(220, available - (count > 1 ? 24 : 0))
            sideMargin = Self.margin
            positions = count
        }
        imageHeight = ((cardWidth - border) / aspect).rounded()
    }
}
