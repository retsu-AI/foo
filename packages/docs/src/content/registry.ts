import { Schema } from "effect"
import type { Markdown } from "effect/ui/html"
import {
  type Section,
  Section as SectionSchema,
  type Surface,
  Surface as SurfaceSchema,
  sectionOrder,
  surfaceOrder,
} from "./surfaces.ts"
import { headingIds, links } from "./text.ts"
import { ContentFrontmatter } from "./vocabulary.ts"

export interface Doc {
  readonly surface: Surface
  readonly section: Section
  readonly slug: string
  readonly title: string
  readonly summary: string
  readonly order: number
  readonly document: Markdown.Document
  readonly path: string
  readonly source: string
}

export interface Source {
  readonly file: string
  readonly document: Markdown.Document
  readonly frontmatter: Readonly<Record<string, string>> | undefined
}

const Location = Schema.Struct({
  surface: SurfaceSchema,
  section: SectionSchema,
  slug: Schema.String.check(Schema.isPattern(/^[a-z0-9]+(-[a-z0-9]+)*$/)),
})

const decodeLocation = Schema.decodeUnknownSync(Location)
const decodeFrontmatter = Schema.decodeUnknownSync(ContentFrontmatter)

const load = ({ file, document, frontmatter }: Source): Doc => {
  const source = `packages/docs/${file.slice(file.indexOf("content/"))}`
  const [surface, section, name] = file.split("/").slice(-3)
  const location = decodeLocation({ surface, section, slug: name?.replace(/\.md$/, "") })
  if (frontmatter === undefined) {
    throw new Error(`${source} has no frontmatter. Add title, summary, and order.`)
  }
  return {
    ...location,
    ...decodeFrontmatter(frontmatter),
    document,
    path: `/${location.surface}/${location.section}/${location.slug}`,
    source,
  }
}

const rank = (doc: Doc) =>
  surfaceOrder.indexOf(doc.surface) * 1e6 + sectionOrder.indexOf(doc.section) * 1e4 + doc.order

export interface Registry {
  readonly docs: ReadonlyArray<Doc>
  readonly paths: ReadonlyArray<string>
  readonly find: (path: string) => Doc | undefined
  readonly docsFor: (surface: Surface) => ReadonlyArray<Doc>
  readonly docsIn: (surface: Surface, section: Section) => ReadonlyArray<Doc>
}

export const surfacePath = (surface: Surface): string => `/${surface}`

export const makeRegistry = (sources: ReadonlyArray<Source>): Registry => {
  const docs = sources.map(load).sort((a, b) => rank(a) - rank(b) || a.slug.localeCompare(b.slug))
  const byPath = new Map(docs.map((doc) => [doc.path, doc]))
  const paths = ["/", ...surfaceOrder.map(surfacePath), ...docs.map((doc) => doc.path)]
  checkLinks(docs, new Set(paths))
  return {
    docs,
    paths,
    find: (path) => byPath.get(path),
    docsFor: (surface) => docs.filter((doc) => doc.surface === surface),
    docsIn: (surface, section) =>
      docs.filter((doc) => doc.surface === surface && doc.section === section),
  }
}

const checkLinks = (docs: ReadonlyArray<Doc>, known: ReadonlySet<string>) => {
  const anchors = new Map(
    docs.map((doc) => [doc.path, new Set([...headingIds(doc.document).values()].map((h) => h.id))]),
  )
  for (const doc of docs) {
    for (const url of links(doc.document)) {
      if (!url.startsWith("/") && !url.startsWith("#")) continue
      const [path = "", hash] = url.split("#")
      const target = path === "" ? doc.path : path
      if (!known.has(target)) {
        throw new Error(`${doc.source} links to ${url}, which is not a page.`)
      }
      if (hash !== undefined && anchors.get(target)?.has(hash) !== true) {
        throw new Error(`${doc.source} links to ${url}, which has no heading #${hash}.`)
      }
    }
  }
}
