import { defineConfig } from "astro/config";
import tailwindcss from "@tailwindcss/vite";
import { visit } from "unist-util-visit";

/**
 * Rewrites relative `*.md` links inside `../docs/*.md` (e.g. `vocabulary-notes.md#离线查词`)
 * into clean site routes (`/docs/vocabulary-notes/#离线查词`), and strips the leading H1
 * from rendered doc bodies because the doc layout renders the H1 in the page hero.
 */
function remarkShioriDocs() {
  return (tree) => {
    let removedFirstH1 = false;
    if (Array.isArray(tree.children)) {
      const idx = tree.children.findIndex(
        (node) => node.type === "heading" && node.depth === 1
      );
      if (idx === 0) {
        tree.children.splice(0, 1);
        removedFirstH1 = true;
      }
    }
    void removedFirstH1;

    visit(tree, "link", (node) => {
      if (typeof node.url !== "string") return;
      const url = node.url;
      if (
        url.startsWith("http://") ||
        url.startsWith("https://") ||
        url.startsWith("mailto:") ||
        url.startsWith("#") ||
        url.startsWith("/")
      ) {
        return;
      }
      const match = url.match(/^(?:\.\/)?(?:docs\/)?([a-zA-Z0-9_-]+)\.md(#.*)?$/);
      if (match) {
        const slug = match[1].toLowerCase();
        const hash = match[2] || "";
        node.url = `/docs/${slug}/${hash}`;
      }
    });
  };
}

export default defineConfig({
  site: "https://shiori.astrolithia.site",
  trailingSlash: "ignore",
  markdown: {
    remarkPlugins: [remarkShioriDocs],
    shikiConfig: {
      themes: {
        light: "github-light",
        dark: "github-dark",
      },
    },
  },
  vite: {
    plugins: [tailwindcss()],
  },
});
