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

- **Two-line menu bar label**, like a network-speed meter: adapter input on top while plugged in, time remaining (h:mm) on top while on battery, battery net power below (positive while charging, negative while discharging).
- **Live readings** straight from the SMC: total system power `PSTR` and adapter power `PDTR`, updated about once a second, the same source as [macmon](https://github.com/vladkens/macmon)'s Total. The battery gauge (updated every 30–40 s) is only a fallback.
- **Time remaining**:
  - On battery: from adaptively smoothed live power, calibrated against how fast the battery really drains.
  - Charging: macOS's own time to full when available, otherwise a model with the usual slowdown past 80 %.
- **On-device learned correction** uses a 1,553-parameter GRU to adjust the horizon-matched EWMA power estimate after validation. All data stays on this Mac.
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

## Usage

It lives in the menu bar only: no Dock icon, no main window.

**Menu bar**, two lines:
- Plugged in: adapter input on top, battery net power below (positive while charging).
- On battery: time remaining on top (`h:mm`, or `-:--` when there is no estimate yet), battery net power below (negative while discharging).

**Click the menu bar item** to open the panel:
- **Status and power**: charging state and charge, then adapter input, system power and battery net power.
- **Time estimate**: time remaining or time to full. The grey line under it shows how it was computed, e.g. `剩余 40.0 Wh ÷ 预测功耗 8.5 W` (40.0 Wh left ÷ predicted 8.5 W); hover it for the full calculation (average power, model correction, drain calibration).
- **Learning status**: minutes collected at first, then progress such as `有效检验 x/120 · 放电 x/2 段` (measured checks and discharges against the thresholds), and the weight and error once the correction is enabled. Nothing to do: normal battery use collects the data.
- **Top apps** by power, and the **power chart** (5, 15 or 60 minutes, top right).
- **Refresh interval** at the bottom, for while the panel is open; with it closed the app refreshes less often to save power. The estimate is unaffected.
- **退出** (Quit) at the bottom.

**Start at login**: System Settings › General › Login Items, click "+" and add `battery.app`.

**Local data**: the learned model and discharge log are in `~/Library/Application Support/io.github.alg0rhythm6.battery/`. To start learning over, quit the app and delete that folder. `discharge-log.csv` opens in any spreadsheet app.

## How it works

| Value | Source | Updates |
|---|---|---|
| System power | SMC `PSTR` | ~1 s |
| Adapter input | SMC `PDTR` | ~1 s |
| Battery net power | `PDTR − PSTR` (on battery: `−PSTR`) | ~1 s |
| Charge, voltage, capacity | IOKit `AppleSmartBattery` | 30–40 s |

**Time remaining** = energy left (Wh) ÷ (predicted power × calibration factor).

- **Fallback smoothing** (when the EWMA is unavailable or charge is at or below 5%): a slow average (10 min, stretched to up to 20 min when the load swings) keeps the estimate steady; a fast one (1 min) spots real changes of level. If they stay more than 30 % apart for a minute, the slow one jumps to the new level.
- **When an app quits**: if it mattered, the next minute (at least 5 readings) is measured on its own and replaces the old level, instead of guessing what the app used.
- **Calibration**: on battery, the real drop in charge (mAh × V) over at least 5 minutes is compared with the SMC energy over the same span. The resulting factor (0.7–1.5) is smoothed and saved. Spans start and end on fresh gauge updates to avoid its 30–40 s lag.

**Horizon-matched EWMA and GRU** (Stage 2's `gru-res-c5-g16`; c5 is the EWMA). Every 30 seconds the EWMA bank (11 averages, 5–720 minutes) selects an averaging window twice the estimated time to 5% charge, bounded to 5–720 minutes. Every discharge updates the EWMA bank. A single-layer GRU reads 60 steps of 14 features and maps its final 16 hidden values through a linear layer and tanh. Predicted power is `EWMA × exp(weight × residual)`.

The target is the mean power from each prediction until 5%, and no discharge has to reach any level to supply it. Predictions are settled at 5%, plug-in, sleep, a sampling gap or app quit (at least 15 minutes measured after the prediction, except at 5%), and each ending is counted separately. Only plug-in or 5% ends a discharge; sleep and gaps do not start a new one, unless the first reading after sleep, a gap or a restart is more than 3 points higher than last seen (charged while asleep or quit). The **training target** completes the measured part to 5% with the EWMA at that point, scaled by the drain calibration, and each example is weighted in the loss by its measured share (measured time over time to 5%). The **score** that enables the correction uses measured power only, weighted by the same share and summed as "measured checks". Correction requires 120 measured checks across at least two discharges and an estimated 5% reduction in mean squared log error; weight is capped at 0.5 before 720 measured checks. Every 120 labels trigger ten batches of 32 examples (16 new, 16 replay) using Adam and Huber loss, at most one batch per sampling tick. EWMA statistics, weights, optimizer and scores persist in `~/Library/Application Support/io.github.alg0rhythm6.battery/model.json`; waiting labels and up to 4,096 replay examples in `training.bin` next to it, so restarts lose nothing. The two are saved in order on a background queue and paired by model id and save number, so a crash or failed write never mismatches them or trains twice. When other apps quit, averages up to 30 minutes restart at the new level and longer ones drop by the same ratio, but never below the power measured after the quit. A local `discharge-log.csv` in the same folder (trimmed to the newer half past 50 MB) has `row` lines (each 30-second row with its measured seconds and energy, calibration, EWMA, residual and weight), `check` lines (each settled prediction with the measured mean power, measured time, training target and measured share, enough to replay the score exactly) and `end` lines (each settlement and its ending), all tagged with model id, model version, discharge and stretch numbers, with six decimals on every value the score uses. Older models start over.

The simulation used to pick the model measures time to 5% and derives power from known capacity. The app uses measured power with separate calibration and displays time based on all remaining energy. Simulation errors do not establish real-world accuracy.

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
xcrun swiftc -O battery/PowerReading.swift battery/PowerHistory.swift battery/SMC.swift battery/AppPower.swift battery/Cadence.swift battery/PowerModel.swift battery/LearningStore.swift Tests/PowerReadingTests.swift -o /tmp/power-tests && /tmp/power-tests
```

```bash
xcrun swift-format lint --strict --recursive battery Tests
```

## CI/CD

Two GitHub Actions workflows, both on `macos-latest` with the newest Xcode on the runner (betas included). Building the app needs Xcode 27; until the runner has it, CI runs lint and tests only and skips the build with a warning, and the release workflow fails.

| Workflow | Runs on | Does |
|---|---|---|
| [`ci.yml`](.github/workflows/ci.yml) | pushes to `main`, every pull request, manual dispatch | strict swift-format lint → build and run the logic tests → unsigned Release build (fails on any Swift compiler warning) → zip `battery.app` as a build artifact kept for 14 days |
| [`release.yml`](.github/workflows/release.yml) | pushing a `v*` tag | logic tests → Release build with the tag's version → ad-hoc signing → a GitHub Release with `battery-vX.Y.Z.zip` and generated notes |

Run the same checks locally before opening a pull request (see Build from source). To try the build of any commit, open its CI run under Actions and download the `battery-app` artifact.

### Releasing

GitHub's runners don't have Xcode 27 yet, so for now releases are made locally (Xcode 27 and a signed-in [`gh`](https://cli.github.com)). Replace `1.0.0` with the new version.

1. Build Release and sign ad hoc:

```bash
xcodebuild -scheme battery -configuration Release -derivedDataPath build CODE_SIGNING_ALLOWED=NO MARKETING_VERSION=1.0.0 build
```

```bash
codesign --force --deep --options runtime --sign - build/Build/Products/Release/battery.app
```

2. Zip it:

```bash
ditto -c -k --keepParent build/Build/Products/Release/battery.app battery-v1.0.0.zip
```

3. Tag and create the release with the zip:

```bash
gh release create v1.0.0 battery-v1.0.0.zip --title v1.0.0 --generate-notes
```

`build/` and `*.zip` are git-ignored. Once the runners have Xcode 27, pushing a tag like `v1.0.0` makes [`release.yml`](.github/workflows/release.yml) do all three steps. The app is not notarized, so first launch needs the steps under Install.

## Acknowledgements

The SMC access and the per-app power method follow [macmon](https://github.com/vladkens/macmon).

## License

[MIT](LICENSE)
