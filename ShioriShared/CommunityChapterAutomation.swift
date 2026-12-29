import Combine
import Foundation
import UserNotifications
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/// One instance per library, shared by every window. Preferences and scheduling
/// are local to this device, never part of a backup or WebDAV merge.
@MainActor
final class CommunityChapterAutomation: ObservableObject {
    private typealias ID = CommunityLibraryEntry.ID
    private typealias Schedule = CommunityChapterSchedule<ID>
    private static let hoursKey = "library.community.intervalHours"
    private static let scheduleKey = "library.community.chapterSchedule"
    private static let notificationKey = "library.community.chapterNotifications"
    private let presenter = ChapterNotificationPresenter()
    private var schedule = Schedule()
    private var running: Task<Bool, Never>?
    private var timer: Task<Void, Never>?
    private var generation = UUID()
    @Published private(set) var mode: Int
    @Published private(set) var notifications = UserDefaults.standard.bool(forKey: notificationKey)
    @Published private(set) var requesting = false
    @Published private(set) var notificationNote: String?
    @Published private(set) var schedulingNote: String?
    @Published private(set) var nextCheck: Date?

    init() {
        let hours = UserDefaults.standard.integer(forKey: Self.hoursKey)
        mode = [6, 12, 24].contains(hours) ? hours : (CommunityLibraryStartupCheck.isEnabled ? -1 : 0)
        if mode > 0, let data = UserDefaults.standard.data(forKey: Self.scheduleKey),
           let saved = try? JSONDecoder().decode(Schedule.self, from: data) {
            schedule = saved
            nextCheck = saved.due
        }
    }

    func setMode(_ value: Int, library: CommunityLibrary, updates: CommunityLibraryUpdates) {
        guard value != mode else { return }
        generation = UUID()
        timer?.cancel()
        running?.cancel()
        updates.cancelStartupCheck()
        mode = value
        UserDefaults.standard.set(value == -1, forKey: CommunityLibraryStartupCheck.enabledKey)
        UserDefaults.standard.set(max(0, value), forKey: Self.hoursKey)
        schedule = Schedule()
        UserDefaults.standard.removeObject(forKey: Self.scheduleKey)
        nextCheck = nil
        schedulingNote = nil
        if value == 0 { disableNotifications() }
        #if os(iOS)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        #endif
        activate(library: library, updates: updates)
    }

