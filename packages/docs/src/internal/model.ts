import type { Markdown, MarkdownParser } from "effect/ui/html"

export interface InternalDoc {
  readonly group: string
  readonly slug: string
  readonly title: string
  readonly document: Markdown.Document
  readonly problems: ReadonlyArray<MarkdownParser.Problem>
  readonly path: string
  readonly source: string
}

export interface InternalCollection {
  readonly enabled: boolean
  readonly docs: ReadonlyArray<InternalDoc>
}
