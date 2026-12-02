---
title: What is planned
summary: A phone client of the same host protocol the desktop app uses. Nothing is built yet.
order: 1
---

:::Callout{tone="note"}
Mobile is planned. No phone client exists, and no date is set.
:::

## What is known

The [desktop release sequence](/desktop/design/release-sequence) lists the phone as an expansion after the personal daily-use desktop release.

- The phone is a client of the same host protocol as the desktop app and the CLI. Work runs on a registered host, not on the phone.
- Closing a client never stops work. A goal keeps running on its host, and any client can reattach to it.
- A review-ready item waits in the host's inbox until a client attaches. Later phone push can deliver it while the desktop is off.
- Phone execution comes later still, after phone-as-client.

## What is not decided

The platform, the toolkit, the screens, and how the phone reaches a host are open. They follow the desktop host protocol once that protocol is versioned.
