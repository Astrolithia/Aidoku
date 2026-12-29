import CoreGraphics

/// Source discovery prioritizes artwork over the library's denser shelf.
/// Use the actual content pane so a sidebar or Split View can take a column.
nonisolated struct MobileSourceBookLayout {
    let columns: Int
    let spacing: CGFloat
    let rowSpacing: CGFloat
    let shelfCardWidth: CGFloat
    let sideMargin: CGFloat = 16

    /// Installed-source tiles can grow with the iPad pane without becoming oversized.
    var directoryIconSize: CGFloat {
        min(128, max(88, shelfCardWidth * 0.58))
    }

    init(width: CGFloat, isPad: Bool) {
        guard isPad else {
            columns = 2
            spacing = 12
            rowSpacing = 14
            shelfCardWidth = 152
            return
        }

        switch width {
        case 1080...: columns = 5
        case 800...: columns = 4
        case 600...: columns = 3
        default: columns = 2
        }
        spacing = columns == 2 ? 12 : 20
        rowSpacing = spacing
        let available = width - 2 * sideMargin - CGFloat(columns - 1) * spacing
        shelfCardWidth = max(1, available / CGFloat(columns))
    }
}
