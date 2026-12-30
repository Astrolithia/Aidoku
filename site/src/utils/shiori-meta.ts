import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export interface ShioriVersionInfo {
  version: string;
  build: string;
}

export function getShioriVersion(): ShioriVersionInfo {
  try {
    const here = path.dirname(fileURLToPath(import.meta.url));
    const xcconfigPath = path.resolve(here, "../../../Shiori.xcconfig");
    const raw = fs.readFileSync(xcconfigPath, "utf8");
    const verMatch = raw.match(/MARKETING_VERSION\s*=\s*([^\s]+)/);
    const buildMatch = raw.match(/CURRENT_PROJECT_VERSION\s*=\s*([^\s]+)/);
    return {
      version: verMatch?.[1] ?? "2.8.0",
      build: buildMatch?.[1] ?? "89",
    };
  } catch {
    return { version: "2.8.0", build: "89" };
  }
}

export type DocCategoryKey =
  | "sources"
  | "servers"
  | "reading"
  | "sync-track"
  | "build-privacy";

export interface DocCategoryMeta {
  key: DocCategoryKey;
  label: string;
  order: number;
}

export const DOC_CATEGORIES: Record<DocCategoryKey, DocCategoryMeta> = {
  sources: { key: "sources", label: "图源生态与换源", order: 1 },
  servers: { key: "servers", label: "私人书库与自建服务", order: 2 },
  reading: { key: "reading", label: "阅读器、OCR 与生词本", order: 3 },
  "sync-track": { key: "sync-track", label: "同步、备份与阅读追踪", order: 4 },
  "build-privacy": { key: "build-privacy", label: "隐私、版本与构建验收", order: 5 },
};

const DOC_CATEGORY_MAP: Record<string, { category: DocCategoryKey; order: number }> = {
  mihon: { category: "sources", order: 1 },
  "community-sources": { category: "sources", order: 2 },
  "source-migration": { category: "sources", order: 3 },

  "shiori-server": { category: "servers", order: 1 },
  komga: { category: "servers", order: 2 },
  kavita: { category: "servers", order: 3 },
  suwayomi: { category: "servers", order: 4 },

  "image-enhancement": { category: "reading", order: 1 },
  "page-ocr": { category: "reading", order: 2 },
  "vocabulary-notes": { category: "reading", order: 3 },
  "reading-time-and-ipad": { category: "reading", order: 4 },
  "chapter-updates": { category: "reading", order: 5 },

  "mac-backup": { category: "sync-track", order: 1 },
  "webdav-sync": { category: "sync-track", order: 2 },
  bangumi: { category: "sync-track", order: 3 },
  anilist: { category: "sync-track", order: 4 },
  myanimelist: { category: "sync-track", order: 5 },
  shikimori: { category: "sync-track", order: 6 },

  privacy: { category: "build-privacy", order: 1 },
  "mac-dmg": { category: "build-privacy", order: 2 },
  "shelf-acceptance": { category: "build-privacy", order: 3 },
};

function stripMarkdownInline(text: string): string {
  return text
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\*\*([^*]+)\*\*/g, "$1")
    .replace(/\*([^*]+)\*/g, "$1")
    .replace(/^>\s*/gm, "")
    .trim();
}

export function extractDocMeta(id: string, body: string | undefined, dataTitle?: string) {
  const raw = body ?? "";
  const lines = raw.split(/\r?\n/);

  let title = dataTitle?.trim() || "";
  if (!title) {
    const h1Line = lines.find((line) => /^#\s+/.test(line.trim()));
    title = h1Line ? stripMarkdownInline(h1Line.replace(/^#\s+/, "")) : id;
  }

  let summary = "";
  const paragraphs: string[] = [];
  let current: string[] = [];
  let inCodeBlock = false;

  for (const line of lines) {
    const trimmed = line.trim();
    if (trimmed.startsWith("```")) {
      inCodeBlock = !inCodeBlock;
      continue;
    }
    if (inCodeBlock) continue;
    if (!trimmed) {
      if (current.length > 0) {
        paragraphs.push(current.join(" "));
        current = [];
      }
      continue;
    }
    if (trimmed.startsWith("#")) continue;
    current.push(trimmed.replace(/^[-*]\s+/, ""));
  }
  if (current.length > 0) {
    paragraphs.push(current.join(" "));
  }

  if (paragraphs.length > 0) {
    summary = stripMarkdownInline(paragraphs[0]);
    if (summary.length > 105) {
      summary = summary.slice(0, 104).trimEnd() + "…";
    }
  }

  const mapped = DOC_CATEGORY_MAP[id] ?? {
    category: "sync-track" as DocCategoryKey,
    order: 99,
  };

  return {
    slug: id,
    title,
    summary: summary || `${title} 使用说明与配置参考。`,
    category: mapped.category,
    categoryLabel: DOC_CATEGORIES[mapped.category].label,
    categoryOrder: DOC_CATEGORIES[mapped.category].order,
    itemOrder: mapped.order,
  };
}
