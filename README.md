# hummin-menubar-macos

A native macOS menubar app for controlling a personal fleet of LLM servers
across multiple machines: local launchd services, Linux laptops over ssh
(systemd), and NAS docker compose stacks. Click the bird and one window shows
every host and every model, with start/stop/restart in place.

![window](docs/window.png)

Part of the [hummin](https://github.com/rennf93/hummin) family. MIT licensed,
zero dependencies, builds with the Swift toolchain alone. The window design is
specified in [DESIGN.md](DESIGN.md).

## Features

- One window, opened from the menubar bird. Left click toggles it; right
  click offers Open, Refresh All and Quit. No Dock icon
- Host cards (Mac, Laptop, NAS - or whatever you define) that expand and
  collapse and remember their state, each with a running count. Every server
  row shows a state dot plus a word (running, stopped, starting..., no
  response), its port and mode, and only the actions that apply right now
- Crafted controls and motion: icon buttons that press and spring back,
  hover fills, a flipping chevron tile, and cards that grow and fade their
  rows in (expand, collapse and search filtering all animate). Reduce Motion
  turns the movement off and keeps short fades
- A filter field (Cmd-F) that searches label, id, host and port across the
  whole fleet; Cmd-R refreshes; Esc clears the filter, then closes
- Failures stay visible: a failed or timed-out action shows on its row with a
  Show Log button, instead of only in the log file
- Config-driven: servers live in a personal `servers.json`, not in code. Adding
  a model or a machine never means recompiling
- Mutex groups for servers that share a resource: starting one stops the
  others (e.g. several models, one small GPU); the Start button names them
- Optional mode switcher per server for anything driven by a mode file
  (included: a replay-trim proxy mode with instant `all / strip / off`
  switching)
- Health checks run only while the window is visible (plus once at launch),
  concurrently and bounded by timeouts, so an asleep laptop never stalls
  anything and nothing polls in the background
- Actions and health probes are logged to `~/Library/Logs/hummin-menubar-*.log`
  (`HUMMIN_MENUBAR_LOGS` points them elsewhere; the tests and the preview
  script use it so they never touch the real logs)

## Build

Requires macOS 14 or later (the window uses SwiftUI Observation).

```bash
swift build -c release
# binary at .build/release/HumminMenubar
# or: make build
```

## Configure

```bash
mkdir -p ~/.config/hummin-menubar
cp examples/servers.example.json ~/.config/hummin-menubar/servers.json
# edit: your hosts, your service names, your commands
```

Config search order: `$HUMMIN_MENUBAR_CONFIG`, then
`~/.config/hummin-menubar/servers.json`, then `./servers.json`.

Host cards can show a telemetry line ("52 °C · 6.1 / 15.8 GB") from a
Prometheus node_exporter. List the exporters in the optional
`~/.config/hummin-menubar/hosts.json` (see `examples/hosts.example.json`);
a host that is not listed shows no line, and an exporter that does not answer
shows "-". It is fetched with the health checks, only while the window is visible.

| Field | Meaning |
|---|---|
| `hostOrder` | root menu order of the host groups |
| `servers[].id` | stable identifier (used in logs) |
| `servers[].label` | menu title |
| `servers[].host` | group name, must appear in `hostOrder` to be shown |
| `servers[].port` | optional, shown after the label; omit for non-network rows |
| `servers[].up` / `down` / `health` | shell commands; `health` exits 0 = running |
| `servers[].mutexGroup` | optional exclusivity group (start one, stop the rest) |
| `servers[].modes` / `modeGet` / `modeSet` | optional mode switcher; `{mode}` in `modeSet` is replaced |

## Run

```bash
.build/release/HumminMenubar
```

For always-on use, a LaunchAgent is the usual setup. `make install` copies the
build to `~/colibri/bin` and reloads the agent with `bootout` + `bootstrap`
(not `kickstart`: macOS pins a LaunchAgent to its binary's code identity, and
restarting it on a new binary is killed with "Launch Constraint Violation"
until the agent is re-registered). Example plist (adjust paths, then
`launchctl bootstrap gui/501 <plist>`):

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>com.hummin.menubar</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/zsh</string>
        <string>-lc</string>
        <string>exec $HOME/colibri/bin/hummin-menubar</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
```

## Security notes

- `servers.json` contains shell commands that this app executes through your
  login shell. That is the entire point (it wraps ssh, launchctl, docker),
  and it means the file is trusted input: never install a config you have
  not read, and keep personal hostnames out of anything you publish.
- The app performs no network calls of its own. Every network action it can
  trigger is a command you wrote in your config.
- Health checks and actions run concurrently and bounded by timeouts, so an
  unreachable machine degrades to a gray dot, never to a hang.

## License

MIT. The bird is drawn pixel by pixel in code, so there are no assets.
