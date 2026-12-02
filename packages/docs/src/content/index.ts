import { Markdown } from "effect/ui/html"
import { makeRegistry } from "./registry.ts"

const modules = import.meta.glob<{
  readonly default: Markdown.DocumentEncoded
  readonly frontmatter: Readonly<Record<string, string>> | undefined
}>("../../content/*/*/*.md", { eager: true })

export const registry = makeRegistry(
  Object.entries(modules).map(([file, module]) => ({
    file,
    document: Markdown.decodeDocument(module.default),
    frontmatter: module.frontmatter,
  })),
)
