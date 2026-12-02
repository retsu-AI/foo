import { loadInternal } from "./load.ts"
import type { InternalCollection } from "./model.ts"

const sources = import.meta.glob<string>("../../../../docs/**/*.md", {
  eager: true,
  query: "?raw",
  import: "default",
})

export const internal: InternalCollection = {
  enabled: true,
  docs: loadInternal(Object.entries(sources)),
}
