---
title: JSONL protocol
summary: Drive foo from another process with versioned JSON lines on stdin and stdout.
order: 3
---

`foo rpc` reads one UTF-8 JSON object per line from stdin and writes versioned records to stdout. Keep stdin open to receive results and to send more commands.

## Commands

```json
{"version":1,"id":"p1","command":"prompt","prompt":"Summarize the input"}
{"version":1,"id":"c1","command":"cancel","run":1}
```

- The decoder accepts LF and CRLF and skips blank lines.
- Give each command in flight a distinct string `id` of 1 to 128 bytes, without control characters.
- The server assigns a positive integer `run` to each admitted prompt.
- Send a cancel with its own command ID and the `run` to cancel.

## Responses

Every response includes `version` and `type`. A response includes the request `id` when the decoder can recover it. Run responses include `run`. Optional fields are omitted when absent.

| Type | Meaning |
| --- | --- |
| `accepted` | The prompt was admitted. Wait for its `result`. |
| `event` | The run emitted a delta, a committed message, or a committed tool result. Committed records include their sequence. |
| `cancel_ack` | A cancel matched the active run. The prompt's `result` carries its outcome. |
| `result` | The terminal outcome of an admitted prompt. It is the only terminal record for that prompt. |
| `error` | The command was rejected. Read the typed `code`. |

## One run at a time

A second prompt while a run is active receives the error `busy`. foo does not queue it or turn it into steering. Wait for the `result`, then send the next prompt.

| Error code | Cause |
| --- | --- |
| `busy` | A run is already active. |
| `no_active_run` | A cancel named a run that is not active. |
| `invalid_command` | The command failed validation. |
| `unknown_command` | The `command` value is not `prompt` or `cancel`. |
| `unsupported_version` | The `version` is not 1. |
| `limit_exceeded` | The input exceeded a limit below. |

A rejected command has no terminal result.

## Outcomes

A run's outcome is in `result.outcome`. A `provider_error` other than a refusal carries an optional `detail` object with one key.

| Key | Fields |
| --- | --- |
| `authentication` | `endpoint`, optional `status` |
| `rate_limited` | `endpoint`, optional `retry_after_ms` |
| `rejected` | `endpoint`, `status` |
| `transport` | `endpoint`, `kind` of `trust`, `connect`, `disconnected`, or `deadline` |
| `protocol` | `endpoint` |

```json
{"version":1,"id":"p1","run":1,"type":"result","outcome":{"reason":"provider_error","uncertain_effects":false,"detail":{"authentication":{"endpoint":"https://api.openai.com/v1/chat/completions","status":401}}}}
```

The endpoint omits any query string or fragment.

## Limits

- A prompt is at most the smaller of 1 MiB and the configured transcript byte limit.
- An input frame or encoded event is at most the smaller of 8 MiB and the configured wire-message limit.
- The output queue holds at most the smaller of 64 events and the configured pending-event limit.
- Control replies have their own allowance of 16 queued records and one reserved terminal record.

## Closing the connection

While output is blocked, foo still reads cancel commands. Resume reading to receive the acknowledgment and the result.

EOF or a handled signal closes admission, cancels the prompt, and gives stdout up to 500 ms to drain. A clean close returns exit status 0.

:::Callout{tone="warning"}
If the transport ends during a write, the last line can be incomplete. Discard a final line that does not parse.
:::
