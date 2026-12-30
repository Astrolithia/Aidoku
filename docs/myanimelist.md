# MyAnimeList 阅读追踪

Shiori 2.9 起支持通过官方 MyAnimeList API v2 与系统浏览器 OAuth2 PKCE（`plain`）单向上报漫画/轻小说阅读进度。不内嵌 `client_secret`，也不借用第三方应用的 Client ID。

## 准备公开 Client ID 与授权

1. 前往 [MyAnimeList API 配置页](https://myanimelist.net/apiconfig) 创建自己的原生/其他（Other / iOS / macOS）公开应用（不勾选需要服务器密钥的模式）。
2. 将应用回调地址（App Redirect URL）设置为：`shiori://oauth/mal`。
3. 在 Shiori「设置 → 阅读追踪 → MyAnimeList 追踪」粘贴你的公开 Client ID，点击「在系统浏览器中授权连接」。
4. 授权全程在系统浏览器（`ASWebAuthenticationSession`）中完成，使用一次性 `state` 与官方支持的 PKCE（`code_challenge_method=plain`，64 位随机 `code_verifier`）；校验回调地址与 `state` 通过后才换取访问令牌与刷新令牌，并仅保存于本机钥匙串。

## 绑定、上报与隐私

- 在书库右键（iOS/iPadOS 长按）作品 →「MyAnimeList 追踪…」，支持按书名搜索（自动按官方 64 字符上限截断）或按数字 ID 核对条目后显式绑定。
- 漫画分页、条漫与小说在章末按书源正整数章号单向上报，仅向 `PATCH /v2/manga/{id}/my_list_status` 提交 `num_chapters_read`，不修改评分、标签、备注或阅读状态；远端已领先时跳过写入，服务端返回更高已读数时同步高水位。
- 令牌过期或返回 401 时自动单并发刷新令牌并重试；若刷新期间触发退出账号或换号，旧刷新结果会被安全丢弃，不会回写钥匙串。
- 无痕阅读不产生待报记录并暂停请求；429/断网失败保留最高待报章号供手动重试；令牌与绑定均不进入备份、日志或 WebDAV。

## 验证说明

- 自动化验证：运行 `./scripts/check-mal.sh`（使用内存钥匙串、独立 UserDefaults 与合成 MAL 模拟服务，验证 PKCE `plain`、一次性 `state`、回调校验、无 `client_secret`、搜索/绑定/去重、无痕隔离、并发合并、401 自动刷新、429 重试与刷新/退出竞态）。
- 未验证项：尚未在真实 MyAnimeList 账号与真实 Client ID 下进行线上端到端联调与真机系统浏览器回调验收。
