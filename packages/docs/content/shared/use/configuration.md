---
title: Configuration
summary: Where foo looks for configuration, how layers merge, and how to inspect the result.
order: 2
---

## Files

| File | When foo reads it |
| --- | --- |
| User `config.json` | Always, when it exists. |
| Project `.foo/config.json` | Only with `--approve`. |
| `--config PATH` | Each one, in command order. A missing explicit file is an error. |

The user file is `$XDG_CONFIG_HOME/foo/config.json` on Linux and macOS, or `~/.config/foo/config.json` when `XDG_CONFIG_HOME` is unset or relative. On Windows it is `%APPDATA%\foo\config.json`. Set `FOO_CONFIG_DIR` to an absolute directory to use its `config.json` on any platform.

For an explicit command, pass `--approve` after the command, as in `foo config show --approve`.

## Precedence

Each layer takes precedence over the one before it.

1. Built-in defaults and providers.
2. The selected preset, such as `--preset coding`.
3. The user `config.json`.
4. The approved project `.foo/config.json`.
5. `--config` files in command order.
6. `FOO_CONFIG_JSON`, an inline JSON layer from the environment.
7. Command-line flags such as `--model` and `--thinking`.

Every supplied layer must be valid, including layers that a later one overrides. Unknown and duplicate keys are rejected everywhere in the tree.

## Merging

- Provider entries and their model entries merge field by field. `null` removes an entry.
- `limits`, `process`, `session`, `tui`, `tui.keys`, and `tui.colors` merge field by field.
- Arrays, `options` objects, and `system_prompt` replace as a unit.
- `[]` clears a list and `false` disables a boolean. Omitting a setting keeps its earlier value.

## A minimal profile

```json
{
  "$schema": "../src/config/schema.json",
  "model": "anthropic/claude-sonnet-5-5",
  "thinking": "medium",
  "enabled_tools": ["read", "edit"],
  "permissions": "ask"
}
```

`$schema` gives an editor completion and validation. foo treats it as editor metadata.

## Root keys

| Key | Value | Default |
| --- | --- | --- |
| `version` | `1` | 1 |
| `providers` | Object keyed by provider ID | The built-in providers |
| `model` | `provider/id` | The first provider with a credential |
| `thinking` | `none` to `xhigh` | Unset; the model options decide |
| `cwd` | Path | The invocation directory |
| `system_prompt` | `text` and `append_files` | Empty |
| `enabled_tools` | Tool names | `[]` |
| `custom_tools` | Executable tool declarations | `[]` |
| `mcp_servers` | MCP server declarations | `[]` |
| `permissions` | `allow`, `ask`, or `deny` | `deny` |
| `retry_attempts` | Integer | `0` |
| `session` | `directory` and `limits` | Persistence disabled |
| `tui` | `keys` and `colors` | See [TUI keys](/tui/use/keys-and-display) |

## Add a provider

A provider needs a protocol `family`, a `base_url`, and the models it serves.

```json
{
  "providers": {
    "local": {
      "family": "openai_chat",
      "base_url": "http://localhost:8080/v1",
      "credential": { "environment": "LOCAL_API_KEY" },
      "models": { "qwen": { "name": "Qwen local" } }
    }
  },
  "model": "local/qwen"
}
```

| Family | Route appended to `base_url` |
| --- | --- |
| `openai_responses` | `/responses` |
| `openai_chat` | `/chat/completions` |
| `anthropic_messages` | `/messages` |

A credential is `{"environment":"NAME"}`, `{"literal":"value"}`, `{"auth":"provider-id"}` for the [credential store](/shared/use/providers-and-login#the-credential-store), or `null`.

:::Callout{tone="warning"}
Changing a provider's `base_url` origin clears its inherited credential and headers, because a secret belongs to a server. Supply a new credential, or set it to `null` for an unauthenticated server.
:::

## Inspect the result

```sh
foo config check
foo config show
foo config show --model local/qwen
```

`config show` redacts literal credentials, header values, environment values, URL queries, and nonempty options. It keeps reference names, and records the source and location of every setting.
