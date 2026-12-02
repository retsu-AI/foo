---
title: Keys and display
summary: The default keys, how to rebind them, and what the status row shows.
order: 1
---

Open the TUI with `foo` or `foo tui`. It shows a transcript, a multiline editor, and a status row.

## Default keys

| Action | Key | Setting |
| --- | --- | --- |
| Submit the prompt | `Enter` | `tui.keys.submit` |
| Insert a newline | `Alt+Enter` | `tui.keys.newline` |
| Cancel the run | `Ctrl+C` | `tui.keys.cancel` |
| Quit | `Ctrl+D` | `tui.keys.quit` |
| Move in the prompt | Arrow keys | Fixed |
| Scroll the transcript | `Page Up`, `Page Down` | Fixed |

`/hotkeys` lists the keys in effect, including your bindings.

## Rebind keys

The four action keys accept `enter`, `alt+enter`, `ctrl+enter`, `ctrl+c`, `ctrl+d`, `ctrl+j`, `ctrl+q`, and `escape`. The four bindings must be distinct.

```json
{
  "tui": {
    "keys": { "submit": "ctrl+enter", "newline": "enter" }
  }
}
```

:::Callout{tone="note"}
A modified Enter works only when the terminal forwards the modifier. foo recognises the enhanced VT encodings for `Ctrl+Enter`, and the Windows console reports it directly.
:::

## Colors

`tui.colors` sets `assistant`, `tool`, `error`, and `status`. The defaults are `default`, `cyan`, `red`, and `bright_black`. The values are `default`, the eight named terminal colors, and their `bright_` variants.

foo honors `NO_COLOR`. With `TERM=dumb`, or when stdin or stdout is not a terminal, the TUI falls back to plain mode. It reads one prompt until EOF and writes the committed assistant text.

## The status row

The status row ends with the current `provider/id`. A notice, such as a failure or a usage line, can wrap onto three rows on a narrow terminal. The `provider/id` suffix is dropped first.

While a run is active, the status row says `busy`.

## Paste and text

The editor accepts bracketed paste and replaces invalid UTF-8. Width follows Unicode 16.0.0. Ambiguous-width characters take one cell and emoji take two, so a font or terminal with other tables can draw them differently.

## Leaving

The TUI uses the alternate screen. On exit it restores the terminal's modes, cursor, and screen.
