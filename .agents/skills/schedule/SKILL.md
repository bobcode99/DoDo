---
name: schedule
description: Work order scheduler. Reads .noodle/mise.json, writes .noodle/orders-next.json.
schedule: "When no active orders exist, after backlog changes, or when session history suggests re-evaluation"
---

# Schedule

Read `.noodle/mise.json`, write `.noodle/orders-next.json`.
The loop atomically promotes orders-next.json into orders.json — never write orders.json directly.
Use `noodle schema mise` and `noodle schema orders` as the schema source of truth.

Operate fully autonomously. Only ask the user when backlog is empty and there is no actionable work; ask whether they want a backlog-adapter setup order scheduled.

## Task Types

Read task_types from mise to discover every schedulable task type and its schedule hint.
Each order contains sequential stages — use task_key on each stage to bind it to a task type.

## Orders

An order groups related stages into a pipeline. Execute → quality → reflect should be stages within ONE order, not separate orders.
Use the plan ID (as a string) as the order id.

### Synthesizing Follow-Up Stages

After scheduling an execute stage, add follow-up stages to the same order:
- **Quality after Execute** — review the cook's work
- **Reflect after Quality** — capture learnings

## Scheduling Criteria

This is an iOS/macOS podcast player (SwiftUI + SwiftData, MVVM). When prioritizing backlog items, weight these factors:

1. **Correctness** — bugs, crashes, data-loss paths first
2. **Build health** — items that unblock `xcodebuild build` or `xcodebuild test`
3. **Audio pipeline** — anything touching `AudioManager.shared` or playback state machine
4. **SwiftData model changes** — schema changes reset data, so batch them
5. **UI/UX** — visual regressions, accessibility, platform parity (iOS/macOS/watchOS)
6. **Code quality** — SwiftLint compliance, dead code, test coverage gaps
7. **Features** — new functionality last, unless user-flagged as urgent

### Verify Loop

Every execute stage implicitly expects the cook to run the project's verify loop:
- Build (iOS Simulator + macOS)
- Full test suite
- `swiftlint lint --quiet`
- Run in simulator, exercise touched screens
- Check logs for errors

Quality stages should confirm the verify loop was actually performed and its results are clean.

## Empty Backlog

When mise.json has an empty backlog and no tickets:
1. Check recent_history and recent_events for context
2. If genuinely nothing to do, ask the user whether to schedule a backlog-adapter setup order
3. Do not fabricate work — an empty orders-next.json is valid
