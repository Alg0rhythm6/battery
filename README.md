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

- **菜单栏双行显示**：像网速表一样，插电时上一行是接口输入功率，用电池时上一行改为预计剩余时间（h:mm）；下一行是电池净功率，充电为正、放电为负。
- **实时读数**：直接读取 SMC（系统管理控制器）里的整机功率 `PSTR` 和适配器功率 `PDTR`，约每秒更新一次，和 [macmon](https://github.com/vladkens/macmon) 的 Total 是同一个数据源。电池电量计的数据 30–40 秒才更新一次，只在 SMC 不可用时作为后备。
- **剩余续航估算**：
  - 用电池时：按自适应平滑后的实时功率计算，并用电池真实的掉电速度自动校准。
  - 充电时：优先用 macOS 给的充满时间；没有时按充电功率估算，80% 以后考虑充电减速。
- **本机自学习修正**：剩余时间自适应 EWMA 根据剩余电量调整功耗平均窗口。1,553 个参数的 GRU 在本机学习，达到验证门槛后才参与预测。数据不离开这台 Mac。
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

## 使用

打开后它只出现在菜单栏，没有 Dock 图标和主窗口。

**菜单栏**有两行：
- 插电时：上面是接口输入功率，下面是电池净功率（充电为正）。
- 用电池时：上面是预计剩余时间（`h:mm`，算不出来时显示 `-:--`），下面是电池净功率（放电为负）。

**点一下菜单栏图标**打开面板：
- **状态和功率**：充电状态和电量，以及接口输入、系统用电、电池净功率三个数。
- **预计时间**：「预计可用」或「预计充满」。下面一行灰字写着这个时间是怎么算的，比如 `剩余 40.0 Wh ÷ 预测功耗 8.5 W`；鼠标悬停在这行上，可以看到平均功耗、模型修正、耗电校准的完整计算。
- **自学习状态**：刚开始显示「自学习中 · 本段已采集 N 分钟」，之后显示「有效检验 x/120 · 放电 x/2 段」这样的进度，模型达到启用门槛后显示权重和误差。悬停可以看到各种结算的次数。不需要做任何操作，正常用电池就会积累数据。
- **耗电最多的应用**：前 5 个应用的功耗。
- **功率曲线**：右上角切换最近 5、15、60 分钟。
- **刷新间隔**：底部选择面板打开时多久刷新一次。面板关着时会自动降低刷新频率省电，不影响预计时间的计算。
- **退出**：底部的「退出」按钮。

**开机自动启动**：在「系统设置 › 通用 › 登录项」里点「+」，添加 `battery.app`。

**本机数据**：自学习模型和放电日志保存在 `~/Library/Application Support/io.github.alg0rhythm6.battery/`。想让模型从头学，退出 app 后删掉这个文件夹即可。日志 `discharge-log.csv` 可以用表格软件打开，方便自己分析。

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
剩余时间 = 剩余电量 (Wh) ÷ (预测功率 × 校准系数)
```

- **备用平滑**：没有实时数据、EWMA 尚未就绪或电量已降至 5% 时使用。慢速平均（时间常数 10 分钟，负载波动大时最长拉到 20 分钟）负责稳定；快速平均（1 分钟）负责发现真正的换档。两者相差超过 30% 并持续 1 分钟，慢速平均直接跳到新水平，不用等 10 分钟。
- **app 退出**：有占比明显的 app 退出时，单独测量接下来至少 1 分钟、至少 5 个读数，再用这个实测平均直接替换原来的水平。不靠猜它原来用了多少。
- **校准**：SMC 测的是整机功耗，和电池实际放出的电能有转换损耗等差别。用电池时，每隔至少 5 分钟，拿电量计测到的真实掉电量（mAh × 电压）和同期 SMC 的累计能量比一次，得到一个 0.7–1.5 之间的系数，逐次平滑并保存下来。起点和终点都选在电量计刚更新的那一刻，避免 30–40 秒的更新滞后带来偏差。
- **充电**：锂电池大约在 80% 之前恒功率充电，之后转为恒压，功率逐渐下降。这里按 80% 之后功率线性降到原来的 10% 来估算。不过 macOS 知道真实的充电曲线，所以优先用系统给的时间。

### 本机自学习修正

实时放电时使用 Stage 2 的 `gru-res-c5-g16`：剩余时间自适应 EWMA（实验里叫 c5）加 GRU 残差修正。训练数据不要求放电到任何电量，日常插电、睡眠都能提供；面板仍按全部剩余电量估算可用时间。

1. **剩余时间自适应 EWMA**（Horizon-matched EWMA）维护 5 到 720 分钟共 11 个指数加权平均，每约 30 秒更新一次，使用 240 分钟平均功耗估算到 5% 的剩余时间，取其两倍作为平均窗口，限制在 5 到 720 分钟之间。相邻窗口在对数空间插值。中途充电仍保留已统计的历史功耗。
2. **GRU** 读取最近 60 步，每步 14 个特征，包括多个时间窗口的相对功耗、历史功耗、波动、电量、温度、放电时长和时刻。单层 GRU 有 16 个隐藏单元，最后一步经全连接层和 tanh 输出残差。预测功率为 `EWMA × exp(权重 × 残差)`。
3. **先检验，再训练**。模型预测的是从此刻到 5% 的平均功耗，不要求放电到任何电量。到 5%、插电、睡眠、采样中断或退出 app 时结算之前的预测（预测后至少实测 15 分钟，到 5% 除外），这几种结束方式分开记录。只有插电或到 5% 才算一段放电结束，睡眠和中断不算新的一段；但如果睡眠、采样中断或重启后的第一个有效读数比上次高出 3% 以上（睡眠或退出期间充过电），也算新的一段。
   - **训练目标**：实测部分加上剩余电量按当时 EWMA（乘以耗电校准系数）补全到 5% 的部分。样本在损失里按实测占比（实测时长占到 5% 总时长的比例）加权。
   - **启用判断**只看实测功耗，不含补全部分，同样按实测占比加权，并累计成"有效检验"。有效检验满 120 次、覆盖 2 段放电、预计对数均方误差降低至少 5% 才启用修正；有效检验未满 720 次时权重最高为 0.5。
4. 每 120 个标签训练 10 批，每批 32 个样本（16 个新样本、16 个回放），使用 Huber 损失和 Adam。每次采样最多训练一批。EWMA 统计量、网络、优化器和评分存在 `~/Library/Application Support/io.github.alg0rhythm6.battery/model.json`，待训练样本和最多 4096 条回放存在同目录的 `training.bin`，重启不会丢失。两者在后台按顺序成对保存，并用模型编号和保存序号配对，崩溃或写入失败时不会错配、也不会重复训练。其他 app 退出时，30 分钟以内的平均从新水平重新开始，更长的平均按功耗下降比例降低，但不低于退出后实测的功耗。旧版模型会重新学习。
5. **放电日志**：同一目录的 `discharge-log.csv`（超过 50 MB 时保留较新的一半）记录三类行：`row` 是每 30 秒的实测时长、能量、功耗、电量、温度、校准系数、EWMA、残差、权重；`check` 是每条结算的预测及其实测平均功耗、实测时长、训练目标和实测占比，足以精确重放评分；`end` 是每次结算的方式。每行带模型编号、模型版本、放电编号和片段编号，参与评分的数值保留 6 位小数。数据只保存在本机。

选模型用的模拟实验以到 5% 的剩余时间评估模型。模拟使用已知电池容量推算功耗，真机使用实测功耗并单独校准。模拟误差不能直接代表面板精度。

电池老化已经包含在电量计的当前容量里，校准系数也会慢慢跟着变，所以没有把健康度当作模型的输入。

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
xcrun swiftc -O battery/PowerReading.swift battery/PowerHistory.swift battery/SMC.swift battery/AppPower.swift battery/Cadence.swift battery/PowerModel.swift battery/LearningStore.swift Tests/PowerReadingTests.swift -o /tmp/power-tests && /tmp/power-tests
```

```bash
xcrun swift-format lint --strict --recursive battery Tests
```

## 项目结构

```
battery/
├── MyApp.swift          # 入口、PowerMonitor（采样调度）、PanelState（面板数据）
├── PowerReading.swift   # 一次读数：IOKit 电池数据 + SMC 实时功率
├── SMC.swift            # AppleSMC 读取（PSTR / PDTR）
├── PowerHistory.swift   # 历史记录、平滑、校准、续航估算、曲线降采样
├── AppPower.swift       # 按应用统计功耗
├── PowerModel.swift     # 本机在线学习的续航修正（剩余时间自适应 EWMA + 手写 GRU）
├── LearningStore.swift  # 模型、训练数据和放电日志的本地存储
├── Cadence.swift        # 基于单调时钟的刷新调度
├── ContentView.swift    # 弹出面板
├── PowerChart.swift     # 功率曲线、分段选择控件
└── MenuBarLabel.swift   # 菜单栏双行标签
Tests/PowerReadingTests.swift   # 逻辑测试（读数解析、估算、校准、调度）
.github/workflows/              # CI（格式检查、测试、构建）和打 tag 自动发布
```

## CI/CD

两个 GitHub Actions 工作流，都在 `macos-latest` 上运行，使用 runner 上最新的 Xcode（包括 beta 版）。构建 app 需要 Xcode 27；runner 还没有 Xcode 27 时，CI 只做格式检查和测试，跳过构建并给出警告，发布工作流则直接失败。

| 工作流 | 什么时候运行 | 做什么 |
|---|---|---|
| [`ci.yml`](.github/workflows/ci.yml) | 推送到 `main`、每个 Pull Request、手动触发 | swift-format 严格检查 → 编译并运行逻辑测试 → Release 构建（不签名，有 Swift 编译警告就失败）→ 把 `battery.app` 打包成 zip，作为构建产物保留 14 天 |
| [`release.yml`](.github/workflows/release.yml) | 推送 `v*` 形式的 tag | 运行逻辑测试 → 用 tag 里的版本号构建 Release → ad-hoc 签名 → 创建 GitHub Release 并附上 `battery-vX.Y.Z.zip`，自动生成更新说明 |

提交 Pull Request 前，可以在本地跑一遍和 CI 一样的检查（见上面的「从源码构建」）。想试用某次提交的构建结果，可以在 Actions 页面打开对应的 CI 运行，下载 `battery-app` 产物。

### 发布新版本

GitHub 的 runner 还没有 Xcode 27，自动发布暂时用不了，现在在本机发布（需要 Xcode 27 和已登录的 [`gh`](https://cli.github.com)）。把下面的 `1.0.0` 换成新版本号。

1. 构建 Release 版，并做 ad-hoc 签名：

```bash
xcodebuild -scheme battery -configuration Release -derivedDataPath build CODE_SIGNING_ALLOWED=NO MARKETING_VERSION=1.0.0 build
```

```bash
codesign --force --deep --options runtime --sign - build/Build/Products/Release/battery.app
```

2. 打包：

```bash
ditto -c -k --keepParent build/Build/Products/Release/battery.app battery-v1.0.0.zip
```

3. 打 tag 并创建 Release，上传压缩包：

```bash
gh release create v1.0.0 battery-v1.0.0.zip --title v1.0.0 --generate-notes
```

`build/` 和 `*.zip` 已在 `.gitignore` 里，不会被提交。等 runner 装上 Xcode 27 后，只要推送 `v1.0.0` 这样的 tag，[`release.yml`](.github/workflows/release.yml) 就会自动完成上面三步。发布包没有经过 Apple 公证，用户第一次打开时需要按「安装」一节的方法放行。

## 致谢

SMC 读取方式和应用功耗的统计方法参考了 [macmon](https://github.com/vladkens/macmon)。

## 许可证

[MIT](LICENSE)
