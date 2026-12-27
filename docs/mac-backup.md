# 统一 Aidoku 备份（.aib）

Shiori 的 Mac 和 iPhone 版（原 AidokuMac 与 Aidoku+）共用「设置 → 备份与恢复」。手动导出、本地定期备份及恢复前副本使用同一二进制 property list `.aib` 格式。

## 本地副本

- 自动备份默认关闭。选择每天、每 3 天或每周后立即检查，以后启动或回到前台时检查距上次成功的定期备份是否满 24、72 或 168 小时。不注册后台任务，不保证固定时刻运行。多窗口共用同一处理队列，忙时不重复启动。
- 「立即备份到本机」无需打开自动备份，也计入定期副本。默认保留 5 份，可选择 1、3、5、10、20 份。写入同目录临时文件，核对字节并重新解码通过后再发布，之后才清理同类旧文件。手动导出到用户所选目录的文件不参与轮换。
- 每次确认恢复（含原版分项导入）先单独保存一份当前非空书库，保留最近 5 份，不影响定期备份时间。书库与分类都为空时跳过；无法读取本机数据或写入副本时停止导入。预览不写入。副本仍按补缺规则恢复，**不是清空当前库或撤销新增记录**。
- 文件位于应用沙盒 `Application Support/AidokuMac/Backups` 或 `Application Support/AidokuMobile/Backups`。在「本地副本」中可预览、导出或删除。卸载可能移除沙盒，重要副本请导出到其他位置；`.aib` 未加密，包含个人阅读数据。

## 字段与兼容边界

标准字段按上游 Aidoku v0.9.1（`40e3311a597e2debfb1b530da63b883248a68a04`）的 `Aidoku/Core/Backup/Models/` 模型写入：

- `library`、`manga`、`sources`、`date`：精确的图源／作品 ID、显示资料和时间。
- `categories[].title/sort/group` 与 `library[].categories`：分类及按分类名称建立的作品归属。
- `history`：章节已读标记，或有实际总页数的漫画续读（标准的一基页码）。不伪造小说页码，也不把小说文字偏移写成漫画页码。

可选的 `aidokuMac` 字典独立版本化，含分类 UUID、图源显示名、小说 UTF-16 偏移／标准字段无法表达的本机位置、自定义封面原件和可选的 `recent`（收藏作品的近期阅读历史，最多 100 条）。未带 `recent` 的旧备份仍可读取，不根据进度虚构浏览记录。恢复时先对标准字段和扩展的作品、章节身份及状态做一致性检查，扩展不能引入书库之外的作品。

上游 `Backup.load(from:)` 用 Codable 解码已知标准字段，因此会忽略 `aidokuMac`。**上游重新导出不会保留这个扩展**，不能承诺通过 iPhone 往返后保留自定义封面或小说位置。上游恢复可能替换书库和历史，须先备份原资料。代码兼容性核对不等于真实 iPhone 验收。

## 恢复规则

- Shiori 统一备份及旧版 Mac 备份预览按图源 ID 核对整个备份，列出本机缺失的图源和受影响的作品数；同名但 ID 不同的图源分别列出。无法读取安装目录时明确提示，不推断为全部缺失。缺少图源不阻止恢复离线记录，备份不会安装图源。
- 有 `aidokuMac` 扩展的 `.aib`：按精确 ID 匹配，补缺失作品、分类归属、章节状态、历史及封面。先恢复进度再补历史；若历史已存在，保护对应章节，避免撤销用户手动标为未读的操作。
- 没有扩展的原版 `.aib`：建议按 **书库 → 分类 → 已读标记 → 续读页码 → 阅读历史** 的顺序分项导入。先导入历史可能使对应进度被保护。漫画页码只在打开章节并确认实际总页数一致后使用。历史最多 100 条，按日期填补空位，不挤掉本机记录。
- 原版导入时，作品与章节标识须符合本机备份格式，标识和标题最多 4096 个 UTF-8 字节且不含空字符。不截短标识；跳过不兼容的标识或作品资料，章节标题可回退到章节号或“未命名章节”，避免导入后无法再次备份。
- 原版普通分类按名称匹配（忽略大小写和全半角差异），只归类已入库、图源可用且尚未分类的作品。确认导入时再次检查图源，跳过预览后被卸载的图源所对应的作品归属。仅创建缺失分类，不清空或替换原分类。分组、规则分类与不合法名称不导入。导入结果按新增分类数与新增归属数之和统计。
- 未知字段、图源设置、订阅列表、追踪与内置服务等不直接写入本机；预览会提示未支持的内容和缺失图源。
- 初期 `.aidokumacbackup`：仅保留读取兼容，不再导出。不能只改扩展名来转换。

新 `.aib` 最多 64 MiB，自定义封面合计最多 48 MiB。文件不包含本地书架、下载、未收藏作品的浏览历史、站点 URL、登录密码、Cookie、令牌或钥匙串条目。图源包另行安装。

## 验证

在仓库根目录运行以下隔离检查（Xcode 27，zsh）。测试使用临时目录和独立的 UserDefaults suite，不读取个人备份。

```zsh
(
  set -e
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  for check in CommunityBackupPreviewChecks CommunityBackupArchiveChecks CommunityLibraryCategoriesChecks; do
    xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
      AidokuShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages}.swift \
      AidokuShared/Community{MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift \
      "Tests/$check.swift" -o "$tmp/$check"
    "$tmp/$check"
  done
)
```

隔离样例的手动验收见 `docs/shelf-acceptance.md` 第 23 节。正式文件选择和保存面板使用正常 App 验收；独立验收版只能在自身沙盒内读写。

## 与 WebDAV 同步的边界

本地备份不联网。[WebDAV 双向同步（#14）](webdav-sync.md) 独立保存基线、变更和删除标记，使用强 ETag 做条件写入，坚果云也可使用经检测的排他写锁，不会将 `.aib` 上传覆盖另一端。备份用于同步前保护、初次迁移和手动恢复。服务器密码留在本机钥匙串，不进入 `.aib`。
