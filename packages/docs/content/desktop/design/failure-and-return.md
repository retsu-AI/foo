---
title: Failure and return
summary: What the user sees when a client closes, a host goes offline, or a run is interrupted.
order: 4
---

| Situation | What the user sees and can do |
| --- | --- |
| GUI closes or SSH disconnects | The owning host continues. Reopen an active goal, catch up on committed activity, and steer the same live session. Multiple viewers can subscribe. |
| Machine offline before submission | Keep a labeled draft addressed to that device. Retry when reachable. Show “queued on host” only after the host durably acknowledges admission. |
| Connection drops after clicking Run | Show “Confirming submission.” Reconnect with the original request ID and recover the host receipt before offering another execution. |
| Host restarts during a command | Label the assignment interrupted. Show last committed evidence, actual checkout/forge state and any unresolved effect. Offer inspection or a new linked attempt once reconciled. |
| Two clients answer one question | First matching decision wins. The second client sees who answered and the resulting state. |
| PR ready while the user is away | Persist one inbox item per PR revision and reason. An online desktop client or subscribed notification helper links directly to that review. With every endpoint offline, the item is waiting at next attach. Later phone push can deliver it while the desktop is off. |
| Long run reaches a context limit | Preserve the transcript, plan and evidence. Offer a successor session with an inspectable handoff and links back. |
| Required skill, model or tool unavailable | Identify the device, failed requirement and affected phase. Allow fixing that host or starting a linked successor goal on another host with an explicitly transferred revision and plan snapshot. |
