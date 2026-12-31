# Shiori 双端 WebDAV 同步（#14）

更名前后的客户端复用同一份 `AidokuSync-v1.plist`。升级不需要重建目录、改名或重新初始化。

仅这两个客户端理解 v1 协议。原版用户请先用 `.aib` [迁移](mac-backup.md)，原版客户端不会参与同步。无需 CloudKit 容器。默认未连接，自动同步默认关闭。

## 配置

1. 在可信的 HTTPS WebDAV 服务创建一个**专用私有目录**。两台设备用相同的最终目录 URL（不含账号、密码、查询或片段），不要填写文件 URL。需支持 HTTP Basic、Depth: 0 PROPFIND、GET、PUT、DELETE、强 ETag、If-Match、If-None-Match（坚果云的排他锁兼容路径见下文）。建议为此目录单独授权应用密码。不会跟随重定向，也不绕过系统证书检查。
2. Mac 进入「设置 → 跨设备同步 → WebDAV 同步」，iPhone 进入「设置 → WebDAV 同步」。本机输入账号、密码，点「测试连接并保存」。普通服务连接测试只读；坚果云会自动运行临时文件检测。密码进本机钥匙串，连接信息与基线分别按此连接的 UUID 保存。切换目录或账号前先断开；同一账号可重新测试并更新密码。
3. 先在第一台设备「预览同步差异」，核查新增、移除、章节与分类变化后确认。**第二台再预览并确认**，最后回到第一台再同步一次。首次没有基线，空书库不是清空指令。若两端均已有内容，先各自手动导出 `.aib` 留存；自动安全副本只覆盖本机可备份内容，恢复是补缺，不是撤销整个同步。
4. 成功后可分别开启「自动同步」。回到前台、书库或历史变化、手动标记、离开阅读器会尝试同步，短时间的重复触发合并。不驻留后台，不承诺实时。同步中断、冲突、清空或失败时请回到设置查看提示，重新预览再确认。关闭开关保留手动同步；「断开并清除凭据」清除本机连接、密码和基线，**不会删除云端文件**。

## 坚果云连接与写入排查

- 账号大小写与坚果云网页端的账户信息保持一致，确认在该账号下已创建专用同步文件夹，例如 https://dav.jianguoyun.com/dav/aidoku/ 。不要使用其他软件的同步目录。连接阶段 404 请先核对目录和账号。
- 仅对 HTTPS 的 `dav.jianguoyun.com` 使用专用策略，不使用 `If-None-Match: *` 防重复创建，也不依赖无引号的 ETag。真实服务隔离测试中，条件重复 PUT 返回过 204 且确实覆盖原文；缺失文件 LOCK 返回 404。正式文件永远不用无条件 PUT 或 DELETE。
- 连接坚果云时自动检测。也可以取消待确认预览后运行「检测安全写入（仅临时文件）」。检测会读取目录及现有同步文件，只写入随机临时文件，不上传书库、不改变基线。排他锁和首建单独报告；网络、认证或限流错误会中断检测。可复制诊断报告，不含地址、账号、密码、令牌、内容或原始响应。
- **新文件**：用随机临时文件验证 `MOVE` + `Overwrite: F`。目标存在时 409 和 412 仅在两份原文均未变时通过。再并发移动两个文件到同一新名称，必须只有一方返回 201，另一方为 409 或 412，核对目标、源文件消失及失败方原文。只有确认预览后才把书库写到同目录的 `AidokuStage-*.plist`，回读后防覆盖改名。正式改名只有 201 且回读一致才算成功。遇到 409/412，若存在有效的新文件，则重新合并并要求再次确认；若仍不存在则报错，不自动重传。网络中断可能遗留含阅读数据的暂存文件，不要公开分享。
- **已有文件**：验证排他锁会拒绝无令牌、错误令牌、写入后绕过与释放后重放，并回读内容。正式更新时加锁后再核对预览版本，携带令牌写入（200/201/204），回读一致并成功解锁后才继续。手动检测若只有首建不支持，已有同步文件仍可用通过验证的排他锁更新。
- 同一连接、账号和目录的验证最多复用 24 小时，不跨设备。只验证过更新不能授权首建。重新测试、换密码、断开或同步失败会清除或刷新记录。过期后在下一次实际写入前按需重测；不会缓存正式文件版本来代替回读。
- **若服务器也不支持防覆盖改名**：仅当已有文件排他锁检测通过且从未同步时，才会提供「导出空白初始化文件」。只用一台设备导出到本机，确认坚果云专用目录是全新的空目录后，通过网页上传导出的 `AidokuSync-v1.plist` 一次。它只含新的书库标识和空数据，不是零字节文件。若云端已有同名文件或提示覆盖，请立即停止。上传后重新检测、预览并确认，再从第二台设备同步。
- 空文件不会当作空库或自动覆盖。锁冲突时请稍后重试。避免反复运行手动检测，以免触发服务方限流。

