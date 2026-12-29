import AppKit
import CryptoKit
import Darwin
import Foundation
import Security
import UniformTypeIdentifiers

/// App-Sandbox-compliant local Mihon runtime manager for macOS.
///
/// Because `ShioriMac` runs inside the macOS App Sandbox (`com.apple.security.app-sandbox`),
/// it never attempts prohibited direct `posix_spawn` of host JVM binaries. Instead, it manages
/// an isolated user-authorized directory via security-scoped bookmarks, optionally downloads and
/// SHA-256-verifies the official `Suwayomi-Server` JAR, writes a loopback-only (`127.0.0.1`)
/// authenticated `server.conf` (`0600`) + Keychain credentials, generates a double-clickable
/// headless launcher `.command` (and optional `~/Library/LaunchAgents` plist), opens it via
/// `NSWorkspace`, and monitors health over loopback HTTP.
@MainActor
@Observable
final class MihonManagedRuntime {
    enum Failure: LocalizedError {
        case directoryNotSelected
        case jarNotReady
        case downloadHTTPFailed(Int)
        case sha256Mismatch(expected: String, actual: String)
        case invalidRuntimeFile
        case randomGenerationFailed
        case launchFailed
        case startupTimedOut

        var errorDescription: String? {
            switch self {
            case .directoryNotSelected:
                "请先选择一个用于存放本机 Mihon 运行时的文件夹。"
            case .jarNotReady:
                "尚未准备 Suwayomi-Server 核心 JAR，请先点击「一键下载官方核心」或导入本地 JAR。"
            case .downloadHTTPFailed(let code):
                "下载官方运行时失败（HTTP \(code)）。"
            case .sha256Mismatch(let expected, let actual):
                "官方 JAR 的 SHA-256 校验未通过（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…），已拒绝写入。"
            case .invalidRuntimeFile:
                "请选择有效的 Suwayomi-Server .jar 文件。"
            case .randomGenerationFailed:
                "无法生成安全随机凭据。"
            case .launchFailed:
                "无法交由系统启动托管脚本，请确认已在弹出的目录中授权并安装了 Java 21+（例如 brew install --cask temurin@21）。"
            case .startupTimedOut:
                "已请求启动脚本，但在 24 秒内未探测到本机端口响应。请检查终端窗口提示（需安装 Java 21+，例如 brew install --cask temurin@21）。"
            }
        }
    }

    static let shared = MihonManagedRuntime()

    nonisolated static let officialReleaseVersion = "v2.4.2373"
    nonisolated static let officialJARFileName = "Suwayomi-Server-v2.4.2373.jar"
    nonisolated static let officialJARDownloadURL = URL(
        string: "https://github.com/Suwayomi/Suwayomi-Server/releases/download/v2.4.2373/Suwayomi-Server-v2.4.2373.jar"
    )!
    nonisolated static let officialJARSHA256 = "dd05d523cc785b7acf90c9feac0bc84c53d5fb3af5ab2a33653646e2076e5217"
    nonisolated static let launcherScriptName = "Start-Shiori-Mihon-Runtime.command"
    nonisolated static let launchAgentLabel = "com.astrolithia.ShioriMac.mihon-runtime"
    nonisolated static let managedUsername = "shiori"

    private static let bookmarkDefaultsKey = "mihon.managed.directoryBookmark"
    private static let portDefaultsKey = "mihon.managed.port"
    private static let jarNameDefaultsKey = "mihon.managed.jarFileName"

    var directoryPath: String?
    var jarFileName: String?
    var port: Int {
        didSet {
            let clamped = min(max(port, 1024), 65535)
            if port != clamped {
                port = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.portDefaultsKey)
        }
    }
    var isDownloading = false
    var downloadProgress: Double?
    var downloadedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var isStarting = false

    init() {
        let savedPort = UserDefaults.standard.integer(forKey: Self.portDefaultsKey)
        self.port = (1024...65535).contains(savedPort) ? savedPort : 4567
        self.jarFileName = UserDefaults.standard.string(forKey: Self.jarNameDefaultsKey)
        refreshBookmarkState()
    }

    var loopbackAddress: String {
        "http://127.0.0.1:\(port)"
    }

    var isReadyToLaunch: Bool {
        directoryPath != nil && jarFileName != nil
    }

