import { Schema } from "effect"
import { Head, Router, UiSchema } from "effect/ui"
import { Html, HtmlHead } from "effect/ui/html"
import { internal } from "#internal/collection"
import { registry } from "../content/index.ts"
import type { Doc } from "../content/registry.ts"
import {
  type Surface,
  sectionOrder,
  sections,
  surfaceOrder,
  surfaces,
} from "../content/surfaces.ts"
import { outline } from "../content/text.ts"
import type { InternalDoc } from "../internal/model.ts"
import { AppRoute } from "../routes.ts"
import { Palette } from "../search/Palette.ts"
import { Prose } from "./Prose.ts"
import { ThemeToggle } from "./ThemeToggle.ts"

const repo = "https://github.com/retsu-AI/foo/blob/main"

const searchParam = (route: AppRoute): string | null =>
  "q" in route.search ? (route.search.q ?? null) : null

const AppMessage = UiSchema.TaggedEnum({
  ChangedRoute: { route: AppRoute },
  ToggledMenu: {},
})

const numeral = (n: number) => String(n).padStart(2, "0")

type H = Html.H<typeof AppMessage.Type>

const internalByPath = new Map(internal.docs.map((doc) => [doc.path, doc]))

const resolveInternalLink = (doc: InternalDoc) => (url: string) => {
  if (/^[a-z]+:/.test(url) || url.startsWith("#") || url.startsWith("/")) return url
  const [target = "", hash] = url.split("#")
  const base = doc.source.split("/").slice(0, -1)
  for (const part of target.split("/")) {
    if (part === "..") base.pop()
    else if (part !== ".") base.push(part)
  }
  const path = base.join("/")
  const suffix = hash === undefined ? "" : `#${hash}`
  if (path.startsWith("docs/") && path.endsWith(".md")) {
    const name = path.slice("docs/".length, -".md".length).replace(/(^|\/)README$/, "$1index")
    const internalPath = `/internal/${name}`
    if (internalByPath.has(internalPath)) return `${internalPath}${suffix}`
  }
  return `${repo}/${path}${suffix}`
}

const Brand = (h: H) =>
  h.a
    .class("brand")
    .attr("href", AppRoute.Home.href())
    .children(
      h.span.class("brand-mark").children("foo"),
      h.span.class("brand-sub").children("field manual"),
    )

const SurfaceTabs = (h: H, current: Surface | "internal" | null) =>
  h.nav
    .class("tabs")
    .attr("aria-label", "Surfaces")
    .children(
      h.ol(
        surfaceOrder.map((surface) =>
          h.li.key(surface).children(
            h.a
              .class("tab")
              .attr("data-surface", surface)
              .attr("href", AppRoute.Surface.href({ params: { surface } }))
              .attr("aria-current", current === surface ? "page" : undefined)
              .children(surfaces[surface].label),
          ),
        ),
        internal.enabled &&
          h.li.key("internal").children(
            h.a
              .class("tab tab-internal")
              .attr("href", AppRoute.Internal.href())
              .attr("aria-current", current === "internal" ? "page" : undefined)
              .children("Internal"),
          ),
      ),
    )

const SurfaceNav = (h: H, surface: Surface, currentPath: string) =>
  h.nav
    .class("sidenav")
    .attr("aria-label", `${surfaces[surface].label} pages`)
    .attr("data-surface", surface)
    .children(
      h.p
        .class("sidenav-root")
        .children(
          h.a
            .attr("href", AppRoute.Surface.href({ params: { surface } }))
            .children(surfaces[surface].label),
          h.span
            .class("status")
            .attr("data-status", surfaces[surface].status)
            .children(surfaces[surface].status),
        ),
      sectionOrder.map((section) => {
        const pages = registry.docsIn(surface, section)
        return (
          pages.length > 0 &&
          h.section
            .key(section)
            .class("sidenav-group")
            .children(
              h.h2(sections[section]),
              h.ol(
                pages.map((doc) =>
                  h.li.key(doc.path).children(
                    h.a
                      .attr("href", doc.path)
                      .attr("aria-current", doc.path === currentPath ? "page" : undefined)
                      .children(doc.title),
                  ),
                ),
              ),
            )
        )
      }),
    )

