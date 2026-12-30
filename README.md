# Shiori · 栞

[官网](https://shiori.astrolithia.site/) · [在线文档](https://shiori.astrolithia.site/docs/) · [下载 Shiori（iOS / iPadOS / macOS）](https://github.com/Astrolithia/Shiori/releases/latest)

[版本与构建](docs/mac-dmg.md) · [Mihon 与 Tachimanga 图源](docs/mihon.md) · [备份](docs/mac-backup.md) · [WebDAV](docs/webdav-sync.md) · [OPDS 与 Shiori Server](docs/shiori-server.md) · [Bangumi 追踪](docs/bangumi.md) · [漫画图像增强](docs/image-enhancement.md) · [识别文字与查词](docs/page-ocr.md) · [生词本与笔记](docs/vocabulary-notes.md) · [Komga 书库](docs/komga.md) · [Kavita 书库](docs/kavita.md) · [Suwayomi 书库](docs/suwayomi.md)

Shiori（栞）是面向 Apple 平台（macOS / iOS / iPadOS）的独立漫画与轻小说阅读器，基于 [Aidoku](https://github.com/Aidoku/Aidoku) 社区生态演进而来。

> 从 **Shiori 2.0.0** 起，仓库、工程、目录与应用标识全面统一为 Shiori 标准（`Shiori.xcodeproj`、`ShioriMac`、`ShioriMobile`、`ShioriShared`、`com.astrolithia.ShioriMac` / `com.astrolithia.ShioriMobile`）。旧版用户请先在旧应用中导出 `.aib` 备份或通过 WebDAV 同步，再在新应用中导入并重新登录书源与服务器。

## 项目结构

- `Shiori.xcodeproj`：Xcode 工程（含 `ShioriMac` 与 `ShioriMobile` 两个 target）
- `ShioriMac/`：macOS 27+ 原生应用代码与图标资源
- `ShioriMobile/`：iOS / iPadOS 26+ 原生应用代码与图标资源
- `ShioriShared/`：三端共享的阅读器、书架、书源、OPDS / Shiori Server、WebDAV、备份与追踪逻辑
- `Tests/`：命令行合成回归测试套件（通过 `scripts/check-*.sh` 运行）
- `scripts/`：双端 Release 打包、版本递增与回归检查脚本

## 双端构建

在选用 Xcode 27 的 Apple Silicon Mac 上运行：

```sh
./scripts/build-mac-dmg.sh
./scripts/build-ios-mobile-ipa.sh
```

两端共用 `Shiori.xcconfig`，输出 `Shiori-<version>-macOS.dmg`（Apple Silicon, macOS 27+, Ad Hoc 签名未公证）和 `Shiori-<version>-iOS.ipa`（arm64, iOS 26+, 未签名自行侧载）。默认输出至 `~/Downloads`，传入目录参数时输出到指定目录且不会覆盖已有异内容文件。Xcode 构建缓存分别位于 `~/Library/Caches/ShioriMac-dmg` 与 `~/Library/Caches/ShioriMobile-ipa`。

通过 Homebrew 安装或更新 macOS 版：

```sh
brew tap astrolithia/tap
brew install --cask shiori
```

通过订阅源在 iOS / iPadOS 上安装与自动获取更新（支持 LCSign、AltStore、SideStore、Feather、LiveContainer 等）：

```text
https://raw.githubusercontent.com/Astrolithia/Shiori/altstore/apps.json
```

### 离线验收版（macOS）

如需构建独立沙盒、带可复现样例书架的 Debug 验收版（`ShioriMacAcceptance.app`），参见 [shelf-acceptance.md](docs/shelf-acceptance.md)。

### 社区图源与 Mihon / Tachimanga 扩展运行时

`ShioriMac` 与 `ShioriMobile` 使用固定版本的 [AidokuMacRunner](https://github.com/Astrolithia/AidokuMacRunner) 运行 `.aix` Wasm 图源，并通过 [Mihon / Tachimanga 图源桥接与备份迁移层](docs/mihon.md)（兼容 Tachimanga `index.pb` / `.tmb` 备份、Mihon `.tachibk` 备份、Suwayomi-Server v2.4.2373+ 协议及 macOS 本机沙盒托管运行时）将海量漫画扩展直接融入同一套浏览、书架、阅读与离线下载流程。

## 许可与致谢

本项目沿用 [GPLv3](LICENSE) 协议，感谢 [Aidoku](https://github.com/Aidoku/Aidoku) 及其社区生态。
