# Shikimori 阅读追踪

Shiori 2.9 起支持通过官方 Shikimori API（v1/v2 REST）与系统浏览器 OAuth2 PKCE（`S256`）公开客户端单向上报漫画阅读进度。不内嵌 `client_secret`，也不借用第三方应用 Client ID。

## 准备公开 Client ID 与授权

1. 前往 [Shikimori OAuth 应用管理](https://shikimori.one/oauth/applications) 创建 **Public（公开）** 客户端应用（不勾选 Confidential）。
2. 将 Redirect URI 设置为：`com.astrolithia.shiori://oauth/shikimori`，授权范围使用 `user_rates`。
3. 在 Shiori「设置 → 阅读追踪 → Shikimori 追踪」填入你的公开 Client ID，点击「在系统浏览器中授权连接」。
4. 全程在系统浏览器（`ASWebAuthenticationSession`）完成授权，采用一次性 `state` 与 `S256` PKCE；所有请求均附带非通用 `User-Agent: Shiori/1.0 (https://github.com/Astrolithia/Shiori)`；令牌仅保存于本机钥匙串。

## 绑定、上报与隐私

- 在书库右键（iOS/iPadOS 长按）作品 →「Shikimori 追踪…」，支持按书名搜索或按数字 ID 核对并显式绑定。
- 章末仅按书源正整数章号单向上报：已有 `user_rates` 记录时仅 `PATCH` 更新 `chapters` 字段（不改评分/状态/备注），首次记录时 `POST` 创建 `Manga` 条目；严格核对返回的 `user_id`、`target_id`、`target_type` 与章号，并采纳服务端更高的已读高水位。
- 支持 401 自动刷新令牌、无痕阅读隔离与暂停、429/断网持久待报重试、解绑与退出清理。

## 验证说明

- 自动化验证：运行 `./scripts/check-shikimori.sh`（使用内存钥匙串、独立 UserDefaults 与合成模拟响应，验证 PKCE `S256`、`User-Agent`、`POST`/`PATCH user_rates`、`target_id` 异常校验、401 刷新、无痕拦截与退出清理）。
- 未验证项：尚未在真实 Shikimori 账号与真实公开 Client ID 下完成线上端到端联调与真机系统浏览器回调验收。
