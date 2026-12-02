---
title: Design intent
summary: What the terminal UI is for, the rules it keeps, and what it leaves out of the first release.
order: 1
---

## One state, two views

The TUI and the CLI run the same conversation engine. The TUI keeps one state projection over the engine's events. It never assembles a separate transcript for the model, so what you see is what the model receives.

## The parts

- A transcript viewport with scrolling.
- A multiline input editor with paste.
- Tool progress.
- A compact status line.

The TUI handles resize, scrolling, paste, cancellation, and reliable terminal restoration. It renders only changed rows and coalesces rapid deltas, so typing stays responsive while a response streams. When the terminal lacks the capabilities it needs, the TUI falls back to plain output.

## Slash commands are the control interface

One registry parses every command and one place dispatches it, before the prompt path. Each command names its argument, its rule while a run is active, and the host interface it calls.

The host supplies every capability as an interface on the TUI options. The terminal UI itself reads no credentials, configuration layers, or journal files. A command whose interface is missing says that it is unavailable.

Text a command writes for you is host text. It goes to the transcript and is never sent to the model or journaled.

## One run at a time

The TUI accepts a prompt when idle and cancellation while running. It does not queue a second prompt or turn it into steering. This matches the [JSONL protocol](/cli/use/jsonl-protocol#one-run-at-a-time).

## Out of the first release

- Syntax highlighting grammars.
- Images in terminal cells.
- Mouse-driven layouts.
- Agent lanes and session fleets.
- Themes with arbitrary scripts.
- Desktop integration and a general widget framework.

Unicode width, basic key bindings, and terminal behavior still have tested implementations. Leaving out a dependency is no reason to mishandle ordinary text.
