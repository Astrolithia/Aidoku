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
                .frame(minWidth: 440, idealWidth: 520, minHeight: 520, idealHeight: 720)
                #endif
        }
    }
}

struct CommunityReadingStatisticsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var meter = CommunityReadingMeter.shared
    @AppStorage(CommunityReadingMeter.enabledKey) private var enabled = true
    @State private var monthOffset = 0
    @State private var selected: Int?
    @State private var confirmingClear = false
    private let calendar = CommunityReadingLog.calendar
    private var log: CommunityReadingLog { meter.log }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: Date.now, by: 60)) { timeline in
                let today = calendar.startOfDay(for: timeline.date)
                let current = calendar.dateInterval(of: .month, for: today)?.start ?? today
                let month = calendar.date(byAdding: .month, value: monthOffset, to: current) ?? current
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let error = meter.error { Text(error).foregroundStyle(.red) }
                        HStack(alignment: .top) {
                            figure("今日", duration(log.seconds(on: key(today))))
                            figure("累计阅读", duration(log.total))
                            figure("阅读天数", "\(log.days.count) 天")
                        }
                        .panel()
                        trend(today)
                        calendarPanel(month: month, today: today)
                        ranking(month: month)
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("记录阅读时长", isOn: $enabled)
                            Text("仅统计本机阅读器在前台显示内容的时间，包括停留在同一页的时间。不会从历史记录推算，也不参与同步或备份。")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("清除阅读统计", role: .destructive) { confirmingClear = true }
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
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .confirmationDialog("清除本机全部阅读统计？", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("清除统计", role: .destructive) { meter.clear(); selected = nil; monthOffset = 0 }
                Button("取消", role: .cancel) {}
            } message: { Text("此操作无法撤销，不影响阅读历史、书库与进度。") }
        }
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
