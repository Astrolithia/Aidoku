import SwiftUI

struct CommunityStatisticsButton: View {
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            Label("阅读统计", systemImage: "chart.bar.fill")
        }
        .sheet(isPresented: $presented) {
            CommunityReadingStatisticsView()
                #if os(macOS)
                .frame(minWidth: 500, idealWidth: 580, minHeight: 560, idealHeight: 740)
                #endif
        }
    }
}

struct CommunityReadingStatisticsView: View {
    private enum Mode: String, CaseIterable {
        case overview
        case annual

        var title: String {
            switch self {
            case .overview: "概览与月历"
            case .annual: "热力图与年度回顾"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var meter = CommunityReadingMeter.shared
    @AppStorage(CommunityReadingMeter.enabledKey) private var enabled = true
    @State private var mode: Mode = .overview
    @State private var monthOffset = 0
    @State private var selected: Int?
    @State private var selectedYear: Int?
    @State private var selectedHeatmapDay: Int?
    @State private var confirmingClear = false
    private let calendar = CommunityReadingLog.calendar
    private var log: CommunityReadingLog { meter.log }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: Date.now, by: 60)) { timeline in
                let today = calendar.startOfDay(for: timeline.date)
                let current = calendar.dateInterval(of: .month, for: today)?.start ?? today
                let month = calendar.date(byAdding: .month, value: monthOffset, to: current) ?? current
                let years = log.availableYears(including: today, in: calendar)
                let activeYear = selectedYear.flatMap { years.contains($0) ? $0 : nil } ?? years.first ?? calendar.component(.year, from: today)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let error = meter.error { Text(error).foregroundStyle(.red) }
                        modeSwitcher

                        if mode == .overview {
                            HStack(alignment: .top) {
                                figure("今日", duration(log.seconds(on: key(today))))
                                figure("累计阅读", duration(log.total))
                                figure("阅读天数", "\(log.days.count) 天")
                            }
                            .panel()
                            trend(today)
                            calendarPanel(month: month, today: today)
                            ranking(month: month)
                        } else {
                            annualReviewContent(year: activeYear, years: years, today: today)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("记录阅读时长", isOn: $enabled)
                            Text("仅统计本机阅读器在前台显示内容的时间，包括停留在同一页的时间。不会从历史记录推算，也不参与同步或备份。")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("清除阅读统计", role: .destructive) { confirmingClear = true }
                                #if os(macOS)
                                .font(.callout)
                                .frame(minHeight: 32)
                                .buttonStyle(.glass)
                                #endif
                        }
                        .panel()
                    }
                    .padding(16)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
                }
            }
            .background(.quaternary.opacity(0.4))
            .navigationTitle("阅读统计")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        #if os(macOS)
                        .font(.callout)
                        .frame(minHeight: 32)
                        .buttonStyle(.glass)
                        #endif
                }
            }
            .confirmationDialog("清除本机全部阅读统计？", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("清除统计", role: .destructive) {
                    meter.clear()
                    selected = nil
                    selectedHeatmapDay = nil
                    monthOffset = 0
                }
                Button("取消", role: .cancel) {}
            } message: { Text("此操作无法撤销，不影响阅读历史、书库与进度。") }
        }
    }

    @ViewBuilder
    private var modeSwitcher: some View {
        #if os(macOS)
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(Mode.allCases, id: \.self) { item in
                    Button(item.title) { mode = item }
                        .font(.callout)
                        .frame(minHeight: 32)
                        .buttonStyle(.glass)
                        .tint(mode == item ? .accentColor : nil)
                }
                Spacer()
            }
        }
        #else
        Picker("统计视图", selection: $mode) {
            ForEach(Mode.allCases, id: \.self) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)
        #endif
    }

    @ViewBuilder
    private func annualReviewContent(year: Int, years: [Int], today: Date) -> some View {
        let review = log.annualReview(year: year, today: today, in: calendar)
        let weeks = log.yearHeatmap(year: year, in: calendar)
        let yearIndex = years.firstIndex(of: year) ?? 0
        let canGoOlder = yearIndex + 1 < years.count
        let canGoNewer = yearIndex > 0

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button {
                    selectedYear = years[yearIndex + 1]
                    selectedHeatmapDay = nil
                } label: {
                    Image(systemName: "chevron.left").frame(width: 32, height: 32)
                }
                #if os(macOS)
                .buttonStyle(.glass)
                #endif
                .disabled(!canGoOlder)
                .accessibilityLabel("上一年")

                Spacer()
                VStack(spacing: 2) {
                    Text("\(String(year)) 年度回顾").font(.headline)
                    Text("基于本机实际前台阅读时长").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()

                Button {
                    selectedYear = years[yearIndex - 1]
                    selectedHeatmapDay = nil
                } label: {
                    Image(systemName: "chevron.right").frame(width: 32, height: 32)
                }
                #if os(macOS)
                .buttonStyle(.glass)
                #endif
                .disabled(!canGoNewer)
                .accessibilityLabel("下一年")
            }

            HStack(alignment: .top) {
                figure("年度总计", duration(review.totalSeconds))
                figure("活跃天数", "\(review.activeDays) 天")
                figure("最长连续", "\(review.longestStreak) 天")
                if year == calendar.component(.year, from: today) {
                    figure("当前连续", "\(review.currentStreak) 天")
                }
            }

            if let busiest = review.busiestDay {
                HStack(spacing: 12) {
                    Label("最投入的一天：\(formattedDay(busiest.day))（\(duration(busiest.seconds))）", systemImage: "flame.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            if let month = review.busiestMonth {
                Label("阅读最多的月份：\(month.month) 月（\(duration(month.seconds))）", systemImage: "calendar")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .panel()

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(String(year)) 全年热力图").font(.headline)
                Spacer()
                HStack(spacing: 4) {
                    Text("少").font(.caption2).foregroundStyle(.secondary)
                    ForEach(0..<5, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(heatmapColor(level: level))
                            .frame(width: 10, height: 10)
                    }
                    Text("多").font(.caption2).foregroundStyle(.secondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 3) {
                    VStack(spacing: 3) {
                        ForEach(["一", "", "三", "", "五", "", "日"], id: \.self) { label in
                            Text(label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 14, height: 12)
                        }
                    }
                    ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: 3) {
                            ForEach(week) { cell in
                                if cell.day == 0 {
                                    Color.clear.frame(width: 12, height: 12)
                                } else {
                                    Button {
                                        selectedHeatmapDay = selectedHeatmapDay == cell.day ? nil : cell.day
                                    } label: {
                                        RoundedRectangle(cornerRadius: 2.5)
                                            .fill(heatmapColor(level: cell.level))
                                            .frame(width: 12, height: 12)
                                            .overlay {
                                                if selectedHeatmapDay == cell.day {
                                                    RoundedRectangle(cornerRadius: 2.5)
                                                        .stroke(Color.primary, lineWidth: 1.5)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(formattedDay(cell.day))，\(duration(cell.seconds))")
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if let day = selectedHeatmapDay, day / 10000 == year {
                HStack {
                    Text("\(formattedDay(day))：\(duration(log.seconds(on: day)))")
                        .font(.callout.monospacedDigit())
                    Spacer()
                    Button("查看全年") { selectedHeatmapDay = nil }
                        #if os(macOS)
                        .font(.callout)
                        .frame(minHeight: 32)
                        .buttonStyle(.glass)
                        #endif
                }
            }
        }
        .panel()

        monthlyDistributionPanel(year: year, monthlyTotals: review.monthlyTotals)

        let selectedDayForYear = selectedHeatmapDay.flatMap { $0 / 10000 == year ? $0 : nil }
        let items = selectedDayForYear.map { log.ranking(year: year, selectedDay: $0) } ?? review.topWorks
        VStack(alignment: .leading, spacing: 12) {
            Text(selectedDayForYear.map { "\(formattedDay($0)) 作品排行" } ?? "\(String(year)) 年度作品排行")
                .font(.headline)
            if items.isEmpty {
                Text("这段时间还没有阅读记录。").foregroundStyle(.secondary).font(.subheadline)
            }
            ForEach(Array(items.prefix(10).enumerated()), id: \.element.id) { index, item in
                HStack {
                    Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: 22)
                    Text(item.title).lineLimit(2)
                    Spacer()
                    Text(duration(item.seconds)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .panel()
    }

    private func monthlyDistributionPanel(year: Int, monthlyTotals: [TimeInterval]) -> some View {
        let peak = max(1, monthlyTotals.max() ?? 0)
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(String(year)) 各月分布").font(.headline)
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<12, id: \.self) { index in
                    let secs = monthlyTotals[index]
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(secs == 0 ? Color.secondary.opacity(0.15) : Color.accentColor.opacity(0.75))
                            .frame(maxWidth: 26)
                            .frame(height: max(3, 64 * secs / peak))
                        Text("\(index + 1)月")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(index + 1) 月，\(duration(secs))")
                }
            }
        }
        .panel()
    }

    private func heatmapColor(level: Int) -> Color {
        switch level {
        case 0: Color.secondary.opacity(0.14)
        case 1: Color.accentColor.opacity(0.28)
        case 2: Color.accentColor.opacity(0.50)
        case 3: Color.accentColor.opacity(0.74)
        default: Color.accentColor
        }
    }

    private func formattedDay(_ day: Int) -> String {
        let year = day / 10000
        let month = (day / 100) % 100
        let d = day % 100
        return "\(year) 年 \(month) 月 \(d) 日"
    }

    private func key(_ date: Date) -> Int { CommunityReadingLog.day(date, in: calendar) }
    private func duration(_ value: TimeInterval) -> String {
        let seconds = Int(value)
        if seconds < 60 { return value > 0 && seconds == 0 ? "<1 秒" : "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分" }
        let minutes = seconds / 60 % 60
        return minutes == 0 ? "\(seconds / 3600) 小时" : "\(seconds / 3600) 时 \(minutes) 分"
    }

    private func figure(_ label: String, _ value: String) -> some View {
        VStack(spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity)
    }

    private func trend(_ today: Date) -> some View {
        let dates = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let peak = max(1, dates.map { log.seconds(on: key($0)) }.max() ?? 0)
        return VStack(alignment: .leading, spacing: 12) {
            Text("近七天").font(.headline)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(dates, id: \.self) { date in
                    let seconds = log.seconds(on: key(date))
                    VStack(spacing: 5) {
                        Text(seconds == 0 ? "–" : duration(seconds)).lineLimit(1).minimumScaleFactor(0.55)
                        RoundedRectangle(cornerRadius: 5)
                            .fill(seconds == 0 ? Color.secondary.opacity(0.15) : Color.accentColor.opacity(date == today ? 1 : 0.55))
                            .frame(maxWidth: 34).frame(height: max(3, 72 * seconds / peak))
                        Text(date == today ? "今天" : "\(calendar.component(.day, from: date)) 日").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption2.monospacedDigit())
        }
        .panel()
    }

    private func calendarPanel(month: Date, today: Date) -> some View {
        let monthKey = key(month) / 100
        let first = (calendar.component(.weekday, from: month) + 5) % 7
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let total = log.days.keys.filter { $0 / 100 == monthKey }.reduce(0.0) { $0 + log.seconds(on: $1) }
        return VStack(spacing: 10) {
            HStack {
                Button { monthOffset -= 1; selected = nil } label: {
                    Image(systemName: "chevron.left").frame(width: 32, height: 32)
                }.accessibilityLabel("上个月")
                Spacer()
                VStack {
                    Text(month.formatted(.dateTime.year().month(.wide))).font(.headline)
                    Text("合计 \(duration(total))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { monthOffset += 1; selected = nil } label: {
                    Image(systemName: "chevron.right").frame(width: 32, height: 32)
                }.disabled(monthOffset == 0).accessibilityLabel("下个月")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                ForEach(0..<first, id: \.self) { _ in Color.clear.frame(height: 1) }
                ForEach(0..<count, id: \.self) { offset in
                    let day = monthKey * 100 + offset + 1
                    let seconds = log.seconds(on: day)
                    Button { selected = selected == day ? nil : day } label: {
                        Text("\(offset + 1)").font(.callout.monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 33)
                            .background(Color.accentColor.opacity(seconds == 0 ? 0 : min(0.48, 0.12 + seconds / 7200)), in: .rect(cornerRadius: 8))
                            .overlay { if selected == day { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 2) } }
                            .contentShape(Rectangle())
                    }
                    .disabled(day > key(today))
                    .accessibilityLabel("\(offset + 1) 日，\(duration(seconds))")
                }
            }
        }
        .buttonStyle(.plain)
        .panel()
    }

    private func ranking(month: Date) -> some View {
        let monthKey = key(month) / 100
        let day = selected.flatMap { $0 / 100 == monthKey ? $0 : nil }
        let items = log.ranking(month: monthKey, selectedDay: day)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(day.map { "\($0 % 100) 日作品排行" } ?? "月度作品排行").font(.headline)
                Spacer()
                if let day { Button("\(duration(log.seconds(on: day))) · 查看整月") { selected = nil }.font(.caption) }
            }
            if items.isEmpty {
                Text("这段时间还没有阅读记录。").foregroundStyle(.secondary).font(.subheadline)
            }
            ForEach(Array(items.prefix(10).enumerated()), id: \.element.id) { index, item in
                HStack {
                    Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: 20)
                    Text(item.title).lineLimit(2)
                    Spacer()
                    Text(duration(item.seconds)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .panel()
    }
}

private extension View {
    func panel() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading).background(.background, in: .rect(cornerRadius: 18))
    }
}