const InternalNav = (h: H, currentPath: string) => {
  const groups = [...new Set(internal.docs.map((doc) => doc.group))]
  return h.nav
    .class("sidenav sidenav-internal")
    .attr("aria-label", "Internal documents")
    .children(
      h.p
        .class("sidenav-root")
        .children(
          h.a.attr("href", AppRoute.Internal.href()).children("Internal"),
          h.span.class("status").attr("data-status", "internal").children("dev only"),
        ),
      groups.map((group) =>
        h.section
          .key(group)
          .class("sidenav-group")
          .children(
            h.h2(group),
            h.ol(
              internal.docs
                .filter((doc) => doc.group === group)
                .map((doc) =>
                  h.li.key(doc.path).children(
                    h.a
                      .attr("href", doc.path)
                      .attr("aria-current", doc.path === currentPath ? "page" : undefined)
                      .children(doc.title),
                  ),
                ),
            ),
          ),
      ),
    )
}

const Outline = (h: H, entries: ReturnType<typeof outline>) =>
  entries.length > 1 &&
  h.nav
    .class("outline")
    .attr("aria-label", "On this page")
    .children(
      h.h2("On this page"),
      h.ol(
        entries.map((entry) =>
          h.li
            .key(entry.id)
            .attr("data-level", `${entry.level}`)
            .children(h.a.attr("href", `#${entry.id}`).children(entry.text)),
        ),
      ),
    )

const PageHead = (
  h: H,
  options: {
    readonly kicker: ReadonlyArray<string>
    readonly title: string
    readonly summary?: string
    readonly numeral?: string
  },
) =>
  h.header
    .class("page-head")
    .children(
      options.numeral !== undefined &&
        h.span.class("page-numeral").attr("aria-hidden", "true").children(options.numeral),
      h.p
        .class("kicker")
        .children(options.kicker.map((part, i) => h.span.key(`${i}`).children(part))),
      h.h1(options.title),
      options.summary !== undefined && h.p.class("summary").children(options.summary),
    )

const Pager = (h: H, doc: Doc) => {
  const siblings = registry.docsFor(doc.surface)
  const index = siblings.indexOf(doc)
  const previous = siblings[index - 1]
  const next = siblings[index + 1]
  return h.nav
    .class("pager")
    .attr("aria-label", "Adjacent pages")
    .children(
      previous !== undefined &&
        h.a
          .class("pager-prev")
          .attr("href", previous.path)
          .children(h.span("Previous"), previous.title),
      next !== undefined &&
        h.a.class("pager-next").attr("href", next.path).children(h.span("Next"), next.title),
    )
}

const DocPage = (h: H, doc: Doc) => {
  const siblings = registry.docsFor(doc.surface)
  return h.div
    .class("layout")
    .attr("data-surface", doc.surface)
    .children(
      SurfaceNav(h, doc.surface, doc.path),
      h.article.class("page").children(
        PageHead(h, {
          numeral: numeral(siblings.indexOf(doc) + 1),
          kicker: [surfaces[doc.surface].label, sections[doc.section]],
          title: doc.title,
          summary: doc.summary,
        }),
        Prose(h, doc.document),
        h.footer
          .class("page-foot")
          .children(Pager(h, doc), h.p.class("source").children("Source ", h.code(doc.source))),
      ),
      Outline(h, outline(doc.document)),
    )
}

const SurfacePage = (h: H, surface: Surface) => {
  const info = surfaces[surface]
  let count = 0
  return h.div
    .class("layout")
    .attr("data-surface", surface)
    .children(
      SurfaceNav(h, surface, ""),
      h.article.class("page").children(
        PageHead(h, {
          numeral: numeral(surfaceOrder.indexOf(surface) + 1),
          kicker: ["Surface", info.status],
          title: info.label,
          summary: info.purpose,
        }),
        sectionOrder.map((section) => {
          const pages = registry.docsIn(surface, section)
          return (
            pages.length > 0 &&
            h.section
              .key(section)
              .class("index-group")
              .children(
                h.h2.id(section).children(sections[section]),
                h.ol.class("index-list").children(
                  pages.map((doc) => {
                    count += 1
                    return h.li
                      .key(doc.path)
                      .children(
                        h.a
                          .attr("href", doc.path)
                          .children(
                            h.span.class("index-num").children(numeral(count)),
                            h.span.class("index-title").children(doc.title),
                            h.span.class("index-summary").children(doc.summary),
                          ),
                      )
                  }),
                ),
              )
          )
        }),
      ),
    )
}

