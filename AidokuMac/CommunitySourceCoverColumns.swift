import Foundation

nonisolated enum CommunitySourceCoverColumns: Equatable {
    case standard, compact, custom(Int)

    static let customRange = 1...15
    static let spacing: CGFloat = 10
    static let minimumCustomWidth: CGFloat = 64
    static let defaultValue = 0 // Keep the existing adaptive grid on upgrade.
    static let menuChoices = [Self.standard, Self.compact] + customRange.map(Self.custom)

    init(storedValue: Int) {
        switch storedValue {
        case -1: self = .standard
        case Self.customRange: self = .custom(storedValue)
        default: self = .compact
        }
    }

    var storedValue: Int {
        switch self {
        case .standard: -1
        case .compact: Self.defaultValue
        case .custom(let count): count
        }
    }

    var title: String {
        switch self {
        case .standard: "标准（自动）"
        case .compact: "紧凑（自动）"
        case .custom(let count): "每行 \(count) 个"
        }
    }

    /// Keep the requested count saved even when a narrow window has to show fewer covers.
    func customCount(in availableWidth: CGFloat) -> Int? {
        guard case .custom(let count) = self else { return nil }
        let requested = min(max(count, Self.customRange.lowerBound), Self.customRange.upperBound)
        guard availableWidth.isFinite, availableWidth > 0 else { return 1 }
        let fitting = ((availableWidth + Self.spacing) / (Self.minimumCustomWidth + Self.spacing)).rounded(.down)
        return Int(min(CGFloat(requested), max(1, fitting)))
    }
}
