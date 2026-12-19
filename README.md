<div align="center">

<img src="battery/Assets.xcassets/AppIcon.appiconset/icon_256x256@1x.png" width="128" alt="battery 图标">

# battery

**macOS 菜单栏功率监视器**：实时显示接口输入、系统用电和电池净功率，并给出按真实功耗估算的剩余续航。

[![CI](https://github.com/Alg0rhythm6/battery/actions/workflows/ci.yml/badge.svg)](https://github.com/Alg0rhythm6/battery/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-orange)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

中文 · [English](README.en.md)

</div>

<p align="center">
  <img src="docs/images/menubar-light.png" height="40" alt="菜单栏">
  &nbsp;
  <img src="docs/images/menubar-dark.png" height="40" alt="菜单栏">
</p>

<p align="center">
  <img src="docs/images/panel-light.png" width="340" alt="面板（浅色）">
  &nbsp;
  <img src="docs/images/panel-dark.png" width="340" alt="面板（深色）">
</p>

## 功能

- **菜单栏双行显示**：像网速表一样，上一行是接口输入功率（用电池时显示系统用电），下一行是电池净功率，充电为正、放电为负。
- **实时读数**：直接读取 SMC（系统管理控制器）里的整机功率 `PSTR` 和适配器功率 `PDTR`，约每秒更新一次，和 [macmon](https://github.com/vladkens/macmon) 的 Total 是同一个数据源。电池电量计的数据 30–40 秒才更新一次，只在 SMC 不可用时作为后备。
- **剩余续航估算**：
  - 用电池时：按自适应平滑后的实时功率计算，并用电池真实的掉电速度自动校准。
  - 充电时：优先用 macOS 给的充满时间；没有时按充电功率估算，80% 以后考虑充电减速。
- **耗电最多的应用**：按进程能耗计数器统计各个应用的功耗，Helper 进程合并到所属的 app，列出前 5 名，加上一行「其它应用、屏幕及系统」。
- **功率曲线**：最近 5、15、60 分钟的电池净功率，充电绿色、放电橙色。
- **省电**：功率每 2 秒读一次；面板关着时，菜单栏每 5 秒、应用统计每 30 秒才更新一次，面板本身不再重绘。实测默认设置下 CPU 占用约 0.5%。

## 安装

在 [Releases](https://github.com/Alg0rhythm6/battery/releases) 下载 `battery-vX.Y.Z.zip`，解压后把 `battery.app` 拖进「应用程序」。

这个 app 是 ad-hoc 签名，没有经过 Apple 公证。第一次打开时请右键点击 `battery.app`，选择「打开」；或者在终端执行：

```bash
xattr -dr com.apple.quarantine /Applications/battery.app
```

**系统要求**：macOS 14 或更高，Apple 芯片的 Mac。发布包只包含 arm64；代码在读不到 SMC 时会退回电池电量计的数据，但 Intel Mac 没有测试过。

## 原理

### 功率从哪里来

| 数值 | 来源 | 更新频率 |
|---|---|---|
| 系统用电 | SMC `PSTR`（整机功率） | 约 1 秒 |
| 接口输入 | SMC `PDTR`（适配器输入功率） | 约 1 秒 |
| 电池净功率 | `PDTR − PSTR`，用电池时为 `−PSTR` | 约 1 秒 |
| 电量、电压、容量 | IOKit `AppleSmartBattery` | 30–40 秒 |

SMC 通过 IOKit 的 `AppleSMC` 用户客户端读取，写法和 macmon 一样。读不到 SMC 时，退回电池电量计的 `Voltage × InstantAmperage` 和 `PowerTelemetryData`。刚插拔电源时，电量计的快照往往还是旧状态（比如拔掉后仍带着充电电流），这类前后矛盾的值会当作未知处理，不会显示错误的数字。

### 剩余续航怎么算

```
剩余时间 = 剩余电量 (Wh) ÷ (平滑后的功率 × 校准系数)
```

- **平滑**：慢速平均（时间常数 10 分钟，负载波动大时最长拉到 20 分钟）负责稳定；快速平均（1 分钟）负责发现真正的换档。两者相差超过 30% 并持续 1 分钟，慢速平均直接跳到新水平，不用等 10 分钟。
- **app 退出**：有占比明显的 app 退出时，单独测量接下来至少 1 分钟、至少 5 个读数，再用这个实测平均直接替换原来的水平。不靠猜它原来用了多少。
- **校准**：SMC 测的是整机功耗，和电池实际放出的电能有转换损耗等差别。用电池时，每隔至少 5 分钟，拿电量计测到的真实掉电量（mAh × 电压）和同期 SMC 的累计能量比一次，得到一个 0.7–1.5 之间的系数，逐次平滑并保存下来。起点和终点都选在电量计刚更新的那一刻，避免 30–40 秒的更新滞后带来偏差。
- **充电**：锂电池大约在 80% 之前恒功率充电，之后转为恒压，功率逐渐下降。这里按 80% 之后功率线性降到原来的 10% 来估算。不过 macOS 知道真实的充电曲线，所以优先用系统给的时间。

### 应用功耗

和 macmon 的做法一样：每次采样读取每个进程的累计能耗计数器（`proc_pid_rusage` 的 `ri_energy_nj`），用两次读数之差除以时间得到功率。只能读当前用户自己的进程，系统进程读不到，和 macmon 的「own processes only」相同。这个计数器主要反映 CPU 的能耗，所以各个应用加起来会明显小于整机功率，剩下的部分（屏幕、芯片其它部分、系统进程）显示在「其它应用、屏幕及系统」里。

### 为什么不开沙盒

App Sandbox 会拒绝打开 `AppleSMC`，也不允许读取其它进程的能耗计数器。所以这个 app 和 macmon 一样不开沙盒，也就没法上架 Mac App Store。它只读取数据，不写 SMC，不改任何系统设置，也不联网。

## 从源码构建

需要 **Xcode 27 或更高**（工程文件使用 Xcode 27 的 `project.xcproj` 格式）。

```bash
git clone https://github.com/Alg0rhythm6/battery.git
cd battery
open battery.xcodeproj
```

在 Xcode 里选择你自己的开发团队（Signing & Capabilities），然后按 ⌘R 运行。

命令行构建、测试和格式检查：

```bash
xcodebuild -scheme battery -configuration Release CODE_SIGNING_ALLOWED=NO build
```

```bash
xcrun swiftc battery/PowerReading.swift battery/PowerHistory.swift battery/SMC.swift battery/AppPower.swift battery/Cadence.swift Tests/PowerReadingTests.swift -o /tmp/power-tests && /tmp/power-tests
```

```bash
xcrun swift-format lint --strict --recursive battery Tests tools
```

## 项目结构

```
battery/
├── MyApp.swift          # 入口、PowerMonitor（采样调度）、PanelState（面板数据）
├── PowerReading.swift   # 一次读数：IOKit 电池数据 + SMC 实时功率
├── SMC.swift            # AppleSMC 读取（PSTR / PDTR）
├── PowerHistory.swift   # 历史记录、平滑、校准、续航估算、曲线降采样
├── AppPower.swift       # 按应用统计功耗
├── Cadence.swift        # 基于单调时钟的刷新调度
├── ContentView.swift    # 弹出面板
├── PowerChart.swift     # 功率曲线、分段选择控件
└── MenuBarLabel.swift   # 菜单栏双行标签
Tests/PowerReadingTests.swift   # 逻辑测试（读数解析、估算、校准、调度）
tools/make_icon.swift           # 生成 app 图标
.github/workflows/              # CI（格式检查、测试、构建）和打 tag 自动发布
```

## 发布新版本

推送形如 `v1.0.0` 的 tag，GitHub Actions 会自动测试、构建、ad-hoc 签名，并把 `battery-v1.0.0.zip` 附到对应的 Release 上：

```bash
git tag v1.0.0 && git push origin v1.0.0
```

## 致谢

SMC 读取方式和应用功耗的统计方法参考了 [macmon](https://github.com/vladkens/macmon)。

## 许可证

[MIT](LICENSE)
