import Foundation

/// Keep local calendar days, not a list of timestamped reading sessions. Travelling
/// doesn't move yesterday's reading to a different date. No chapter text or covers.
nonisolated struct CommunityReadingLog: Codable, Equatable {
    struct Work: Hashable, Codable {
        let sourceID: String
        let mangaKey: String
    }
    struct Rank: Identifiable, Equatable, Sendable {
        let id: Work
        let title: String
        let seconds: TimeInterval
    }
    struct DayPeak: Equatable, Sendable {
        let day: Int
        let seconds: TimeInterval
    }
    struct MonthPeak: Equatable, Sendable {
        let month: Int
        let seconds: TimeInterval
    }
    struct AnnualReview: Equatable, Sendable {
        let year: Int
        let totalSeconds: TimeInterval
        let activeDays: Int
        let longestStreak: Int
        let currentStreak: Int
        let busiestDay: DayPeak?
        let busiestMonth: MonthPeak?
        let monthlyTotals: [TimeInterval]
        let topWorks: [Rank]
    }
    struct HeatmapCell: Equatable, Sendable, Identifiable {
        let id: Int
        let day: Int
        let seconds: TimeInterval
        let level: Int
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

    func availableYears(including today: Date, in calendar: Calendar) -> [Int] {
        var years = Set(days.keys.map { $0 / 10000 }.filter { $0 > 0 })
        years.insert(calendar.component(.year, from: today))
        return years.sorted(by: >)
    }

    func ranking(month: Int, selectedDay: Int?) -> [Rank] {
        var totals: [Work: TimeInterval] = [:]
        for (day, books) in days where day / 100 == month && (selectedDay == nil || selectedDay == day) {
            for (work, seconds) in books { totals[work, default: 0] += seconds }
        }
        return sortedRanks(from: totals)
    }

    func ranking(year: Int, selectedDay: Int? = nil) -> [Rank] {
        var totals: [Work: TimeInterval] = [:]
        for (day, books) in days where day / 10000 == year && (selectedDay == nil || selectedDay == day) {
            for (work, seconds) in books { totals[work, default: 0] += seconds }
        }
        return sortedRanks(from: totals)
    }

    private func sortedRanks(from totals: [Work: TimeInterval]) -> [Rank] {
        totals.map { Rank(id: $0.key, title: titles[$0.key] ?? "未命名作品", seconds: $0.value) }
            .sorted {
                if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
                return ($0.title, $0.id.sourceID, $0.id.mangaKey) < ($1.title, $1.id.sourceID, $1.id.mangaKey)
            }
    }

    static func heatmapLevel(for seconds: TimeInterval) -> Int {
        if seconds <= 0 { return 0 }
        if seconds < 15 * 60 { return 1 }
        if seconds < 45 * 60 { return 2 }
        if seconds < 90 * 60 { return 3 }
        return 4
    }

    /// 52/53 week columns (Monday = row 0 ... Sunday = row 6) covering every calendar day of `year`.
    func yearHeatmap(year: Int, in calendar: Calendar) -> [[HeatmapCell]] {
        guard let jan1 = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let nextJan1 = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else {
            return []
        }
        let leadingPad = (calendar.component(.weekday, from: jan1) + 5) % 7
        var flat: [HeatmapCell] = (0..<leadingPad).map {
            HeatmapCell(id: -($0 + 1), day: 0, seconds: 0, level: 0)
        }
        var cursor = jan1
        while cursor < nextJan1 {
            let dayKey = Self.day(cursor, in: calendar)
            let secs = seconds(on: dayKey)
            flat.append(HeatmapCell(id: dayKey, day: dayKey, seconds: secs, level: Self.heatmapLevel(for: secs)))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        let remainder = flat.count % 7
        if remainder != 0 {
            let trailing = 7 - remainder
            for i in 0..<trailing {
                flat.append(HeatmapCell(id: -(100 + i), day: 0, seconds: 0, level: 0))
            }
        }
        var weeks: [[HeatmapCell]] = []
        weeks.reserveCapacity(flat.count / 7)
        for start in stride(from: 0, to: flat.count, by: 7) {
            weeks.append(Array(flat[start..<min(start + 7, flat.count)]))
        }
        return weeks
    }

    func annualReview(year: Int, today: Date, in calendar: Calendar) -> AnnualReview {
        var totalSeconds: TimeInterval = 0
        var activeDays = 0
        var monthlyTotals = Array(repeating: TimeInterval(0), count: 12)
        var busiestDay: DayPeak?
        var activeDayKeys: Set<Int> = []

        for (day, books) in days where day / 10000 == year {
            let secs = books.values.reduce(0, +)
            guard secs > 0 else { continue }
            totalSeconds += secs
            activeDays += 1
            activeDayKeys.insert(day)
            let monthIndex = (day / 100 % 100) - 1
            if (0..<12).contains(monthIndex) {
                monthlyTotals[monthIndex] += secs
            }
            if let existing = busiestDay {
                if secs > existing.seconds || (secs == existing.seconds && day > existing.day) {
                    busiestDay = DayPeak(day: day, seconds: secs)
                }
            } else {
                busiestDay = DayPeak(day: day, seconds: secs)
            }
        }

        var busiestMonth: MonthPeak?
        for (index, secs) in monthlyTotals.enumerated() where secs > 0 {
            if busiestMonth == nil || secs > busiestMonth!.seconds {
                busiestMonth = MonthPeak(month: index + 1, seconds: secs)
            }
        }

        var longestStreak = 0
        var run = 0
        if let jan1 = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
           let nextJan1 = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) {
            var cursor = jan1
            while cursor < nextJan1 {
                if activeDayKeys.contains(Self.day(cursor, in: calendar)) {
                    run += 1
                    if run > longestStreak { longestStreak = run }
                } else {
                    run = 0
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
                cursor = next
            }
        }

        var currentStreak = 0
        let todayYear = calendar.component(.year, from: today)
        if year == todayYear {
            let todayStart = calendar.startOfDay(for: today)
            let todayKey = Self.day(todayStart, in: calendar)
            var cursor: Date? = if activeDayKeys.contains(todayKey) {
                todayStart
            } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart),
                      calendar.component(.year, from: yesterday) == year,
                      activeDayKeys.contains(Self.day(yesterday, in: calendar)) {
                yesterday
            } else {
                nil
            }
            while let date = cursor, calendar.component(.year, from: date) == year,
                  activeDayKeys.contains(Self.day(date, in: calendar)) {
                currentStreak += 1
                cursor = calendar.date(byAdding: .day, value: -1, to: date)
            }
        }

        return AnnualReview(
            year: year,
            totalSeconds: totalSeconds,
            activeDays: activeDays,
            longestStreak: longestStreak,
            currentStreak: currentStreak,
            busiestDay: busiestDay,
            busiestMonth: busiestMonth,
            monthlyTotals: monthlyTotals,
            topWorks: ranking(year: year)
        )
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
