import { MarkdownParser } from "effect/ui/html"
import { inlineText } from "../content/text.ts"
import type { InternalDoc } from "./model.ts"

const load = (file: string, raw: string): InternalDoc => {
  const relative = file.slice(file.lastIndexOf("docs/") + "docs/".length)
  const parts = relative.replace(/\.md$/, "").split("/")
  const group = parts.length > 1 ? parts.slice(0, -1).join("/") : "docs"
  const name = parts.at(-1) ?? "README"
  const slug = [...parts.slice(0, -1), name === "README" ? "index" : name].join("/")
  const { document, problems } = MarkdownParser.parseMarkdownLenient(raw, { islands: {} })
  const heading = document.blocks.find((block) => block._tag === "Heading" && block.level === 1)
  return {
    group,
    slug,
    title: heading?._tag === "Heading" ? inlineText(heading.content) : name,
    document,
    problems,
    path: `/internal/${slug}`,
    source: `docs/${relative}`,
  }
}

export const loadInternal = (
  files: ReadonlyArray<readonly [file: string, raw: string]>,
): ReadonlyArray<InternalDoc> =>
  files
    .map(([file, raw]) => load(file, raw))
    .sort((a, b) => a.group.localeCompare(b.group) || a.slug.localeCompare(b.slug))
