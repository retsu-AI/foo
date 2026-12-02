import { Schema } from "effect"

export const Surface = Schema.Literals(["cli", "tui", "desktop", "mobile", "web", "shared"])
export type Surface = typeof Surface.Type

export const Section = Schema.Literals(["use", "design"])
export type Section = typeof Section.Type

export type Status = "available" | "in design" | "planned"

export interface SurfaceInfo {
  readonly label: string
  readonly purpose: string
  readonly status: Status
}

export const surfaces: { readonly [S in Surface]: SurfaceInfo } = {
  cli: {
    label: "CLI",
    purpose: "One-shot runs, scripting, and the JSONL process interface.",
    status: "available",
  },
  tui: {
    label: "TUI",
    purpose: "An interactive terminal session with slash commands.",
    status: "available",
  },
  shared: {
    label: "Shared",
    purpose: "Configuration, providers, and credentials that every surface reads.",
    status: "available",
  },
  desktop: {
    label: "Desktop",
    purpose: "A workbench for plans, workers, code, and review across devices.",
    status: "in design",
  },
  mobile: {
    label: "Mobile",
    purpose: "A phone client of the same host protocol.",
    status: "planned",
  },
  web: {
    label: "Web",
    purpose: "A browser client of the same host protocol.",
    status: "planned",
  },
}

export const surfaceOrder: ReadonlyArray<Surface> = Surface.literals

export const sections: { readonly [S in Section]: string } = {
  use: "Use",
  design: "Design",
}

export const sectionOrder: ReadonlyArray<Section> = Section.literals
