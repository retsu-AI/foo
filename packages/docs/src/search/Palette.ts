import { Effect, Schema } from "effect"
import { Command, Component, Mount, Router, UiSchema } from "effect/ui"
import { Html, HtmlCommand, HtmlSubscription } from "effect/ui/html"
import { surfaces } from "../content/surfaces.ts"
import { type Hit, highlight, PreparedIndex, type SearchIndex, search, terms } from "./core.ts"

const indexUrl = "/search-index.json"

let prepared: Promise<PreparedIndex> | undefined

const loadIndex = (): Promise<PreparedIndex> => {
  prepared ??= fetch(indexUrl)
    .then((response) => {
      if (!response.ok) throw new Error(`${indexUrl} answered ${response.status}`)
      return response.json() as Promise<SearchIndex>
    })
    .then((index) => new PreparedIndex(index))
    .catch((error: unknown) => {
      prepared = undefined
      throw error
    })
  return prepared
}

let ready: PreparedIndex | undefined

export const PaletteMessage = UiSchema.TaggedEnum({
  Opened: { query: Schema.String },
  Closed: {},
  QueryChanged: { query: Schema.String },
  MovedSelection: { by: Schema.Number },
  FilteredSurface: { surface: Schema.NullOr(Schema.String) },
  Chose: { index: Schema.Number },
  LoadedIndex: { rows: Schema.Number },
  FailedIndex: { reason: Schema.String },
})

const LoadIndex = Command.make("LoadIndex", {}, () =>
  Effect.tryPromise(loadIndex).pipe(
    Effect.match({
      onSuccess: (index) => {
        ready = index
        return PaletteMessage.LoadedIndex({ rows: index.rows.length })
      },
      onFailure: (error) => PaletteMessage.FailedIndex({ reason: String(error.cause) }),
    }),
  ),
)

const Field = Html.ref("Palette.field", "input")
const Option = Html.ref("Palette.option", "a")

const IndexState = Schema.Literals(["idle", "loading", "ready", "failed"])

const Model = Schema.Struct({
  open: Schema.Boolean,
  query: Schema.String,
  surface: Schema.NullOr(Schema.String),
  selected: Schema.Number,
  index: IndexState,
  rows: Schema.Number,
})
type Model = typeof Model.Type

const hitsFor = (model: Model): ReadonlyArray<Hit> =>
  model.index === "ready" && ready !== undefined && model.open
    ? search(ready, model.query, model.surface)
    : []

const silent = () => Component.noop

class Go extends Command.Service<Go>()("Palette/Go", { args: { href: Schema.String } }) {
  static readonly layer = this.toLayer(
    Effect.map(
      Router.Router,
      (router) =>
        ({ href }) =>
          Effect.asVoid(router.navigate(href)),
    ),
  )
}

const SearchIcon = <M>(h: Html.H<M>) =>
  h.svg
    .class("search-icon")
    .attrs({
      viewBox: "0 0 16 16",
      fill: "none",
      stroke: "currentColor",
      "stroke-width": "1.6",
      "aria-hidden": "true",
    })
    .children(
      h.circle.attrs({ cx: "7", cy: "7", r: "4.75" }),
      h.path.attr("d", "m10.5 10.5 3.5 3.5"),
    )

const OpenOnLoad = Mount.make("Palette/OpenOnLoad", {}, () => Effect.void)

