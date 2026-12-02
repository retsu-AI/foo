# foo documentation site

This package builds the foo manual, one site for the CLI, the TUI, and the planned Desktop, Mobile, and Web apps. It uses TypeScript, Effect, and `effect/ui`, with Vite for the dev server and the prerendered build. Nub installs packages and runs the scripts on Node.

## Commands

Run each command from the repository root inside `nix develop .#ci`.

```sh
nub install --frozen-lockfile
nub run dev
nub run check
nub run build
nub run format
```

`dev` serves the site with server rendering at `http://localhost:5173`. `build` writes static HTML for every public page to `packages/docs/dist/` and then runs the guard. `check` type-checks, runs `biome ci`, and runs the guard over any existing `dist/`.

`nub run --filter @foo/docs bench:search` times the search function over `dist/search-index.json`. Pass a dev URL such as `http://localhost:5173/search-index.json` to time the dev index with internal docs.

## What is where

| Path | Contents |
| --- | --- |
| `content/<surface>/<section>/<slug>.md` | Public pages. The path sets the surface, section, and URL. |
| `src/content/surfaces.ts` | The surface table: label, purpose, status. |
| `src/content/vocabulary.ts` | The frontmatter schema and the Markdown islands. |
| `src/content/registry.ts` | Loads public pages, checks their links, and lists every public path. |
| `src/internal/` | The internal collection, in a dev module and a prod module. |
| `src/search/` | The index builder, the ranking, and the palette component. |
| `src/ui/` | The root component, the page layouts, and the Markdown renderer. |
| `src/styles/` | Plain CSS with custom properties. |
| `scripts/guard.ts` | Fails the build when internal documentation reaches `dist/`. |

The registry is the single list of pages. Navigation, routes, prerender paths, and the search index all read it.

## Add a public page

Create a Markdown file under `content/`. The surface is one of `cli`, `tui`, `desktop`, `mobile`, `web`, or `shared`. The section is `use` or `design`.

```md
---
title: Sessions
summary: Where foo keeps journals and how resume works.
order: 5
---

## Session directory

Text.
```

`order` sorts the page within its section. The build fails on an unknown frontmatter field, a missing field, raw HTML, an unknown island, or a link to a page or heading that does not exist.

One island is available. `:::Callout{tone="note"}` or `:::Callout{tone="warning"}` opens a block of Markdown, and `:::` on its own line closes it. Add an island to `src/content/vocabulary.ts` and its view to `src/ui/Prose.ts`.

## Internal documents

Every Markdown file under the repository's `docs/` directory appears in dev under `/internal`. The site reads them at request time, so a new file appears without a code change. A file with Markdown the parser does not support still renders, with a banner that lists each construct.

Internal pages never appear in a production build. `vite.config.ts` resolves `#internal/collection` to `src/internal/collection.dev.ts` for `vite dev` and to `src/internal/collection.prod.ts`, an empty collection, for `vite build`. The prod bundle and the prerender never import the files under `docs/`.

`scripts/guard.ts` checks the result after every build. It fails when `dist/` contains an `/internal` route or link, an internal search entry, or any long heading from `docs/` that no public page also contains.

## Release age exception

Nub refuses packages younger than 24 hours by default. `nub.jsonc` exempts `effect` and `@effect/*`, because `effect/ui` first shipped in `effect@4.2.0` and that release was hours old when this site was written. Remove the exemption once a later `effect` release has aged past the window.
