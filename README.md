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

- **菜单栏两行**：插电时显示接口输入功率，用电池时显示预计剩余时间；下面一行是电池净功率（充电为正，放电为负）。
- **实时功率**：直接读取 SMC 里的整机功率和适配器功率，约每秒更新，和 [macmon](https://github.com/vladkens/macmon) 的数据源相同。
- **更准的剩余时间**：按真实功耗估算，自动校准，并在本机慢慢学习你的使用习惯。面板会写明这个时间是怎么算出来的。
- **耗电最多的应用**：列出前 5 个应用的功耗。
- **功率曲线**：最近 5、15、60 分钟。
- **省电**：默认设置下 CPU 占用约 0.5%。
- **中英文界面**：默认跟随系统语言，也可以在面板里选。

## 安装

在 [Releases](https://github.com/Alg0rhythm6/battery/releases) 下载 `battery-vX.Y.Z.zip`，解压后把 `battery.app` 拖进「应用程序」。

这个 app 没有经过 Apple 公证，第一次打开会被 macOS 拦下。放行方法：

1. 双击 `battery.app`，被拦下后关掉提示；
2. 打开「系统设置 › 隐私与安全性」，往下找到 battery，点「仍要打开」。

在 macOS 14 上，也可以右键点击 `battery.app`，选择「打开」。或者直接在终端执行：

```bash
xattr -dr com.apple.quarantine /Applications/battery.app
```

需要 macOS 14 或更高，Apple 芯片的 Mac。

## 使用

打开后它只出现在菜单栏，没有 Dock 图标。点一下菜单栏图标打开面板，可以看到：

- 充电状态、电量和三个功率数值；
- 预计剩余时间或充满时间，下面一行写着计算方法，鼠标悬停可以看到完整计算；
- 自学习进度：正常用电池就会积累数据，不需要任何操作，达到条件后才会修正预计时间；
- 耗电最多的应用、功率曲线；
- 底部可以选刷新间隔，或者退出。

想开机自动启动：先把 `battery.app` 放进「应用程序」文件夹，再打开面板里的「开机时启动」开关。

## 隐私

- 不联网，所有数据只保存在本机：`~/Library/Application Support/io.github.alg0rhythm6.battery/`。想让自学习从头开始，退出 app 后删掉这个文件夹即可。
- 只读取数据，不写 SMC，也不修改任何系统设置。
- 因为 App Sandbox 不允许读取 SMC 和其他进程的能耗，这个 app 和 macmon 一样不开沙盒，所以也没有上架 Mac App Store。

## 从源码构建

需要 Xcode 27 或更高。

```bash
git clone https://github.com/Alg0rhythm6/battery.git
```

用 Xcode 打开 `battery.xcodeproj`，在 Signing & Capabilities 里选择你自己的开发团队，然后按 ⌘R 运行。

## 致谢

SMC 读取方式和应用功耗的统计方法参考了 [macmon](https://github.com/vladkens/macmon)。

## 许可证

[MIT](LICENSE)
