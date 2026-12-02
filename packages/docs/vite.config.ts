import { rename } from "node:fs/promises"
import { fileURLToPath } from "node:url"
import { plugin as htmlServer } from "effect/ui/html/HtmlServerVite"
import { markdown } from "effect/ui/html/MarkdownVite"
import { defineConfig, type Plugin } from "vite"
import { ContentFrontmatter, ContentIslands } from "./src/content/vocabulary.ts"

const internalCollection = (command: "build" | "serve") =>
  fileURLToPath(
    new URL(
      command === "build"
        ? "./src/internal/collection.prod.ts"
        : "./src/internal/collection.dev.ts",
      import.meta.url,
    ),
  )

// HtmlServerVite writes every prerendered path as `<path>.html`.
const searchIndexFile = (outDir: string): Plugin => ({
  name: "foo-docs-search-index",
  buildApp: {
    order: "post",
    handler: async () => {
      await rename(`${outDir}/search-index.json.html`, `${outDir}/search-index.json`)
    },
  },
})

export default defineConfig(({ command }) => ({
  base: "/",
  resolve: {
    alias: { "#internal/collection": internalCollection(command) },
  },
  server: {
    fs: { allow: ["../.."] },
  },
  build: {
    outDir: "dist",
    emptyOutDir: true,
  },
  plugins: [
    markdown({ islands: ContentIslands, frontmatter: ContentFrontmatter }),
    htmlServer({ entry: "/src/entry.server.ts" }),
    searchIndexFile(fileURLToPath(new URL("./dist", import.meta.url))),
  ],
}))
