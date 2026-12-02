# foo documentation

## Current implementation

The reviewed F00 contract baseline is `55bd327`. It supplies shared Zig contracts, scripted test adapters, a minimal executable, and build gates. F01 adds a production HTTP and TLS transport, with a loopback suite. It trusts the platform root store unless `FOO_CA_FILE` or `SSL_CERT_FILE` names a PEM bundle. F02 adds bounded wire framing and JSON-RPC correlation. F03 adds the single-conversation core and its scripted suite. F04 adds streaming provider adapters for Responses, Chat Completions, and Anthropic Messages. F05 adds opt-in coding tools, configured executable tools, and native child process ownership. F07 adds bounded in-memory sessions and a local append-only journal. F08 provides the ACP v1 stdio adapter. F09 resolves explicit JSON configuration into runtime and launch settings. F10 provides callable one-shot and duplex JSONL CLI commands. F11 provides the terminal UI and native terminal adapters. F12 wires the production executable and registers the deterministic suites. See the [native integration and candidate guide](../tests/integration/README.md) for commands.

The [successful native Nightly run](https://github.com/retsu-AI/foo/actions/runs/43960887714) qualified the F00 bootstrap at `5c53fde07c0923ce914f9139dc21f43d3e5779da`. Its 13 contract tests and bootstrap behavior passed in Debug and ReleaseSafe on Linux x86_64, macOS arm64, and Windows x86_64. The Linux Nix checks also passed. This evidence completes F00; it does not qualify the planned runtime modules or the first release. Later contract changes require their own affected checks.

| Document | Purpose |
| --- | --- |
| [Project README](../README.md) | Project entry point |
| [Shared contracts](../src/contracts/README.md) | Implemented interfaces, lifetimes, effect ordering, test commands, and current limits |
| [HTTP transport](../src/transport/README.md) | Streaming, cancellation, proxy and TLS options, test commands, and dependencies |
| [Wire framing](../src/wire/README.md) | SSE, NDJSON, bounded JSON, and request correlation |
| [Conversation core](../src/core/README.md) | Run admission, tool and journal order, cancellation, and verification commands |
| [Provider adapters](../src/providers/README.md) | Streaming codecs, tool replay, usage, and retry policy |
| [Provider routes](../src/providers/routes.md) | Endpoints and credential settings for OpenAI, Anthropic, xAI, DeepSeek, LiteLLM, and Bedrock |
| [Coding and executable tools](../src/tools/README.md) | Tool selection, argument and result schemas, permissions, and output limits |
| [MCP client](../src/mcp/README.md) | Profile selection, stdio and HTTP connections, the run catalog, and context retrieval |
| [Code Mode](../src/codemode/README.md) | JavaScript over enabled tools, limits, and nested journal records |
| [Native process ownership](../src/platform/process/README.md) | Child lifecycle, cancellation, exit status, and platform test commands |
| [Session store](../src/session/README.md) | Journal format, writer ownership, recovery, artifact limits, and test commands |
| [ACP agent](../src/acp/README.md) | Session and prompt lifecycles, editor host delegation, and native pipe tests |
| [Configuration](../src/config/README.md) | JSON schema, precedence, paths, provenance, and redacted effective output |
| [CLI](../src/cli/README.md) | Commands, JSONL protocol, exit codes, and real-pipe verification |
| [TUI and native terminal](../tests/tui/README.md) | Native terminal fixtures, captured frames, and input measurements |
| [Nix environment](../nix/README.md) | Development shells, toolchain versions, and environment checks |
| [Continuous integration](ci.md) | Fast pull-request checks, nightly native coverage, and toolchain caches |

The [documentation site](../packages/docs/README.md) renders the user manual, and in dev it also serves every file under `docs/` under `/internal`. Run it with `nub run dev`.

See [the agent workflow guide](pstack.md) for installation, usage, and maintenance of the shared pstack skills.

## Target design and decisions

These documents describe the accepted direction and the remaining work for v1.

| Document | Purpose |
| --- | --- |
| [Architecture](architecture.md) | Product boundaries, module ownership, and target runtime behavior |
| [Protocols](protocols.md) | Proposed MCP and ACP roles, pinned revisions, and capability requirements |
| [Testing and qualification](testing.md) | Proposed behavioral fixtures and first-release acceptance |
| [Architecture decisions](adr/README.md) | Lasting decisions, their alternatives, and consequences |

## Active v1 implementation plan

The [v1 plan](plan/README.md) remains active. It contains [execution and ownership rules](plan/execution.md), [reference evidence](plan/evidence.md), and the [work-package manifest](plan/work-packages.json). The [offline HTML view](plan/index.html) includes the complete plan documents, this index, the ADRs, and the package board.

Linear holds live assignments and workflow status. The local manifest records completed packages. Use **Ready to start** on the [work-package board](plan/index.html#packages) to find packages with completed start prerequisites. F13 qualifies the F12 candidate.

After the v1 candidate passes its required qualification, freeze the whole v1 plan and its self-contained HTML under `docs/archive/v1-plan/`. Snapshot every source in the builder's `DOCS` registry, including the architecture, protocol, testing, index, and decision documents. Preserve source-relative paths or record exact source paths and revisions in an archive manifest. Freeze those sources and the generated HTML together so later edits cannot rewrite the historical plan. Keep current documentation and later decisions outside the archive. No archive is created before qualification.
