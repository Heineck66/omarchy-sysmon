# CPU and RAM for Omarchy

A calm-until-urgent CPU sparkline, jitter-free RAM pressure meter, and native `PopupCard` system monitor for the [Omarchy](https://omarchy.org/) status bar.

![CPU and RAM widget preview](preview.png)

## What it shows

- **Bar widget (calm by default, loud when it matters)**
  - **CPU sparkline**: 16-second rolling bar chart with recency fade. Idle and low load stay muted (`<50%`) so routine motion stays out of your peripheral vision; bars brighten at `50%+`, switch to theme warning at `75%+`, and turn urgent at `90%+`.
  - **Jitter-free RAM meter**: Compact fixed-decimal readout (`6.9G`, optionally `6.9/16G`) with a reserved width probe so crossing whole numbers or double digits never shifts neighboring widgets, paired with a 2px pressure underline that shifts to warning (`80%+`) and urgent (`90%+`).
  - **Horizontal and vertical bars**: Adapts cleanly to top, bottom, left, or right bar positions, as well as sharp or rounded themes and transparent/glassy bars.

- **Click popup (`PopupCard`)**
  - **Per-core CPU bars** and peak-core callout to catch single-core spikes that look small in an aggregate graph.
  - **CPU temperature** (via `hwmon` / `thermal_zone`) and **load average** (`/proc/loadavg`).
  - **Memory & Swap** progress bars with exact GiB readouts.
  - **Top Processes & X-day History**: Switch between `CPU`, `RAM`, and `Both` (combined impact) across `Now`, `1h`, `24h`, and your configured retention window (e.g. `7d`, `30d`), with grouped multi-process rollups, proportional share bars, tracked-time summaries, a two-click `Clear` action, and an **Open btop** button.

## Interactions

| Action | Behavior |
|--------|----------|
| **Left click** | Toggle the native System Monitor `PopupCard` |
| **Right click** | Launch or focus `btop` directly (`omarchy-launch-or-focus-tui btop`) |
| **Hover** | Multi-line tooltip with CPU %, peak core %, RAM, and Swap |

## How it works

- **Zero-fork bar polling**: The bar reads `/proc/stat` and `/proc/meminfo` directly via Quickshell `FileView` on a 1s timer with zero subprocess spawns while the popup is closed.
- **Zero delegate churn**: The sparkline uses a fixed-count `Repeater` instead of tearing down and recreating delegates each tick.
- **On-demand details**: `/proc/loadavg` and `details.sh` (CPU temperature + grouped `ps` top 5 processes for `CPU`, `RAM`, and `Both`) run only while the popup card is open.
- **Persistent X-day metrics history (`history.sh`)**: When `historyEnabled` is `true`, a lightweight background snapshot runs every `historyIntervalSec` seconds (default `60s`), using `/proc/[pid]/stat` tick deltas and `flock` deduplication across monitors. Daily TSV logs live in `~/.local/state/omarchy/omasys/history/` (honoring `$XDG_STATE_HOME`); days older than yesterday auto-compact into hourly rollups (~20 KB/day) and files older than `historyDays` are pruned automatically. Disable recording anytime via `historyEnabled` or wipe history from the popup's two-click `Clear` button.
- **Safe plain text**: Every text element uses `Text.PlainText`, and dynamic process names are stripped of control characters and length-capped.

## Install

```bash
omarchy plugin add https://github.com/Heineck66/omarchy-sysmon.git --enable
```

`--enable` places the widget on the `left` section of the bar by default (right after workspaces). To move it elsewhere:

```bash
omarchy bar move github.heineck66.omasys --section right
```

## Configuration

Configure via Omarchy bar settings or `omarchy bar set github.heineck66.omasys <key> <value> --json`:

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `showTotal` | boolean | `false` | Show `used/total` (e.g. `16.4/64G`) instead of compact `16.4G` |
| `showRamBar` | boolean | `true` | Draw the 2px RAM pressure bar beneath the RAM readout |
| `sampleInterval` | integer | `1000` | Polling interval in ms (`250`–`10000`) |
| `sampleCount` | integer | `16` | Number of sparkline bars (`6`–`32`) |
| `includeIoWait` | boolean | `false` | Count I/O wait as busy CPU (`false` matches `htop`/`btop`) |
| `cpuWarnPercent` | integer | `75` | CPU warning color threshold (%) |
| `cpuUrgentPercent` | integer | `90` | CPU urgent color threshold (%) |
| `ramWarnPercent` | integer | `80` | RAM warning color threshold (%) |
| `ramUrgentPercent` | integer | `90` | RAM urgent color threshold (%) |
| `historyEnabled` | boolean | `true` | Record periodic CPU and RAM process history to local state |
| `historyDays` | integer | `7` | Retention window in days (`1`–`90`) |
| `historyIntervalSec` | integer | `60` | Background history sampling interval in seconds (`15`–`300`) |

Example:

```bash
omarchy bar set github.heineck66.omasys showTotal true --json
```

## Update & Remove

```bash
omarchy plugin update github.heineck66.omasys
omarchy plugin remove github.heineck66.omasys
```

## Tests & Validation

```bash
node tests/model.test.js
omarchy plugin validate .
omarchy agent look plugin .
```

## License

MIT. See [LICENSE](LICENSE).
