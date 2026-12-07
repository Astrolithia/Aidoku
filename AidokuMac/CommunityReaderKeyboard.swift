import SwiftUI

enum CommunityReaderKeyboard {
    enum Motion {
        case left
        case right
        case up
        case down
        case screenUp
        case screenDown
    }

    static let scrollKeys: Set<KeyEquivalent> = [.upArrow, .downArrow, .space]
    static let pageKeys: Set<KeyEquivalent> = scrollKeys.union([.leftArrow, .rightArrow])

    static func motion(for press: KeyPress) -> Motion? {
        guard press.modifiers.intersection([.control, .command, .option]).isEmpty else {
            return nil
        }

        let shifted = press.modifiers.contains(.shift)
        if press.key == .space { return shifted ? .screenUp : .screenDown }
        guard !shifted else { return nil }

        switch press.key {
        case .leftArrow: return .left
        case .rightArrow: return .right
        case .upArrow: return .up
        case .downArrow: return .down
        default: return nil
        }
    }
}
