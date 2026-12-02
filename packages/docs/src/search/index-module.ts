import { internal } from "#internal/collection"
import { registry } from "../content/index.ts"
import { buildIndex } from "./build.ts"

export const searchIndex = buildIndex(registry, internal)
