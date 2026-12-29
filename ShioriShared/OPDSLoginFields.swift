import SwiftUI

struct OPDSLoginFields: View {
    @Bindable var session: OPDSWindowSession
    let hasSavedSecret: Bool

    var body: some View {
        Picker("认证方式", selection: $session.authentication) {
            Text("匿名或 HTTP Basic").tag(OPDSAuthentication.standard)
            Text("Bearer 令牌").tag(OPDSAuthentication.bearer)
        }
        if session.authentication == .bearer {
            SecureField("设备令牌", text: $session.password,
                        prompt: Text(hasSavedSecret ? "留空则使用钥匙串令牌" : "输入令牌，不含 Bearer 前缀"))
                .autocorrectionDisabled()
#if os(iOS)
                .textInputAutocapitalization(.never)
#endif
            Text("Shiori Server：原生书库地址如 https://example.org/api/v1/series（或 /api/v1），旧版使用 https://example.org/opds/index.xml。只读令牌可比较进度，提交进度需写入权限。请勿将令牌放进网址。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            TextField("用户名（可选）", text: $session.username)
                .autocorrectionDisabled()
#if os(iOS)
                .textInputAutocapitalization(.never)
#endif
            SecureField("密码（可选）", text: $session.password,
                        prompt: Text(hasSavedSecret ? "留空则使用钥匙串密码" : "匿名访问请留空"))
        }
    }
}
