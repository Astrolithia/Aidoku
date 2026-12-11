# macOS DMG 构建

GitHub Actions 的 **Build macOS DMG** 工作流在 `main` 的 Mac 源码、项目或打包配置有变更时自动运行。也可以打开该工作流，点击 **Run workflow** 手动重建 `main`。它使用 GitHub 的 Apple silicon `xcode-27` 托管环境，不依赖开发 Mac 在线，也不运行测试。

打开成功的运行记录，在 **Artifacts** 下载 `AidokuMac-…-arm64`，解压得到 DMG 和 `SHA256SUMS.txt`。产物保留 30 天。工作流复用 `scripts/build-mac-dmg.sh`，打包 `AidokuMac` 的 Release 版本，并验证磁盘映像完整性、挂载后的 App 签名及沙盒权限。

这是 **Apple silicon / macOS 27+** 的临时（ad-hoc）签名包，不是 Developer ID 公证版。工作流不读取个人凭据、不自动发布 GitHub Release，也不会安装或启动 App。对外公证发布需单独配置，iOS 的 IPA 工作流不受影响。

在 Apple silicon Mac 上手动打包仍可用：

```sh
./scripts/build-mac-dmg.sh ~/Downloads
```
