# Shiori Agent 协作与架构约定

所有在本仓库工作的 Agent（包括 Antigravity、Claude Code、Codex、Cursor 等）在新增或修改功能时必须遵守以下约定。

## 1. 阅读器设置作用域：全局设置 vs 局部（单本作品）设置

本项目的阅读器配置严格区分 **全局设置（Global Settings）** 与 **局部设置（Per-Manga / Local Settings）**：

### 全局设置（Global Settings）
- **定义**：对所有漫画生效的默认设定。在全局设置中修改某项配置后，**所有未单独配置局部覆盖的漫画都会自动继承该设置**，并即时生效。
- **入口**：
  - **macOS**：通过 `Command + ,`（`⌘,`）打开的原生 Settings 窗口（`ShioriMac/ShioriMacApp.swift` → `ShioriMac/CommunityReadingSettingsView.swift`）。
  - **iOS / iPadOS**：应用设置中的全局阅读设置（`MobileReaderSettingsView(scope: .global)`，位于 `ShioriMobile/MobileReaderPreferences.swift`）。
- **存储模型**：`CommunityMangaPreferences`（`ShioriShared/CommunityMangaPreferences.swift`），使用 `@AppStorage("reader.community.<field>")`。

### 局部设置（Per-Manga / Local Settings）
- **定义**：仅针对**当前打开的单本漫画**生效的独立覆盖（跨章节以及同一作品的在线 / 离线 / 本地书架入口共享）。修改局部设置**绝不能**改动全局默认值。
- **入口**：
  - **macOS**：点开某本漫画进入阅读器后，点击**右上角的设置按钮 / 菜单**（`ShioriMac/CommunityPageView.swift` 中的 `moreReaderOptionsMenu` 及顶部画质增强/布局控件）。
  - **iOS / iPadOS**：点开某本漫画进入阅读器后，点击**右上角的阅读设置**（`MobileReaderSettingsView(scope: .manga(sourceID:mangaKey:isNovel:))` 中的 `MobileMangaOverrideSection`）。
- **存储模型**：`CommunityMangaOverrides(sourceID:mangaKey:)`（`ShioriShared/CommunityMangaPreferences.swift`），使用可空 `@AppStorage`（键前缀 `reader.community.manga.<base64(sourceID)>.<base64(mangaKey)>.<field>`）：
  - `nil` 表示**跟随全局**；阅读器读取有效值时必须统一采用 `overrides.<field> ?? defaults.<field>`。
  - 单本设置界面必须提供「跟随全局（当前全局值）」选项，并在 `!overrides.isEmpty` 时提供「恢复本作品为全局设置」按钮。
  - 新增局部覆盖字段时，必须同步更新 `CommunityMangaOverrides` 的 `init(sourceID:mangaKey:)`、`removeSettings(sourceID:mangaKey:in:)`、`isEmpty` 与 `reset()`。

### 当前支持「全局 + 单本局部覆盖」的漫画阅读项
- 阅读方式 / 翻页方向（`mode`）
- 分页布局（`layout`）
- 首页单独展示（`firstPageAlone`）
- 左右间距（`horizontalSpacing`，单位 `pt`，范围 `0...64`，步进 `8`；开启后页面左右两侧留白，双页模式中缝与书脊保持白色/纸张底色间隔）
- 画质增强（`enhancement`）

> **强制规则**：以后任何需求提到「全局设置」均指 `⌘,`（macOS）/ 全局阅读设置（iOS），由所有漫画继承；提到「局部设置 / 单本漫画设置」均指打开某本漫画后右上角的阅读设置，仅作用于该作品。涉及两者时必须双端（`ShioriMac`、`ShioriMobile`）与共享层（`ShioriShared`）同步实现，并补充自动化校验测试。

## 2. 仓库结构与代码规范

- **工程结构**：统一工程 `Shiori.xcodeproj`，包含 `ShioriMac`、`ShioriMobile`、`ShioriShared` 与 `Tests`。
- **macOS 视觉与控件规范**：
  - 所有带文字的按钮、筛选框、分类标签、分段器、搜索框必须保持统一字号（13pt / `.callout` 标准，`ShioriMacGlass.controlFont`）与控件高度（32pt，`ShioriMacGlass.controlHeight`）。
  - 控件优先使用 macOS 26/27 原生 Liquid Glass API（`.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)` / `.glassEffect(...)` / `GlassEffectContainer`），并正确处理 `accessibilityReduceTransparency` 回退。
- **双端版本与发布**：参照 `docs/mac-dmg.md`，版本配置统一由根目录 `Shiori.xcconfig` 和 `./scripts/bump-shiori-version.sh` 管理；不要提交临时文件（如未跟踪的 `tmp-query.go`）。
