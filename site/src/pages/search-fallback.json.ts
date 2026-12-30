import type { APIRoute } from "astro";
import { getCollection } from "astro:content";
import { extractDocMeta } from "../utils/shiori-meta";
import { ROADMAP_MODULES } from "../data/roadmap";

export const GET: APIRoute = async () => {
  const docsEntries = await getCollection("docs");
  const entries = [
    {
      title: "Shiori · 栞 首页概览",
      excerpt: "面向 macOS 27+ 与 iOS / iPadOS 26+ 的独立漫画与轻小说阅读器，支持 Aidoku 与 Mihon 生态。",
      displayExcerpt: "面向 macOS 27+ 与 iOS / iPadOS 26+ 的独立漫画与轻小说阅读器，支持 Aidoku 与 Mihon 生态。",
      url: "/",
      badge: "页面",
    },
    {
      title: "双端安装与更新指南",
      excerpt: "Homebrew Cask、macOS DMG、iOS 侧载订阅源（AltStore / SideStore / Feather / LCSign）安装说明。",
      displayExcerpt: "Homebrew Cask、macOS DMG、iOS 侧载订阅源（AltStore / SideStore / Feather / LCSign）安装说明。",
      url: "/install/",
      badge: "页面",
    },
    {
      title: "开发路线图",
      excerpt: ROADMAP_MODULES.flatMap((m) => m.groups.flatMap((g) => g.items.map((i) => i.title))).join(" · "),
      displayExcerpt: "查看 Shiori 各核心模块已完成、开发中与计划中的功能演进全景。",
      url: "/roadmap/",
      badge: "路线图",
    },
    ...docsEntries.map((entry) => {
      const meta = extractDocMeta(entry.id, entry.body, entry.data.title);
      return {
        title: meta.title,
        excerpt: `${meta.summary} ${(entry.body ?? "").slice(0, 320)}`,
        displayExcerpt: meta.summary,
        url: `/docs/${meta.slug}/`,
        badge: meta.categoryLabel,
      };
    }),
  ];

  return new Response(JSON.stringify(entries), {
    headers: {
      "Content-Type": "application/json; charset=utf-8",
    },
  });
};
