---
title: Commands
summary: Every foo command, its flags, and what it writes to stdout and stderr.
order: 2
---

## Overview

```sh
foo --help
foo --version
foo --approve
foo tui --config profile.json
foo run --config profile.json --prompt 'Summarize the input'
printf 'Summarize the input\n' | foo run --config profile.json --stdin
foo run --config profile.json --resume --prompt 'Continue'
foo config check --config profile.json
foo config show --config profile.json --model example
foo models
foo models zai --all
foo auth login
foo auth login anthropic
foo rpc --config profile.json
foo acp
```

| Command | Purpose |
| --- | --- |
| `foo`, `foo tui` | Open the [terminal UI](/tui). |
| `foo run` | Run one prompt and print the committed assistant text. |
| `foo rpc` | Serve the [JSONL protocol](/cli/use/jsonl-protocol) on stdin and stdout. |
| `foo acp` | Serve the ACP v1 agent protocol to an editor over stdio. |
| `foo config check` | Validate the resolved configuration. Exits silently on success. |
| `foo config show` | Print the redacted effective configuration as JSON, with provenance. |
| `foo models` | List models of providers that have a credential. |
| `foo auth` | Log in, list credentials, and log out. See [Providers and login](/shared/use/providers-and-login). |

`--help` anywhere prints usage.

## run

`run` requires exactly one prompt source. `--prompt TEXT` supplies it inline. `--stdin` reads UTF-8 until EOF and keeps the bytes, including trailing newlines.

Plain stdout contains committed assistant text. A successful nonempty output ends with a newline. Diagnostics go to stderr. The same rules apply to terminals and pipes.

A provider failure prints one reason line on stderr:

```text
foo: authentication failed for <endpoint> (HTTP 401). Set <VARIABLE>
foo: rate limited by <endpoint>, retry after 2 s
foo: <endpoint> rejected the request (HTTP 400)
foo: could not reach <endpoint>: certificate not trusted
foo: <endpoint> sent an invalid response
```

Before a run, a missing built-in credential prints `foo: no credential for zai. Run foo auth login zai or set ZAI_API_KEY`.

### Resume

`--resume` selects the existing journal in the configured session directory. foo passes the recovered context to the runner. When the journal reports unresolved tool effects, the run returns an interrupted outcome with exit status 7. A launch without `--resume` starts a new session.

## Selection flags

These flags apply to `run`, `tui`, `rpc`, `models`, and `config`.

| Flag | Effect |
| --- | --- |
| `--config PATH` | Load another configuration file. Repeat it to apply files in command order. |
| `--approve` | Include the project's `.foo/config.json`. |
| `--preset coding` | Select the coding preset: the coding prompt and the `read`, `edit`, `write`, and `exec` tools. |
| `--provider ID` | Select a provider's default model. |
| `--model PROVIDER/ID` | Select a model. `--model ID` keeps the selected provider. |
| `--thinking LEVEL` | Set the reasoning level: `none`, `minimal`, `low`, `medium`, `high`, `max`, or `xhigh`. |
| `--family FAMILY` | Override the selected provider's protocol family. |
| `--endpoint URL` | Override the selected model's complete POST URL. |
| `--credential-env NAME` | Read the credential from another environment variable. |
| `--cwd PATH` | Run in another working directory. |

`--provider` and a qualified `--model` must name the same provider.

## models

`foo models [PROVIDER] [--all]` prints one model per line: `provider/id`, display name, context window, and status. `*` marks the model `foo run` would use with the same flags.

`PROVIDER` filters the rows and selects that provider, as `--provider` does. `foo models zai` stars `zai/glm-5.3`. It may stand anywhere among the flags.

| Status | Meaning |
| --- | --- |
| `ready` | A credential is available. |
| `needs login` | Run `foo auth login PROVIDER`. |
| `needs VAR` | Set the named environment variable. |
| `needs login or VAR` | Either works. |
| `no credential` | The model's endpoint is on another origin, so foo sends no provider credential to it. |

A trailing stderr line counts the providers hidden for lack of a credential. `--all` shows them.

## config

`config check` validates the resolved configuration and exits silently on success. `config show` writes redacted effective JSON with the source of every setting. Both commands run before credentials are available.

`run` and `rpc` check declared model credentials and header environment references before they open any runtime adapter.

## Next

- [Exit status](/cli/use/exit-status) explains the numbers foo returns.
- [Configuration](/shared/use/configuration) explains layers and precedence.
