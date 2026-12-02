import { Schema } from "effect"

export const ContentIslands = {
  Callout: Schema.Struct({ tone: Schema.Literals(["note", "warning"]) }),
}

export const ContentFrontmatter = Schema.Struct({
  title: Schema.String,
  summary: Schema.String,
  order: Schema.NumberFromString,
})
