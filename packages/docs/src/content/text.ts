import type { Markdown } from "effect/ui/html"

export const inlineText = (nodes: ReadonlyArray<Markdown.Inline>): string =>
  nodes
    .map((node) => {
      switch (node._tag) {
        case "Text":
        case "InlineCode":
          return node.value
        case "HardBreak":
          return " "
        case "Image":
          return node.alt
        default:
          return inlineText(node.content)
      }
    })
    .join("")

const blockText = (block: Markdown.Block): string => {
  switch (block._tag) {
    case "Heading":
    case "Paragraph":
      return inlineText(block.content)
    case "CodeBlock":
      return block.value
    case "List":
      return block.items.map((item) => item.blocks.map(blockText).join(" ")).join(" ")
    case "Blockquote":
    case "Island":
      return block.blocks.map(blockText).join(" ")
    case "Table":
      return [block.headerRow, ...block.bodyRows]
        .map((row) => row.cells.map((cell) => inlineText(cell.content)).join(" "))
        .join(" ")
    case "ThematicBreak":
      return ""
  }
}

const slugify = (text: string): string =>
  text
    .toLowerCase()
    .replace(/[`'"’]/g, "")
    .replace(/[^\p{L}\p{N}]+/gu, "-")
    .replace(/^-+|-+$/g, "") || "section"

export interface Slugger {
  readonly next: (text: string) => string
}

export const slugger = (): Slugger => {
  const seen = new Map<string, number>()
  return {
    next: (text) => {
      const base = slugify(text)
      const count = seen.get(base) ?? 0
      seen.set(base, count + 1)
      return count === 0 ? base : `${base}-${count}`
    },
  }
}

export interface HeadingEntry {
  readonly level: Markdown.HeadingLevel
  readonly text: string
  readonly id: string
}

const nested = (block: Markdown.Block): ReadonlyArray<Markdown.Block> => {
  switch (block._tag) {
    case "List":
      return block.items.flatMap((item) => item.blocks)
    case "Blockquote":
    case "Island":
      return block.blocks
    default:
      return []
  }
}

export const headingIds = (document: Markdown.Document): Map<Markdown.Heading, HeadingEntry> => {
  const slugs = slugger()
  const ids = new Map<Markdown.Heading, HeadingEntry>()
  const visit = (block: Markdown.Block): void => {
    if (block._tag === "Heading") {
      const text = inlineText(block.content)
      ids.set(block, { level: block.level, text, id: slugs.next(text) })
    }
    nested(block).forEach(visit)
  }
  document.blocks.forEach(visit)
  return ids
}

export const outline = (document: Markdown.Document): ReadonlyArray<HeadingEntry> =>
  [...headingIds(document).values()].filter((entry) => entry.level === 2 || entry.level === 3)

export interface Chunk {
  readonly headings: ReadonlyArray<string>
  readonly anchor: string | null
  readonly text: string
}

export const chunks = (document: Markdown.Document): ReadonlyArray<Chunk> => {
  const ids = headingIds(document)
  const result: Array<Chunk> = []
  let path: Array<string> = []
  let anchor: string | null = null
  let text: Array<string> = []
  const flush = () => {
    if (text.length > 0 || anchor !== null) {
      result.push({ headings: path, anchor, text: text.join(" ").replace(/\s+/g, " ").trim() })
    }
    text = []
  }
  for (const block of document.blocks) {
    const entry = block._tag === "Heading" ? ids.get(block) : undefined
    if (entry !== undefined && entry.level <= 3) {
      flush()
      path = entry.level <= 2 ? [entry.text] : [...path.slice(0, 1), entry.text]
      anchor = entry.id
      continue
    }
    text.push(blockText(block))
  }
  flush()
  return result
}

export const links = (document: Markdown.Document): ReadonlyArray<string> => {
  const found: Array<string> = []
  const inline = (nodes: ReadonlyArray<Markdown.Inline>) => {
    for (const node of nodes) {
      if (node._tag === "Link") found.push(node.url)
      if ("content" in node) inline(node.content)
    }
  }
  const block = (node: Markdown.Block): void => {
    switch (node._tag) {
      case "Heading":
      case "Paragraph":
        return inline(node.content)
      case "List":
        return node.items.forEach((item) => item.blocks.forEach(block))
      case "Blockquote":
      case "Island":
        return node.blocks.forEach(block)
      case "Table":
        for (const row of [node.headerRow, ...node.bodyRows]) {
          for (const cell of row.cells) inline(cell.content)
        }
        return
      default:
        return
    }
  }
  document.blocks.forEach(block)
  return found
}
