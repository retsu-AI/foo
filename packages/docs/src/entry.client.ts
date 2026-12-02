import "./styles/fonts.css"
import "./styles/base.css"
import "./styles/layout.css"
import "./styles/prose.css"
import "./styles/palette.css"
import { Effect, Layer } from "effect"
import { Router } from "effect/ui"
import { BrowserRouter, HtmlHydrate } from "effect/ui/html"
import { AppRoute } from "./routes.ts"
import { App } from "./ui/App.ts"

const state = JSON.parse(document.getElementById("state")?.textContent ?? "{}")

const Main = Layer.suspend(() =>
  HtmlHydrate.hydrate(
    App,
    Router.props(AppRoute),
    document.getElementById("app") as HTMLElement,
    state,
  ),
).pipe(Layer.provide(BrowserRouter.layer({ routes: AppRoute, base: import.meta.env.BASE_URL })))

Layer.launch(Main).pipe(Effect.runFork)
