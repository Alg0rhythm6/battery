<div align="center">

<img src="battery/Assets.xcassets/AppIcon.appiconset/icon_256x256@1x.png" width="128" alt="battery icon">

# battery

**A macOS menu bar power monitor**: live adapter input, system power and battery net power, plus a time-remaining estimate based on real power draw.

[![CI](https://github.com/Alg0rhythm6/battery/actions/workflows/ci.yml/badge.svg)](https://github.com/Alg0rhythm6/battery/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-orange)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

[中文](README.md) · English

</div>

<p align="center">
  <img src="docs/images/menubar-light.png" height="40" alt="Menu bar">
  &nbsp;
  <img src="docs/images/menubar-dark.png" height="40" alt="Menu bar">
</p>

<p align="center">
  <img src="docs/images/panel-light.png" width="340" alt="Panel (light)">
  &nbsp;
  <img src="docs/images/panel-dark.png" width="340" alt="Panel (dark)">
</p>

> The interface is in Chinese.

## Features

- **Two-line menu bar label**, like a network-speed meter: adapter input on top (system power when on battery), battery net power below (positive while charging, negative while discharging).
- **Live readings** straight from the SMC: total system power `PSTR` and adapter power `PDTR`, updated about once a second, the same source as [macmon](https://github.com/vladkens/macmon)'s Total. The battery gauge (updated every 30–40 s) is only a fallback.
- **Time remaining**:
  - On battery: from adaptively smoothed live power, calibrated against how fast the battery really drains.
  - Charging: macOS's own time to full when available, otherwise a model with the usual slowdown past 80 %.
- **Top apps by power** from per-process energy counters, with helper processes folded into their app.
- **Power chart** for the last 5, 15 or 60 minutes.
- **Light on power**: power is read every 2 s. With the panel closed, the menu bar updates every 5 s, the app list every 30 s, and the panel isn't redrawn at all. About 0.5 % CPU with default settings.

## Install

Download `battery-vX.Y.Z.zip` from [Releases](https://github.com/Alg0rhythm6/battery/releases), unzip it, and move `battery.app` to Applications.

The app is ad-hoc signed and not notarized. On first launch, right-click it and choose Open, or run:

```bash
xattr -dr com.apple.quarantine /Applications/battery.app
```

**Requirements**: macOS 14 or later on Apple silicon. Release builds are arm64 only; the code falls back to the battery gauge when the SMC can't be read, but Intel Macs are untested.

## How it works

| Value | Source | Updates |
|---|---|---|
| System power | SMC `PSTR` | ~1 s |
| Adapter input | SMC `PDTR` | ~1 s |
| Battery net power | `PDTR − PSTR` (on battery: `−PSTR`) | ~1 s |
| Charge, voltage, capacity | IOKit `AppleSmartBattery` | 30–40 s |

**Time remaining** = energy left (Wh) ÷ (smoothed power × calibration factor).

- **Smoothing**: a slow average (10 min, stretched to up to 20 min when the load swings) keeps the estimate steady; a fast one (1 min) spots real changes of level. If they stay more than 30 % apart for a minute, the slow one jumps to the new level.
- **When an app quits**: if it mattered, the next minute (at least 5 readings) is measured on its own and replaces the old level, instead of guessing what the app used.
- **Calibration**: on battery, the real drop in charge (mAh × V) over at least 5 minutes is compared with the SMC energy over the same span. The resulting factor (0.7–1.5) is smoothed and saved. Spans start and end on fresh gauge updates to avoid its 30–40 s lag.

**Per-app power** works like macmon: each process's cumulative energy counter (`proc_pid_rusage`, `ri_energy_nj`) is read and differenced over time. Only the current user's processes can be read, and the counter mostly reflects CPU energy, so the rest (display, rest of the chip, system processes) is shown as one extra row.

**Why no sandbox**: the App Sandbox refuses to open `AppleSMC` and to read other processes' energy counters, so, like macmon, the app runs unsandboxed. It only reads data: it doesn't write to the SMC, change system settings or use the network.

## Build from source

Requires **Xcode 27 or later** (the project uses Xcode 27's `project.xcproj` format).

```bash
git clone https://github.com/Alg0rhythm6/battery.git
cd battery
open battery.xcodeproj
```

Pick your own team under Signing & Capabilities and press ⌘R. Tests and lint:

```bash
xcrun swiftc battery/PowerReading.swift battery/PowerHistory.swift battery/SMC.swift battery/AppPower.swift battery/Cadence.swift Tests/PowerReadingTests.swift -o /tmp/power-tests && /tmp/power-tests
```

```bash
xcrun swift-format lint --strict --recursive battery Tests tools
```

Pushing a tag like `v1.0.0` builds, ad-hoc signs and attaches the app to a GitHub Release.

## Acknowledgements

The SMC access and the per-app power method follow [macmon](https://github.com/vladkens/macmon).

## License

[MIT](LICENSE)
