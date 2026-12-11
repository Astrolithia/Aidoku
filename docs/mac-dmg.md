# macOS DMG 构建

GitHub Actions 的 **Build macOS DMG** 工作流在 `main` 的 Mac 源码、项目或打包配置有变更时自动运行。也可以打开该工作流，点击 **Run workflow** 手动重建 `main`。它使用 GitHub 的 Apple silicon `xcode-27` 托管环境，不依赖开发 Mac 在线，也不运行测试。

打开成功的运行记录，在 **Artifacts** 下载 `AidokuMac-…-arm64`，解压得到 DMG 和 `SHA256SUMS.txt`。产物保留 30 天。工作流复用 `scripts/build-mac-dmg.sh`，打包 `AidokuMac` 的 Release 版本，并验证磁盘映像完整性、挂载后的 App 签名及沙盒权限。

这是 **Apple silicon / macOS 27+** 的临时（ad-hoc）签名包，不是 Developer ID 公证版。工作流不读取个人凭据、不自动发布 GitHub Release，也不会安装或启动 App。对外公证发布需单独配置，iOS 的 IPA 工作流不受影响。

在 Apple silicon Mac 上手动打包仍可用：

```sh
./scripts/build-mac-dmg.sh ~/Downloads
```

## 版本标签与 Release 草稿

普通的 `main` 推送和手动运行仍只上传 Actions 工件。准备发版时，给 `main` 上已经包含工作流的提交打一个 `aidokumac-v…` 标签，再只推送这一个标签。标签的版本号要与 `AidokuMac` 的 `MARKETING_VERSION` 一致（`1.0` 和 `1.0.0` 视作同一版本）。例如，当前版本可用 `aidokumac-v1.0`：

```sh
git tag -a aidokumac-v1.0 -m 'AidokuMac 1.0'
git -c core.hooksPath=/dev/null push origin refs/tags/aidokumac-v1.0
```

标签构建完成后，Actions 会验证标签仍指向构建的提交和产物校验和，再在 **Releases** 创建草稿并附上 DMG、`SHA256SUMS.txt`。如果同一标签已经有发行版，工作流不会覆盖原文件；若附件不完整，请先检查草稿和该次构建产物。草稿不会标为仓库的 Latest，也不会触发 IPA 打包或 AltStore 更新。

确认安装、旧书库和 OPDS 续读没问题后，由维护者在网页上补齐说明并点 **Publish release**。工作流不代替实机验收，也不执行 Apple 公证。
