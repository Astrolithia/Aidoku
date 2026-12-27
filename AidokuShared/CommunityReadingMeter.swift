import Combine
import CryptoKit
import SwiftUI

@MainActor
final class CommunityReadingMeter: ObservableObject {
    static let shared = CommunityReadingMeter()
    static let enabledKey = "reader.community.recordReadingTime"
    @Published private(set) var log = CommunityReadingLog()
    @Published private(set) var error: String?
    private var clock = CommunityReadingClock()
    private var timer: Task<Void, Never>?
    private var unreadable = false

    private static func file() throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("ReadingTime-v1.json")
    }

    private init() {
        do {
            log = try JSONDecoder().decode(CommunityReadingLog.self, from: Data(contentsOf: Self.file()))
        } catch let failure as CocoaError where failure.code == .fileReadNoSuchFile {
            // No reading time before the first session.
        } catch {
            unreadable = true
            self.error = "无法读取统计文件，已暂停写入，原文件未覆盖。"
        }
    }

    private func persist(_ value: CommunityReadingLog) throws {
        let file = try Self.file()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }

    func clear() {
        do {
            let empty = CommunityReadingLog()
            try persist(empty)
            log = empty
            unreadable = false
            error = nil
            clock.resetSample(at: .now)
        } catch { self.error = "清除失败，已保留原统计。" }
    }

    private func checkpoint() {
        guard !unreadable else { return }
        let active = clock.active
        clock.sample(at: .now, into: &log, calendar: CommunityReadingLog.calendar)
        guard active else { return }
        do {
            try persist(log)
            error = nil
        } catch { self.error = "统计尚未保存到本机，下次记录时会重试。" }
    }

    func update(_ id: UUID, work: CommunityReadingLog.Work?, title: String) {
        checkpoint()
        if let work {
            // A local book's reading key can contain an absolute file path.
            let key = Data(SHA256.hash(data: Data(work.mangaKey.utf8))).base64EncodedString()
            clock.show(id, work: .init(sourceID: work.sourceID, mangaKey: key), title: title)
        } else {
            clock.hide(id)
        }
        if !clock.active {
            timer?.cancel()
            timer = nil
        } else if timer == nil {
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.checkpoint()
                }
            }
        }
    }
}

struct CommunityReadingTime: ViewModifier {
    let sourceID: String
    let mangaKey: String
    let title: String
    let ready: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.appearsActive) private var focused
    @AppStorage(CommunityReadingMeter.enabledKey) private var enabled = true
    @State private var token = UUID()
    @State private var visible = false

    func body(content: Content) -> some View {
        let work = visible && enabled && ready && focused && phase == .active
            ? CommunityReadingLog.Work(sourceID: sourceID, mangaKey: mangaKey) : nil
        content
            .onAppear { visible = true }
            .onChange(of: work) { _, next in
                CommunityReadingMeter.shared.update(token, work: next, title: title)
            }
            .onDisappear {
                visible = false
                CommunityReadingMeter.shared.update(token, work: nil, title: title)
            }
    }
}
