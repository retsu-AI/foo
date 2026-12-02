---
title: Working surfaces
summary: Home, the project workspace, plans, permissions, code, terminal, and PR review.
order: 3
---

## Home and project creation

Home opens immediately from the last known state. First comes **Needs you**, ordered by blocked work, requested reviews and failed actions. Then **Running** shows goals grouped by project with host, phase, last meaningful event and time. A completed run leaves the running list and stays in project history. Show offline hosts with last-contact time. A disconnected job’s status reads “Last seen testing,” until contact confirms its current state.

**New project** asks for a name, a local or remote checkout and a preferred target. Preselect the current device. The device picker shows the checkout, repository revision, availability and whether the requested tools are available. **Add device** verifies an SSH destination, discovers its installed foo service, confirms its persistent identity and binds a checkout. An onboarding screen explains missing host installation, model credentials or repository access. Provider authentication belongs to the selected host. New contributors can install the app, choose a provider, open a repo and run a small goal without a mandatory hosted account.

## Project workspace

| Surface | Default behavior |
| --- | --- |
| Left sidebar | Project switcher, active goals, pinned plans, quick sessions and searchable archived sessions. Group related worker sessions beneath their goal. The project coordinator entry point opens a planning conversation with access to project notes and goal summaries. Each active goal still has an identifiable lead on its selected host. Filters include host, status and branch. |
| Center | Selected goal’s editable plan, active phase, acceptance criteria and evidence. Show completed phases compactly. A code file, diff, terminal or PR can take the full center as a tab. Restore the last reading position per project. |
| Activity pane | Events grouped by phase and worker. Show instructions, status, tool actions, command outcomes and questions. Collapse repetitive output. Expand an event to inspect the exact command, changed file or retained log. |
| Composer | Address the lead by default. Reply to a worker explicitly. Attach selected lines, hunks, terminal output, plan sections or test failures. Display target device, session and effective permission profile before submission. |
| Command palette | Search projects, goals, files, symbols where indexed, sessions and actions by keyboard. Include “Show pending decisions,” “Send selection to agent” and “Attach terminal.” |

On a laptop, tab between plan and activity and open details on demand. On a wide display, show plan, activity and an optional inspection pane at once. Panel widths are user-adjustable. Following a worker is an explicit toggle. New activity preserves the reading position, text selection and keyboard focus, with a “new events” action to catch up.

## Plans, skills and execution

A planning chat can produce or import a normal repo Markdown file. **Run plan** previews the phase names, dependencies, acceptance conditions and requested outputs. For informal prose, the lead proposes a structured interpretation for the user to edit or accept. The original Markdown remains readable in Git. Save the approved bytes and content digest even when the file is uncommitted. When targeting a different machine, explicitly transfer the approved plan snapshot or select a committed revision available there. Show the destination base revision and ask about any mismatch.

During execution the run follows the approved plan version. Editing future phases offers **Apply revision** with a summary of affected assignments. Completed work retains its original criteria and evidence. Running assignments keep their inputs until deliberately superseded. Failed checks return the evidence to their worker. A bounded retry setting limits repeated attempts before requesting a decision.

Discover skills from the selected checkout. Show their description, source path, version or digest, required helpers and availability on that device. Support direct invocation, goal-level defaults and phase overrides. A pstack recipe could use planning, implementation under `poteto-mode`, then `interrogate` for review. Show the chosen models and each role’s tools. Unavailable mappings produce a specific explanation and an editable alternative. The app can save a recipe per project after it works.

## Permissions and phase control

| User intent | Visible behavior |
| --- | --- |
| “Propose how to split this.” | Lead proposes assignments, dependencies, cost/concurrency bounds and worktrees. Approve all, edit individual assignments or keep it sequential. |
| “Delegate as needed.” | Lead dispatches within the goal’s host, concurrency, scope and budget. Children inherit the permitted subset. Every assignment remains inspectable. |
| “I want to watch this.” | Display live progress. Watching has no effect on whether the next phase begins. |
| “Stop after the design.” | Save a review gate on that phase. The lead waits there even if all checks pass. Approve or request changes from CLI or desktop. |
| “Implement X.” | Edit the isolated work area and verify results. Report the patch. Publication actions follow the authority actually granted for this goal. |
| “Commit this change.” | Commit the verified change to the named task branch. Return the commit SHA and keep it local. A request to implement only retains a discoverable patch and worktree for later review. |
| “Open a PR and tell me when to review.” | Expand the requested outcome into branch commit, branch push, PR creation and review-ready notification, visible in the goal. Deliver the PR and evidence. |
| “Merge this PR after checks pass.” | Record explicit merge authority for the named target/revision or an explicitly defined future revision policy. Observe forge rules, required checks and conflicts. Confirm the resulting merge from the forge. Default approval binds the exact reviewed head. |

A goal can allow automatic delegation while requiring review before publishing. Permission questions show the exact proposed action and what depends on it. Running out of budget, losing a worker or needing the user’s provider login all get different statuses and recovery actions.

## Code, testing, Git and PR review

Open a source file on the goal’s host. The editor, terminal, line note and diff header identify the selected worktree and branch. If two workers edit the same path, their buffers remain separate. Edit, save, search across the project and jump to definitions where a compatible language server is available. A selected line or range plus a note targets the lead or originating worker. Preserve path, revision or draft digest, selected text and nearby context. If the file moves, offer a verified relocation or show the original selection. A conflicting save opens both versions. Explicitly attaching unsaved text sends those bytes as a snapshot.

A terminal opens in the selected worktree on the selected device. Keep interactive shells visually distinct from agent commands recorded as evidence. A test result includes command, directory, exit status, revision or working-tree digest, timing and retained output. **Investigate failure** opens a worker on that evidence. This covers the initial debugging workflow. A breakpoint/step/watch debugger is a later option driven by actual use.

The PR tab includes changed files, side-by-side or unified hunks, head/base, checks, discussions, outdated anchors and pending review. Keep a private note to an agent distinct from **Publish review** to GitHub. Support drafting comments, requesting changes, and approving when the user has that capability. A new push marks the earlier review revision and offers “Changes since your review.” **Resolve with agent** gives a worker an isolated integration worktree and asks for the resolution diff plus rerun checks. Expose a three-way view for inspection. A generated resolution that changes the reviewed head requires a fresh decision under revision-bound authorization.

Use conventional text editing and shortcuts initially. Modal editing means that the same keys do different things in different modes. Helix, for example, has Normal, Insert and Select modes. A compatible keymap can be added later if it materially improves editing. [Helix keymap](https://docs.helix-editor.com/keymap.html)
