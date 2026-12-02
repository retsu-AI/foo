---
title: Release sequence
summary: Product boundaries, the release order, and the defaults open to revision.
order: 6
---

| Deliverable | Experience |
| --- | --- |
| First vertical slice | Local goal, one worker and one durable host. Start from CLI, observe in a native desktop window, quit, reattach and send a line note. |
| Personal daily-use release | Linux/Wayland client on `thor`, local and registered SSH Linux hosts, projects and history, plan revisions, pstack subset, permission-aware parallel workers on the chosen host, editor and terminal, evidence, in-app GitHub PR review and conflict repair. |
| Open-source release | Verified install on a clean NixOS machine and a mainstream Linux distribution, documented host setup, a fixture project, versioned protocol, contributor workflow, supported skill matrix, diagnostics and measured performance. |
| Expansion | Web and phone as clients, always-on Linear/Discord intake, an optional shared project directory and routing service, cross-host phase dispatch, later phone execution and additional desktop OSs as each passes native qualification. |

For the public demo, start a goal from a terminal on one device, close that client, send a line-level note from the desktop, and review the resulting PR in the same project. Publish the reproducible fixture, recovery behavior and timings alongside it. Useful measures are time from launch to finding the blocked phase, time from a failing test to the relevant code, duplicate work after reconnect and the number of times the user had to leave the app to finish the goal.

## Defaults open to revision

Linux/Wayland first, GitHub as the first forge, one host per active goal, a plan/activity-first layout and conventional editing are deliberate choices for the personal release. The companion implementation plan recommends Zig with GTK 4, provisional performance targets and an SSH-backed first remote transport. Change these choices when the prototype or daily use supplies contrary evidence.