    func refreshBookmarkState() {
        guard let dir = resolveDirectoryBookmark() else {
            directoryPath = nil
            return
        }
        let access = dir.startAccessingSecurityScopedResource()
        defer { if access { dir.stopAccessingSecurityScopedResource() } }
        directoryPath = dir.path

        if let currentJar = jarFileName,
           FileManager.default.fileExists(atPath: dir.appendingPathComponent(currentJar).path) {
            return
        }
        // Auto-detect any existing Suwayomi-Server*.jar in the bookmarked folder.
        if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
           let found = items.first(where: { $0.pathExtension.lowercased() == "jar" && $0.lastPathComponent.localizedCaseInsensitiveContains("suwayomi") })
               ?? items.first(where: { $0.pathExtension.lowercased() == "jar" }) {
            jarFileName = found.lastPathComponent
            UserDefaults.standard.set(found.lastPathComponent, forKey: Self.jarNameDefaultsKey)
        } else {
            jarFileName = nil
            UserDefaults.standard.removeObject(forKey: Self.jarNameDefaultsKey)
        }
    }

    @discardableResult
    func selectDirectoryInteractively() throws -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择本机 Mihon 运行时托管目录"
        panel.message = "Shiori 将在此目录存放 Suwayomi-Server 核心、127.0.0.1 隔离配置与已安装的 Mihon .apk 扩展数据。"
        panel.prompt = "授权此目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = Self.realUserHomeDirectory()
        guard panel.runModal() == .OK, let selected = panel.url else { return nil }

