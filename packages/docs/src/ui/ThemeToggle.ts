import { Effect, Schema } from "effect"
import { Command, Component, Mount, UiSchema } from "effect/ui"
import { Html } from "effect/ui/html"

const Theme = Schema.Literals(["auto", "light", "dark"])
type Theme = typeof Theme.Type

const ThemeMessage = UiSchema.TaggedEnum({
  ReadStoredTheme: { theme: Theme },
  ClickedTheme: {},
})

const storageKey = "foo-docs-theme"

const ReadTheme = Mount.make("Theme/Read", {}, () =>
  Effect.sync((): Theme => {
    const stored = localStorage.getItem(storageKey)
    return stored === "light" || stored === "dark" ? stored : "auto"
  }),
)

const ApplyTheme = Command.make("Theme/Apply", { args: { theme: Theme } }, ({ theme }) =>
  Effect.sync(() => {
    if (theme === "auto") {
      localStorage.removeItem(storageKey)
      delete document.documentElement.dataset.theme
    } else {
      localStorage.setItem(storageKey, theme)
      document.documentElement.dataset.theme = theme
    }
    return Component.noop
  }),
)

const next: { readonly [T in Theme]: Theme } = { auto: "light", light: "dark", dark: "auto" }

export const ThemeToggle = Html.component({
  name: "ThemeToggle",
  model: Theme,
  message: ThemeMessage,
}).make({
  init: () => "auto" as const,
  update: ($, message) =>
    ThemeMessage.match(message, {
      ReadStoredTheme: ({ theme }) => theme,
      ClickedTheme: () => {
        const theme = next[$.model]
        return $.set(theme).run(ApplyTheme.make({ theme }))
      },
    }),
  view: (h, theme) =>
    h.button
      .class("theme-toggle")
      .attr("type", "button")
      .attr("title", "Cycle colour scheme: auto, light, dark")
      .on("click", ThemeMessage.ClickedTheme())
      .onMount(ReadTheme().pipe(Mount.map((theme) => ThemeMessage.ReadStoredTheme({ theme }))))
      .children(
        h.span.class("theme-label").children("Theme"),
        h.span.class("theme-value").children(theme),
      ),
})
