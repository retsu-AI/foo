import type { Registry } from "../content/registry.ts"
import { sections, surfaces } from "../content/surfaces.ts"
import { chunks } from "../content/text.ts"
import type { InternalCollection } from "../internal/model.ts"
import type { IndexEntry, SearchIndex } from "./core.ts"

export const buildIndex = (registry: Registry, internal: InternalCollection): SearchIndex => {
  const entries: Array<IndexEntry> = []
  for (const doc of registry.docs) {
    const docChunks = chunks(doc.document)
    const intro = docChunks.find((chunk) => chunk.anchor === null)?.text ?? ""
    entries.push({
      page: doc.title,
      headings: [],
      text: intro === "" ? doc.summary : `${doc.summary} ${intro}`,
      url: doc.path,
      surface: doc.surface,
      section: sections[doc.section],
      internal: false,
    })
    for (const chunk of docChunks) {
      if (chunk.anchor === null) continue
      entries.push({
        page: doc.title,
        headings: chunk.headings,
        text: chunk.text,
        url: `${doc.path}#${chunk.anchor}`,
        surface: doc.surface,
        section: sections[doc.section],
        internal: false,
      })
    }
  }
  for (const [surface, info] of Object.entries(surfaces)) {
    entries.push({
      page: info.label,
      headings: [],
      text: info.purpose,
      url: `/${surface}`,
      surface,
      section: info.status,
      internal: false,
    })
  }
  for (const doc of internal.docs) {
    for (const chunk of chunks(doc.document)) {
      if (chunk.anchor === null && chunk.text === "") continue
      const headings = chunk.headings[0] === doc.title ? chunk.headings.slice(1) : chunk.headings
      entries.push({
        page: doc.title,
        headings,
        text: chunk.text,
        url: chunk.anchor === null ? doc.path : `${doc.path}#${chunk.anchor}`,
        surface: "internal",
        section: doc.group,
        internal: true,
      })
    }
  }
  const seen = new Set<string>()
  for (const entry of entries) {
    if (seen.has(entry.url)) throw new Error(`search index: duplicate entry for ${entry.url}`)
    seen.add(entry.url)
  }
  return { version: 1, entries }
}
