import Foundation

@main
struct CommunitySourceCoverColumnsChecks {
    static func main() throws {
        typealias Columns = CommunitySourceCoverColumns
        try expect(Columns(storedValue: Columns.defaultValue) == .compact
                   && Columns(storedValue: -7) == .compact && Columns(storedValue: 99) == .compact,
                   "existing readers and invalid saved values keep the familiar compact grid")
        try expect(Columns.standard.customCount(in: 900) == nil && Columns.compact.customCount(in: 900) == nil,
                   "the two presets use SwiftUI adaptive widths instead of fixed counts")
        try expect(Columns.menuChoices.count == 17 && Columns.menuChoices.allSatisfy { Columns(storedValue: $0.storedValue) == $0 },
                   "both presets and all 15 custom choices have distinct, persistent selections")
        let ten = Columns.custom(10)
        try expect(ten.customCount(in: 950) == 10 && ten.customCount(in: 2500) == 10,
                   "a custom grid never adds more columns than requested")
        try expect(ten.customCount(in: 285) == 3 && ten.customCount(in: 286) == 4,
                   "the size guard accounts for the horizontal gaps and protects cover legibility")
        try expect(ten.storedValue == 10 && ten.customCount(in: 950) == 10,
                   "narrowing the window does not overwrite the saved column count")
        try expect(Columns.custom(15).customCount(in: 1100) == 15
                   && ten.customCount(in: 0) == 1 && ten.customCount(in: .infinity) == 1,
                   "wide windows can use the largest setting and transient geometry stays safe")
        print("Community source cover column checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