    func activate(library: CommunityLibrary, updates: CommunityLibraryUpdates) {
        guard mode > 0, running == nil else { return }
        #if os(iOS)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        if schedule.due <= .now {
            start(library: library, updates: updates, background: false)
        } else {
            arm(at: schedule.due, library: library, updates: updates)
        }
    }

    private func saveAndArm(library: CommunityLibrary, updates: CommunityLibraryUpdates) {
        UserDefaults.standard.set(try? JSONEncoder().encode(schedule), forKey: Self.scheduleKey)
        arm(at: schedule.due, library: library, updates: updates)
    }

    // A full manual sweep supersedes the pending one. Retrying by hand consumes
    // those pending retries, but doesn't postpone unrelated work.
    func didCheckManually(_ ids: [CommunityLibraryEntry.ID], failures: [CommunityLibraryEntry.ID], retry: Bool,
                          library: CommunityLibrary, updates: CommunityLibraryUpdates) {
        guard mode > 0 else { return }
        if retry {
            schedule.manualRetry(Set(ids), now: .now, hours: mode)
        } else {
            schedule = Schedule()
            _ = schedule.targets(live: ids, now: .now, batchID: updates.latestChapterCheckID)
            schedule.finish(processed: ids.count, failed: Set(failures), now: .now, hours: mode)
        }
        saveAndArm(library: library, updates: updates)
    }

    @discardableResult
    private func start(library: CommunityLibrary, updates: CommunityLibraryUpdates, background: Bool) -> Task<Bool, Never>? {
        guard mode > 0, running == nil else { return nil }
        let token = generation
        timer?.cancel()
        // Reserve another opportunity before I/O, including on abrupt expiration.
        arm(at: max(schedule.due, Date.now.addingTimeInterval(15 * 60)), library: library, updates: updates)
        running = Task(priority: .utility) { [self] in
            defer {
                running = nil
                if token != generation { activate(library: library, updates: updates) }
            }
            guard !Task.isCancelled, token == generation, .now >= schedule.due,
                  updates.canRefresh, library.loadError == nil, !library.entries.isEmpty else { return false }
            var plan = schedule
            let live = Dictionary(library.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let entries = plan.targets(live: library.entries.map(\.id), now: .now).compactMap { live[$0] }
            var count = 0
            if !entries.isEmpty {
                let deadline = background ? ContinuousClock.now.advanced(by: .seconds(15)) : nil
                guard let processed = await updates.scheduledCheck(entries, library: library, batch: plan.batch,
                                                                   deadline: deadline), token == generation else { return false }
                count = processed
            }
            let failures = Set(updates.chapterCheckFailures.map(\.id))
            plan.finish(processed: count, failed: failures, now: .now, hours: mode)
            schedule = plan
            saveAndArm(library: library, updates: updates)
            return count == 0 || failures.intersection(entries.prefix(count).map(\.id)).count < count
        }
        return running
    }

    private func arm(at date: Date, library: CommunityLibrary, updates: CommunityLibraryUpdates) {
        timer?.cancel()
        nextCheck = date
        #if os(iOS)
        if registered {
            let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
            request.earliestBeginDate = date
            do {
                try BGTaskScheduler.shared.submit(request)
                schedulingNote = UIApplication.shared.backgroundRefreshStatus == .available ? nil : "系统后台刷新不可用，将在使用 App 时补查。"
            } catch {
                schedulingNote = "系统未安排后台刷新，将在使用 App 时补查。"
            }
        } else {
            schedulingNote = "无法注册后台刷新，将在使用 App 时补查。"
        }
        #endif
        timer = Task { [weak self, weak library, weak updates] in
            do { try await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow))) } catch { return }
            guard let self, let library, let updates, !Task.isCancelled else { return }
            self.activate(library: library, updates: updates)
        }
    }

    #if os(iOS)
    private static let identifier = "com.astrolithia.ShioriMobile.chapters"
    private var registered = false

    func register(library: CommunityLibrary, updates: CommunityLibraryUpdates) {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let job = self.start(library: library, updates: updates, background: true) else {
                    task.setTaskCompleted(success: false)
                    return
                }
                let grant = BackgroundGrant(task)
                task.expirationHandler = {
                    job.cancel()
                    Task { @MainActor in grant.finish(false) }
                }
                Task { @MainActor in grant.finish(await job.value && !job.isCancelled) }
            }
        }
    }

    @MainActor
    private final class BackgroundGrant {
        var task: BGTask?
        init(_ task: BGTask) { self.task = task }
        func finish(_ success: Bool) {
            task?.setTaskCompleted(success: success)
            task = nil
        }
    }
    #endif

    private func disableNotifications() {
        notifications = false
        UserDefaults.standard.set(false, forKey: Self.notificationKey)
        notificationNote = nil
    }

    func setNotifications(_ enabled: Bool) async {
        guard enabled else { disableNotifications(); return }
        guard mode != 0, !requesting else { return }
        requesting = true
        defer { requesting = false }
        let token = generation
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            guard generation == token else { return }
            notifications = allowed
            UserDefaults.standard.set(allowed, forKey: Self.notificationKey)
            notificationNote = allowed ? nil : "通知未获授权，请在系统设置中允许 Shiori 发送通知。"
        } catch {
            if generation == token { notificationNote = "无法申请通知权限，请稍后重试。" }
        }
    }

    func checkPermission() async {
        guard notifications else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if notifications && settings.authorizationStatus == .denied {
            disableNotifications()
            notificationNote = "通知已被系统关闭，请在系统设置中允许 Shiori 发送通知。"
        }
    }

    func notify(works: Int, chapters: Int) async {
        guard notifications, mode != 0, chapters > 0, !Task.isCancelled else { return }
        await checkPermission()
        guard notifications, !Task.isCancelled else { return }
        let content = UNMutableNotificationContent()
        content.title = "书库有新章节"
        content.body = "\(works) 本收藏更新了 \(chapters) 话。打开书库查看。"
        content.sound = .default
        do {
            let center = UNUserNotificationCenter.current()
            if center.delegate == nil { center.delegate = presenter }
            try await center.add(.init(identifier: "chapters." + UUID().uuidString, content: content, trigger: nil))
            notificationNote = nil
        } catch {
            if notifications { notificationNote = "系统未能发送通知，新章已保留在书库。" }
        }
    }
}

// Launch checks usually finish in the foreground, where the system otherwise suppresses alerts.
private nonisolated final class ChapterNotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    // Both targets enable C++ interoperability. Xcode 27 imports this ObjC block's options as Int.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (Int) -> Void) {
        let options: UNNotificationPresentationOptions = notification.request.identifier.hasPrefix("chapters.") ? [.banner, .list] : []
        completionHandler(Int(options.rawValue))
    }
}