const startHere: ReadonlyArray<readonly [label: string, path: string]> = [
  ["Build foo and run a first prompt", "/cli/use/getting-started"],
  ["Every command and flag", "/cli/use/commands"],
  ["Pick a provider and log in", "/shared/use/providers-and-login"],
  ["TUI keys and slash commands", "/tui/use/slash-commands"],
  ["Desktop: the first job", "/desktop/design/the-first-job"],
]

const HomePage = (h: H, initialQuery: string | null) =>
  h.div.class("home").children(
    h.section
      .class("home-search")
      .children(
        h.p.class("kicker").children(h.span("foo"), h.span("Configurable agent harness")),
        h.h1("Manual"),
        Palette(h, { key: "home", props: { initialQuery } }),
      ),
    h.section
      .class("switchboard")
      .attr("aria-label", "Surfaces")
      .children(
        h.h2.class("rule-label").children("Surfaces"),
        h.ol(
          surfaceOrder.map((surface, i) =>
            h.li
              .key(surface)
              .attr("data-surface", surface)
              .children(
                h.a
                  .attr("href", AppRoute.Surface.href({ params: { surface } }))
                  .children(
                    h.span.class("switch-num").children(numeral(i + 1)),
                    h.span.class("switch-label").children(surfaces[surface].label),
                    h.span
                      .class("status")
                      .attr("data-status", surfaces[surface].status)
                      .children(surfaces[surface].status),
                    h.span.class("switch-purpose").children(surfaces[surface].purpose),
                    h.span
                      .class("switch-count")
                      .children(`${registry.docsFor(surface).length} pp.`),
                  ),
              ),
          ),
        ),
      ),
    h.section
      .class("start-here")
      .children(
        h.h2.class("rule-label").children("Start here"),
        h.ol(
          startHere
            .filter(([, path]) => registry.find(path) !== undefined)
            .map(([label, path]) =>
              h.li.key(path).children(h.a.attr("href", path).children(label)),
            ),
        ),
      ),
  )

const InternalIndex = (h: H) =>
  h.div.class("layout layout-internal").children(
    InternalNav(h, "/internal"),
    h.article.class("page").children(
      PageHead(h, {
        kicker: ["Internal", "dev only"],
        title: "Implementation documents",
        summary: `${internal.docs.length} Markdown files under docs/, read live from the repository. A production build never contains them.`,
      }),
      h.ol
        .class("index-list")
        .children(
          internal.docs.map((doc, i) =>
            h.li
              .key(doc.path)
              .children(
                h.a
                  .attr("href", doc.path)
                  .children(
                    h.span.class("index-num").children(numeral(i + 1)),
                    h.span.class("index-title").children(doc.title),
                    h.span.class("index-summary").children(doc.source),
                  ),
              ),
          ),
        ),
    ),
  )

const InternalPage = (h: H, doc: InternalDoc) =>
  h.div.class("layout layout-internal").children(
    InternalNav(h, doc.path),
    h.article.class("page").children(
      PageHead(h, { kicker: ["Internal", doc.group], title: doc.title }),
      doc.problems.length > 0 &&
        h.aside
          .class("problems")
          .attr("role", "note")
          .children(
            h.p
              .class("callout-label")
              .children(`${doc.problems.length} unsupported Markdown constructs`),
            h.ul(doc.problems.map((problem, i) => h.li.key(`${i}`).children(problem.message))),
          ),
      Prose(h, doc.document, { rewriteLink: resolveInternalLink(doc), skipFirstH1: true }),
      h.footer
        .class("page-foot")
        .children(h.p.class("source").children("Source ", h.code(doc.source))),
    ),
    Outline(h, outline(doc.document)),
  )

