# hummin-menubar-macos

A native macOS menubar app for controlling a personal fleet of LLM servers
across multiple machines: local launchd services, Linux laptops over ssh
(systemd), and NAS docker compose stacks. Click the bird to see what is
running and stop it; open the window for every model and every host.

![window](docs/window.png)

Part of the [hummin](https://github.com/rennf93/hummin) family. MIT licensed,
zero dependencies, builds with the Swift toolchain alone. The window design is
specified in [DESIGN.md](DESIGN.md).

## Features

- Click the bird for a small panel: what is running, with Stop, and what you
  used last, with Start. The window is one more click; right click offers Open,
  Refresh All and Quit. No Dock icon
- One window with a sidebar: what is running, all models, and a page per host
  with its memory and temperature. A model that lives on several hosts is one
  row, and its details show where it runs and where it could
- States you can trust: a server says Running only after it answered. Until then
  it says Loading, a silent host says No response, and a failed action keeps its
  reason on the row, collected under "Needs a look"
- Before you start something you see what it stops: servers in the same mutex
  group (e.g. several models, one small GPU) never run together
- Search with Cmd-F or / over name, id, host and port; arrows walk the models;
  Cmd-R checks again; Esc goes back one step at a time
- Copy a running server's address with one click
- Config-driven: servers live in a personal `servers.json`, not in code. Adding
  a model or a machine never means recompiling
- Optional mode switch per server for anything driven by a mode file
  (included: a replay-trim proxy mode with instant `all / strip / off`
  switching)
- Light on the machine: checks run only while the window or the panel is open
  (plus once at launch), plain `curl` checks run inside the app without a shell,
  and an asleep laptop never stalls anything
- Actions, with the output of failed ones, and state changes are logged to
  `~/Library/Logs/hummin-menubar-*.log`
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

A host can show its memory and temperature from a Prometheus node_exporter.
List the exporters in the optional `~/.config/hummin-menubar/hosts.json` (see
`examples/hosts.example.json`). They are read with the health checks, only while
the window or the panel is open.

A `health` command that is a plain `curl` of one URL with its output thrown away,
such as `curl -sf -m 2 http://host:9998/health >/dev/null`, runs inside the app
instead of a shell. Everything else runs in your login shell as written.

| Field | Meaning |
|---|---|
| `hostOrder` | order of the hosts in the sidebar |
| `servers[].id` | stable, unique identifier (used in logs); a repeated one is reported in the window |
| `servers[].label` | model name; servers with the same label are one model on several hosts |
| `servers[].host` | host name; hosts that are not in `hostOrder` come last |
| `servers[].port` | optional; omit for non-network rows |
| `servers[].up` / `down` / `health` | shell commands; `health` exits 0 = running |
| `servers[].mutexGroup` | optional exclusivity group (start one, stop the rest) |
| `servers[].modes` / `modeGet` / `modeSet` | optional mode switcher; `{mode}` in `modeSet` is replaced |
| `servers[].hostIp` | optional; with `port` it is the address to copy and to warm up |
| `servers[].warm` / `warmKeyFile` | optional; after a start, wait for `/health` and send a one-token prompt so the model is loaded before you need it. `warmKeyFile` is a file with the API key |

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
- The app itself only calls addresses from your own config: plain `curl` health
  checks, the exporters in `hosts.json`, and the warm-up of servers marked
  `warm`. Everything else is a command you wrote.
- Health checks and actions run concurrently and bounded by timeouts, so an
  unreachable machine shows as "No response", never as a hang.

## License

MIT. The bird is drawn pixel by pixel in code, so there are no assets.
