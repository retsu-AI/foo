# Terminal UI integration

Call `tui.run(allocator, operation, options)` from the frontend. Supply the shared runner, the prepared `host.RunInput`, and the TUI settings from `configuration.Effective.launch.tui`. The input supplies the session, the first run ID, and any committed history from the caller's session binding. The UI borrows the services and initial messages until it returns. Use a synchronous runner that honors the operation cancellation and deadline.

Pass the environment map for `TERM=dumb` and `NO_COLOR` handling. The default streams are process stdin and stdout. Supply `Options.streams` to use other handles. Plain mode reads a bounded prompt through EOF and writes committed assistant text. It also applies when either stream lacks native terminal support.

## Input and display

The default keys are Enter to submit, Alt+Enter for a newline, Ctrl+C to cancel, and Ctrl+D to quit. The four action bindings and display colors come from the resolved configuration. The editor accepts bracketed paste and replaces invalid UTF-8. Arrow keys edit the prompt, and Page Up and Page Down scroll the transcript. Modified Enter depends on the terminal forwarding the modifier. The parser recognizes enhanced VT encodings for Ctrl+Enter and Ctrl+F, and the Windows adapter can distinguish console key records that carry the modifier.

The status row ends with the current `provider/id`. A notice (a failure, a usage error, or the picker's hint) may wrap onto up to three rows so its last words survive a narrow terminal; the `provider/id` suffix is dropped first, and the ordinary states keep one row.

## Switching models

`/model` opens a picker in place of the transcript. It lists the models of providers that can run now, which is the `ready` rows of `foo models`: a stored key or login, the provider's environment variable, or a provider that needs no credential. Favorites come first, marked `*`, then the rest in listing order. Each row shows `provider/id`, the name, the context window, and `current` on the model behind the next run. Type to filter by `provider/id` or name, Backspace edits the filter, Up and Down move, Page Up and Page Down page, Enter switches, and Escape or the cancel key closes without a change. Ctrl+F toggles the favorite of the highlighted row, re-pins it, and saves `favorites.json` in the user configuration directory. Each toggle takes `favorites.lock` and reloads the file before it writes, so two instances keep each other's favorites, and a failed save leaves the picker unchanged. If another process holds the lock for more than a second, Ctrl+F reports that favorites are busy instead of freezing the UI. A malformed or unreadable favorites file never blocks the picker and is never overwritten; Ctrl+F then names the file in the status row. With no ready model the picker says to run `foo models --all` to see what each provider needs.

`/model provider/id` switches directly, and `/model id` resolves against the current provider like `--model`. The argument is one token: a line with more words is the usage notice `usage: /model [PROVIDER/MODEL]` and the editor keeps the text. A switch never sends a request. While a run is active the status row says `busy` and the editor keeps the text. An unknown provider or an unlisted model of a user provider gives `unknown model provider/id` (a built-in accepts any id, as `--model` does), and a missing credential gives the same sentence as the CLI. On success the status row shows `model: provider/id`, the next run sends the new model, and history replay blocks that belong to another model are dropped. With a session directory the launch model and every switch are journaled, so `foo tui --resume` and `foo run --resume` restore the last one unless the command line names `--model` or `--provider`, in which case that override is journaled instead. A resume needs no configured `model` and no built-in credential of its own: the journal's record is the selection, and only a journal without one fails as a fresh launch without a selection does. A resume keeps an explicit `--endpoint`, `--family` or `--credential-env` and applies it to the restored model, since those flags describe this invocation rather than a model.

The host supplies this through `Options.models` and `Options.selected`; without them `/model` reports that switching is unavailable. The `tui` module itself never reads credentials or configuration layers.

## Slash commands

`commands` in `root.zig` is the registry. Each `Spec` names a `Command`, its name and aliases, a usage synopsis, a one-line summary, a busy rule (`allow` or `refuse`), and an argument shape (`none` or `one_token`). `parseCommand` matches the first token of the trimmed editor text against every name, so `/modelx`, `say /model`, and a line that starts with a path are prompts. `Ui.submit` applies the table in one place, before any run checks: a line the argument shape rejects shows `usage: <synopsis>`, and a `refuse` command during a run shows `busy`. In both cases the editor keeps the text. A new command adds an enum member, a table row, and a handler arm.

| Command | While a run is active | Effect |
| --- | --- | --- |
| `/model [PROVIDER/MODEL]` | refused | Switches models or opens the model picker. |
| `/quit`, `/exit` | allowed | Quits as the quit key does. |
| `/hotkeys` | allowed | Lists the four configured keys, the fixed keys, and every registry row. |
| `/config` | allowed | Shows the redacted effective configuration as JSON from `Options.config`. Without it: `configuration is unavailable`. |
| `/logout [PROVIDER]` | refused | Removes a stored login through `Options.auth`. Without it: `logout is unavailable`. |

`/hotkeys` and `/config` write host text: a transcript entry in the `host` style, drawn in the status color. Host text goes to `view.Log` only. It never enters the conversation history, the journal, or a request. The transcript keeps the last 384 rows and up to 16 KiB per entry, so a long `/config` shows its tail.

`/logout provider` removes that provider's entry from the authentication store and shows `logged out of provider`. A provider with no stored entry gives `not logged in to provider`. Bare `/logout` opens the same picker `/model` uses, titled `Provider:`, with one row per stored login: provider, `api_key` or `oauth`, and the expiry as `foo auth list` prints it. Type to filter by provider, then press Enter to log out of the highlighted row. Ctrl+F does nothing in this picker. With nothing stored, the picker says `No stored login. Run foo auth login to add one`. A credential that comes only from an environment variable is not listed, because foo cannot remove it. Without a user configuration directory, both forms give the CLI's `FOO_CONFIG_DIR` sentence.

The renderer uses the terminal's alternate screen and clips frames to the visible view. It redraws changed rows and coalesces streamed updates. Display retention is bounded separately from the committed conversation used for later prompts. The Unicode tables are generated from Unicode 16.0.0 data. The renderer assumes one cell for ambiguous-width characters and two for emoji presentation. Fonts and terminal Unicode versions can affect the cells users see.

Linux and macOS use POSIX terminal modes. Windows uses console input records and VT output. On controlled exit the adapter restores saved modes. The cursor, alternate screen, and paste reset sequences require a usable output stream. Tests exercise native Unix PTY and Windows ConPTY behavior. [Native test and measurement commands](../../tests/tui/README.md).
