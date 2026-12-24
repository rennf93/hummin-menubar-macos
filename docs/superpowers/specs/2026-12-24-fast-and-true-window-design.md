# Fast and true fleet window

Status: approved 2026-12-24 ("Build it: window, bird panel and the five earlier improvements, on one branch"). Scope: the macOS app only.

## Why

The window should cost little while it is open, and every row should say what is really going on. Today it starts one shell per server every 5 s, animates the whole window when one row changes, and shows "Stopped" for hosts that are off and for models that are still loading.

The layout also works against how the fleet is used. The live list has 123 rows for 54 models, spread over 8 host cards, while the actions log holds 28 stops and 10 starts on only 9 servers. So the window should open on what is running, show one row per model, and keep the recently used servers close.

## Goals, measured on the Mac mini with 123 rows

| What | Today | Target | Measured on the branch |
|---|---|---|---|
| Shells started per round of checks | 127 | 38 or fewer | 38 |
| CPU for the 89 plain web checks | most of the 1.7 s measured for 110 shell checks | under 0.1 s (0.04 to 0.07 s in a trial) | 0.04 to 0.075 s; the same answer as the shell for all 89 |
| Half of the web checks answered | about 2.3 s when hosts are off | under 0.1 s (0.03 to 0.05 s in the trial) | 0.02 to 0.05 s. The first round after a pause took 2 s: five hosts were off, and they hold more than half of the rows |
| CPU when one row changes state | about 1,000 ms | under 150 ms | 240 to 280 ms with 8 cards: missed. It is the 0.25 s glide, once per start or stop |
| "Checked" clock, all cards open | 35 ms every second | under 5 ms per second | 0.8 ms per second, ticking every 5 s |

## Not in scope

- `servers.json` does not change and stays compatible with the Linux app.
- No background polling. Checks still run only while the window is visible, plus once at launch.
- No new dependency and no change to the Linux app.
- Reloading the config without a restart is a later piece of work.

It would be a failure if a running server ever showed as stopped because of the new checks.

## Approaches

**Checks**

1. **Recognize plain web checks and run them in the app (picked).** A strict pattern accepts `curl` with only `-s`, `-f`, `-S` and `-m N`, one http(s) URL, and output sent to `/dev/null`. It matches 89 of the 123 live rows. Everything else (ssh, launchctl, pipes, token headers) keeps its shell. No config edits.
2. A new `healthUrl` field. Cleaner to read, but it means editing 89 rows and changing the Linux app too.
3. One `curl` process for all URLs. Fewer shells, but the app still depends on a shell starting, which is where checks stalled on Dec 23.

**Drawing**

1. **Limit what animates and what is on screen (picked).** Only the changed dot and buttons fade, counts change without the rolling-digit effect, and long lists draw only their visible rows.
2. Rebuild the list on AppKit's table view. Faster still, but the target is reachable without it: with animations off, a changing round already costs about 50 ms.

**Window**

1. **Sidebar, main area and details pane, opening on what is running (picked).** Shown as a clickable prototype and approved.
2. Keep the host cards and only fix speed and states. Rejected: "I want a polished UI that better uses all of its capabilities".

**The bird**

1. **A click opens a small panel, the window is one click further (picked).**
2. A click keeps opening the window. Offered as "Skip the panel", not chosen.

## Design

### 1. Web checks in the app

- `FleetCore` gets a pure function that turns a `health` command into a URL, a timeout and a "fail on 400+" flag, or nil for "use the shell".
- One `URLSession` per round runs them: no proxy, no cache, redirects not followed, no per-host connection limit that would queue rows behind an unreachable host. This matches what `curl` does without `-L`. The session ends with the round, so no idle connection holds a server thread between rounds or goes stale.
- Shell checks keep their 5 s limit. About 38 are left, counting mode reads, so they fit in one wave.

### 2. Cheaper drawing

- No rolling digits on counts, and no animation keyed on a value the whole window reads.
- Each row gets a plain value with everything it shows. A row whose value did not change is not drawn again.
- State is written only when it differs, so a round where nothing changed redraws nothing except the clock.
- The "checked 3 s ago" text gets a fixed frame, so its tick does not lay out the window.
- Names, chips and mutex groups are worked out once at launch, not on every draw.

### 3. Rows update as answers arrive

