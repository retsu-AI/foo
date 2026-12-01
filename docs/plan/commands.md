# foo TUI slash commands

The TUI knows one slash command, `/model`. This plan adds the rest of the set that Pi, OpenCode, and Codex users expect, and records for each command what the engine can do today and what has to exist first. The commands are grouped by what blocks them, so the first PR can land the ones that need no engine change while the session layout and the product decisions are settled.

Read with `src/tui/README.md` for the `/model` behavior this plan generalizes, and with [the usability plan](usability.md) for U04 and U08, which several commands build on.

## How to read this

The command table is the registry. Each row is one command with its aliases, its argument, its rule while a run is active, the engine capability it needs, and that capability's state today. The waves below the table group the rows by what blocks them. A box is one unit of work with the evidence that checks it, as in the usability plan. The appendix records what the code does today, with file and line references taken at commit `8a45cb5`.

## Command table

The `Busy` column is the rule when `Ui.active != null`. `refuse` prints `busy` in the status row and keeps the editor text, as `/model` does. `allow` runs the command during a run.

| Command | Argument | Busy | Engine capability | Today | Wave |
| --- | --- | --- | --- | --- | --- |
| `/quit`, `/exit` | none | allow | set `Ui.quit` | exists | 1 |
| `/hotkeys` | none | allow | read `Options.settings.keys` and the fixed keys in `input.zig` | exists | 1 |
| `/config` | none | allow | redacted `Effective` as JSON | `config.effectiveJson` exists, no TUI vtable | 1 |
| `/logout [provider]` | provider id | refuse | `auth.Store.remove` | exists, no TUI vtable | 1 |
| `/model [provider/model]` | one token | refuse | list ready models, switch, journal the switch | exists (U08) | done |
| `/copy` | none | allow | write the last assistant message to the clipboard | nothing writes a clipboard | 2 |
| `/login [provider]` | provider id | refuse | `auth.Store.put` after an API key or OAuth flow | store and flows exist, flows block and prompt on stdin | 2 |
| `/thinking [level]` | level | refuse | a typed reasoning level patched into `Model.options_json` per family, journaled | validation only, no config field, no record | 2 |
| `/mcp` | none | refuse | list configured servers with connection state, reconnect, enable, disable, change exposure | config list exists, peers are private and lazy, no control API | 2 |
| `/reload` | none | refuse | re-resolve configuration and rebind the session | `config.resolve` reruns in `cli.models.select`, MCP peers borrow the old settings | 2 |
| `/new` | none | refuse | close the journal, create another, reset history | one journal per directory, `create` fails on an existing one | 3 |
| `/sessions [name]`, `/resume [name]` | name or id | refuse | list journals with id and name, reopen one | no listing, no durable id | 3 |
| `/name [name]` | free text | allow | a name record in the journal | `Record` has no name variant | 3 |
| `/fork` | none | refuse | a new journal seeded with a prefix of the current messages | nothing | 3 |
| `/export [path]` | path | refuse | copy `journal.jsonl` or render HTML | JSONL is on disk, the TUI has no path to it, no HTML renderer | 3 |
| `/import <path>` | path | refuse | parse an external JSONL file into a new store, keeping its id and `cwd` | `format.decode` requires the CRC frame | 3 |
| `/compact [instructions]` | free text | refuse | a host-owned summarization pass that replaces history | `RequestPreparation` hook exists, nothing implements it | 4 |
| `/trust` | none | refuse | save a project trust decision | `--approve` is live, U04 is planned, no prompt exists | 4 |
| `/tree`, `/timeline` | none | refuse | parent links between sessions | ruled out by `docs/architecture.md:183` | 4 |

## Shared grammar

Every command shares one parser and one dispatch point, so a new command is one row in a table and one handler.

- A command is the first whitespace-delimited token of the trimmed editor text when that token is `/` followed by a registered name or alias. `/modelx` and `say /model` stay prompts, as they do today, so a line that starts with a path is still a prompt.
- The parser returns the command and the rest of the line. Each handler tokenizes its own argument. A one-token command with more tokens prints its usage line, as `/model a b` prints `usage: /model [PROVIDER/MODEL]`, and keeps the editor text.
- A handler that reads its argument copies it before it clears the editor. `runModelCommand` at `src/tui/root.zig:267` shows why.
- Each handler owns its busy rule from the table. `Ui.submit` runs the parser before the `active`, `history_incomplete`, and budget checks, so nothing else enforces it.
- A short result goes to the status row as a notice. A notice is cleared on the next keystroke and may wrap to three rows, so a login URL, a config dump, a hotkey list, or a session list goes to the transcript pane instead. Today nothing writes host text to `view.Log`. Wave 1 adds that path once and every later command uses it.
- The host supplies each capability as a function-pointer interface on `tui.Options`, as `Options.models` does. The `tui` module reads no configuration layers, credentials, or journal files itself. Without the interface the command reports that it is unavailable, as `/model` reports `model switching is unavailable`.
- `/hotkeys` lists every command with its aliases and its usage line, so the registry is also the help text.

