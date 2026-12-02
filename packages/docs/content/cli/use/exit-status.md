---
title: Exit status
summary: What each exit code means and how signals end a run.
order: 4
---

## Codes

| Exit | Meaning |
| --- | --- |
| 0 | Success. `rpc` also returns 0 after a clean stdin close and output drain. |
| 2 | Invalid arguments or configuration, malformed RPC framing, or unavailable configured credentials. |
| 3 | Input or run limit. |
| 4 | Provider failure. |
| 5 | Session or journal failure, including a damaged credential store. |
| 6 | Other host failure, unavailable runtime, or failed output. |
| 7 | Interrupted run. Review any unresolved tool effects before continuing. |
| 130 | Cancellation or a handled process signal. |

In `rpc` mode, each run's outcome is in `result.outcome`. The exit code describes the process transport, not a single run.

## Signals

foo handles SIGINT and SIGTERM on Linux and macOS, and Ctrl+C and Ctrl+Break in the Windows console. It joins active work before it returns. A signal can interrupt a blocked stream while the runner completes cleanup.

## Scripting

```sh
foo run --prompt "$prompt" > answer.txt
status=$?
case $status in
  0) ;;
  4) echo "provider failed; see stderr" ;;
  7) echo "interrupted; inspect the journal before --resume" ;;
  *) echo "foo exited with $status" ;;
esac
```

Read `$?` on the line right after `foo`. A negated test such as `if ! foo ...` resets it to 0.
