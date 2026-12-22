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

> The interface is in Chinese or English: it follows your system language, or pick one in the panel. The screenshots show the Chinese one.

## Features

- **Two-line menu bar label**: adapter input while plugged in, time remaining while on battery; battery net power below (positive charging, negative discharging).
- **Live power** read straight from the SMC, about once a second, the same source as [macmon](https://github.com/vladkens/macmon).
- **A better time estimate** from real power draw, self-calibrating and learning your usage on device. The panel shows how each estimate is computed.
- **Top apps** by power, and a **power chart** for the last 5, 15 or 60 minutes.
- **Light**: about 0.5 % CPU with default settings.

## Install

Download `battery-vX.Y.Z.zip` from [Releases](https://github.com/Alg0rhythm6/battery/releases), unzip it and move `battery.app` to Applications.

The app is not notarized, so macOS blocks the first launch. To allow it:

1. Double-click `battery.app` and dismiss the warning.
2. Open System Settings › Privacy & Security, scroll down to battery and click Open Anyway.

On macOS 14 you can also right-click the app and choose Open. Or run:

```bash
xattr -dr com.apple.quarantine /Applications/battery.app
```

Requires macOS 14 or later on Apple silicon.

## Usage

It lives in the menu bar only. Click it to open the panel: charge and power readings, the time estimate (hover the grey line under it for the full calculation), learning progress (nothing to do: normal battery use collects the data), top apps, the power chart, and at the bottom the refresh interval and Quit.

To start it at login, keep `battery.app` in Applications and turn on Start at login in the panel.

## Privacy

- No network access. Everything stays in `~/Library/Application Support/io.github.alg0rhythm6.battery/`; delete that folder (with the app quit) to start learning over.
- Read-only: it never writes to the SMC or changes system settings.
- The App Sandbox blocks reading the SMC and other processes' energy, so, like macmon, the app is not sandboxed and not on the Mac App Store.

## Build from source

Requires Xcode 27 or later.

```bash
git clone https://github.com/Alg0rhythm6/battery.git
```

Open `battery.xcodeproj`, pick your own team under Signing & Capabilities and press ⌘R.

## Acknowledgements

The SMC access and the per-app power method follow [macmon](https://github.com/vladkens/macmon).

## License

[MIT](LICENSE)
