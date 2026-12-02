export interface IndexEntry {
  readonly page: string
  readonly headings: ReadonlyArray<string>
  readonly text: string
  readonly url: string
  readonly surface: string
  readonly section: string
  readonly internal: boolean
}

export interface SearchIndex {
  readonly version: 1
  readonly entries: ReadonlyArray<IndexEntry>
}

interface Prepared {
  readonly entry: IndexEntry
  readonly page: string
  readonly heading: string
  readonly text: string
}

export class PreparedIndex {
  readonly rows: ReadonlyArray<Prepared>
  readonly surfaces: ReadonlyArray<string>
  constructor(index: SearchIndex) {
    this.rows = index.entries.map((entry) => ({
      entry,
      page: entry.page.toLowerCase(),
      heading: entry.headings.join(" ").toLowerCase(),
      text: entry.text.toLowerCase(),
    }))
    this.surfaces = [...new Set(index.entries.map((entry) => entry.surface))]
  }
}

export interface Hit {
  readonly entry: IndexEntry
  readonly score: number
  readonly snippet: string
}

const isWord = (char: string | undefined) => char !== undefined && /[\p{L}\p{N}_]/u.test(char)

type Kind = 0 | 1 | 2 | 3

const matchKind = (hay: string, term: string): Kind => {
  let best: Kind = 0
  let index = hay.indexOf(term)
  let tries = 0
  while (index !== -1 && tries < 8) {
    if (!isWord(hay[index - 1])) {
      if (!isWord(hay[index + term.length])) return 3
      best = 2
    } else if (best === 0) {
      best = 1
    }
    index = hay.indexOf(term, index + 1)
    tries++
  }
  return best
}

const pageWeight = [0, 40, 70, 100] as const
const headingWeight = [0, 15, 25, 35] as const
const textWeight = [0, 1, 4, 6] as const

export const terms = (query: string): ReadonlyArray<string> =>
  query
    .toLowerCase()
    .split(/\s+/)
    .filter((term) => term.length > 0)

const snippet = (text: string, lower: string, words: ReadonlyArray<string>): string => {
  const at = words.reduce((found, term) => {
    const index = lower.indexOf(term)
    return index === -1 || (found !== -1 && found < index) ? found : index
  }, -1)
  if (at === -1) return text.slice(0, 140)
  const start = Math.max(0, at - 50)
  const end = Math.min(text.length, at + 110)
  return `${start > 0 ? "…" : ""}${text.slice(start, end).trim()}${end < text.length ? "…" : ""}`
}

export const search = (
  index: PreparedIndex,
  query: string,
  surface: string | null,
  limit = 40,
): ReadonlyArray<Hit> => {
  const words = terms(query)
  if (words.length === 0) return []
  const hits: Array<Hit> = []
  for (const row of index.rows) {
    if (surface !== null && row.entry.surface !== surface) continue
    let score = 0
    let matched = true
    for (const term of words) {
      const page = matchKind(row.page, term)
      const heading = matchKind(row.heading, term)
      const text = matchKind(row.text, term)
      if (page === 0 && heading === 0 && text === 0) {
        matched = false
        break
      }
      score += pageWeight[page] + headingWeight[heading] + textWeight[text]
    }
    if (!matched) continue
    if (row.entry.headings.length === 0) score += 5
    if (row.page.startsWith(words[0] ?? "")) score += 20
    hits.push({ entry: row.entry, score, snippet: snippet(row.entry.text, row.text, words) })
  }
  hits.sort((a, b) => b.score - a.score || a.entry.url.localeCompare(b.entry.url))
  return hits.slice(0, limit)
}

export interface Segment {
  readonly text: string
  readonly mark: boolean
}

const escapeRegExp = (term: string) => term.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")

export const highlight = (text: string, words: ReadonlyArray<string>): ReadonlyArray<Segment> => {
  if (words.length === 0) return [{ text, mark: false }]
  const pattern = new RegExp(
    `(${[...words]
      .sort((a, b) => b.length - a.length)
      .map(escapeRegExp)
      .join("|")})`,
    "gi",
  )
  return text
    .split(pattern)
    .filter((part) => part !== "")
    .map((part) => ({ text: part, mark: words.includes(part.toLowerCase()) }))
}
