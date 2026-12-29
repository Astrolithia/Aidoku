import AidokuMacRunner
import SwiftUI

struct MobileSourceSettingsView: View {
    let source: AidokuMacRunner.Source
    let onSessionChange: () -> Void

    @ObservedObject var session: CommunitySourceSession
    @Environment(\.dismiss) private var dismiss

    @State private var options: [AidokuMacRunner.Setting] = []
    @State private var selectedKey = ""
    @State private var username = ""
    @State private var password = ""
    @AppStorage("community.zero.rememberSessionOnLogin") private var rememberZero = true
    @AppStorage("community.noyacg.rememberSessionOnLogin") private var rememberNoyAcg = true
    @AppStorage("community.zaimanhua.rememberSessionOnLogin") private var rememberZaimanhua = true
    @AppStorage("community.copymanga.rememberSessionOnLogin") private var rememberCopy = true
    @AppStorage("community.picacomic.rememberSessionOnLogin") private var rememberPicacomic = true
    @State private var isLoading = false
    @State private var showsForm = false
    @State private var feedback: String?
    @State private var preferences: CommunitySourcePreferences?
    @State private var preferenceValues: [String: CommunitySourcePreferences.Value] = [:]
    @State private var isApplyingPreference = false
    @State private var preferenceFeedback: String?

