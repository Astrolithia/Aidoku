# Suwayomi 原生书库

Shiori 1.21.0 起可直接浏览 Suwayomi 书库，在线逐话阅读。按 [Suwayomi-Server v2.4.2373](https://github.com/Suwayomi/Suwayomi-Server/releases/tag/v2.4.2373) 验证。不安装服务端扩展、不搜索库外图源、不把漫画下载到本机书架。

## 连接

1. Mac 选「来源 → Suwayomi」，iPhone 选「浏览 → Suwayomi」，iPad 在「浏览 → 图源与筛选」中选 Suwayomi。
2. 填写可信服务器的 HTTPS 根地址，保留反代子路径，不填 `/api/v1`、账号、查询串或片段。不跟随重定向。仅本机回环地址可用 HTTP。
3. 支持 `basic_auth` 用户名和密码。仅对已配置为 `none` 的服务选「匿名连接」。不支持 `simple_login` 或 `ui_login` 网页会话；不要为了连接而关闭认证。Basic 凭据仅随请求头发送。
4. 默认不保存。勾选「用钥匙串记住连接」后，地址和凭据一起保存在本机，与 [Komga](komga.md)、[Kavita](kavita.md) 隔离。断开连接后可移除记录。连接信息不随备份或 WebDAV 迁移。

## 阅读和隐私

选择分类，按标题搜索本分类，在系列中从前往后选话。分类和章节接口返回整份列表，Shiori 本地筛选、排序和分页。新章节可能还没有页数，打开时再载入。首次打开未读章节从第一页开始，阅读中的章节从服务器断点继续，已读章节从头重读且不重置已读。

- [REST 路由](https://github.com/Suwayomi/Suwayomi-Server/blob/v2.4.2373/server/src/main/kotlin/suwayomi/tachidesk/manga/MangaAPI.kt)中，图片按漫画 ID 和章节顺序索引获取，页码从 0 起。读图始终传 `updateProgress=false`。普通模式只在图片解码成功后，按漫画 ID 和稳定章节 ID 提交 `lastPageRead`；末页同时提交 `isRead=true`。例如四页漫画读完时保存 3 和已读，而不是 4。快速翻页合并待写进度，失败可重试。
- 无痕阅读不提交进度。[普通章节详情](https://github.com/Suwayomi/Suwayomi-Server/blob/v2.4.2373/server/src/main/kotlin/suwayomi/tachidesk/manga/controller/MangaController.kt)可能触发服务器从 KOReader 拉取并写回进度，所以无痕改用服务内置的 [单话元数据接口](https://github.com/Suwayomi/Suwayomi-Server/blob/v2.4.2373/server/src/main/kotlin/suwayomi/tachidesk/opds/repository/ChapterRepository.kt)准备页面，再读取章节列表。反代需允许 `/api/opds/v1.2/series/…/chapter/…/metadata`；失败时不回退到普通详情。
- 无痕不代表匿名。认证、读取元数据和图片仍访问服务，服务器可能缓存页数、图片或保留访问日志。

## 验证

```sh
# macOS + Xcode：地址、凭据类型及内存钥匙串测试
./scripts/check-suwayomi.sh

# 实服：Python 3 和官方 v2.4.2373 macOS arm64 包中的 Java 与 JAR
SUWAYOMI_TEST_JAVA=/path/to/jre/bin/java \
SUWAYOMI_TEST_JAR=/path/to/bin/Suwayomi-Server.jar ./scripts/check-suwayomi.sh
```

脚本校验官方 JAR 的 SHA-256，在临时目录、随机回环端口和一次性 Basic 账户下启动服务，使用自造的两话四页 CBZ。核对错误凭据、分类、搜索、封面、八张图片像素、两个独立客户端的断点与已读保护，并独立检查原始页码、已读和无痕时间戳。测试后停止实例并清理临时资料，不用应用中保存的连接。

集中真机验收：HTTPS 反代、钥匙串跨启动恢复、iPad 分屏、翻页与 OCR，并用 Suwayomi WebUI 对照进度。其他服务器版本、外部图源和实际 KOReader 联动未验证。
