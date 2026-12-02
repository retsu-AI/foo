---
title: The first job
summary: The morning workflow the desktop app is built around, one acceptance story, and a worked example.
order: 1
---

Open foo in the morning. See that a server finished a goal, a worker on `thor` needs an answer, and another phase is still testing. Open the question. The relevant paragraph of the plan, the two choices, and the working diff are together. Answer once. The worker continues. Later, review its PR and ask for one change by selecting a line. Do all of this without opening a separate editor, terminal, or forge tab.

The first user is a developer who routinely plans work with agents, uses repository skills, sometimes follows each phase and sometimes leaves a large goal running. Give the most screen space to the **plan and the work in progress**. Source, terminal, tests, Git and PRs are full working surfaces one action away. The desktop app and the CLI are equal clients of an execution service. Each goal names the project and device that own its work.

## One acceptance story

1. Register `thor` and a headless Linux server. Create a project named `foo`. Choose its repo and bind the appropriate checkout on each device.
2. Open a planning conversation, choose a project skill and ask for a plan. Edit the Markdown, select **Run plan**, choose `thor`, name the expected deliverable, and set when the lead may delegate or publish.
3. Watch two implementation sessions under the goal. Navigate away while they work. Open the CLI, inspect the same phase and reply to its pending question. The desktop reflects that reply.
4. Inspect the tests and changed files. Select a line and send “keep this behavior for old records” to its worker. Review the resulting diff. If an agent encounters a merge conflict, dispatch the repair and compare its resolution in the app.
5. If the instruction was “open a PR and notify me,” receive one review-ready item with the PR, head revision and verification evidence. A later explicit merge request can complete the PR. Closing every client during steps 2–5 leaves execution on the selected host.

## Worked example from the D2R project

Suppose the goal is “replay a saved test fixture and show the first difference between expected and observed events.” The plan has three phases. First, agree on the fixture format and pause for your review. Second, let a reader worker and a comparison-view worker implement against the approved format in separate worktrees. Third, run both against a known matching fixture and one with a deliberate difference. In the project view, selecting the failing fixture opens its captured output beside the relevant plan criterion. You can mark a line in the comparison view, send a correction to its worker, and watch just that check rerun before integration. The private fixture and its raw output remain on the selected machine unless explicitly attached or exported.
