import type { Registry } from "../content/registry.ts"
import { sections, surfaces } from "../content/surfaces.ts"
import { chunks } from "../content/text.ts"
import type { InternalCollection } from "../internal/model.ts"
import type { IndexEntry, SearchIndex } from "./core.ts"

export const buildIndex = (registry: Registry, internal: InternalCollection): SearchIndex => {
  const entries: Array<IndexEntry> = []
  for (const doc of registry.docs) {
    entries.push({
      page: doc.title,
      headings: [],
      text: doc.summary,
      url: doc.path,
      surface: doc.surface,
      section: sections[doc.section],
      internal: false,
    })
    for (const chunk of chunks(doc.document)) {
      if (chunk.anchor === null && chunk.text === "") continue
      entries.push({
        page: doc.title,
        headings: chunk.headings,
        text: chunk.text,
        url: chunk.anchor === null ? doc.path : `${doc.path}#${chunk.anchor}`,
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
  return { version: 1, entries }
}
