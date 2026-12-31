# Mihon 与 Tachimanga 图源扩展生态

Shiori 2.5.0+ 支持完整的 **Mihon / Tachimanga / Tachiyomi 图源生态**，并在 **2.6.0** 起原生兼容 Tachimanga 的 `index.pb` 协议缓冲仓库与 `.tmb` / `.tachibk` 书架备份无损导入，将所有已安装的 `HttpSource` 直接桥接进 Shiori 现有的「浏览 / 书库 / 下载」体系：

- **深度融合体验**：每个 Mihon / Tachimanga 图源以 `mihon.<64位确定性图源ID>` 注入 `AidokuMacRunner.Source`，与原生 `.aix` Wasm 图源共享书架收藏、分类管理、跨图源全局搜索、新章更新检查、双页/条漫阅读器、书签、页面 OCR、离线章节下载以及 WebDAV / `.aib` 备份图源标识。
- **Tachimanga 与 Mihon 仓库原生通用**：Tachimanga 与 Mihon 共用同一套扩展仓库标准（现代仓库如 **Keiyoushi** 使用内含预编译 `.jar` 与 `.apk` 的 Gzip 压缩 Protobuf 索引 `index.pb`）。Shiori 内置 Keiyoushi `index.pb` 一键添加，自动兼容 Tachimanga 风格的 `https://github.com/<owner>/<repo>/raw/<branch>/index.pb` 链接及旧版 `index.min.json` / `repo.json` 链接，并支持上传安装本机 `.apk` 插件包。
- **Tachimanga (`.tmb`) 与 Mihon (`.tachibk` / `.proto.gz`) 备份无损导入**：在「设置 → 备份与恢复」或「浏览 → Mihon 图源扩展 → 导入备份」中，可直接选择 Tachimanga 导出的 `.tmb`（双层 ZIP 内嵌 `tachimanga.db` SQLite 数据库）或 Mihon / Tachimanga Pro 导出的 `.tachibk` / `.proto.gz`（Gzip Protobuf），无损合并收藏作品、分类归属、已读话数、续读页码与阅读历史，并可一键将备份内的扩展仓库同步至运行时。
- **全类型扩展偏好编辑**：在「Mihon 图源扩展 → 已装图源」或任意 Mihon 图源右上角「配置」面板中，支持实时修改 `SwitchPreferenceCompat`、`CheckBoxPreference`、`ListPreference`、`MultiSelectListPreference` 与 `EditTextPreference`（如镜像域名、画质开关、自定义 UA 等）。

### 备份合并规则（2.6.1 起）

- **同一份备份内**：同一图源 ID 和作品路径的多条收藏只生成一本书，保留首条书籍信息，合并所有分类、章节和阅读历史。相同章节优先保留已读状态，其次取较远的页码；历史取最近的阅读时间。Mihon 分类优先匹配唯一的排序值，否则按原始位置匹配。名称只有大小写或全半角差异的分类会合并，成员不重复。
- **与本机书库合并时**：只给尚未分类的作品补归属，不改动已有归类。本机已有章节进度时，即使备份里的页码更靠后或标为已读，也保留本机进度。本机已有阅读历史的章节同样受保护，避免重新标记已手动改为未读的章节。
- **同名分类**：按标识区分。比如本机手动建过 `Reading`，首次导入可能另建 `Reading（备份 2）`，不会把两组作品混在一起。自 2.6.1 起，外部分类按规范化名称生成稳定标识。之后即使在本机改名，再导入原备份仍会认出该分类，不会重复创建。旧版本导入的随机标识不会被改写。
- 分类数、成员关系数或进度数超过书库上限时，导入会报错，不会只恢复前一部分。
- `.tmb` 缺少总页数时仍可恢复续读页码。仅含书架、不含章节表的备份也可导入；如果存在章节表但缺少作品关联等必要字段，会提示备份无效。

### 重复导入验收（2.6.1）

在 `a53053f0` 的 Debug 构建上，用 iOS 26.2 的 iPhone 17 Pro 和 iPad Pro 11 英寸（M5）模拟器分别执行以下检查，均通过。使用空白测试书库和合成的 `.tachibk`，不涉及真实账号或图源服务。

1. 准备一部收藏作品，归入唯一分类 `Reading`（排序值及作品引用均为 `7`，而非位置 `0`），包含一条未读完的章节进度和一条阅读历史。
2. 在「设置 → 备份与恢复」打开文件选择器，先取消，再打开并选择测试文件。确认合并后，作品、分类、归类、章节进度、阅读历史各增加 **1** 条。
3. 完全退出并重启应用，再选同一份文件。以上五项均为 **0**，提示保护本机已有进度，且「本机已包含全部内容」按钮不可用。

这项检查不代替真机侧载或真实备份兼容性验收。`.tmb` 的字段兼容性由下方 `check-mihon.sh` 检查。

## 双端轻量运行架构

