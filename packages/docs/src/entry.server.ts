import { document } from "virtual:effect/ui/document"
import { Layer } from "effect"
import { HttpRouter, HttpServerResponse } from "effect/http"
import { layerHttp } from "effect/ui/html/HtmlServerHttp"
import { registry } from "./content/index.ts"
import { AppRoute } from "./routes.ts"
import { searchIndex } from "./search/index-module.ts"
import { App } from "./ui/App.ts"

const SearchIndexRoute = HttpRouter.add(
  "GET",
  "/search-index.json",
  HttpServerResponse.jsonUnsafe(searchIndex),
)

export default Layer.mergeAll(
  SearchIndexRoute,
  layerHttp(App, { routes: AppRoute, document, base: import.meta.env.BASE_URL }),
)

export const prerender = [...registry.paths, "/search-index.json", "/404"]
