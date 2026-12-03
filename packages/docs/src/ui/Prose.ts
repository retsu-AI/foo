import { Effect, Option, Schema } from "effect"
import { Command, UiSchema } from "effect/ui"
import { Html, Markdown } from "effect/ui/html"
import { headingIds } from "../content/text.ts"
import { ContentIslands } from "../content/vocabulary.ts"

const CodeMessage = UiSchema.TaggedEnum({
  ClickedCopy: {},
  Copied: {},
  FailedCopy: {},
})

const Copy = Command.make("Code/Copy", { args: { text: Schema.String } }, ({ text }) =>
  Effect.tryPromise(() => navigator.clipboard.writeText(text)).pipe(
    Effect.match({
      onSuccess: () => CodeMessage.Copied(),
      onFailure: () => CodeMessage.FailedCopy(),
    }),
  ),
)

const eventKind = (language: string): string =>
  /^(sh|bash|zsh|shell|console)$/.test(language)
    ? "exec"
    : /^(json|jsonl|jsonc|toml|yaml|yml)$/.test(language)
      ? "data"
      : language === "text"
        ? "output"
        : "source"

const CodeBlock = Html.component({
  name: "CodeBlock",
  props: Schema.Struct({ language: Schema.String, value: Schema.String }),
  model: Schema.Literals(["idle", "copied", "failed"]),
  message: CodeMessage,
}).make({
  init: () => "idle" as const,
  update: ($, message) =>
    CodeMessage.match(message, {
      ClickedCopy: () => $.run(Copy.make({ text: $.props.value })),
      Copied: () => "copied" as const,
      FailedCopy: () => "failed" as const,
    }),
  view: (h, state) =>
    h.figure
      .class("code")
      .attr("data-language", h.props.language)
      .attr("data-kind", eventKind(h.props.language))
      .children(
        h.figcaption.class("code-bar").children(
          h.span.class("code-kind").children(eventKind(h.props.language)),
          h.span.class("code-language").children(h.props.language),
          h.button
            .class("code-copy")
            .attr("type", "button")
            .attr("aria-live", "polite")
            .on("click", CodeMessage.ClickedCopy())
            .children(state === "copied" ? "Copied" : state === "failed" ? "Copy failed" : "Copy"),
        ),
        h.pre.attr("tabindex", "0").children(h.code.children(h.props.value)),
      ),
})

export interface ProseOptions {
  readonly rewriteLink?: (url: string) => string
  readonly skipFirstH1?: boolean
}

export const Prose = <Msg>(
  h: Html.H<Msg>,
  document: Markdown.Document,
  options: ProseOptions = {},
) => {
  const ids = headingIds(document)
  const firstH1 = document.blocks.find((block) => block._tag === "Heading" && block.level === 1)
  const body =
    options.skipFirstH1 === true && firstH1 !== undefined
      ? { blocks: document.blocks.filter((block) => block !== firstH1) }
      : document
  return h.div.class("prose").children(
    Markdown.viewBlocks(h, body, {
      views: {
        Heading: (h, heading, content) => {
          const id = ids.get(heading)?.id ?? ""
          return (h[`h${heading.level}`] as typeof h.h2)
            .id(id)
            .children(
              content,
              h.a
                .class("anchor")
                .attr("href", `#${id}`)
                .attr("aria-label", "Link to this section")
                .children("#"),
            )
        },
        Link: (h, link, content) => {
          const url = options.rewriteLink?.(link.url) ?? link.url
          const external = /^https?:/.test(url)
          return h.a
            .attr("href", url)
            .attr("title", Option.getOrUndefined(link.title))
            .attr("rel", external ? "noopener" : undefined)
            .class(external && "external")
            .children(content)
        },
        CodeBlock: (h, block, occurrence) =>
          CodeBlock(h, {
            key: `code-${occurrence}`,
            props: { language: Option.getOrElse(block.language, () => "text"), value: block.value },
          }),
        Table: (h, _table, headerRow, bodyRows) =>
          h.div
            .class("table-wrap")
            .children(h.table.children(h.thead.children(headerRow), h.tbody.children(bodyRows))),
        ListItem: (h, item, blocks) =>
          Option.isSome(item.checked)
            ? h.li
                .class("task")
                .attr("data-done", `${item.checked.value}`)
                .children(
                  h.span
                    .class("task-box")
                    .attr("aria-label", item.checked.value ? "Done" : "Open")
                    .children(item.checked.value ? "✕" : ""),
                  blocks,
                )
            : h.li.children(blocks),
      },
      islands: Markdown.islandsFor(ContentIslands, {
        Callout: (h, { tone }, content) =>
          h.aside
            .class("callout")
            .attr("data-tone", tone)
            .children(
              h.p.class("callout-label").children(tone === "warning" ? "Warning" : "Note"),
              content,
            ),
      }),
    }),
  )
}