## Wave 1. Commands that need no engine change

**Depends on.** U08.

**Files.** `src/tui/root.zig`, `src/tui/view.zig`, `src/main.zig`, `src/contracts/runtime/session.zig`, `tests/tui/probe.zig`, `tests/tui/test_terminal.py`, `src/tui/README.md`.

**Build.**

- [ ] Replace `modelCommand` with a command registry. One `Command` enum, one table of name, aliases, usage line, and busy rule, one parser that returns the command and the rest of the line. `/model` keeps its three outcomes.
- [ ] Add a host-text path to the transcript pane. `view.Log` gains an entry kind for text the TUI writes itself, rendered in the muted color, never sent to the model, never journaled.
- [ ] `/quit` and `/exit` set `Ui.quit`. The deferred cleanup in `interactive` already closes an active run and restores the terminal.
- [ ] `/hotkeys` writes the four configured keys from `Options.settings.keys`, the fixed keys from `input.zig`, and the command registry to the transcript pane.
- [ ] `/config` writes the redacted effective configuration to the transcript pane through a new `Options.config` interface whose host side calls `config.effectiveJson` on `Session.settings`. Values stay read-only in this wave.
- [ ] `/logout <provider>` calls `auth.Store.remove` through a new `Options.auth` interface. Without an argument it writes `foo auth list` output to the transcript pane. Logging out the current model's provider leaves the model selected and the next run fails with the U02 authentication sentence, as the CLI does.

**You see.**

- [ ] `/hotkeys` prints the keys and every command. `/config` prints JSON with `[redacted]` where a secret was. `/logout openai` prints `logged out openai` in the status row and `foo auth list` no longer shows it. `/quit` restores the terminal.

**Verify, unit.**

- [ ] `tests/tui/probe.zig` gains scripted `config` and `auth` interfaces. `tests/tui/test_terminal.py` gains one test per command, copying `test_tui_model_direct_switch_errors_and_busy` for the busy rule. The parser unit tests next to `src/tui/root.zig:527` cover aliases, the path case, and usage. Run `nix develop .#ci -c zig build test -Dmodule=tui`.

**Verify, live.**

- [ ] Each command in the real binary with the committed `.foo/config.json`. Text captures of the screen, as U08 lane 5 recorded.

## Wave 2. Commands whose host side exists but needs an interface

**Depends on.** Wave 1.

- [ ] `/copy` writes the last committed assistant message from `Ui.history.messages` with OSC 52. The terminal decides whether to honor it, so the status row says `copied` only when the write succeeded and the README names the terminals that drop OSC 52. Nothing in `src` writes a clipboard today, so this is new code in `src/platform/terminal/`.
- [ ] `/login <provider>` with an API key provider puts the editor into a hidden-input mode, then calls `auth.Store.put`. `secret_input.read` fights the TUI's raw mode, so the TUI does not call it. With an OAuth provider the flow runs on `io.concurrent` as `runtime.Run` does, the URL or device code goes to the transcript pane through a TUI `auth.Prompt`, and the status row shows `waiting for login` until the flow returns. Without an argument it lists providers and their login methods, as `foo auth login` does. Opening a browser is a separate decision. Nothing in the repo opens one today.
- [ ] `/thinking <level>` adds a typed `reasoning` field to `foo.config.Model` with the levels the three families accept, a per-family patch into `options_json` in `src/providers/request.zig`, and a journal record so `--resume` restores it. Without an argument it prints the current level. The record is additive to format 2. Decide whether the field also lands in `foo.json` and `--thinking` before writing it.
- [ ] `/mcp` lists `settings.runtime.mcp_servers` with the connection state of each `Session.peers` entry. Peers are opened lazily on the first tool run, so a server shows `not connected` until then. Reconnect, enable, disable, and exposure need a `Peer` control API on `Session`. Sign-in waits on MCP OAuth, which `docs/protocols.md:122` keeps out of v1.
- [ ] `/reload` reruns `config.resolve` against the launch `Input` and the current layers, as `cli.models.select` does, and rebinds `Session.settings`. MCP peers borrow `mcp_servers` and `launch` (`session.zig:290`), so a reload closes and reopens peers or refuses while any is open. Skills do not exist in foo, so `/reload` reloads configuration only.

## Wave 3. Commands that need a session layout

**Depends on.** A session layout decision. Today a session directory holds one `journal.jsonl`, the `SessionId` is always `1` and is not persisted, and nothing enumerates sessions.

