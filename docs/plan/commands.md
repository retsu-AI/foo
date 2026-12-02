# foo TUI slash commands

The TUI has one slash command, `/model`. The full set that Pi, OpenCode, and Codex users expect is nineteen commands. This document is the registry. It names each command, its argument, its rule while a run is active, and the engine capability it needs. The work is four packages, T01 through T04, on the [work-package board](index.html#packages) and in [the execution plan](execution.md#work-packages). `src/tui/README.md` describes the `/model` behavior the registry generalizes.

## Grammar

A command is the first whitespace-delimited token of the trimmed editor text when that token is `/` followed by a registered name or alias. `/modelx` and `say /model` are prompts, so a line that starts with a path is still a prompt.

A lone `/` followed by a partial name, with the cursor at the end, shows the registered commands that start with that text above the editor. Tab inserts the highlighted name and Enter runs it. A prefix that matches no name lists nothing and stays a prompt.

The parser returns the command and the rest of the line. Each handler tokenizes its own argument. A one-token command with more tokens prints its usage line, as `/model a b` prints `usage: /model [PROVIDER/MODEL]`, and keeps the editor text. A handler that reads its argument copies it before it clears the editor.

Each handler owns its busy rule. `Ui.submit` runs the parser before the `active`, `history_incomplete`, and budget checks, so nothing else enforces it. `refuse` prints `busy` in the status row and keeps the editor text. `allow` runs the command during a run.

A short result is a status row notice. A notice is cleared on the next keystroke and may wrap to three rows. A login URL, a configuration dump, a hotkey list, or a session list goes to the transcript pane as host text, which is rendered in the muted color, never sent to the model, and never journaled.

The host supplies each capability as a function-pointer interface on `tui.Options`, as `Options.models` does. The `tui` module reads no configuration layers, credentials, or journal files. Without the interface the command reports that it is unavailable, as `/model` reports `model switching is unavailable`.

`/hotkeys` lists every command with its aliases and its usage line, so the registry is also the help text.

## Registry

| Command | Argument | Busy | Engine capability | Package |
| --- | --- | --- | --- | --- |
| `/model [provider/model]` | one token | refuse | list ready models, switch, journal the switch | U08 |
| `/quit`, `/exit` | none | allow | set `Ui.quit` | T01 |
| `/hotkeys` | none | allow | `Options.settings.keys`, the fixed keys, and the registry | T01 |
| `/config` | none | allow | redacted effective configuration as JSON | T01 |
| `/logout [provider]` | provider id | refuse | `auth.Store.remove`; bare `/logout` opens the `/model` picker over the stored logins and Enter removes one | T01 |
| `/login [provider]` | provider id | refuse | `auth.Store.put` after a hidden-input API key or an OAuth flow off the render loop | T02 |
| `/thinking [level]` | level | refuse | `foo.config.Reasoning` on the model, written per family by `request.zig`, journaled as a `reasoning` record and restored on `--resume`; Anthropic refuses `minimal` and `xhigh` | T02 |
| `/mcp [reconnect\|enable\|disable server]` | none, or an action and a server id | refuse | configured servers with connection state, and a peer control API for reconnect, enable, and disable | T02 |
| `/copy` | none | allow | the last assistant message to the clipboard with OSC 52; terminals send no acknowledgement, so `copied` means the bytes were written | T02 |
| `/reload` | none | refuse | re-resolve configuration around the current model, close open MCP peers, and rebind the session | T02 |
| `/new` | none | refuse | close the journal, create another, reset history | T03 |
| `/sessions [name]`, `/resume [name]` | name or id | refuse | list journals by id and name, reopen one | T03 |
| `/name [name]` | free text | allow | a name record in the journal | T03 |
| `/fork` | none | refuse | a new journal seeded with the records up to a chosen user message | T03 |
| `/export [path]` | path | refuse | copy `journal.jsonl`, or render HTML | T03 |
| `/import <path>` | path | refuse | copy a foo journal under the session directory, keeping its id and `cwd` | T03 |
| `/compact [instructions]` | free text | refuse | a host-owned summarization pass through `RequestPreparation` | T04 |
| `/trust` | none | refuse | a project trust decision, or the tool permission prompt | T04 |
| `/tree`, `/timeline` | none | refuse | session lineage from `forked_from` | T04 |

## What exists at `8a45cb5`

`modelCommand` at `src/tui/root.zig:516` is the only parser and `Ui.submit` at `root.zig:204` the only dispatch point. `runModelCommand` refuses while `self.active != null`, copies the argument to a stack buffer, and either switches or opens the picker. `tui.Models` at `root.zig:28` is the one host interface. `ModelSwitcher` in `src/contracts/runtime/session.zig` implements it and `src/main.zig:233` passes it. `view.PickerView` hard-codes the `Model: ` prefix and the model columns.

`config.Key` has eight members and `tui.keys` configures four of them. The other keys are fixed in `src/tui/input.zig`. Ctrl+D sets `Ui.quit` and the deferred cleanup in `interactive` closes an active run and restores the terminal.

A session directory holds one `journal.jsonl`. `journal.Store.create` fails with `AlreadyExists` when one is present. `SessionId` is always `1` and is not persisted. `Record` has `header`, `message`, `dispatch_intent`, `tool_result`, `nested_tool`, `finished`, and `model`. The header carries a SHA-256 of `cwd`. Only ACP `editor` mode creates subdirectories, named `acp-<32 hex>`, and nothing enumerates them. `format.decode` requires the CRC frame.

`runAuth` in `src/cli/root.zig` implements login, list, and logout. `auth.Flow` has optional `browser`, `device`, and `refresh` functions that take a `Prompt` for the URL or device code. The browser flow prints the URL and waits up to 120 seconds for the callback. The device flow polls until the code expires. `secret_input.read` sets raw mode on stdin, which the TUI already holds.

`configuration.resolve` runs once at launch. `config.effectiveJson` redacts secrets. `cli.models.select` reruns `config.resolve` on every `/model` switch and takes only the model from the result. MCP peers borrow `mcp_servers` and `launch` for the life of the session. No field in `src/config` names a reasoning level. (T02 adds `thinking` to the configuration, `--thinking`, and `Model.reasoning`.) `src/providers/request.zig:135` validates `reasoning_effort`, `reasoning.effort`, `thinking.type`, and `output_config.effort` inside `options_json`.

`Session.peers` is private, opened on the first run that names a remote tool, and closed in `Session.deinit`. There is no list, reconnect, enable, or disable call. MCP OAuth is out of v1 per [the protocol plan](../protocols.md).

Nothing in `src` writes a clipboard. `runTui` passes `host = .{}`, so `permissions: ask` is always rejected in the TUI. `--approve` is live at `src/cli/arguments.zig:53` and U04, which replaces it, is `planned`.

`tests/tui/probe.zig` builds `tui.Options` with a scripted runner and a scripted `Models` interface toggled by flags. `tests/tui/test_terminal.py` drives `/model` through a PTY with `submit`, `expect`, and `expect_visible`. A new command adds an interface to `probe.zig`, a PTY test, and a parser unit test next to `src/tui/root.zig:527`.