## 数据与恢复

- 同步图源收藏（图源 ID + 作品 key）、已安装社区书源 ID 清单、普通分类及归属、章节已读与未读、页码、小说 UTF-16 位置、作品可读章节目录快照和收藏作品最近 100 条历史。保留本机现有书名、封面和排序；不传输 `.aix` 插件包、封面图片、作品 URL、下载、本地书架、网站会话或凭据。未收藏历史留在本机并优先占用本机历史容量。取消收藏或卸载书源不清除本机原有阅读数据。
- **章节目录快照同步与自动后台补齐**：WebDAV 同步会向后兼容地同步每部在库作品的可读章节目录快照（不含新章红点基线），因此一端已浏览或检查过的漫画同步到另一端后无需点开详情页即可直接统计未读章节数并参与「有未读章节」筛选。若同步、补装书源或导入备份后仍有作品缺少目录，客户端会在后台按图源轮询限速自动补齐并逐本落盘（失败作品进入冷却期，不干扰手动检查新章或 WebDAV 写入）。
- **书源同步与自动补装**：同步只传输已安装社区书源的 ID 清单与移除墓碑，保持与旧版 `AidokuSync-v1.plist` 协议向后兼容（混用旧客户端时不会误删本机书源）。合并后本机缺失的书源会在同步完成后自动从社区官方目录下载、校验并安装；未安装成功或目录未收录的书源不会写入本机基线（因此不会在下一次同步时反删云端清单），并可在「WebDAV 同步」设置页查看原因及一键重试「补装缺失书源」。涉及卸载本机已安装书源或清空书源时，自动同步会暂停并要求在预览中显式确认。
- **缺图自动补全**：封面地址和图片仍不经 WebDAV。同步成功后（包括书库内容未变时）会主动为最多 24 部缺图收藏排队补取封面，macOS 与 iOS/iPadOS 安装、更新或自动补装书源后也会立即为该书源触发补取。书库和历史列表的可见作品优先，其余随滚动按需补取。客户端只向已安装的对应图源请求作品详情，不请求章节或改变新章状态。仅保存相同图源和作品 ID 返回的有效封面地址，不覆盖本机图片。未安装图源或需要登录时，请先完成安装或登录，再返回列表。请求失败后有 30 秒冷却期。
- 服务器文件为 `AidokuSync-v1.plist`，二进制 plist（上限 16 MiB），**不是端到端加密**，服务方可以读到书名、书源清单、章节标识、分类和阅读记录。不要放进公开共享目录。普通服务每次实际上传前用单独的随机 `AidokuProbe-*.tmp` 验证条件写入；中断可能遗留仅含随机值的探测文件，确认没有客户端正在同步时可删除。测试连接成功不代表具备安全写入能力。
- 按上次成功基线进行记录级三方合并，传输整个协议文件而非 `.aib`。本机无变化的记录跟随云端。删除用墓碑标识；同名新分类合并，分类成员独立增减，冲突改名需先手动解决。章节按阅读时间而非上传时间比较，两端都有修改时同时间优先云端。已知总页数的未完成漫画需实际页数匹配才续读。请保持两端系统时间准确。
- 写入前验证本机未变；常规路径首建使用 `If-None-Match: *`，更新必须匹配强 ETag；坚果云还可使用上文经验证的排他锁。成功后回读核对。若本机发生变化或请求超时，云端可能已写入，本机不会用旧预览覆盖新修改；重新同步会从服务器重读。应用到非空本机前先用 #11 保存安全副本。跨设备和跨本地存储不是单个事务，故障后应先比较两端和副本，不要随意删除远端文件。
- 正式文件损坏、格式不兼容、身份改变、版本回退、同一版本号下已同步记录发生变化、缺少必要删除标记或服务不可靠时停止。同版本核对以上次成功同步的本机基线为准，不把本机离线修改当成云端冲突。因本机历史容量或书源补装失败而未进入基线的记录，仍允许重试。检查目录、账号和服务端历史版本；确认需要全新合并后才断开重连。不要通过反复断开连接处理临时网络故障。

