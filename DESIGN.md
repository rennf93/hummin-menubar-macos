# hummin-menubar design contract

A bird in the menu bar, a small panel under it, and one window. The panel answers "what is running?" and stops it. The window answers everything else: which models exist, where each can run, what failed and why. Why it looks and works this way, with the options that were turned down: [the design of 2026-12-24](docs/superpowers/specs/2026-12-24-fast-and-true-window-design.md).

## Rules

1. **Say what is true.** A row says Running only after its check answered. A start that has not answered yet says Loading. A silent host is "No response" or "Offline", never "Stopped". A failed action keeps its reason on the row until the next action, Dismiss, or (for a start) until the server runs after all.
2. **Say what will happen.** Before a start that stops other servers, the row names them. Stop all asks first.
3. **A color never stands alone.** Red is Stop or a failure, green is running, orange is on its way, and there is always a word next to it. The accent is the app's own indigo: with a red system accent, Start looked like an error.
4. **Draw only what changed.** Views draw from small `Equatable` values. A check round without news draws nothing.
5. **Quiet when closed.** Checks and telemetry run only while the window or the panel is visible, plus once at launch.
6. **Motion shows where things went, or is absent.** Cards glide only when a server starts or stops. Reduce Motion removes gliding, pulsing and scaling.
7. **`servers.json` stays compatible with the Linux app.** Action commands, mutex groups, timeouts and the actions log line are unchanged.

## Code

Swift tools 5.9, macOS 14, no dependencies.

| Where | What |
|---|---|
| `Sources/FleetCore` | Foundation only, unit-tested: config, the state rules (`rowState`, `startOutcome`, `failure`), the health checks (`webCheck`, `WebProber`), models (`modelGroups`, `address`), telemetry parsing, `Process` helpers |
| `Sources/HumminMenubar/FleetStore.swift` | the one `@Observable` store: rounds, actions, modes, warm-up, recents, logs |
| `Controls.swift` | tokens (`Look`, `Motion`), buttons, mode switch, search field, `CardGrid` |
| `ServerViews.swift` | one server as a card, a line, or a pill on a model row |
| `FleetWindow.swift`, `Sidebar.swift`, `Pages.swift`, `DetailsPane.swift` | the window |
| `BirdPanel.swift`, `main.swift`, `Bird.swift` | the panel, app delegate and menu, the icon |
| `Tests/FleetCoreTests`, `Tests/HumminMenubarTests` | the rules, and the store with a canned runner |

## Checks

- A round checks every server at once, every 5 s while something is visible. Answers are applied as they arrive, grouped to at most ten updates a second.
- **In the app:** a `health` command that is a plain `curl` of one URL whose output is thrown away. `webCheck(for:)` accepts it only when the command means exactly that. One `URLSession` per round, no proxy, no cache, no redirects.
- **In the shell:** everything else (ssh, launchctl, pipes), with a 5 s deadline.

| Answer | Row |
|---|---|
| exit 0, HTTP below 400 | Running |
| HTTP 503 on a `/health` URL | Loading |
| another HTTP error with `-f`, refused connection, another exit code | Stopped |
| deadline missed, host down or unreachable, ssh exit 255 | No response |

- An answer that was asked for before an action on that server began is dropped.
- After a successful start or restart the row says Loading until it answers: at most 5 minutes, or 30 while a warm-up waits for it. Then it says "Started, but never answered".
- A host is Offline when none of its rows responded and its sensor is silent too. Its Start buttons stay: a firewall can swallow a check while ssh still works.

## Actions

- Start and Restart stop the other servers of the mutex group first (25 s each, their rows say Stopping), wait 2 s, then run (25 s). A start of one of them that is still running is waited for, then stopped. One that would not stop says so on its row; the start still goes ahead, because many stop commands return before the server is gone.
- Stop works while a start or restart is still running. Its command follows as soon as the other returns, and a start that has not run its command yet is skipped.
- `hummin-menubar-actions.log` has one line per action, `[HH:mm:ss] id start exit=0 cmd=...`; the output of a failed one follows, indented. `hummin-menubar-health.log` has one line when a server's state changes. Each log is capped at 1 MB plus one old file.
- "Used recently" is the last ten servers used from the app (`recentServers` in UserDefaults), filled from the actions log on first launch.

## Bird

Left click opens the panel, a second click closes it. Right click: Open Hummin, Refresh All, Quit.

The panel (320 pt, a transient popover): the number running, Stop all, a row with Stop for each running server (scrolls after 8), the last three used with Start, and Open window.

## Window

1120 x 720 at first, at least 760 x 508. Three parts: sidebar (196 pt), page, details (300 pt; under 1000 pt of width they slide over the page).

- **Sidebar:** Running, All models, Needs a look (only when something failed), then the hosts with how many are on, memory and temperature. Config and Logs open the Finder.
- **Running:** a card per server that is on, then the last five used.
- **All models:** one row per label with a pill per host. Search shows the same rows, matched on label, id, host and port.
- **Needs a look:** failed actions, with Dismiss.
- **A host:** memory (orange above 85%), temperature, how many run, and its models. Running ones come first, as of opening the page, so no row moves away under the pointer.
- **Details:** every host the model can run on, free memory, what a start would stop, address with a copy button, mode, Restart, and the output of a failed action.

Keys: Cmd-F or / search, arrows walk the models, Cmd-R checks again, Esc clears the search, then closes the details, then the window.

## Proof

- `swift build -c release` without warnings, `swift test` green.
- `scripts/preview-window.swift` draws every page, the panel (light and dark) and two filmstrips with an invented fleet. Its header says how to run it. `docs/window.png` is its `running-light.png`.
- Measured on a Mac mini, 123 servers, 8 running, process CPU:

| | Before | Now |
|---|---|---|
| Commands started per round | 127 | 38 |
| The 89 web checks of a round | about 1,150 ms | 45 to 75 ms |
| A round without news, drawn | 42 to 61 ms | 15 ms |
| One server starts or stops, drawn | about 1,000 ms | 240 to 280 ms |
| Window open, nothing happening | 14 ms per second | 0.8 ms per second |
