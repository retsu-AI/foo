---
title: Project, device and session
summary: The objects a user names and how they relate across devices.
order: 2
---

| Object | Meaning to the user |
| --- | --- |
| Project | Named workspace with a stable ID, repo identity, default target, shared instructions and goal history. Keep one primary repo per project initially. Two projects can use the same repo with different purposes. |
| Device | Registered execution service, such as `thor` or `build-server`, with a verified identity, capabilities, last contact and current capacity. A device can also run a client. |
| Checkout | The project’s repo at a particular path on a particular device. Bind it explicitly. The same project can have different paths, credentials and available tools on different devices. |
| Goal | A durable outcome, such as “implement fixture replay and open a PR.” Records the selected host, plan revision, stop condition, permission scope and outputs. |
| Phase / assignment | An independently verifiable part of a plan. Dependencies control when it may start. An assignment records the worker, worktree, evidence and attempts. |
| Session / turn | A conversation with a lead or worker, and one prompt-to-outcome cycle inside it. Quick sessions work without a goal and can later create one. |
| Review item | A concrete decision linked to the phase and exact revision. Examples include a proposed split, a question, a stale edit and a PR ready for review. |

Store portable project instructions, approved plan documents and selected knowledge in the repo. Keep transcripts, credentials, local paths and device-specific state in the relevant private host stores. Knowledge learned by an agent can become a proposed edit to project notes with its source. Starting a later session can explicitly include the accepted notes. In the first multi-device release, named hosts can run independent goals for the same project. An individual goal and its workers stay on one host. Git revisions carry committed project files between checkouts. The target picker shows missing plans or mismatched revisions before launch.
