# Fleet Window Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the host-card window with a sidebar window and a bird panel, on top of in-app web checks, true row states and real error texts.

**Architecture:** `FleetCore` holds everything pure (command recognition, answers, states, grouping) plus the in-app web check. `FleetStore` runs rounds, applies answers as they land and hands views one plain value per server. The views only draw those values.

**Tech Stack:** Swift 5.9 tools, macOS 14+, SwiftUI in `NSWindow` and `NSPopover`, URLSession, XCTest. No dependencies.

**Spec:** `docs/superpowers/specs/2026-12-24-fast-and-true-window-design.md`

## Global Constraints

- `servers.json` does not change and stays compatible with the Linux app.
- Checks run only while the window or the panel is visible, plus once at launch.
- A running server must never show as stopped because of the new checks.
- Example names only in tests, previews and docs; never a name from the live config.
- No em-dash or en-dash anywhere. Tests live in the file of the behavior they protect, no real sleeps, each under 1 s.
- Build and test on the Mac mini in a fresh `mktemp -d` from `git archive` of a commit. No install, no push.

## Review Focus

- Stop pressed while Start is still running: the server must end up stopped, not started (Task 2).
- A health check that answers after the row was stopped or started must not overwrite the newer state (Task 2).
- A URL with shell characters (`&`, `?`, `$`) must go to the shell, never to the in-app check (Task 1).
- Action output with color codes, blank last lines or no output at all still gives a readable error (Task 1).
- An empty or broken `servers.json` still opens a window that says what is wrong (Task 3).

---

### Task 1: Checks, states and grouping in FleetCore

**Files:** Create `Sources/FleetCore/HealthCheck.swift`, `Sources/FleetCore/Models.swift`. Modify `FleetModel.swift`, `Process.swift`, `Telemetry.swift`. Test: `Tests/FleetCoreTests/HealthCheckTests.swift`, `ModelsTests.swift`, existing files.

**Interfaces (produces):**
- `enum CheckResult: String { case up, down, loading, noResponse }`, `struct CheckAnswer { result; detail: String }`
- `struct WebCheck { url: URL; timeout: TimeInterval; failOnHTTPError: Bool }`, `func webCheck(for command: String) -> WebCheck?`
- `func webAnswer(status: Int, for: WebCheck) -> CheckAnswer`, `func webAnswer(error: Error) -> CheckAnswer`, `func shellAnswer(exit: Int32, out: String) -> CheckAnswer`
- `final class WebProber { init(); func run(_ check: WebCheck) async -> CheckAnswer; func finish() }`
- `ServerPhase.loading`; `func rowState(check: CheckResult?, pending: ServerAction?, starting: Bool) -> RowState`
- `enum StartOutcome { case waiting, answered, gaveUp }`, `func startOutcome(since: Date, now: Date, check: CheckResult, warming: Bool) -> StartOutcome` (300 s, 1800 s while warming)
- `func outputTail(_ out: String, lines: Int) -> String`, `func failureText(_ action: ServerAction, exit: Int32, out: String) -> String`
- `struct ModelGroup: Identifiable, Equatable { id, name: String; chip: String?; servers: [Server] }`, `func modelGroups(_ servers: [Server], hosts: [String]) -> [ModelGroup]`
- `func address(of server: Server) -> String?`, `func recentIDs(fromLog text: String, known: Set<String>) -> [String]`, `func pushRecent(_ id: String, onto: [String]) -> [String]` (cap 10)
- `HostTelemetryState.current: HostTelemetry?` replaces `text`; `HostTelemetry.memoryFraction`, `.freeText`

- [ ] Tests first: the command table (accepts the live shapes; refuses pipes, headers, `$(...)`, extra flags, `&`, `?`), status and error tables, a local listener answering 200, 503 and 302 plus a refused port, row states, start outcome on fixed dates, output tail with ANSI codes, grouping, recents.
- [ ] Implement, run `swift test`, commit.

### Task 2: The store

**Files:** Modify `Sources/HumminMenubar/FleetStore.swift`; move `Warmer` to `Warmer.swift`. Test: `Tests/HumminMenubarTests/FleetStoreTests.swift`, new test target in `Package.swift`.

**Interfaces (produces):** `struct ServerInfo: Equatable, Identifiable` (server, name, chip, state, warmth, mode, modePending, problem, rivals); `store.info(_:)`, `store.isOn(_:)`, `store.isOffline(host:)`, `store.models`, `store.recent`, `store.perform(_:on:)`, `store.stopAll(_:)`, `store.dismissProblem(_:)`, `store.setVisible(_:_:)`.

- [ ] Tests first, with a canned runner and gates instead of sleeps: a fast row updates before a slow one ends; Stop during Start runs `down` after `up` and ends stopped; a check begun before an action does not overwrite it; a failed action shows its last line and clears on the next action; health changes are logged once; recents are kept in order.
- [ ] Implement, run `swift test`, commit.

### Task 3: The window

**Files:** Rewrite `FleetWindow.swift`, `Controls.swift`; create `Sidebar.swift`, `Pages.swift`, `ServerViews.swift`, `DetailsPane.swift`; delete `HostCard.swift`. Modify `scripts/preview-window.swift`.

- [ ] Build every page from `ServerInfo` values, following the prototype and spec section 6.
- [ ] Render every page in light and dark with the preview script, compare with the prototype, fix, commit.

### Task 4: The bird panel

**Files:** Create `BirdPanel.swift`; modify `main.swift`.

- [ ] Panel view and popover, right-click menu unchanged, polling while either surface is visible. Render, commit.

### Task 5: Proof and docs

- [ ] Old against new on the live list: running or not running must match on every recognized row.
- [ ] Before and after drawing cost with one bench on 123 invented rows. Targets in the spec.
- [ ] Rewrite `DESIGN.md`, correct `README.md`, new `docs/window.png`. Commit.
- [ ] One independent review of the whole branch, fix its findings.
