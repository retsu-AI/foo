---
title: Providers and login
summary: Built-in providers, the login methods each takes, and where foo keeps credentials.
order: 1
---

Every surface of foo reads the same providers and the same credential store. A login made with the CLI works in the TUI, and a login made with `/login` in the TUI works with `foo run`.

## List and log in

```sh
foo auth login
foo auth login PROVIDER
foo auth list
foo auth logout PROVIDER
```

`foo auth login` with no provider prints every built-in provider with its login methods and environment variables. `foo auth login PROVIDER` picks the provider's best method in this order: the browser, then a device code, then a hidden API key prompt.

| Flag | Effect |
| --- | --- |
| `--browser` | Use the browser flow. |
| `--device` | Use the device-code flow. |
| `--api-key` | Prompt for an API key. It also stores a key under any name for a user-configured provider. |

A method the provider lacks is refused with the command to run instead. An unknown provider is refused with a spelling suggestion.

These commands work before you configure a model.

## Environment variables

When nothing is stored for a provider, foo reads its environment variables in the order `foo auth login` lists them. A variable that is empty, padded with spaces, or holds control bytes counts as unset.

`foo auth list` shows stored entries with their type and expiry, then each built-in whose variable is set, as `PROVIDER  env  VARIABLE`.

:::Callout{tone="warning"}
An expired stored token that cannot be refreshed does not fall back to the environment. Log in again or log out.
:::

## Subscription logins

| Provider | Login |
| --- | --- |
| `openai-codex` | ChatGPT subscription. The browser flow waits on `http://localhost:1455/auth/callback` for 120 seconds, then switches to the device flow. |
| `xai` | SuperGrok or X Premium subscription through the xAI device flow. The code expires after at most 15 minutes. |
| `meta` | Muse subscription through the Meta device flow. foo exchanges the identity token for a Model API key that lives about a day and renews it on refresh. |
| `opencode` | API key only. `OPENCODE_API_KEY` works without a login. |

foo refreshes an OAuth token when it expires within 60 seconds, and once more after an HTTP 401.

## The credential store

The store is `auth.json` in the user configuration directory, next to `config.json`. Set `FOO_CONFIG_DIR` to an absolute path to use another directory.

- On Linux and macOS, foo creates the store with mode `0600` and refuses to read it when group or world can.
- On Windows, the store has a protected ACL for the current account.
- foo holds a writer lock at `auth.lock` and replaces the store atomically.

A damaged `auth.json` stops every command that reads it with `cannot use authentication store in DIR` and exit status 5.

## Choosing a model

With nothing selected, foo asks each built-in provider in registry order whether it has a credential and selects the first one's default model. When none has one, foo stops with `no model selected and no provider has a credential. Run foo auth login PROVIDER or set "model" in config`.

`foo models` shows which model that is. See [Commands](/cli/use/commands#models).
