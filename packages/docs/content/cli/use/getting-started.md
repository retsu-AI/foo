---
title: Getting started
summary: Enter the development shell, build foo, log in to a provider, and run a first prompt.
order: 1
---

foo is a configurable agent harness written in Zig. One executable provides a one-shot runner, an interactive terminal UI, a JSONL process interface, and an ACP agent for editors.

## Enter the shell

The development shell pins Zig and every other tool the build needs.

```sh
nix develop
```

Use `nix develop .#ci` for the smaller shell that CI uses. The [Nix environment guide](https://github.com/retsu-AI/foo/blob/main/nix/README.md) lists the toolchain versions and platform coverage.

## Build

```sh
zig build
zig build run -- --help
```

The executable is `zig-out/bin/foo`. `zig build run` passes the arguments after `--` to it. Put the build output on `PATH` so the examples below can call `foo` directly.

```sh
export PATH="$PWD/zig-out/bin:$PATH"
```

## Log in

A built-in provider needs no configuration. List the providers and their login methods, then log in to one.

```sh
foo auth login
foo auth login anthropic
```

An environment variable works instead of a login. With `ANTHROPIC_API_KEY` set, foo uses Anthropic without `foo auth login`. See [Providers and login](/shared/use/providers-and-login).

## Run a prompt

```sh
foo run --prompt 'Summarize the input'
printf 'Summarize the input\n' | foo run --stdin
```

`foo run` uses the default model of the first provider that has a credential. `foo models` marks that model with `*`.

## Open the terminal UI

```sh
foo
```

With no arguments, foo opens the [TUI](/tui) with the user configuration. Add `--approve` to include the project's `.foo/config.json` for that run.

:::Callout{tone="note"}
`foo --approve` and `zig build run -- --approve` are the same switch. Without it, foo never reads project configuration.
:::

## Next

- [Commands](/cli/use/commands) lists every command and flag.
- [Configuration](/shared/use/configuration) explains files, layers, and precedence.
- [JSONL protocol](/cli/use/jsonl-protocol) drives foo from another process.
