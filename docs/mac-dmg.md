# Shiori 双端版本与构建

## 版本规则

应用名为 Shiori（栞），两端共用仓库根目录的 `Shiori.xcconfig`。1.3.0 (4) 承接旧 Mac 版 1.2 (3) 和 iPhone 版 0.1 (1)。保留原 target、模块名、应用标识和存储目录，图标源文件为两端各自的 `AppIcon.icon`，需保持一致。不要改动原版 `Aidoku/`。

准备下一版时，按变更影响选择一项，**每次发布仅执行一次**，提交版本配置后从同一提交构建两端：

- `./scripts/bump-shiori-version.sh patch`：兼容修复及优化，例如 1.3.1。
- `./scripts/bump-shiori-version.sh minor`：向后兼容的新功能，例如 1.4.0。
- `./scripts/bump-shiori-version.sh major`：不兼容变更，例如 2.0.0。

构建号随以上操作自动加 1。只改一端也发布同一版本的两端安装包。重复构建不改版本，不把提交哈希拼进版本号和文件名。

## 双端打包

在选用 Xcode 27 的 Apple Silicon Mac 上运行：

```sh
out=$(mktemp -d)
./scripts/build-mac-dmg.sh "$out"
./scripts/build-ios-mobile-ipa.sh "$out"
(cd "$out" && shasum -a 256 Shiori-*-macOS.dmg Shiori-*-iOS.ipa > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)
```

不传目录时输出到 ~/Downloads。已有同名异内容文件时脚本停止，测试构建用独立目录。Mac 为 arm64、macOS 27+、Ad Hoc 签名、未公证；DMG 挂载后检查签名、沙盒权限和 Applications 链接。iPhone 为 arm64、iOS 26+、未签名，需自行签名侧载。

## 双端发布

从干净提交构建并推送后，以 `shiori-v<版本>` 为唯一标签（例如 `shiori-v1.3.0`），发布标题 `Shiori v<版本>`，附双端安装包、SHA256SUMS.txt、中文更新说明、签名状态和提交号。核对标签、回下载校验，再保留 Downloads 副本；不覆盖历史文件。该标签不触发上游 AltStore 更新。

GitHub Actions 的 Build macOS DMG、Build iOS Mobile IPA 仍可手动单独验证，或随 main 的相关修改运行。单平台旧标签仅供旧流程创建草稿，不用于双端正式发版。

## 从旧版升级

- Mac：退出 AidokuMac，复制 Shiori.app 到「应用程序」。新旧文件名不同，不会自动替换；请勿同时运行。确认新应用可以访问书库后再移除旧 App，不要清理容器。
- iPhone：沿用原签名身份和实际 Bundle ID 覆盖安装，不要先卸载。若签名工具为新应用分配不同标识，先停止安装，检查设置并备份。
- 保留 WebDAV 的目录及文件名，沿用原有 .aib 备份格式。真实设备上的授权与数据保留仍需安装后核对。