export const Palette = Html.component({
  name: "Palette",
  props: Schema.Struct({ initialQuery: Schema.NullOr(Schema.String) }),
  model: Model,
  message: PaletteMessage,
})
  .make({
    init: ($) => ({
      open: $.props.initialQuery !== null,
      query: $.props.initialQuery ?? "",
      surface: null,
      selected: 0,
      index: "idle" as const,
      rows: 0,
    }),
    update: ($, message) =>
      PaletteMessage.match(message, {
        Opened: ({ query }) => {
          const next = $.evolve({ open: true, query, selected: 0 })
          const focused = next.run(HtmlCommand.focus(Field, silent))
          return $.model.index === "idle" || $.model.index === "failed"
            ? focused.evolve({ index: "loading" as const }).run(LoadIndex.make())
            : focused
        },
        Closed: () => $.evolve({ open: false }),
        QueryChanged: ({ query }) => $.evolve({ query, selected: 0 }),
        FilteredSurface: ({ surface }) =>
          $.evolve({ surface, selected: 0 }).run(HtmlCommand.focus(Field, silent)),
        MovedSelection: ({ by }) => {
          const count = hitsFor($.model).length
          if (count === 0) return $.model
          const selected = ($.model.selected + by + count) % count
          return $.evolve({ selected }).run(
            HtmlCommand.scrollIntoView(Option.at(selected), silent, { block: "nearest" }),
          )
        },
        Chose: ({ index }) => {
          const hit = hitsFor($.model)[index]
          return hit === undefined
            ? $.model
            : $.evolve({ open: false }).run(Go.make({ href: hit.entry.url }))
        },
        LoadedIndex: ({ rows }) => $.evolve({ index: "ready" as const, rows }),
        FailedIndex: () => $.evolve({ index: "failed" as const }),
      }),
    subscriptions: ({ model }) => [
      HtmlSubscription.shortcuts([
        { key: "/", message: PaletteMessage.Opened({ query: model.query }) },
        {
          key: "k",
          mod: true,
          message: PaletteMessage.Opened({ query: model.query }),
          whileTyping: true,
        },
        ...(model.open
          ? [
              {
                key: "Escape",
                message: PaletteMessage.Closed(),
                whileTyping: true,
                whileModal: true,
              },
            ]
          : []),
      ]),
    ],
    view: (h, model) => {
      const hits = hitsFor(model)
      const words = terms(model.query)
      const marked = (text: string) =>
        highlight(text, words).map((segment) =>
          segment.mark ? h.mark(segment.text) : segment.text,
        )
      const chips = [null, ...(ready?.surfaces ?? [])]
      return h.div(
        h.button
          .class("search-trigger")
          .attr("type", "button")
          .attr("aria-haspopup", "dialog")
          .on("click", PaletteMessage.Opened({ query: model.query }))
          .children(
            SearchIcon(h),
            h.span.class("search-trigger-label").children("Search docs"),
            h.kbd("/"),
          ),
        h.dialog
          .class("palette")
          .attr("aria-label", "Search")
          .modal(model.open)
          .on("cancel", PaletteMessage.Closed(), { preventDefault: true })
          .on("click", PaletteMessage.Closed())
          .onMount(
            OpenOnLoad().pipe(
              Mount.map(() =>
                model.open && model.index === "idle"
                  ? PaletteMessage.Opened({ query: model.query })
                  : Component.noop,
              ),
            ),
          )
          .children(
            h.div
              .class("palette-frame")
              .on("click", () => undefined)
              .children(
                h.div.class("palette-head").children(
                  h.span
                    .class("palette-prompt")
                    .attr("aria-hidden", "true")
                    .children(SearchIcon(h)),
                  h.input
                    .ref(Field)
                    .attrs({
                      type: "search",
                      "aria-label": "Search query",
                      placeholder: "Search commands, keys, settings…",
                      autocomplete: "off",
                      spellcheck: "false",
                      role: "combobox",
                      "aria-expanded": `${hits.length > 0}`,
                      "aria-controls": "palette-results",
                      "aria-activedescendant":
                        hits.length > 0 ? `palette-hit-${model.selected}` : undefined,
                    })
                    .value(model.query)
                    .on("input", ({ value }) => PaletteMessage.QueryChanged({ query: value }))
                    .on(
                      "keydown",
                      ({ key }) =>
                        key === "ArrowDown"
                          ? PaletteMessage.MovedSelection({ by: 1 })
                          : key === "ArrowUp"
                            ? PaletteMessage.MovedSelection({ by: -1 })
                            : key === "Enter"
                              ? PaletteMessage.Chose({ index: model.selected })
                              : undefined,
                      { preventDefault: true },
                    ),
                ),
                h.div
                  .class("palette-chips")
                  .attr("role", "group")
                  .attr("aria-label", "Filter by surface")
                  .children(
                    chips.map((surface) =>
                      h.button
                        .key(surface ?? "all")
                        .attr("type", "button")
                        .class("chip")
                        .attr("aria-pressed", `${model.surface === surface}`)
                        .on("click", PaletteMessage.FilteredSurface({ surface }))
                        .children(
                          surface === null
                            ? "All"
                            : surface === "internal"
                              ? "Internal"
                              : (surfaces[surface as keyof typeof surfaces]?.label ?? surface),
                        ),
                    ),
                  ),
                h.ol
                  .id("palette-results")
                  .class("palette-results")
                  .attr("role", "listbox")
                  .attr("aria-label", "Results")
                  .children(
                    hits.map((hit, index) =>
                      h.li
                        .key(`${hit.entry.url}`)
                        .attr("role", "presentation")
                        .children(
                          h.a
                            .ref(Option.at(index))
                            .id(`palette-hit-${index}`)
                            .class("hit", hit.entry.internal && "hit-internal")
                            .attr("role", "option")
                            .attr("aria-selected", `${index === model.selected}`)
                            .attr("href", hit.entry.url)
                            .on("click", PaletteMessage.Closed())
                            .attr("data-surface", hit.entry.surface)
                            .children(
                              h.span
                                .class("hit-path")
                                .children(
                                  h.span
                                    .class("hit-surface")
                                    .children(
                                      hit.entry.internal
                                        ? "Internal"
                                        : (surfaces[hit.entry.surface as keyof typeof surfaces]
                                            ?.label ?? hit.entry.surface),
                                    ),
                                  h.span.class("hit-section").children(hit.entry.section),
                                  h.span.class("hit-page").children(marked(hit.entry.page)),
                                ),
                              hit.entry.headings.length > 0 &&
                                h.span
                                  .class("hit-heading")
                                  .children(marked(hit.entry.headings.join(" › "))),
                              h.span.class("hit-text").children(marked(hit.snippet)),
                            ),
                        ),
                    ),
                  ),
                h.p
                  .class("palette-status")
                  .attr("role", "status")
                  .children(
                    model.index === "loading"
                      ? "Loading the index…"
                      : model.index === "failed"
                        ? "The search index could not be loaded."
                        : words.length === 0
                          ? `${model.rows} sections indexed. Type to search.`
                          : hits.length === 0
                            ? "No section matches every term."
                            : `${hits.length} ${hits.length === 1 ? "match" : "matches"}`,
                    h.span
                      .class("palette-keys")
                      .children(
                        h.kbd("↑"),
                        h.kbd("↓"),
                        " move ",
                        h.kbd("↵"),
                        " open ",
                        h.kbd("esc"),
                        " close",
                      ),
                  ),
              ),
          ),
      )
    },
  })
  .pipe(Component.provide(Go.layer))