- Each result is applied when it lands, grouped so the window updates at most 10 times a second.
- A row keeps its last state until its new answer arrives. The spinner in the toolbar stays on until the round ends.

### 4. True states

| Answer | Row says | Buttons |
|---|---|---|
| Success | Running | Restart, Stop |
| Connection refused, or any other failed check | Stopped | Start |
| Timeout, host down, no route or name not found, ssh exit 255, curl exit 28 | No response (exists today) | Start |
| HTTP 503 from a `/health` URL | Loading... (new) | Stop |
| Start or Restart succeeded, no answer yet | Loading... (new) | Stop |

- "Loading..." after Start ends when the server answers, when you press Stop, or after 5 minutes. After 5 minutes the row goes back to what the check says and adds a red line: "Started, but never answered".
- While a warm-up is running on a row, "Loading..." lasts as long as the warm-up waits (up to 30 minutes, as today).
- A host says **Offline** when every row on it got no response and its sensor does not answer either. Its rows keep their Start button, because a firewall can swallow health checks on a host that ssh still reaches.
- Stop works while a start or restart is still running: the row says "Stopping...", and the stop command runs as soon as the other one returns. (Today that button does nothing.)

### 5. Real errors

- A failed action shows the last line of its output on the row: `Start failed (exit 1): port 9992 already in use`. Hovering shows the last lines in full. The error can be dismissed, and goes away on the next action or when a failed start turns out to be running.
- `hummin-menubar-actions.log` gets that output, so Show Log opens a file that holds the error.
- `hummin-menubar-health.log` records a check only when its result changes, not every 5 s.

### 6. The window

One window, 1120 x 720 at first, at least 760 x 480, in three parts:

- **Sidebar:** Running, All models, Needs a look (only while an action has failed), then every host with how many servers are on, its temperature and a memory bar that turns orange above 85%. Config and Logs at the bottom.
- **Main area,** with a toolbar: title, "7 running, checked 3 s ago", search (Cmd-F or /), Stop all, refresh (Cmd-R).
  - *Running* (opens first): a card per running server with Stop, Restart, copy address, warm state and mode switch. Below it "Used recently": the last 5 servers started or stopped here that are not running, each with Start.
  - *All models:* one row per model, with a pill for every host it can run on, colored by state.
  - *Needs a look:* the failed rows with their errors.
  - *A host:* memory, temperature and running count, then its servers, running ones first.
  - *Search* covers name, id, host and port across all models.
- **Details pane** (300 pt) for the selected model: every host it can run on, free memory there, Start or Stop, address, mode, Restart, and the full error with Show log. In a window narrower than 1000 pt it slides over the main area.

Rules that apply everywhere:

- If a Start stops another running server, the row says which one before you click.
- "Stop all" always asks first and names the count.
- Start is indigo, not the system accent (red on the build Mac, so Start looked like an error). Red is only for Stop and for failures. A color always comes with a word.
- Esc clears the search, then closes the details, then the window. Up and down move through a list. Reduce Motion removes movement and keeps short fades.
- "Used recently" is saved between launches and starts from the actions log the first time.

### 7. The bird panel

A left click on the bird opens a 320 pt panel: how many servers are running, each one with Stop, Stop all (asks first), the last 3 used with Start, and "Open window". Right click keeps today's menu. Checks run while the panel or the window is visible.

### Docs

`DESIGN.md` and `README.md` are updated in the same change. The README's line "The app performs no network calls of its own" is already wrong today (telemetry and warm-up make some) and is corrected.

## How we know it works

- Unit tests in the existing files: the command pattern (accepts the plain forms; refuses pipes, headers, `$(...)`, extra flags), the answer-to-state table, the Loading rules on a fake clock, the Offline rule, the last-line-of-output rule, grouping rows into models, the recent list. Store tests with a canned runner: rows update before the slowest check ends, Stop during a start, an error shown and cleared.
- **Old against new on the live list:** every web check runs both ways, and running or not running must match on all 89 rows. This only reads.
- The drawing cost is measured with the same off-screen bench used for the numbers above, before and after.
- Preview images of every page, the details pane and the panel, in light and dark, with Loading and Offline rows, using example names only.

## Left to the builder

- Which animation modifiers go, as long as the drawing targets are met and cards still move smoothly when a server starts or stops.
- File layout inside the existing targets.

## Delivery

One branch, one pull request. Installing on the Mac is a separate step that waits for your yes.
