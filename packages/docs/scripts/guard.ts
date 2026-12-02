import { readdir, readFile, stat } from "node:fs/promises"
import { join, relative } from "node:path"
import { fileURLToPath } from "node:url"

const root = fileURLToPath(new URL("..", import.meta.url))
const repo = join(root, "../..")
const dist = join(root, "dist")

const pinned = ["Load platform trust roots by default (U01)", "Build the handoff first"]

const walk = async (dir: string): Promise<Array<string>> => {
  const entries = await readdir(dir, { withFileTypes: true })
  const files = await Promise.all(
    entries.map((entry) => {
      const path = join(dir, entry.name)
      return entry.isDirectory() ? walk(path) : Promise.resolve([path])
    }),
  )
  return files.flat()
}

const exists = (path: string) =>
  stat(path).then(
    () => true,
    () => false,
  )

if (!(await exists(dist))) {
  console.log("guard: no dist/ yet, nothing to check")
  process.exit(0)
}

const publicText = (
  await Promise.all(
    (
      await walk(join(root, "content"))
    )
      .filter((file) => file.endsWith(".md"))
      .map((file) => readFile(file, "utf8")),
  )
).join("\n")

const derived = (
  await Promise.all(
    (
      await walk(join(repo, "docs"))
    )
      .filter((file) => file.endsWith(".md"))
      .map(async (file) => {
        const text = await readFile(file, "utf8")
        return [...text.matchAll(/^#{2,3} (.+)$/gm)]
          .map((match) => (match[1] ?? "").trim())
          .filter((heading) => heading.length >= 24 && !publicText.includes(heading))
          .map((heading) => ({ heading, source: relative(repo, file) }))
      }),
  )
).flat()

const canaries = [...pinned.map((heading) => ({ heading, source: "pinned" })), ...derived]

const textual = /\.(html|js|css|json|txt|xml|svg|map)$/
const problems: Array<string> = []

for (const file of await walk(dist)) {
  const name = relative(dist, file)
  if (/^internal(\/|\.html$)/.test(name)) {
    problems.push(`${name}: an internal route was prerendered`)
  }
  if (!textual.test(name)) continue
  const text = await readFile(file, "utf8")
  if (name.endsWith(".html") && /\bhref=["']?\/internal(?:[/"'#?\s>]|$)/m.test(text)) {
    problems.push(`${name}: renders a link to /internal`)
  }
  if (name.endsWith(".json") && /"url":"\/internal(?:[/"#?])/.test(text)) {
    problems.push(`${name}: indexes an /internal URL`)
  }
  if (name.endsWith(".json") && text.includes('"internal":true')) {
    problems.push(`${name}: contains an internal search entry`)
  }
  for (const { heading, source } of canaries) {
    if (text.includes(heading)) {
      problems.push(`${name}: contains "${heading}" from ${source}`)
    }
  }
}

if (problems.length > 0) {
  console.error(`guard: internal documentation leaked into dist/ (${problems.length} findings)`)
  for (const problem of problems.slice(0, 40)) console.error(`  ${problem}`)
  if (problems.length > 40) console.error(`  … and ${problems.length - 40} more`)
  process.exit(1)
}

console.log(
  `guard: dist/ is clean (${canaries.length} canaries from docs/, no internal routes or links)`,
)
