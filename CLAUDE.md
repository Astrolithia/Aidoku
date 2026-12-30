# Shiori 项目指引

请先阅读并严格遵守根目录的 [AGENTS.md](AGENTS.md)。

核心要点速览：
- **全局设置**：macOS 通过 `Command + ,`（`ShioriMac/CommunityReadingSettingsView.swift`），iOS 通过 `MobileReaderSettingsView(scope: .global)`，存储在 `CommunityMangaPreferences`，所有未单独覆盖的漫画自动继承。
- **局部设置（单本漫画设置）**：点开某本漫画后点击右上角设置（macOS 为 `ShioriMac/CommunityPageView.swift` 右上角菜单，iOS 为 `MobileMangaOverrideSection`），存储在 `CommunityMangaOverrides(sourceID:mangaKey:)`，仅对当前单本漫画生效，读取遵循 `overrides.<field> ?? defaults.<field>`。
- 完整规范（含字段清单、UI 约束与双端发布流程）见 `AGENTS.md`。
