import SwiftUI

/// Defaults hold only an opaque reference. Keep the endpoint and its token together
/// in the login keychain so changing defaults cannot retarget a stored secret.
struct OpenListUploadSettings {
    private let defaults: UserDefaults
    private let key: String
    private let secrets: LocalKeychainStore

    init(scope: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "Shiori.OpenList.upload.v1." + scope
        secrets = LocalKeychainStore(service: key, label: "Shiori · OpenList 直传")
    }

    var enabled: Bool { defaults.object(forKey: key) != nil }
    private var id: UUID? { defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) }

    func load() async throws -> OpenListUpload? {
        guard enabled else { return nil }
        guard let id, let json = try await secrets.value(for: id),
              let profile = try? JSONDecoder().decode(OpenListUpload.self, from: Data(json.utf8)) else {
            throw ShioriIngest.Failure.invalidRequest("无法读取直传设置。请重新配置 OpenList，未切换到服务器中转。")
        }
        return profile
    }

    func save(_ profile: OpenListUpload?) async throws {
        guard let profile else {
            if let id { try await secrets.forget(id) }
            defaults.removeObject(forKey: key)
            return
        }
        _ = try profile.request(relativePath: "check.cbz", size: 1)
        let reference = id ?? UUID()
        let data = try JSONEncoder().encode(profile)
        try await secrets.save(String(decoding: data, as: UTF8.self), for: reference)
        defaults.set(reference.uuidString, forKey: key)
    }
}

struct OpenListUploadEditor: View {
    let settings: OpenListUploadSettings
    let saved: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var directory = ""
    @State private var token = ""
    @State private var error: String?
    @State private var busy = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("OpenList 直传").font(.title2.bold())
            Text("仅用于当前书库和登录令牌。Mac 直接上传文件，Shiori Server 仍负责核验和发布。")
            Grid(alignment: .leading, verticalSpacing: 12) {
                GridRow {
                    Text("站点")
                    TextField("https://openlist.example.com", text: $address)
                }
                GridRow {
                    Text("书库目录")
                    TextField("/115/Books", text: $directory)
                }
                GridRow {
                    Text("专用令牌")
                    SecureField("OpenList 令牌，保存在本机钥匙串", text: $token)
                }
            }
            .textFieldStyle(.roundedBorder)
            .disabled(busy)
            Text("使用仅有书库写入权限的账号，不要填管理员令牌。目录应与服务器的挂载位置一致；若该账号已限定在书库根目录，填 /。更换站点需重新输入令牌。")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            GlassEffectContainer(spacing: 8) {
                HStack {
                    if settings.enabled {
                        Button("停用并删除配置", role: .destructive) { save(nil) }.buttonStyle(.glass)
                    }
                    Spacer()
                    Button("取消") { dismiss() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                    Button("保存并启用") {
                        save(OpenListUpload(address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                            directory: directory.trimmingCharacters(in: .whitespacesAndNewlines),
                                            token: token.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(token.isEmpty || address.isEmpty || directory.isEmpty)
                }
                .frame(height: 32)
                .disabled(busy)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 500)
        .interactiveDismissDisabled(busy)
        .task {
            defer { busy = false }
            do {
                if let profile = try await settings.load() {
                    address = profile.address
                    directory = profile.directory
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ profile: OpenListUpload?) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await settings.save(profile)
                saved(profile != nil)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
