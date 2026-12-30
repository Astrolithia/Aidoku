import Foundation

@main
struct CommunityReadingLogChecks {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 50))!
        let a = CommunityReadingLog.Work(sourceID: "online", mangaKey: "same")
        let b = CommunityReadingLog.Work(sourceID: "local", mangaKey: "same")
        let first = UUID(), second = UUID()
        var clock = CommunityReadingClock()
        var log = CommunityReadingLog()
        func tick(_ seconds: Double) {
            clock.sample(at: start.addingTimeInterval(seconds), into: &log, calendar: calendar)
        }
        tick(0)
        clock.show(first, work: a, title: "甲")
        tick(20)
        precondition(log.seconds(on: 20261231) == 10 && log.seconds(on: 20270101) == 10)
        clock.show(second, work: b, title: "乙")
        tick(35)
        clock.hide(first)
        tick(40)
        clock.hide(second)
        tick(75)
        precondition(log.total == 40 && !clock.active)
        let january = log.ranking(month: 202701, selectedDay: nil)
        precondition(january.map(\.id) == [b, a] && january.map(\.seconds) == [20, 10])
        precondition(log.ranking(month: 202612, selectedDay: 20261231).first?.title == "甲")
        precondition(log.ranking(month: 202701, selectedDay: 20270102).isEmpty)
        clock.show(first, work: a, title: "甲")
        tick(8000) // suspension
        tick(7990) // clock change
        precondition(log.total == 40)
        clock.resetSample(at: start.addingTimeInterval(8000))
        tick(8002)
        precondition(log.total == 42)
        let restored = try JSONDecoder().decode(CommunityReadingLog.self, from: JSONEncoder().encode(log))
        precondition(restored == log)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let transition = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 59, second: 55))!
        log.record(work: a, title: "甲", from: transition, to: transition.addingTimeInterval(15), calendar: calendar)
        precondition(log.seconds(on: 20260308) == 15)

        // Annual review, streak calculation, leap-year heatmap alignment, and empty year checks.
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var yearly = CommunityReadingLog()
        func addDay(_ y: Int, _ m: Int, _ d: Int, work: CommunityReadingLog.Work, title: String, minutes: Int) {
            var cursor = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 10, minute: 0))!
            for _ in 0..<(minutes * 2) {
                let next = cursor.addingTimeInterval(30)
                yearly.record(work: work, title: title, from: cursor, to: next, calendar: calendar)
                cursor = next
            }
        }
        // Leap year 2024: 3-day streak (Feb 28, Feb 29, Mar 1) and 2-day current streak (Mar 10, Mar 11)
        addDay(2024, 2, 28, work: a, title: "甲", minutes: 10) // level 1
        addDay(2024, 2, 29, work: a, title: "甲", minutes: 30) // level 2 (leap day!)
        addDay(2024, 3, 1, work: b, title: "乙", minutes: 60)  // level 3
        addDay(2024, 3, 10, work: b, title: "乙", minutes: 100) // level 4 (busiest day)
        addDay(2024, 3, 11, work: a, title: "甲", minutes: 20)
        let today2024 = calendar.date(from: DateComponents(year: 2024, month: 3, day: 12, hour: 9))! // yesterday was active -> current streak = 2
        let review = yearly.annualReview(year: 2024, today: today2024, in: calendar)
        precondition(review.year == 2024)
        precondition(review.activeDays == 5)
        precondition(Int(review.totalSeconds) == 220 * 60)
        precondition(review.longestStreak == 3)
        precondition(review.currentStreak == 2)
        precondition(review.busiestDay == .init(day: 20240310, seconds: 100 * 60))
        precondition(review.busiestMonth == .init(month: 3, seconds: 180 * 60))
        precondition(Int(review.monthlyTotals[1]) == 40 * 60 && Int(review.monthlyTotals[2]) == 180 * 60)
        precondition(review.topWorks.map(\.id) == [b, a])

        let heatmap2024 = yearly.yearHeatmap(year: 2024, in: calendar)
        let validDays2024 = heatmap2024.flatMap { $0 }.filter { $0.day > 0 }
        precondition(validDays2024.count == 366, "2024 leap year must have 366 heatmap cells")
        precondition(heatmap2024.allSatisfy { $0.count == 7 })
        precondition(validDays2024.first(where: { $0.day == 20240229 })?.level == 2)
        precondition(validDays2024.first(where: { $0.day == 20240310 })?.level == 4)

        let emptyReview = yearly.annualReview(year: 2025, today: today2024, in: calendar)
        precondition(emptyReview.activeDays == 0 && emptyReview.longestStreak == 0 && emptyReview.currentStreak == 0 && emptyReview.busiestDay == nil)
        precondition(yearly.availableYears(including: today2024, in: calendar) == [2024])
        print("Reading log: midnight, year boundary, DST, focus, pauses, ranking, annual review, heatmap and persistence passed")
    }
}
