import SwiftUI
import UniformTypeIdentifiers

struct CommunitySourceImporter: ViewModifier {
    @Binding var selecting: Bool
    @State private var selection: Selection?
    @State private var pickerFailed = false

    private struct Selection: Identifiable {
        let id = UUID()
        let url: URL
    }

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $selecting, allowedContentTypes: [
                UTType(importedAs: "app.aidoku.Aidoku.aix", conformingTo: .zip)
            ]) { result in
                switch result {
                case .success(let url): selection = Selection(url: url)
                case .failure(let error): pickerFailed = (error as? CocoaError)?.code != .userCancelled
                }
            }
            .sheet(item: $selection) { item in
                SourcePackagePreview(url: item.url)
            }
            .alert("无法选择文件", isPresented: $pickerFailed) {
                Button("好", role: .cancel) {}
            } message: { Text("请下载到本机后重新选择 .aix 文件。") }
    }
}

struct SourcePackagePreview: View {
    let url: URL
    var remote: CommunitySourceCatalog.Entry? = nil
    var previous: CommunityCustomIndex.Receipt? = nil
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: CommunityLibrary
    @State private var package: CommunityLocalSourcePackage?
    @State private var installing = false
    @State private var installed = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if previous != nil { Text(installed ? "图源已更新" : "从原索引更新") }
                else { Text(installed ? "已安装图源" : (remote == nil ? "导入本地图源" : "从自定义索引安装")) }
            }.font(.title2.bold())
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            } else if let package {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if remote != nil { Text(verbatim: url.absoluteString).font(.caption).foregroundStyle(.secondary) }
                        Text(verbatim: package.name).font(.headline)
                        Text(verbatim: package.id).font(.body.monospaced()).textSelection(.enabled)
                        if let previous {
                            Text(verbatim: "v\(previous.version) → v\(package.version)").foregroundStyle(.secondary)
                        } else {
                            Text("版本 \(package.version.formatted(.number.grouping(.never)))").foregroundStyle(.secondary)
                        }
                        if package.legacy {
                            Text("旧版离线模式：支持标题搜索、章节、文字和内嵌图片。不能登录、联网或加载远程封面和图片。")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if installed {
                            Text("可在「浏览」的已安装图源中打开。")
                        } else {
                            Divider()
                            Text(library.sourceImpact(package.id))
                            Label("请只安装你信任的作者提供的文件", systemImage: "exclamationmark.shield").font(.headline)
                            if previous != nil {
                                Text("索引地址相同不代表作者身份已验证。确认后会运行插件代码，试加载成功才替换原版本。")
                            } else {
                                Text("名称、标识与版本由文件自行声明，未验证作者身份。安装会运行插件代码，不会覆盖已有插件。")
                            }
                            if !package.legacy { Text("使用时插件可联网并使用此图源的登录状态。") }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView("正在检查图源包…")
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(installed || failure != nil ? "完成" : "取消") { dismiss() }
                    .buttonStyle(.glass)
                    .disabled(installing)
                if package != nil, !installed, failure == nil {
                    if installing { ProgressView().controlSize(.small) }
                    Button(previous == nil ? "信任并安装" : "信任并更新") { installing = true }
                        .buttonStyle(.glassProminent).disabled(installing)
                }
            }
        }
        .padding(24)
#if os(macOS)
        .frame(width: 460, height: 400)
#endif
        .interactiveDismissDisabled(installing)
        .task {
            do {
                let candidate: CommunityLocalSourcePackage
                if let remote { candidate = try await CommunityCustomIndex.package(remote, from: url) }
                else { candidate = try await CommunityLocalSourcePackage.read(url) }
                try Task.checkCancellation()
                if let previous {
                    guard let index = candidate.indexURL, previous.legacy == candidate.legacy,
                          previous.permits(index: index, id: candidate.id, version: candidate.version) else {
                        throw CommunityCustomIndex.Failure.changed
                    }
                } else if CommunitySourceLoader.isInstalled(candidate.id) {
                    throw CommunityLocalSourcePackage.Failure.conflict
                }
                package = candidate
            } catch is CancellationError { return }
            catch { failure = error.localizedDescription }
        }
        .task(id: installing) {
            guard installing, let package else { return }
            defer { installing = false }
            do {
                try await CommunitySourceLoader.installLocal(package, replacing: previous)
                installed = true
            } catch is CancellationError { return }
            catch { failure = error.localizedDescription }
        }
    }
}