- [ ] Decide the layout. One journal per subdirectory named by a durable id, as ACP `editor` mode already does with `acp-<32 hex>`. The id is in the header record. A name is a journal record. Listing reads each header.
- [ ] `/new` closes the current journal, creates one in a new subdirectory, resets `History` and `view.Log`, and keeps the model selection.
- [ ] `/sessions [name]` and `/resume [name]` list the journals under the session directory with id, name, last activity, and model, in a picker generalized from `view.PickerView`, which hard-codes the `Model: ` prefix and the model columns today. Enter reopens the chosen journal through the `.resume` path and converts its history for the current model.
- [ ] `/name [name]` commits a name record. Without an argument it prints the current name.
- [ ] `/fork` copies the current journal's records up to a chosen user message into a new journal with a new id and a `forked_from` field in the header, then resumes it. The picker lists the user messages.
- [ ] `/export [path]` copies `journal.jsonl` to the path, or renders the messages as one self-contained HTML file when the path ends in `.html`. Without a path it writes next to the journal and prints the path.
- [ ] `/import <path>` reads a JSONL file. A foo journal keeps its id and `cwd` and is copied under the session directory. A file without the CRC frame is rejected with the line number.

## Wave 4. Commands that need a product decision

- [ ] `/compact [instructions]`. `docs/architecture.md:206` keeps automatic compaction out of the initial release and names `RequestPreparation` (`src/contracts/host.zig:68`) as the host hook. A manual `/compact` runs one provider request that summarizes the history, replaces the in-memory messages, and journals the summary as a message so `--resume` sees the compacted history. Decide whether that request goes through the engine loop or is a host-owned call, and whether the summary is a `message` record or a new record kind.
- [ ] `/trust`. The usability plan's U04 deletes `--approve` and loads `.foo/config.json` without a flag, but U04 is `planned` and `--approve` is still live at `src/cli/arguments.zig:53`. Also, the TUI passes `host = .{}` to the session, so `permissions: ask` is always rejected. Decide which of the two `/trust` means. If U04 lands as written there is no project trust decision left to save, and `/trust` becomes the tool permission prompt the TUI lacks.
- [ ] `/tree` and `/timeline`. `docs/architecture.md:183` rules out PI's tree navigation model. `/fork` with `forked_from` in the header gives a parent link without a tree UI. Revisit after Wave 3, or drop.

## Appendix A. What the code does today

Taken at `8a45cb5`.

**Parsing and dispatch.** `modelCommand` at `src/tui/root.zig:516` is the only parser. `Ui.submit` at `root.zig:204` calls it before any other check. `runModelCommand` at `root.zig:258` refuses while `self.active != null`, unwraps `Options.models`, copies the argument to a stack buffer, and either switches or opens the picker. `switchModel` at `root.zig:285` writes the new model into `input.settings.model`, converts history, and sets a success notice.

**Status row.** `Ui.notice` is one sentence with a `failed` flag. `Ui.input` clears it on the next keystroke (`root.zig:238`). `state()` at `root.zig:489` orders notice, picker hint, running, last outcome, ready, and appends `provider/id` unless the notice is a success.

**Host interface.** `tui.Models` at `root.zig:28` has `list_fn`, `select_fn`, `favorite_fn`. `ModelSwitcher` at `src/contracts/runtime/session.zig:624` implements it and `src/main.zig:233` passes it. `cli.execute` prints `frontend is unavailable` for `.tui`, so `main.zig:157` is the only production call site.

**Keys.** `config.Key` at `src/config/root.zig:70` has eight members and `tui.keys` configures four of them. Ctrl+F, Escape, arrows, Home, End, Page Up, Page Down, Backspace, Delete, and Tab are fixed in `src/tui/input.zig`.

**Sessions.** `foo.session.Record` at `src/contracts/session.zig:16` has `header`, `message`, `dispatch_intent`, `tool_result`, `nested_tool`, `finished`, and `model`. The header holds `version` and a SHA-256 of `cwd`. `journal.Store.create` fails with `AlreadyExists` on a directory that holds a journal (`src/session/local.zig:39`). `--resume` is a boolean (`src/cli/arguments.zig:132`).

**Auth.** `runAuth` at `src/cli/root.zig:520` is the reference for login, list, and logout. `auth.Flow` at `src/auth/root.zig:83` has optional `browser`, `device`, and `refresh` functions that take an `auth.Login` with a `Prompt` for showing a URL or code. `oauth.Callback.wait` waits up to 120 seconds and `oauth.pollDevice` loops until the code expires. `secret_input.read` sets raw mode on stdin.

**Config.** `configuration.resolve` runs once at `src/main.zig:117`. `config.effectiveJson` at `src/config/root.zig:195` redacts secrets. No field in `src/config` names a reasoning level. `src/providers/request.zig:135` validates `reasoning_effort`, `reasoning.effort`, `thinking.type`, and `output_config.effort` inside `options_json`.

**MCP.** `Session.peers` at `session.zig:166` is private, opened by `openPeers` at `session.zig:402` on the first run that names a remote tool, and closed in `Session.deinit`. There is no list, reconnect, enable, or disable call.

**Clipboard and quit.** No clipboard code exists in `src`. Ctrl+D sets `Ui.quit` at `root.zig:246` and the loop at `root.zig:599` exits.

**Tests.** `tests/tui/probe.zig` builds `tui.Options` with a scripted runner and a scripted `Models` interface, toggled by flags such as `--no-models`. `tests/tui/test_terminal.py:256` through `:404` drive `/model` through a PTY with `submit`, `expect`, and `expect_visible`.
