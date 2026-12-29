# Shiori 双端版本与构建

## 版本规则

应用名为 Shiori（栞），仓库与工程统一为 `Shiori.xcodeproj`（`ShioriMac`、`ShioriMobile`、`ShioriShared`），两端共用根目录的 `Shiori.xcconfig`。从 **2.0.0** 起，双端采用独立的应用标识 `com.astrolithia.ShioriMac` 与 `com.astrolithia.ShioriMobile`，不再包含上游原版 `Aidoku/` target。图标源文件为 `ShioriMac/AppIcon.icon` 与 `ShioriMobile/AppIcon.icon`，保持字节一致。

准备下一版时，按变更影响选择一项，**每次发布仅执行一次**，提交版本配置后从同一提交构建两端：

- `./scripts/bump-shiori-version.sh patch`：兼容修复及优化，例如 2.0.1。
- `./scripts/bump-shiori-version.sh minor`：向后兼容的新功能，例如 2.1.0。
- `./scripts/bump-shiori-version.sh major`：不兼容变更，例如 3.0.0。

构建号随以上操作自动加 1。只改一端也发布同一版本的两端安装包。重复构建不改版本，不把提交哈希拼进版本号和文件名。

## 双端打包

在选用 Xcode 27 的 Apple Silicon Mac 上运行：

```sh
out=$(mktemp -d)
./scripts/build-mac-dmg.sh "$out"
./scripts/build-ios-mobile-ipa.sh "$out"
(cd "$out" && shasum -a 256 Shiori-*-macOS.dmg Shiori-*-iOS.ipa > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)
```

不传目录时输出到 `~/Downloads`。已有同名异内容文件时脚本停止，测试构建用独立目录。Mac 为 arm64、macOS 27+、Ad Hoc 签名、未公证；DMG 挂载后检查签名、沙盒权限和 Applications 链接。iPhone / iPad 为 arm64、iOS 26+、未签名，需自行签名侧载。

## 双端发布

从干净提交构建并推送后，以 `shiori-v<版本>` 为唯一标签（例如 `shiori-v2.0.0`），在 `Astrolithia/Shiori` 创建正式 Latest Release，标题 `Shiori v<版本>`，附双端安装包、`SHA256SUMS.txt`、中文更新说明、签名状态和提交号。核对精确标签与回下载逐字节校验后清理临时目录，并同步更新 `Astrolithia/homebrew-tap` 的 `Casks/shiori.rb`。

## 从 1.x 旧版迁移到 2.0.0

Shiori 2.0.0 切换了全新的 Bundle ID（`com.astrolithia.ShioriMac` / `com.astrolithia.ShioriMobile`）与独立数据容器，会被系统视作全新应用：

- 迁移前请在 1.x 旧版中导出 `.aib` 备份或确认 WebDAV 同步已完成（`AidokuSync-v1.plist` 与 `.aib` / `.aidokumacbackup` 格式继续兼容导入）。
- 安装 Shiori 2.0.0 后，导入 `.aib` 备份或连接 WebDAV，并重新登录图源及 Shiori Server / 阅读服务器。
- 确认所有书库与阅读进度完整迁移后再移除旧版应用。
