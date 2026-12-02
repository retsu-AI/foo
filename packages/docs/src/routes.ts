import { Schema } from "effect"
import { Route } from "effect/ui"
import { Section, Surface } from "./content/surfaces.ts"

export const AppRoute = Route.union({
  Home: Route.make("/", { search: { q: Schema.optional(Schema.String) } }),
  Internal: Route.make("/internal"),
  InternalDoc: Route.make("/internal/*"),
  Surface: Route.make("/:surface", { params: { surface: Surface } }),
  Doc: Route.make("/:surface/:section/:slug", {
    params: { surface: Surface, section: Section, slug: Schema.String },
    search: { q: Schema.optional(Schema.String) },
  }),
  NotFound: Route.make("/*"),
})

export type AppRoute = typeof AppRoute.Type
