---
title: Inputs to the design
summary: What Cursor's interactions and foo's current source each contribute.
order: 5
---

## What Cursor contributes

| Observed interaction | Decision for foo |
| --- | --- |
| Cursor Projects gives a project a coordinator, shared context, inspectable workers and recurring subscriptions. | Keep the project as the persistent home of goals, plans, skills and history. Make a worker addressable directly. Keep project context inspectable in versioned files. |
| Cursor’s personal machine registration lets a named machine execute tools while its cloud runs the agent loop. | The target selector picks where the foo supervisor, harness process, tools and checkout run. Model requests use the provider configured on that host. Exiting the desktop preserves the entire active session. |
| Cursor can feed external events into a project. | Reserve the same goal submission contract for a later service watching Linear or Discord. Give the first release a complete manually launched workflow. |

References · [Cursor Projects launch](https://cursor.com/changelog/projects) · [Cursor My Machines](https://cursor.com/docs/cloud-agent/self-hosted/my-machines)

## What the repository gives us

| Shipped in the inspected source | Desktop consequence |
| --- | --- |
| Zig 0.17.1 build with separate core, provider, tool, CLI, TUI, ACP, MCP, auth and session modules. A core engine admits one active turn. | Run an engine per executing conversation. Put goal orchestration in a shared headless foo service so every client can use it. |
| `foo rpc` accepts prompt/cancel and streams provisional deltas and committed records. Closing its input cancels work. | A persistent host owns the worker. Closing a client detaches a viewer. The managed API also needs discovery, attachment, decisions, events and history. |
| A local conversation journal has exclusive writer ownership, ordered commits and explicit uncertainty on interrupted effects. The runtime identity includes model and working directory. | Reconnect to the original session on its host. Preserve an interrupted run and its evidence. A moved checkout or changed model can start a linked successor session. |
| ACP serves editor clients and delegates supported file, permission and terminal operations. Its adapter does not advertise durable session loading. | Keep external editor interoperability. Build managed-session reattachment and revision-aware file editing into the host contract. |
| The repo vendors 67 pstack skills and documents Codex discovery. Its adapter notes call for platform-specific roles and tools. | Ordinary skill files are the interchange format. Implement and qualify foo-native mappings for the workflows the user relies on. A listed skill and a verified workflow have different labels. |

Source · [build](https://github.com/retsu-AI/foo/blob/2ef641e5972d8ccc6880434af47c3198261eaaec/build.zig) · [core](https://github.com/retsu-AI/foo/blob/2ef641e5972d8ccc6880434af47c3198261eaaec/src/core/README.md) · [CLI](https://github.com/retsu-AI/foo/blob/2ef641e5972d8ccc6880434af47c3198261eaaec/src/cli/README.md) · [journal](https://github.com/retsu-AI/foo/blob/2ef641e5972d8ccc6880434af47c3198261eaaec/src/session/README.md) · [runtime identity](https://github.com/retsu-AI/foo/blob/2ef641e5972d8ccc6880434af47c3198261eaaec/src/contracts/runtime/session.zig#L194-L243) · [ACP](https://github.com/retsu-AI/foo/blob/2ef641e5972d8ccc6880434af47c3198261eaaec/src/acp/README.md) · [pstack](https://github.com/retsu-AI/foo/blob/2ef641e5972d8ccc6880434af47c3198261eaaec/docs/pstack.md)
