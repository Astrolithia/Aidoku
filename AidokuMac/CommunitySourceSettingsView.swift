import AidokuRunner
import SwiftUI

struct CommunitySourceSettingsView: View {
    let source: AidokuRunner.Source
    let onSignIn: () -> Void

    @ObservedObject var session: CommunitySourceSession
    @Environment(\.dismiss) private var dismiss
    @State private var options: [AidokuRunner.Setting] = []
    @State private var selectedKey = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isLoading = false
    @State private var showsForm = false
    @State private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("图源配置", systemImage: "gearshape")
                    .font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(session.isSigningIn)
            }
            Text(source.name).font(.title3.weight(.semibold))

            Divider()
            if isLoading {
                ProgressView("正在读取图源配置…")
            } else if !options.isEmpty {
                signInControls
            } else if feedback == nil {
                Text("此扩展没有可用的账号密码登录入口。")
                    .foregroundStyle(.secondary)
            }

            if let feedback {
                Text(feedback).foregroundStyle(.red)
            }
        }
        .padding(20)
        .frame(width: 430, alignment: .leading)
        .interactiveDismissDisabled(session.isSigningIn)
        .task { await loadOptions() }
        .onDisappear {
            username = ""
            password = ""
        }
    }

    private var signInControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(session.isSignedIn ? "已登录" : "未登录", systemImage: "person.crop.circle")
                .font(.subheadline.weight(.medium))

            if !session.isSignedIn || showsForm {
                if options.count > 1 {
                    Picker("登录方式", selection: $selectedKey) {
                        ForEach(options, id: \.key) { option in
                            Text(option.title.isEmpty ? option.key : option.title).tag(option.key)
                        }
                    }
                }
                TextField(usesEmail ? "邮箱" : "账号", text: $username)
                SecureField("密码", text: $password)
            }

            HStack {
                if session.isSigningIn {
                    ProgressView("正在登录…").controlSize(.small)
                } else if !session.isSignedIn || showsForm {
                    Button("登录", action: submit)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                } else {
                    Button("重新登录") {
                        feedback = nil
                        showsForm = true
                    }
                }
                if session.isSignedIn {
                    Button("退出登录") {
                        session.signOut()
                        username = ""
                        password = ""
                        feedback = nil
                        showsForm = false
                    }
                    .disabled(session.isSigningIn)
                }
            }
            Text("只在你信任的扩展中登录。会话仅在本次运行期间保留，不保存账号或密码。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(session.isSigningIn)
    }

    private var usesEmail: Bool {
        guard let setting = options.first(where: { $0.key == selectedKey }),
              case .login(let login) = setting.value else { return false }
        return login.useEmail == true
    }

    private func loadOptions() async {
        guard source.features.handlesBasicLogin else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let settings = try await source.getSettings()
            guard !Task.isCancelled else { return }
            var keys: Set<String> = []
            options = Self.basicLogins(in: settings).filter { keys.insert($0.key).inserted }
            selectedKey = options.first?.key ?? ""
        } catch {
            guard !Task.isCancelled else { return }
            feedback = "读取图源配置失败。请关闭窗口后重试。"
        }
    }

    private static func basicLogins(in settings: [AidokuRunner.Setting]) -> [AidokuRunner.Setting] {
        settings.flatMap { setting -> [AidokuRunner.Setting] in
            switch setting.value {
            case .group(let group): return basicLogins(in: group.items)
            case .page(let page): return basicLogins(in: page.items)
            case .login(let login) where login.method == .basic && !setting.key.isEmpty: return [setting]
            default: return []
            }
        }
    }

    private func submit() {
        guard !session.isSigningIn,
              let setting = options.first(where: { $0.key == selectedKey }) else { return }
        let enteredName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredPassword = password
        guard !enteredName.isEmpty, !enteredPassword.isEmpty else { return }
        password = ""
        feedback = nil
        Task {
            do {
                try await session.signIn(source: source, setting: setting, username: enteredName, password: enteredPassword)
                username = ""
                showsForm = false
                onSignIn()
            } catch is CancellationError {
                return
            } catch let error as CommunitySourceSession.SignInError {
                feedback = error.localizedDescription
            } catch {
                // Plugin errors can contain request data; don't display or log them here.
                feedback = "登录请求未完成。网站可能拒绝了连接，或要求在浏览器里验证。"
            }
        }
    }
}
