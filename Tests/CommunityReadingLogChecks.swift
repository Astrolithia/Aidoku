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
        print("Reading log: midnight, year boundary, DST, focus, pauses, ranking and persistence passed")
    }
}
