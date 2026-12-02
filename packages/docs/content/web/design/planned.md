---
title: What is planned
summary: A browser client of the same host protocol the desktop app uses. Nothing is built yet.
order: 1
---

:::Callout{tone="note"}
Web is planned. No browser client exists, and no date is set.
:::

## What is known

The [desktop release sequence](/desktop/design/release-sequence) lists the web as an expansion after the personal daily-use desktop release.

- The web app is a client of the same host protocol as the desktop app and the CLI. A registered host owns each goal, its workers, and its checkout.
- Several viewers can subscribe to one goal. When two clients answer one question, the first matching decision wins and the other sees who answered.
- Credentials and transcripts stay in the host's private stores. A client shows them. It does not own them.

## What is not decided

Hosting, authentication between a browser and a host, and the screens are open. They follow the desktop host protocol once that protocol is versioned.
