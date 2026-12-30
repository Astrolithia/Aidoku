# Shiori · 栞 官方网站 (`site/`)

基于 **Astro 5 + Tailwind CSS v4 (`@tailwindcss/vite`) + Pagefind** 构建的零运行时冗余静态官网（线上地址：<https://shiori.astrolithia.site/>），包含产品概览首页、双端安装指南、交互式开发路线图与在线文档中心。

## 核心架构

- **设计系统 (`src/styles/global.css`)**：遵循 Apple HIG 双层材质纪律——顶部导航栏与浮层采用 Liquid Glass，内容区采用与 `ShioriMacTheme.swift` / `MobileDesignSystem.swift` 同源的浅色画廊（`#F7F8FA` / `#FFFFFF`）与暗夜影院（`#070709` / `#111216`）双主题，主色采用官方栞色茜红（`#C91A34` / `#FF6F85`）。
- **单一数据源自动同步**：
  - 版本号与构建号在构建期自动读取根目录 [`../Shiori.xcconfig`](../Shiori.xcconfig)；
  - 在线文档通过 Astro Content Layer `glob({ pattern: "**/*.md", base: "../docs" })` 直接挂载 [`../docs/`](../docs) 目录，无需维护两份 Markdown；
  - 开发路线图条目集中定义在 [`src/data/roadmap.ts`](src/data/roadmap.ts)。
- **静态全文检索**：`pnpm build` 会在静态构建完成后自动调用 `pagefind` 为全站文档与路线图生成中文全文索引（可通过导航栏或 `⌘K` / `Ctrl+K` 唤起）。

## 本地开发与构建

```sh
cd site
pnpm install
pnpm dev      # 启动本地开发服务器
pnpm check    # 运行 Astro 与 TypeScript 类型检查
pnpm build    # 构建静态产物至 site/dist 并生成 Pagefind 索引
pnpm preview  # 预览包含全文检索的生产构建结果
```
