---
title: Slash commands
summary: The commands you type in the editor, their arguments, and which ones wait for an idle session.
order: 2
---

A line whose first word is `/` and a command name is a command. Anything else is a prompt, so `/modelx`, `say /model`, and a line that starts with a path go to the model.

## Completion

Type `/` to list every command above the editor. Keep typing to narrow the list.

| Key | Effect |
| --- | --- |
| `Up`, `Down` | Move the highlight. |
| `Tab` | Insert the highlighted name, plus a space when it takes an argument. |
| `Enter` | Insert the highlighted name and run it. `/m` then `Enter` opens the model picker. |
| `Escape` | Hide the list until the text changes. |

## Commands

| Command | During a run | Effect |
| --- | --- | --- |
| `/model [PROVIDER/MODEL]` | refused | Switch models, or open the model picker. |
| `/thinking [LEVEL]` | refused | Show or set the reasoning level of the next run. |
| `/login [PROVIDER]` | refused | List providers, or log in to one. |
| `/logout [PROVIDER]` | refused | Remove a stored login, or pick one to remove. |
| `/mcp [reconnect\|enable\|disable SERVER]` | refused | List MCP servers, or control one. |
| `/reload` | refused | Read the configuration files again. |
| `/config` | allowed | Show the redacted effective configuration. |
| `/hotkeys` | allowed | List the keys and every command. |
| `/copy` | allowed | Copy the last assistant message to the clipboard. |
| `/quit`, `/exit` | allowed | Quit, as the quit key does. |

## The busy rule

A command marked refused does not run while a run is active. The status row says `busy` and the editor keeps your text, so you can submit it again when the run ends.

A command with the wrong number of arguments shows its usage line, such as `usage: /model [PROVIDER/MODEL]`, and also keeps the text.

## Switch models

`/model` opens a picker over the models that can run now: the `ready` rows of `foo models`. Favorites come first, marked `*`.

- Type to filter by `provider/id` or name.
- `Enter` switches. `Escape` closes without a change.
- `Ctrl+F` toggles the favorite of the highlighted row. foo saves favorites in `favorites.json` next to `config.json`.

`/model provider/id` switches directly, and `/model id` keeps the current provider. A switch never sends a request. With a session directory, `--resume` restores the last model you picked.

## Thinking

`/thinking` alone shows the level. `/thinking LEVEL` takes `none`, `minimal`, `low`, `medium`, `high`, `max`, or `xhigh`. A later `/model` switch keeps it, and `--resume` restores it.

:::Callout{tone="note"}
Anthropic models take no `minimal` or `xhigh` level. foo refuses those levels and names the ones the model takes.
:::

## Log in and out

`/login` with no argument lists the providers. `/login provider` for an API key provider hides your typing and shows one bullet per byte. `Enter` saves and `Escape` cancels. The key never reaches the transcript, the history, or the journal.

For a browser or device login, the TUI writes the URL or the device code to the transcript and waits. The cancel key ends the wait.

`/logout provider` removes a stored login. Bare `/logout` opens a picker of stored logins. A credential that comes only from an environment variable is not listed, because foo cannot remove it.

## Copy

`/copy` sends the last assistant message to the terminal clipboard with OSC 52. Terminals send no acknowledgement, so `copied` means every byte reached the terminal. A multiplexer that drops OSC 52 still shows `copied`.

## MCP servers

`/mcp` lists each configured server with its transport and state: `not connected`, `connected`, `failed`, or `disabled`.

- `/mcp reconnect SERVER` opens the server now.
- `/mcp disable SERVER` closes it. Later runs go without its tools.
- `/mcp enable SERVER` lets the next run open it again.

## Reload

`/reload` reads the configuration files and flags again and keeps the current model. New keys, colors, tools, and MCP servers take effect at once. A changed working directory or session directory asks for a restart, because the journal stays open. A failed reload changes nothing.

## Host text

`/config`, `/hotkeys`, and `/login` write to the transcript in the status color. That text is never sent to the model and never journaled.