    private var isZero: Bool { source.key == CommunityZeroLogin.sourceID }
    private var isNoyAcg: Bool { source.key == CommunityNoyAcgLogin.sourceID }
    private var tokenLogin: CommunityTokenLogin? { CommunityTokenLogin(rawValue: source.key) }
    private var rememberToken: Binding<Bool> {
        switch tokenLogin {
        case .copy: $rememberCopy
        case .picacomic: $rememberPicacomic
        default: $rememberZaimanhua
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let rawMihonID = MihonSourceStore.rawSourceID(from: source.key) {
                    ScrollView {
                        MihonSourcePreferencesView(
                            rawSourceID: rawMihonID,
                            sourceName: source.name,
                            onChanged: onSessionChange
                        )
                        .padding(16)
                    }
                    .background(ShioriTheme.canvas)
                } else {
                    legacySettingsForm
                }
            }
            .navigationTitle("\(source.name) · 配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(session.isSigningIn)
                }
            }
            .interactiveDismissDisabled(session.isSigningIn)
            .task(id: session.signedInSettingKey) {
                if MihonSourceStore.rawSourceID(from: source.key) == nil {
                    await loadOptions()
                }
            }
            .onDisappear {
                username = ""
                password = ""
            }
        }
    }

    private var legacySettingsForm: some View {
        Form {
                if isLoading, preferences == nil {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取图源配置…")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    if let preferences, !preferences.groups.isEmpty {
                        ForEach(preferences.groups) { group in
                            Section {
                                ForEach(group.controls) { control in
                                    preferenceControl(control)
                                        .disabled(!preferences.isEnabled(control))
                                }
                            } header: {
                                if let title = group.title {
                                    Text(title)
                                }
                            }
                        }
                        .disabled(session.isSigningIn || isApplyingPreference || isLoading)
                    }

                    if !options.isEmpty {
                        signInSection
                    } else if preferences?.groups.isEmpty != false && preferenceFeedback == nil {
                        Section {
                            Text("此图源没有可用的配置项。")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if preferences?.hasUnsupportedSettings == true {
                        Section {
                            Text("其他类型或需要设备认证的设置暂不支持。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let preferenceFeedback {
                    Section {
                        Text(preferenceFeedback)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

            if let feedback {
                Section {
                    Text(feedback)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    @ViewBuilder
    private func preferenceControl(_ control: CommunitySourcePreferences.Control) -> some View {
        switch control.kind {
        case .toggle(let fallback, let subtitle):
            Toggle(isOn: Binding {
                if case .toggle(let value)? = preferenceValues[control.id] { return value }
                return fallback
            } set: { updatePreference(control, to: .toggle($0)) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(control.title)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case .select(let choices, let fallback):
            Picker(control.title, selection: Binding {
                if case .selection(let id)? = preferenceValues[control.id] { return id }
                return fallback
            } set: { updatePreference(control, to: .selection($0)) }) {
                ForEach(choices) { choice in
                    Text(choice.title).tag(choice.id)
                }
            }
        case .multiSelect(let choices, let fallback):
            let currentIDs: [String] = {
                if case .multiSelection(let ids)? = preferenceValues[control.id] { return ids }
                return fallback
            }()
            VStack(alignment: .leading, spacing: 8) {
                Text(control.title)
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(choices) { choice in
                            let selected = currentIDs.contains(choice.id)
                            Button {
                                var next = Set(currentIDs)
                                if selected { next.remove(choice.id) } else { next.insert(choice.id) }
                                let ordered = choices.map(\.id).filter { next.contains($0) }
                                updatePreference(control, to: .multiSelection(ordered))
                            } label: {
                                Label(choice.title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.footnote.weight(.medium))
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var signInSection: some View {
        Section {
            LabeledContent("登录状态", value: session.isSignedIn ? "已登录" : "未登录")

            if !session.isSignedIn || showsForm {
                if options.count > 1 {
                    Picker("登录方式", selection: $selectedKey) {
                        ForEach(options, id: \.key) { option in
                            Text(option.title.isEmpty ? option.key : option.title).tag(option.key)
                        }
                    }
                }

                TextField(usesEmail ? "邮箱" : "账号", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(usesEmail ? .emailAddress : .default)
                    .textContentType(usesEmail ? .emailAddress : .username)

                SecureField("密码", text: $password)
                    .textContentType(.password)

                if isZero, selectedKey == CommunityZeroLogin.settingKey {
                    Toggle("记住 Zero 登录会话", isOn: $rememberZero)
                } else if isNoyAcg, selectedKey == CommunityNoyAcgLogin.settingKey {
                    Toggle("记住 NoyAcg 登录会话", isOn: $rememberNoyAcg)
                } else if let tokenLogin, selectedKey == CommunityTokenLogin.settingKey {
                    Toggle("记住\(tokenLogin.name)登录会话", isOn: rememberToken)
                }
            }

            if session.isSigningIn {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在登录…")
                        .foregroundStyle(.secondary)
                }
            } else if !session.isSignedIn || showsForm {
                Button("登录", action: submit)
                    .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            } else {
                Button("重新登录") {
                    feedback = nil
                    showsForm = true
                }
            }

            if session.isSignedIn {
                Button("退出登录", role: .destructive) {
                    session.signOut()
                    username = ""
                    password = ""
                    feedback = nil
                    showsForm = false
                    onSessionChange()
                }
                .disabled(session.isSigningIn)
            }

            if isZero, session.remembersZeroSession {
                Button("忘记已保存的会话", role: .destructive) {
                    session.forgetZeroSession()
                    rememberZero = false
                }
            } else if isNoyAcg, session.remembersNoySession {
                Button("忘记已保存的会话", role: .destructive) {
                    session.forgetNoySession()
                    rememberNoyAcg = false
                }
            } else if tokenLogin != nil, session.remembersTokenSession {
                Button("忘记已保存的会话", role: .destructive) {
                    session.forgetTokenSession()
                    rememberToken.wrappedValue = false
                }
            }
        } header: {
            Text("账号登录")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(loginFootnote)
                if isZero, let notice = session.zeroSessionNotice {
                    Text(notice)
                } else if isNoyAcg, let notice = session.noySessionNotice {
                    Text(notice)
                } else if tokenLogin != nil, let notice = session.tokenSessionNotice {
                    Text(notice)
                }
            }
        }
        .disabled(session.isSigningIn || isApplyingPreference || isLoading)
    }

    private var loginFootnote: String {
        if isZero {
            return "默认将有有效期的 Zero 登录会话存入本机钥匙串，可取消勾选。不保存账号密码，过期后需重新登录。"
        }
        if isNoyAcg {
            return "登录会话默认存入本机钥匙串，不保存密码。切换分流服务器后需重新登录。"
        }
        if let tokenLogin {
            return tokenLogin == .copy
                ? "登录会话默认存入本机钥匙串，不保存密码。切换站点后需重新登录。"
                : "登录会话默认存入本机钥匙串，不保存密码。会话失效后需重新登录。"
        }
        if source.key == CommunityWenkuLogin.sourceID {
            return "官网要求 Cloudflare 验证时，会自动弹出验证页。请手动完成验证；账号密码不会写入磁盘，Cookie 仅在本次运行期间保留。"
        }
        return "只在你信任的扩展中登录。Cookie 会话仅在本次运行期间保留。"
    }

    private var usesEmail: Bool {
        guard let setting = options.first(where: { $0.key == selectedKey }),
              case .login(let login) = setting.value else { return false }
        return login.useEmail == true
    }

    private func loadOptions() async {
        isLoading = true
        defer { isLoading = false }
        var settings = source.staticSettings
        do {
            settings = try await source.getSettings()
        } catch {
            guard !Task.isCancelled else { return }
            preferenceFeedback = "读取动态配置失败，暂时只显示扩展提供的静态配置。"
        }
        guard !Task.isCancelled else { return }
        let scope = currentScope() ?? .init(sourceID: source.key, installedIDs: [])
        let ordinary = CommunitySourcePreferences(settings: settings, scope: scope)
        preferences = ordinary
        preferenceValues = ordinary.values()

        var keys: Set<String> = []
        options = source.features.handlesBasicLogin ? Self.basicLogins(in: settings).filter { keys.insert($0.key).inserted } : []
        if !options.contains(where: { $0.key == selectedKey }) { selectedKey = options.first?.key ?? "" }
    }

    private func currentScope() -> CommunitySourcePreferences.Scope? {
        guard let installed = try? CommunitySourceLoader.installedSources() else { return nil }
        return .init(sourceID: source.key, installedIDs: Set(installed.map(\.id)), activeLoginKey: session.signedInSettingKey)
    }

    private func updatePreference(_ control: CommunitySourcePreferences.Control, to value: CommunitySourcePreferences.Value) {
        guard !isApplyingPreference, !session.isSigningIn, let preferences else { return }
        guard let liveScope = currentScope(), liveScope.key(control.id) != nil else {
            preferenceFeedback = "无法确认当前图源的配置范围，请关闭后重试。"
            return
        }
        guard preferences.store(value, for: control.id, using: liveScope) else {
            preferenceValues = preferences.values()
            return
        }
        preferenceValues = preferences.values()
        preferenceFeedback = nil
        if tokenLogin == .copy, control.id == "url" {
            session.copyMirrorDidChange()
            onSessionChange()
        } else if isNoyAcg, control.id == "server" {
            session.noyServerDidChange()
            onSessionChange()
        }
        CommunitySourceSession.notifySessionChanged(for: source.key)
        guard (control.notification != nil && source.features.handlesNotifications) || control.refreshesSettings else { return }

        isApplyingPreference = true
        Task {
            defer { isApplyingPreference = false }
            if let notification = control.notification, source.features.handlesNotifications {
                do {
                    try await source.handleNotification(notification: notification)
                } catch {
                    preferenceFeedback = "设置已保存，但图源未能处理变更通知。"
                }
            }
            if control.refreshesSettings {
                await loadOptions()
            } else if let current = self.preferences {
                preferenceValues = current.values()
            }
        }
    }

    private static func basicLogins(in settings: [AidokuMacRunner.Setting]) -> [AidokuMacRunner.Setting] {
        settings.flatMap { setting -> [AidokuMacRunner.Setting] in
            switch setting.value {
            case .group(let group): return basicLogins(in: group.items)
            case .page(let page): return basicLogins(in: page.items)
            case .login(let login) where login.method == .basic && !setting.key.isEmpty: return [setting]
            default: return []
            }
        }
    }

    private func submit() {
        guard !session.isSigningIn, !isApplyingPreference,
              let setting = options.first(where: { $0.key == selectedKey }) else { return }
        let enteredName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredPassword = password
        let persistSession: Bool = if isZero {
            rememberZero
        } else if isNoyAcg {
            rememberNoyAcg
        } else {
            tokenLogin != nil && rememberToken.wrappedValue
        }
        guard !enteredName.isEmpty, !enteredPassword.isEmpty else { return }
        password = ""
        feedback = nil
        Task {
            do {
                try await session.signIn(
                    source: source,
                    setting: setting,
                    username: enteredName,
                    password: enteredPassword,
                    rememberSession: persistSession
                )
                username = ""
                showsForm = false
                onSessionChange()
            } catch is CancellationError {
                return
            } catch let error as CommunitySourceSession.SignInError {
                feedback = error.localizedDescription
            } catch let error as CommunityWenkuVerification.Failure {
                feedback = error.localizedDescription
            } catch {
                feedback = "登录请求未完成。网站可能拒绝了连接，或要求在浏览器里验证。"
            }
        }
    }
}