由于图源扩展包含编译后的 JVM / Dalvik 字节码及复杂的 `OkHttp` 拦截器与拼图反混淆逻辑，Shiori 采用基于 [Suwayomi-Server v2.4.2373](https://github.com/Suwayomi/Suwayomi-Server/releases/tag/v2.4.2373) 的轻量双端架构（IPA 保持 ~14 MB，无需在手机端内嵌百兆级 OpenJDK Zero 解释器）：

1. **macOS 端（支持本机沙盒托管运行时 + 远程连接）**：
   - 打开「浏览 → Mihon 扩展…」（或菜单栏「图源 → Mihon 图源扩展…」）切换到「运行时与仓库」。
   - **本机托管模式**：授权一个托管文件夹后，可点击「一键下载官方核心 (`v2.4.2373`)」（自动流式校验官方 SHA-256 `dd05d523…`）或导入本地 JAR，随后点击「启动本机运行时」。Shiori 会自动生成仅绑定 `127.0.0.1` 回环地址的 `0600` Basic Auth 隔离配置（`server.conf`）、将随机生成的 192-bit 凭据存入系统钥匙串，并生成无头启动脚本（需本机安装 Java 21+，如 `brew install --cask temurin@21`）。亦可一键导出 `~/Library/LaunchAgents` 配置实现登录后后台静默运行。
   - **远程 HTTPS 模式**：也可直接连接自建的 HTTPS Suwayomi-Server 实例。
2. **iOS / iPadOS 端（轻量远程连接，零体积膨胀）**：
   - 打开「浏览 → Mihon 扩展」切换到「运行时与仓库」，填写在 Mac 或自建服务器上通过 HTTPS 暴露的运行时根地址与 Basic Auth 凭据。

## 连接、移除与恢复

- 「Suwayomi」用于访问服务器书库，「Mihon 扩展」用于管理扩展并把图源同步到浏览页。两个入口优先使用各自保存的连接；没有保存时可复用另一入口的凭据，不复制到本入口。临时连接不会保存。断开后该入口暂停自动连接，手动重连才恢复；忘记连接只删除本入口保存的凭据。
- 「浏览 → 从本机移除」和 WebDAV 同步删除只影响本机图源缓存，不卸载服务器上的扩展。刷新、切换语言范围和安装扩展都保留移除记录。要恢复，请在「已装图源 → 恢复已移除图源…」确认。恢复会清除本机移除记录，按当前语言范围同步。
- 只有在扩展市场确认「从服务器卸载…」才会卸载整个扩展包，影响其所有语言图源和使用该服务器的其他设备。
- 扩展市场与已装图源分别保留搜索词。连接成功但读取目录失败时，不必删除连接，可在「运行时与仓库」重试同步。

## 安全与隐私边界

- **同源凭据隔离与禁止重定向**：Basic Auth 请求头仅在协议、主机与端口完全匹配当前配置的 Mihon 运行时源站时附加，且所有客户端、封面与阅读器请求均通过无重定向委托执行（遇到 `3xx` 立即终止，绝不向第三方 CDN 或重定向目标泄露凭据）。
- **传输加密**：远程运行时强制要求 `https://`；仅 `127.0.0.1` / `[::1]` 本机回环地址允许使用 `http://`。
- **无痕阅读保护**：开启 Shiori 无痕阅读时，章节页数准备自动走 OPDS 单话元数据接口（`/api/opds/v1.2/series/…/chapter/…/metadata`），每页图片请求强制附带 `updateProgress=false`，避免触发服务端进度回写或外部 KOReader 同步。
- **跨实例确定性键**：漫画与章节在书库、下载、Tachimanga/Mihon 备份导入与 WebDAV 同步中始终以 64 位图源 ID + 图源相对路径 `url` 作为稳定主键；切换服务器或冷启动时通过 GraphQL `mangas(condition: { sourceId, url })` 自动解析目标实例的本地 ID。

## 回归验证

在完成一次 macOS Release 构建（生成 `AidokuMacRunner` 编译产物）后运行：

```sh
./scripts/check-mihon.sh
```

该脚本编译完整客户端、桥接器、备份导入器与 macOS 托管配置生成器，并在随机回环端口启动合成的 HTTP + GraphQL 测试桩，逐项验证：同源 Basic Auth 与跨源隔离、`302` 重定向拦截、Tachimanga `index.pb` 链接规范化、GraphQL `extensionStores` 与旧版 `extensionRepos` 自动回退、扩展市场安装/更新/卸载、本地 `.apk` 上传、多语言同步过滤、7 种搜索筛选器序列化、冷启动跨实例漫画 ID 解析、章节倒序映射、无痕阅读元数据隔离、4 大类扩展偏好读写，以及 **Tachimanga `.tmb`（SQLite）与 Mihon `.tachibk`（Gzipped Protobuf）无损导入与 `.aib` 往返校验**。
