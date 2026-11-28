---
status: accepted
date: 2026-11-28
---

# 0036 — Time limits and debouncing in the runtime, on an injectable clock

## Context

`withDeadline` (ADR-0034) is test support: it lives in `AemiTestKit` and returns `nil` on a miss. Shipped code had nothing,
so the family wrote the race itself — a task group racing the work against `Task.sleep` — 17 times in shipped sources found
on 2026-11-28 (ask, AemiJSON, HTTP, Atelier, kyklos), most with a hard-coded `Task.sleep` no test clock can drive. Apps wrote
their own debouncing the same way (Ful, LotoBuddy, kyklos). And `Throttler` measured elapsed time with `Date()`, which jumps
when the system time changes, and waited with `Task.sleep`.

## Decision

- **`withTimeLimit(_:clock:_:)`** in `AemiRuntime`: the operation's value, or `TimeLimitExceeded` once the limit passes on
  the clock, the operation cancelled and waited for. A cancelled caller gets the operation's own end, never
  `TimeLimitExceeded`. Its name differs from the test kit's `withDeadline(within:)` on purpose: one throws, one returns
  `nil`, and a test target imports both.
- **`Debouncer`** in `AemiRuntime`: each call starts the wait over and only the last call's action runs; an action already
  running is not cancelled. Its tasks start through a `TaskProvider` and its wait is the clock's.
- **`Throttler`** takes a `Clock<Duration>` (a `ContinuousClock` by default) and measures on it; its `TimeInterval`
  initialiser stays and forwards.

## Consequences

Shipped timeouts and debounces are tested by advancing a `TestClock` past a sleeper, with no real waiting. Consumers replace
their races with `withTimeLimit`; the operation must still end when cancelled, as before.
