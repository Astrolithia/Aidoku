import Combine
import LocalAuthentication
import SwiftUI
#if os(macOS)
import AppKit
#endif

@MainActor
final class CommunityPrivacy: ObservableObject {
    static let shared = CommunityPrivacy()
    @Published private(set) var state = CommunityLockState(enabled: UserDefaults.standard.bool(forKey: CommunityLockState.key))
    @Published private(set) var message: String?
    private var context: LAContext?

    private init() {}

    func lock() {
        guard state.pending != nil || (state.enabled && !state.locked) else { return }
        state.lock()
        context?.invalidate()
        context = nil
        message = nil
    }

    func authenticate(_ action: CommunityLockState.Action) {
        guard let id = state.begin(action) else { return }
        message = nil
        let context = LAContext()
        self.context = context
        let reason: String
        switch action {
        case .enable: reason = "验证身份以开启 Shiori 应用锁"
        case .disable: reason = "验证身份以关闭 Shiori 应用锁"
        case .unlock: reason = "验证身份以解锁 Shiori"
        }
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            state.finish(id, success: false)
            self.context = nil
            message = "系统身份验证不可用。请先在系统设置中配置设备密码，然后重试。"
            return
        }
        Task {
            defer { context.invalidate() }
            let passed: Bool
            do {
                passed = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            } catch { passed = false }
            guard state.finish(id, success: passed) else { return }
            self.context = nil
            guard passed else {
                message = "未通过身份验证，请重试。"
                return
            }
            if action != .unlock { UserDefaults.standard.set(state.enabled, forKey: CommunityLockState.key) }
            #if os(macOS)
            if action == .enable && !NSApp.isActive { lock() }
            #endif
        }
    }
}

/// A locked root has no underlying reader, sheets, focus targets or shortcuts.
/// The shared gate protects all WindowGroup instances, including newly opened ones.
struct CommunityPrivacyGate<Content: View>: View {
    @ObservedObject private var privacy = CommunityPrivacy.shared
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if privacy.state.locked {
                VStack(spacing: 18) {
                    Image(systemName: "lock.fill").font(.system(size: 42)).foregroundStyle(.tint)
                    Text("Shiori 已锁定").font(.title2.bold())
                    Button { privacy.authenticate(.unlock) } label: {
                        Label(privacy.state.pending == nil ? "解锁" : "正在验证…", systemImage: "lock.open")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(privacy.state.pending != nil)
                    if let message = privacy.message {
                        Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
                .navigationTitle("Shiori")
                #if os(macOS)
                .frame(minWidth: 660, minHeight: 440)
                #endif
            } else {
                content()
            }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            // The system's own authentication panel can take focus. Don't cancel an unlock prompt.
            if privacy.state.enabled && !privacy.state.locked { privacy.lock() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in privacy.lock() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in privacy.lock() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in privacy.lock() }
        #endif
    }
}

struct CommunityPrivacySettings: View {
    @ObservedObject private var privacy = CommunityPrivacy.shared
    @AppStorage(CommunityReadingPolicy.key) private var privateReading = false
    #if os(iOS)
    @AppStorage(CommunityLockState.previewKey) private var hidePreview = false
    #endif

    var body: some View {
        Section {
            Toggle("无痕阅读", isOn: $privateReading)
            Text("从下次打开阅读器起，不自动保存历史、进度、已读状态、页面调整或阅读时长。已打开的阅读器保持原模式。手动标记、收藏、下载和书源网络请求不受影响。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("应用锁", isOn: Binding(get: { privacy.state.enabled }, set: { enabled in
                privacy.authenticate(enabled ? .enable : .disable)
            }))
            .disabled(privacy.state.pending != nil)
            #if os(iOS)
            Toggle("隐藏多任务预览", isOn: Binding(get: { privacy.state.enabled || hidePreview }, set: { hidePreview = $0 }))
                .disabled(privacy.state.enabled)
            Text("开启应用锁后，启动或从后台返回需通过面容 ID、触控 ID 或设备密码验证。锁定会关闭当前页面，并自动隐藏多任务预览。")
                .font(.caption).foregroundStyle(.secondary)
            #else
            Text("开启后，启动、切换到其他应用或 Mac 睡眠后需通过系统验证。锁定将关闭所有窗口中的阅读和编辑页面。")
                .font(.caption).foregroundStyle(.secondary)
            #endif
            if let message = privacy.message { Text(message).font(.callout).foregroundStyle(.orange) }
            if privacy.state.enabled {
                Button("立即锁定", systemImage: "lock.fill") { privacy.lock() }
            }
        } header: {
            Text("隐私与安全")
        } footer: {
            Text("仅在本机生效。应用锁保护界面，不加密文件或备份，也不停止后台追更。")
        }
    }
}
