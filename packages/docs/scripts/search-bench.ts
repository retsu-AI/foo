import { readFile } from "node:fs/promises"
import { PreparedIndex, type SearchIndex, search } from "../src/search/core.ts"

const source = process.argv[2] ?? "dist/search-index.json"
const raw = source.startsWith("http")
  ? await (await fetch(source)).text()
  : await readFile(source, "utf8")
const index = JSON.parse(raw) as SearchIndex
const prepared = new PreparedIndex(index)

const queries = [
  "busy",
  "login device",
  "model",
  "config show",
  "exit",
  "thinking xhigh",
  "zzzz",
  "a",
]
const keystrokes = queries.flatMap((query) =>
  Array.from({ length: query.length }, (_, i) => query.slice(0, i + 1)),
)

for (let i = 0; i < 200; i++) for (const query of keystrokes) search(prepared, query, null)

const samples: Array<number> = []
for (let round = 0; round < 50; round++) {
  for (const query of keystrokes) {
    const start = performance.now()
    const hits = search(prepared, query, null)
    samples.push(performance.now() - start)
    if (hits.length > 40) throw new Error("limit ignored")
  }
}
samples.sort((a, b) => a - b)
const at = (q: number) => samples[Math.min(samples.length - 1, Math.floor(q * samples.length))] ?? 0

console.log(`index: ${source}`)
console.log(`entries: ${index.entries.length}, bytes: ${raw.length}`)
console.log(`keystrokes timed: ${samples.length}`)
console.log(
  `search ms  p50 ${at(0.5).toFixed(3)}  p95 ${at(0.95).toFixed(3)}  p99 ${at(0.99).toFixed(3)}  max ${at(1).toFixed(3)}`,
)
console.log(`frame budget 16.7 ms: ${at(0.99) < 16.7 ? "met" : "missed"} at p99`)