        try saveDirectoryBookmark(for: selected)
        refreshBookmarkState()
        return selected
    }

    func revealDirectoryInFinder() {
        guard let dir = resolveDirectoryBookmark() else { return }
        let access = dir.startAccessingSecurityScopedResource()
        defer { if access { dir.stopAccessingSecurityScopedResource() } }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    @discardableResult
    func importLocalJARInteractively() async throws -> String? {
        let targetDir: URL
        if let existing = resolveDirectoryBookmark() {
            targetDir = existing
        } else if let chosen = try selectDirectoryInteractively() {
            targetDir = chosen
        } else {
            return nil
        }

        let panel = NSOpenPanel()
        panel.title = "选择本地 Suwayomi-Server JAR"
        panel.message = "选择已下载的 Suwayomi-Server-v2.x.jar 文件，Shiori 将复制至托管目录并生成本机回环启动器。"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let jarType = UTType(filenameExtension: "jar") {
            panel.allowedContentTypes = [jarType, .data]
        }
        guard panel.runModal() == .OK, let srcURL = panel.url else { return nil }
        guard srcURL.pathExtension.lowercased() == "jar" else {
            throw Failure.invalidRuntimeFile
        }

        let dirAccess = targetDir.startAccessingSecurityScopedResource()
        defer { if dirAccess { targetDir.stopAccessingSecurityScopedResource() } }
        let srcAccess = srcURL.startAccessingSecurityScopedResource()
        defer { if srcAccess { srcURL.stopAccessingSecurityScopedResource() } }

        let destURL = targetDir.appendingPathComponent(srcURL.lastPathComponent, isDirectory: false)
        if srcURL.standardizedFileURL != destURL.standardizedFileURL {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: srcURL, to: destURL)
        }
        jarFileName = destURL.lastPathComponent
        UserDefaults.standard.set(destURL.lastPathComponent, forKey: Self.jarNameDefaultsKey)
        _ = try await prepareConfigurationAndLauncher()
        return destURL.lastPathComponent
    }

    func downloadOfficialJAR() async throws {
        let targetDir: URL
        if let existing = resolveDirectoryBookmark() {
            targetDir = existing
        } else if let chosen = try selectDirectoryInteractively() {
            targetDir = chosen
        } else {
            return
        }

        isDownloading = true
        downloadProgress = 0
        downloadedBytes = 0
        totalBytes = 0
        defer {
            isDownloading = false
            downloadProgress = nil
        }

        let request = URLRequest(
            url: Self.officialJARDownloadURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 120
        )
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Failure.downloadHTTPFailed(http.statusCode)
        }

        let expectedTotal = response.expectedContentLength
        if expectedTotal > 0 {
            totalBytes = expectedTotal
        }

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiori-mihon-jar-\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: tempFile.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let handle = try FileHandle(forWritingTo: tempFile)
        defer { try? handle.close() }

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var received: Int64 = 0
        var lastUIUpdate: Int64 = 0

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 64 * 1024 {
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if received - lastUIUpdate >= 256 * 1024 {
                    lastUIUpdate = received
                    downloadedBytes = received
                    if expectedTotal > 0 {
                        downloadProgress = min(1.0, Double(received) / Double(expectedTotal))
                    }
                }
            }
        }
        if !buffer.isEmpty {
            hasher.update(data: buffer)
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
            buffer.removeAll()
        }
        try handle.close()
        downloadedBytes = received
        downloadProgress = 1.0

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest.caseInsensitiveCompare(Self.officialJARSHA256) == .orderedSame else {
            throw Failure.sha256Mismatch(expected: Self.officialJARSHA256, actual: digest)
        }

        let access = targetDir.startAccessingSecurityScopedResource()
        defer { if access { targetDir.stopAccessingSecurityScopedResource() } }

        let destURL = targetDir.appendingPathComponent(Self.officialJARFileName, isDirectory: false)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.moveItem(at: tempFile, to: destURL)

        jarFileName = Self.officialJARFileName
        UserDefaults.standard.set(Self.officialJARFileName, forKey: Self.jarNameDefaultsKey)
        _ = try await prepareConfigurationAndLauncher()
    }

    @discardableResult
    func prepareConfigurationAndLauncher(
        rotateCredentials: Bool = false,
        accountStore: MihonRuntimeAccountStore = .init()
    ) async throws -> ReadingServerClient.Account {
        guard let dir = resolveDirectoryBookmark() else {
            throw Failure.directoryNotSelected
        }
        refreshBookmarkState()
        guard let jarName = jarFileName else {
            throw Failure.jarNotReady
        }

        let password: String
        if !rotateCredentials,
           let existing = try? await accountStore.load(),
           existing.address == loopbackAddress,
           existing.email == Self.managedUsername,
           !existing.secret.isEmpty {
            password = existing.secret
        } else {
            password = try Self.generateRandomHexSecret(byteCount: 24)
        }

        let account = ReadingServerClient.Account(
            address: loopbackAddress,
            email: Self.managedUsername,
            secret: password,
            apiKey: false
        )

        let access = dir.startAccessingSecurityScopedResource()
        defer { if access { dir.stopAccessingSecurityScopedResource() } }

        let dataDir = dir.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

        let confURL = dataDir.appendingPathComponent("server.conf", isDirectory: false)
        let confText = Self.renderServerConf(port: port, username: Self.managedUsername, password: password)
        try Data(confText.utf8).write(to: confURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: confURL.path)

        let launcherURL = dir.appendingPathComponent(Self.launcherScriptName, isDirectory: false)
        let scriptText = Self.renderLauncherScript(port: port, jarFileName: jarName)
        try Data(scriptText.utf8).write(to: launcherURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherURL.path)

        try await accountStore.save(account)
        MihonRuntimeActiveOrigin.update(account: account)
        return account
    }

    func startRuntimeAndWait(accountStore: MihonRuntimeAccountStore = .init()) async throws -> MihonExtensionClient.ServerAbout {
        isStarting = true
        defer { isStarting = false }

        let account = try await prepareConfigurationAndLauncher(accountStore: accountStore)
        let client = try MihonExtensionClient(account: account)
        if let alreadyRunning = try? await client.about() {
            return alreadyRunning
        }

        guard let dir = resolveDirectoryBookmark() else {
            throw Failure.directoryNotSelected
        }
        let access = dir.startAccessingSecurityScopedResource()
        defer { if access { dir.stopAccessingSecurityScopedResource() } }

        let launcherURL = dir.appendingPathComponent(Self.launcherScriptName, isDirectory: false)
        guard NSWorkspace.shared.open(launcherURL) else {
            throw Failure.launchFailed
        }

        for _ in 0..<30 {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(800))
            if let info = try? await client.about() {
                return info
            }
        }
        throw Failure.startupTimedOut
    }

    @discardableResult
    func installLaunchAgentInteractively(accountStore: MihonRuntimeAccountStore = .init()) async throws -> URL? {
        _ = try await prepareConfigurationAndLauncher(accountStore: accountStore)
        guard let dir = resolveDirectoryBookmark() else {
            throw Failure.directoryNotSelected
        }
        let access = dir.startAccessingSecurityScopedResource()
        defer { if access { dir.stopAccessingSecurityScopedResource() } }

        let launcherPath = dir.appendingPathComponent(Self.launcherScriptName, isDirectory: false).path
        let logPath = dir.appendingPathComponent("data/mihon-runtime.log", isDirectory: false).path

        let panel = NSSavePanel()
        panel.title = "安装开机静默后台服务（LaunchAgent）"
        panel.message = "保存到 ~/Library/LaunchAgents 后，macOS 登录时会自动在后台静默运行 127.0.0.1 Mihon 运行时（无需打开终端窗口）。"
        panel.nameFieldStringValue = "\(Self.launchAgentLabel).plist"
        panel.canCreateDirectories = true
        if let plistType = UTType.propertyList as UTType? {
            panel.allowedContentTypes = [plistType]
        }
        panel.directoryURL = Self.realUserHomeDirectory()
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        guard panel.runModal() == .OK, let plistURL = panel.url else { return nil }

        let plistData = try Self.renderLaunchAgentPlistData(
            label: Self.launchAgentLabel,
            launcherPath: launcherPath,
            workingDirectory: dir.path,
            logPath: logPath
        )
        try plistData.write(to: plistURL, options: .atomic)
        return plistURL
    }

    // MARK: - Pure Deterministic Renderers (Testable)

    nonisolated static func renderServerConf(port: Int, username: String, password: String) -> String {
        let escapedUser = escapeHOCON(username)
        let escapedPass = escapeHOCON(password)
        return """
        # Managed by Shiori — Loopback-only Mihon/Suwayomi runtime configuration
        server.ip = "127.0.0.1"
        server.port = \(port)
        server.authMode = "basic_auth"
        server.authUsername = "\(escapedUser)"
        server.authPassword = "\(escapedPass)"
        server.webUIEnabled = false
        server.initialOpenInBrowserEnabled = false
        server.systemTrayEnabled = false
        """ + "\n"
    }

    nonisolated static func renderLauncherScript(port: Int, jarFileName: String) -> String {
        let escapedJar = jarFileName.replacingOccurrences(of: "\"", with: "\\\"")
        return """
        #!/bin/zsh
        set -euo pipefail

        SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
        DATA_DIR="$SCRIPT_DIR/data"
        JAR_PATH="$SCRIPT_DIR/\(escapedJar)"
        PORT=\(port)

        if [[ ! -f "$JAR_PATH" ]]; then
          echo "错误：未找到运行时核心 $JAR_PATH"
          exit 1
        fi

        if /usr/bin/nc -z 127.0.0.1 "$PORT" >/dev/null 2>&1; then
          echo "Shiori Mihon 运行时已在 127.0.0.1:$PORT 运行中。"
          exit 0
        fi

        find_java() {
          if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/java" ]]; then
            echo "$JAVA_HOME/bin/java"
            return 0
          fi
          for candidate in \\
            "/opt/homebrew/opt/openjdk@21/bin/java" \\
            "/opt/homebrew/opt/openjdk/bin/java" \\
            "/usr/local/opt/openjdk@21/bin/java" \\
            "/usr/local/opt/openjdk/bin/java"; do
            if [[ -x "$candidate" ]]; then
              echo "$candidate"
              return 0
            fi
          done
          if [[ -x "/usr/libexec/java_home" ]]; then
            local jh
            if jh="$(/usr/libexec/java_home -v 21+ 2>/dev/null)" && [[ -x "$jh/bin/java" ]]; then
              echo "$jh/bin/java"
              return 0
            fi
          fi
          if command -v java >/dev/null 2>&1; then
            command -v java
            return 0
          fi
          return 1
        }

        if ! JAVA_BIN="$(find_java)"; then
          echo "未检测到 Java 21+ 运行环境。请先在终端安装："
          echo "  brew install --cask temurin@21"
          echo "或："
          echo "  brew install openjdk@21"
          exit 1
        fi

        echo "正在启动 Shiori 本机 Mihon 运行时（127.0.0.1:$PORT）…"
        echo "使用 Java：$JAVA_BIN"
        exec "$JAVA_BIN" \\
          -Dapple.awt.UIElement=true \\
          -Xmx768m \\
          -Dsuwayomi.tachidesk.config.server.rootDir="$DATA_DIR" \\
          -jar "$JAR_PATH"
        """ + "\n"
    }

    nonisolated static func renderLaunchAgentPlistData(
        label: String,
        launcherPath: String,
        workingDirectory: String,
        logPath: String
    ) throws -> Data {
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/bin/zsh", launcherPath],
            "WorkingDirectory": workingDirectory,
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Background",
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    // MARK: - Private Helpers

    nonisolated private static func escapeHOCON(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }

    nonisolated private static func generateRandomHexSecret(byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw Failure.randomGenerationFailed
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func realUserHomeDirectory() -> URL {
        if let pw = getpwuid(getuid()), let dirPtr = pw.pointee.pw_dir {
            let path = String(cString: dirPtr)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private func saveDirectoryBookmark(for url: URL) throws {
        let data = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(data, forKey: Self.bookmarkDefaultsKey)
    }

    private func resolveDirectoryBookmark() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkDefaultsKey) else {
            return nil
        }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        if isStale {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try? saveDirectoryBookmark(for: url)
        }
        return url
    }
}
