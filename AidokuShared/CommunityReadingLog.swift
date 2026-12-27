import Foundation

/// Keep local calendar days, not a list of timestamped reading sessions. Travelling
/// doesn't move yesterday's reading to a different date. No chapter text or covers.
nonisolated struct CommunityReadingLog: Codable, Equatable {
    struct Work: Hashable, Codable {
        let sourceID: String
        let mangaKey: String
    }
    struct Rank: Identifiable {
        let id: Work
        let title: String
        let seconds: TimeInterval
    }
    private(set) var days: [Int: [Work: TimeInterval]] = [:]
    private var titles: [Work: String] = [:]

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func day(_ date: Date, in calendar: Calendar) -> Int {
        let ymd = calendar.dateComponents([.year, .month, .day], from: date)
        return (ymd.year ?? 0) * 10000 + (ymd.month ?? 0) * 100 + (ymd.day ?? 0)
    }

    mutating func record(work: Work, title: String, from start: Date, to end: Date, calendar: Calendar) {
        // A suspended process or wall-clock jump is not evidence of reading.
        guard start < end, end.timeIntervalSince(start) <= 45 else { return }
        var cursor = start
        while cursor < end, let boundary = calendar.dateInterval(of: .day, for: cursor)?.end, boundary > cursor {
            let stop = min(end, boundary)
            days[Self.day(cursor, in: calendar), default: [:]][work, default: 0] += stop.timeIntervalSince(cursor)
            titles[work] = title
            cursor = stop
        }
    }

    func seconds(on day: Int) -> TimeInterval { days[day]?.values.reduce(0, +) ?? 0 }
    var total: TimeInterval { days.values.reduce(0) { $0 + $1.values.reduce(0, +) } }

    func ranking(month: Int, selectedDay: Int?) -> [Rank] {
        var totals: [Work: TimeInterval] = [:]
        for (day, books) in days where day / 100 == month && (selectedDay == nil || selectedDay == day) {
            for (work, seconds) in books { totals[work, default: 0] += seconds }
        }
        return totals.map { Rank(id: $0.key, title: titles[$0.key] ?? "未命名作品", seconds: $0.value) }
            .sorted {
                if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
                return ($0.title, $0.id.sourceID, $0.id.mangaKey) < ($1.title, $1.id.sourceID, $1.id.mangaKey)
            }
    }
}

/// Only the most recently active visible reader owns the clock, including when
/// two iPad windows are visible. A late disappearance cannot stop another reader.
nonisolated struct CommunityReadingClock {
    private struct Reader {
        let id: UUID
        let work: CommunityReadingLog.Work
        let title: String
    }
    private var readers: [Reader] = []
    private var last: Date?
    var active: Bool { !readers.isEmpty }

    mutating func show(_ id: UUID, work: CommunityReadingLog.Work, title: String) {
        hide(id)
        readers.append(Reader(id: id, work: work, title: title))
    }
    mutating func hide(_ id: UUID) { readers.removeAll { $0.id == id } }

    mutating func resetSample(at now: Date) { last = now }

    mutating func sample(at now: Date, into log: inout CommunityReadingLog, calendar: Calendar) {
        defer { last = now }
        guard let reader = readers.last, let last else { return }
        log.record(work: reader.work, title: reader.title, from: last, to: now, calendar: calendar)
    }
}