## 可重复验证

以下仅使用合成数据、独立 UserDefaults suite 和内存模拟传输，不触碰实际账户或书库。备份与分类回归命令见 [mac-backup.md](mac-backup.md)。

```zsh
(
  set -e
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
    ShioriShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages}.swift \
    ShioriShared/Community{MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift \
    ShioriShared/WebDAV{Merge,Client}.swift Tests/WebDAVSyncChecks.swift -o "$tmp/check"
  "$tmp/check"
)
```

WebDAV 快照沿用 Shiori 运行库的阅读方向编码（1 从左向右、2 从右向左），与原版 `.aib` 的水平阅读方向编号相反。接收新作品时转换，已有本地作品不覆盖，也不需要改写云端文件。

第二组检查验证同步导入、五种阅读方向、缺图查询、并发修改与重启保存。先按 [双端打包说明](mac-dmg.md#双端打包) 完成 macOS Release 构建，再从仓库根目录执行。默认使用打包脚本的缓存；如果构建时指定了 `SHIORI_DMG_CACHE_DIR` 或 `SHIORI_SOURCE_PACKAGES`，检查时也要沿用相同的值。

```zsh
(
  set -e
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  cache=${SHIORI_DMG_CACHE_DIR:-${AIDOKU_DMG_CACHE_DIR:-$HOME/Library/Caches/ShioriMac-dmg}}
  packages=${SHIORI_SOURCE_PACKAGES:-${AIDOKU_SOURCE_PACKAGES:-$cache/SourcePackages}}
  p=${SHIORI_MAC_RELEASE:-$cache/DerivedData/Build/Products/Release}
  m="$p/../../Intermediates.noindex/GeneratedModuleMaps"
  xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
    ShioriShared/CommunityBackup{Archive,Export,HistoryMerge,LibraryMerge,Preview,ReadMarks,Reconciliation,ResumePages}.swift \
    ShioriShared/Community{MacBackup,MacBackupAIB,ChapterProgress,LibraryCategories,CoverAsset,PageRotation}.swift ShioriShared/WebDAVMerge.swift \
    ShioriShared/Community{Library,WorkRecovery,ImageURL,MangaTitle,CoverRepairs}.swift Tests/CommunityCoverRepairChecks.swift \
    -I "$p" -Xcc -I"$packages/checkouts/Wasm3/Sources/wasm3-c/include" \
    -Xcc -fmodule-map-file="$m/wasm3-c.modulemap" -Xcc -fmodule-map-file="$m/wasm3-support.modulemap" \
    "$p"/{AidokuMacRunner,SwiftSoup,Wasm3,wasm3-c,wasm3-support,ZIPFoundation}.o -lz -o "$tmp/check"
  "$tmp/check"
)
```

## 真机验收（均待执行）

- [ ] 两端安装对应图源，已有和新同步的缺图收藏均无需打开详情，在书库与历史中可直接加载封面。核对自定义封面不变，重启后仍能显示。

- [ ] Mac：隔离目录，先取消预览，确认没有上传；重新确认后检查文件、钥匙串、关闭和重启；多窗口不能重复上传。
- [ ] iPhone：用侧载签名验证钥匙串重启可读，首次空库合并、后台再前台、阅读退出、未读标记与安全副本。断开后云端保留，重新连接需要输入密码。
- [ ] 两端：各自新增一本、改名和调整归属；断网分别阅读不同章节与同一章节，先上传较新进度，再让旧设备上线；比对漫画实际页码、小说位置和历史。验证删除不复活、重新收藏、双方连续同步不重复新增。
- [ ] 两端：保留一端预览，另一端提交后再确认，应拒绝旧写入；分别测试证书、密码、权限、超时、条件请求不支持与损坏文件，核对错误提示和恢复前副本。
