# Mihon 图源扩展生态

Shiori 2.5.0 起支持完整的 **Mihon / Tachiyomi `.apk` 图源生态**，并将已安装的 Mihon `HttpSource` 直接桥接进 Shiori 现有的「浏览 / 书库 / 下载」体系：

- **深度融合体验**：每个 Mihon 图源以 `mihon.<64位确定性图源ID>` 注入 `AidokuMacRunner.Source`，与原生 `.aix` Wasm 图源共享书架收藏、分类管理、跨图源全局搜索、新章更新检查、双页/条漫阅读器、书签、页面 OCR、离线章节下载以及 WebDAV / `.aib` 备份图源标识。
- **完整插件生命周期**：在 Shiori 内原生管理 Mihon 扩展仓库（`index.min.json` / `repo.json` / `index.pb`，内置 **Keiyoushi 社区仓库**一键添加），按语言浏览、搜索、安装、更新、批量更新与卸载 `.apk` 扩展，或直接上传安装本机 `.apk` 插件包。
- **全类型扩展偏好编辑**：在「Mihon 图源扩展 → 已装图源」或任意 Mihon 图源右上角「配置」面板中，支持实时修改 `SwitchPreferenceCompat`、`CheckBoxPreference`、`ListPreference`、`MultiSelectListPreference` 与 `EditTextPreference`（如镜像域名、画质开关、自定义 UA 等）。

## 双端运行架构

由于 Mihon `.apk` 扩展包含编译后的 Dalvik DEX 字节码及复杂的 Android `OkHttp` 拦截器、Cloudflare/Cookie 签名与 `Bitmap` 拼图反混淆逻辑，Shiori 采用基于 [Suwayomi-Server v2.4.2373](https://github.com/Suwayomi/Suwayomi-Server/releases/tag/v2.4.2373) 的运行时协议：

1. **macOS 端（支持本机沙盒托管运行时 + 远程连接）**：
   - 打开「浏览 → Mihon 扩展…」（或菜单栏「图源 → Mihon 图源扩展…」）切换到「运行时与仓库」。
   - **本机托管模式**：授权一个托管文件夹后，可点击「一键下载官方核心 (`v2.4.2373`)」（自动流式校验官方 SHA-256 `dd05d523…`）或导入本地 JAR，随后点击「启动本机运行时」。Shiori 会自动生成仅绑定 `127.0.0.1` 回环地址的 `0600` Basic Auth 隔离配置（`server.conf`）、将随机生成的 192-bit 凭据存入系统钥匙串，并生成无头启动脚本（需本机安装 Java 21+，如 `brew install --cask temurin@21`）。亦可一键导出 `~/Library/LaunchAgents` 配置实现登录后后台静默运行。
   - **远程 HTTPS 模式**：也可直接连接自建的 HTTPS Suwayomi-Server 实例。
2. **iOS / iPadOS 端（轻量远程连接，零体积膨胀）**：
   - 打开「浏览 → Mihon 扩展」切换到「运行时与仓库」，填写在 Mac 或自建服务器上通过 HTTPS 暴露的运行时根地址与 Basic Auth 凭据。IPA 安装包保持轻量，无需内嵌百兆级 JVM。

## 安全与隐私边界

- **同源凭据隔离与禁止重定向**：Basic Auth 请求头仅在协议、主机与端口完全匹配当前配置的 Mihon 运行时源站时附加，且所有客户端、封面与阅读器请求均通过无重定向委托执行（遇到 `3xx` 立即终止，绝不向第三方 CDN 或重定向目标泄露凭据）。
- **传输加密**：远程运行时强制要求 `https://`；仅 `127.0.0.1` / `[::1]` 本机回环地址允许使用 `http://`。
- **无痕阅读保护**：开启 Shiori 无痕阅读时，章节页数准备自动走 OPDS 单话元数据接口（`/api/opds/v1.2/series/…/chapter/…/metadata`），每页图片请求强制附带 `updateProgress=false`，避免触发服务端进度回写或外部 KOReader 同步。
- **跨实例确定性键**：漫画与章节在书库、下载与 WebDAV 同步中始终以图源相对路径 `url` 作为稳定主键（而非单实例自增整数 `id`）；切换服务器或冷启动时通过 GraphQL `mangas(condition: { sourceId, url })` 自动解析目标实例的本地 ID。

## 回归验证

在完成一次 macOS Release 构建（生成 `AidokuMacRunner` 编译产物）后运行：

```sh
./scripts/check-mihon.sh
```

该脚本编译完整客户端、桥接器与 macOS 托管配置生成器，并在随机回环端口启动合成的 HTTP + GraphQL 测试桩，逐项验证：同源 Basic Auth 与跨源隔离、`302` 重定向拦截、GraphQL `extensionStores` 与旧版 `extensionRepos` 自动回退、扩展市场安装/更新/卸载、本地 `.apk` `multipart/form-data` 上传与魔数校验、多语言同步过滤、7 种搜索筛选器序列化、冷启动跨实例漫画 ID 解析、章节倒序映射、无痕阅读元数据隔离以及全部 4 大类扩展偏好读写。