const NotFound = (h: H, path: string) =>
  h.div
    .class("layout layout-narrow")
    .children(
      h.article
        .class("page")
        .children(
          PageHead(h, { numeral: "404", kicker: ["Not found"], title: "No page at this address" }),
          h.p(h.code(path), " is not in the manual. Press ", h.kbd("/"), " to search."),
        ),
    )

const titleOf = (route: AppRoute): string =>
  AppRoute.match(route, {
    Home: () => "Manual",
    Surface: ({ params }) => surfaces[params.surface].label,
    Doc: (route) => registry.find(AppRoute.printPath(route))?.title ?? "Not found",
    Internal: () => "Internal",
    InternalDoc: (route) => internalByPath.get(AppRoute.printPath(route))?.title ?? "Not found",
    NotFound: () => "Not found",
  })

const currentSurface = (route: AppRoute): Surface | "internal" | null =>
  AppRoute.match(route, {
    Home: () => null,
    Surface: ({ params }) => params.surface,
    Doc: ({ params }) => params.surface,
    Internal: () => (internal.enabled ? "internal" : null),
    InternalDoc: () => (internal.enabled ? "internal" : null),
    NotFound: () => null,
  })

export const App = Html.component({
  name: "App",
  props: Schema.Struct({ route: AppRoute }),
  model: Schema.Struct({ route: AppRoute, menuOpen: Schema.Boolean }),
  message: AppMessage,
}).make({
  init: ($) => ({ route: $.props.route, menuOpen: false }),
  update: ($, message) =>
    AppMessage.match(message, {
      ChangedRoute: ({ route }) => ({ route, menuOpen: false }),
      ToggledMenu: () => $.evolve({ menuOpen: (open) => !open }),
    }),
  subscriptions: ({ model }) => [
    Router.subscription(AppRoute, model.route, (route) => AppMessage.ChangedRoute({ route })),
  ],
  head: ({ model }) => {
    const surface = currentSurface(model.route)
    return [
      Head.title(`${titleOf(model.route)} · foo manual`),
      HtmlHead.meta({ name: "color-scheme", content: "light dark" }),
      ...(surface === null ? [] : [HtmlHead.bodyData("data-surface", surface)]),
    ]
  },
  view: (h, { route, menuOpen }) => {
    const path = AppRoute.printPath(route)
    const surface = currentSurface(route)
    const isInternal = surface === "internal"
    const page = AppRoute.match(route, {
      Home: () => HomePage(h, searchParam(route)),
      Surface: ({ params }) => SurfacePage(h, params.surface),
      Doc: () => {
        const doc = registry.find(path)
        return doc === undefined ? NotFound(h, path) : DocPage(h, doc)
      },
      Internal: () => (internal.enabled ? InternalIndex(h) : NotFound(h, path)),
      InternalDoc: () => {
        const doc = internalByPath.get(path)
        return doc === undefined ? NotFound(h, path) : InternalPage(h, doc)
      },
      NotFound: () => NotFound(h, path),
    })
    return h.div
      .class("shell", isInternal && "shell-internal")
      .attr("data-menu", `${menuOpen}`)
      .children(
        h.a.class("skip").attr("href", "#main").children("Skip to content"),
        h.header.class("masthead").children(
          Brand(h),
          route._tag !== "Home" &&
            h.button
              .class("menu-toggle")
              .attr("type", "button")
              .attr("aria-expanded", `${menuOpen}`)
              .on("click", AppMessage.ToggledMenu())
              .children(menuOpen ? "Close" : "Menu"),
          SurfaceTabs(h, surface),
          isInternal && h.p.class("stamp").children("Internal · dev only"),
          h.div
            .class("masthead-tools")
            .children(
              route._tag !== "Home" &&
                Palette(h, { key: "masthead", props: { initialQuery: searchParam(route) } }),
              ThemeToggle(h, {}),
            ),
        ),
        h.main.id("main").key(path).children(page),
      )
  },
})
