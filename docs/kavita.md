# Kavita 原生书库

Shiori 1.20.0 起可连接 Kavita，直接浏览和阅读漫画，不需要 OPDS、第三方图源或整本下载。本次按 [Kavita 0.9.2 API](https://github.com/Kareadita/Kavita/blob/v0.9.2/openapi.json) 实现并验证，旧版兼容性未验证。

## 登录和密钥

1. 在 Kavita 用户设置的「Manage Auth Keys」中为 Shiori 单独创建 Auth Key。无需把账户密码交给 Shiori。
2. 在 Mac 点侧栏「来源 → Kavita」；iPhone 点「浏览 → Kavita」；iPad 在「浏览 → 图源与筛选」中选 Kavita。
3. 输入最终的 HTTPS 根地址，例如 `https://books.example.org/kavita`，以及 Auth Key。保留反代子路径，不加 `/api`、查询参数、用户名或密码。不跟随重定向。仅设备本身的回环地址允许 HTTP，手机上的 `127.0.0.1` 不指向 NAS。
4. 可选「用钥匙串记住连接」。Kavita 和 Komga 各有一条独立记录，旧版 Komga 命名空间不变。断开后可移除记录；移除不等于在服务器撤销密钥。

**日志注意事项**：Kavita 0.9.2 的 `Reader/image` 接口要求请求网址带 `apiKey`，只给请求头会失败。Shiori 只在该接口添加密钥参数，不将请求网址或响应正文写入应用日志和错误提示；关闭 URL 缓存、凭据缓存与 Cookie 存储。HTTPS 不能阻止服务器或反向代理记录查询字符串。请先配置访问日志忽略查询参数，勿分享包含完整网址的日志，密钥泄漏时从 Kavita 撤销。

## 阅读和进度

- 选择书库，按名称搜索系列，按卷和话选择章节。此版仅开放 Kavita 标记为压缩漫画或图片的章节，未接入 PDF、EPUB 或离线下载。
- 支持横滑、翻页按钮、方向键、进度条、缩放和翻页方向切换。可在阅读选项中识别文字、离线查词并记生词。
- 打开章节时重新获取进度。Kavita 图片和中途进度从 0 开始计数，最后一页额外写入总页数表示已读。例如四页漫画读到第二页，服务端进度为 1；读完第四页，进度为 4。已完成章节重读不覆盖已读状态。读图失败不推进进度；进度写入失败可重试。
- 无痕模式不写入阅读进度。登录、搜索、读取进度和图片仍会访问服务器；这不等于匿名访问。服务器连接和密钥不随 Shiori 备份或 WebDAV 同步。

## 复验

```sh
# macOS + Xcode，验证两种服务的密钥隔离和凭据生命周期
./scripts/check-kavita.sh

# 可选：Apple Silicon Mac、Python 3.12+，使用官方 v0.9.2 macOS arm64 包
KAVITA_TEST_ARCHIVE=/path/to/kavita-osx-arm64.tar.gz ./scripts/check-kavita.sh
```

集成测试先核对官方发行包 SHA-256，随后在临时目录中启动仅监听回环地址的服务，使用临时账号和两本生成的 CBZ。服务自身初始化时可能联网获取模板。测试验证错误密钥拒绝、子路径、搜索、封面、实际页图像素、跨客户端续读、无痕和已读保护。结束后停止服务并清理测试目录，不使用应用中保存的账号。

真机集中验收：检查自己的 HTTPS 反代和权限、钥匙串跨启动恢复、iPad 分屏布局、翻页手感与 OCR 弹窗，并与 Kavita 网页端对照进度。
