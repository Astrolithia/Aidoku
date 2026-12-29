# Shiori 书源迁移

在 iPhone、iPad 的书库作品菜单或 Mac 的作品右键菜单中选择「更换书源」。同一书源的多本收藏可在书库筛选菜单选择「批量换源 → 原书源」。只需本地收藏，原书源可以已经卸载。

1. 核对关键词和目标书源后点「搜索其他书源」。默认向其余已安装书源发送关键词，每个书源仅展示第一页；可缩短关键词或限定一个书源。
2. 选择一个候选，核对标题、书源和章节预览。没有可用目录不能迁入。原目录不可用时只用本机历史中的章节标题；无法确认的条目不迁移，不根据列表位置、跨源 ID 或相似度猜测。
3. 单本点击「确认迁移」。批量时逐本「加入迁移清单」，再统一确认。加入不写书库，退出会丢弃未提交的清单。同一批不能把两本书合到同一目标。失败项可重新选择，已成功项不再提交。

## 数据边界

- 分类取并集。已有目标保留元数据，进度或历史有冲突的章节跳过；未匹配、锁定、重名、卷号冲突和无法核对总页数的未读完漫画不会强行迁入。漫画未完成页码沿用备份机制，需实际总页数相同；小说继承文字偏移，正文或排版变化可能导致位置不同。
- 默认保留原收藏和原进度，**匹配到的历史记录会改指向目标**，保持时间，不挤出其他历史。只有所有本地记录均可匹配时，才可选择同时移出原收藏。下载、封面覆盖和页面旋转等仍属于原书，不跨源复制。
- 预览后本地进度、历史、分类归属、目标版本或收藏状态发生变化时，需重新预览。阅读、同步、备份或已打开同步预览时不提交。单本保存出错会尝试回滚新增进度和分类；清单不是跨作品事务。不同存储之间不保证进程崩溃时的原子性。批量操作前建议导出本地备份。
- 使用正常的 WebDAV 合并和删除标记，无新协议。选择移出原收藏后，这项变更也会同步至其他设备。

## 隔离回归

```zsh
(
  set -e
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
    ShioriShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages}.swift \
    ShioriShared/Community{MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift \
    ShioriShared/{WebDAVMerge,CommunityMigrationPlan}.swift Tests/CommunityMigrationChecks.swift -o "$tmp/check"
  "$tmp/check"
)
```

另执行 [WebDAV 隔离测试](webdav-sync.md#可重复验证)，其中临时书库测试覆盖换源、分类合并和重启读取。

真机验收待执行：使用测试书库与专用 WebDAV 目录，核对双端搜索、取消、确认、失败重试、历史跳转、续读页码、移出原收藏后另一端拉取及原设备再次同步；不得以隔离测试代替签名、网络和交互验证。
