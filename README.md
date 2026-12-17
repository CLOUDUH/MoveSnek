# MoveSnek

**MoveSnek 是基于 [OpenSnek](https://github.com/gh123man/OpenSnek) 和 [OpenLogi](https://github.com/AprilNEA/OpenLogi) 的 macOS 个人改版。** 它为雷蛇巴塞利斯蛇系列的部分型号增加了鼠标手势和按应用设置按键的功能，也能管理罗技 K780 的功能键。

从罗技 M720 换到巴蛇 V3 Pro 后，我最想保留的习惯是用拇指切换桌面和标签页。在 Chrome 里，按住后侧键左右划就能切换桌面，轻按另外两颗侧键就能切换标签页。到了 Photoshop，同样的两颗侧键用来缩放画布。

选购经历、界面截图和我的完整键位表见 [《Mac 最佳鼠标，从罗技 M720 到巴蛇 V3 Pro》](https://clouduh.cn/post/261214)。

## 先配一个手势键

1. 从侧栏选择鼠标，打开 **Buttons → All Applications**。
2. 在 **Physical Buttons** 里选 **Back Button**，打开 **Action** 并选择 **Gesture**。
3. 分别设置单击和四个方向的动作。按住按键并移动鼠标即可触发方向手势，松开后可以开始下一次手势。

| 操作 | 我的设置 | 效果 |
| --- | --- | --- |
| 单击 | Mission Control | 查看所有窗口 |
| 按住向上划 | Toggle Full Screen | 进入或退出全屏 |
| 按住向下划 | Show Desktop | 显示桌面 |
| 按住向左划 | Previous Desktop | 切到左侧桌面 |
| 按住向右划 | Next Desktop | 切到右侧桌面 |

中键和支持长按的侧键可以各自设置手势。鼠标左右主键保持原有功能。切换桌面需要先在调度中心创建多个桌面。

## 调整滚轮左右倾斜

在 **Buttons → Physical Buttons** 中分别选择 **Scroll Left** 和 **Scroll Right**，给每个按键指定 **Pan Left** 或 **Pan Right**。要反转左右，直接交换这两个动作。

- 选择 **Pan Left / Right**、**Left / Right Arrow** 或带修饰键的左右方向键后，在 **Trigger** 中选 **Single**（单次）或 **Continuous**（按住连续触发）。例如，Excel 可以设为单次移动一格，浏览器可以设为按住连续平移。
- **Speed** 仅在选择平移时显示。左右分别调节，范围为 0–1×，每档 0.1×。0× 停止平移，重置按钮恢复 1×。可按应用单独设置，选择带 **Global** 标记的动作可恢复继承。
- 滚轮倾斜默认连续，沿用鼠标的上报节奏。由于水平滚动信号没有独立的松开事件，单次模式将间隔不足 160 毫秒的同向输入合并，换向立即生效。
- 侧键、中键和方向手势默认单次。选连续时按住约 0.3 秒开始重复，松开即停。手势的 **Click** 在松开时触发一次。

## 给不同应用分配按键

点击 **Buttons** 顶部的 **＋** 添加应用，再点击应用图标，选择要修改的实体按键。打开 **Action** 就能按名称或快捷键搜索，直接选择鼠标、方向键、标签页与缩放、桌面窗口或编辑操作。用 **Keyboard Shortcut…** 可以录入其他快捷键，也可以手动填写。

标有 **Global** 的动作跟随全局设置。在应用里可以只改手势的一个方向，其他方向继续跟随全局设置。选择带 **Global** 的原动作即可撤销该项覆盖。

下面是我的 V3 Pro 配置示例，初次安装时可按需设置。

| 应用 | 拇指按键 · Thumb Button | 前侧按键 · Forward Button |
| --- | --- | --- |
| 全局 | 前进 | 后退 |
| Finder | 显示简介 `⌘I` | 上一级文件夹 `⌘↑` |
| Chrome、Zotero | 上一个标签页 `⌃⇧Tab` | 下一个标签页 `⌃Tab` |
| VS Code | 前进到下一个代码位置 `⌃⇧-` | 返回上一个代码位置 `⌃-` |
| Photoshop、Sketch | 放大画布 `⌘=` | 缩小画布 `⌘-` |

在 V3 Pro 上，我还把滚轮后方较远的 **DPI Button** 设为窗口切换快捷键，在 **Performance → Mouse Controls** 里把底部 **Profile Button** 设为 **Cycle DPI**。这样仍然可以用实体按键循环切换 DPI。

## 其他功能

- **Performance** 集中管理 DPI 档位、回报率、滚轮和灯效。菜单栏按当前鼠标的实际预设显示和切换 DPI。
- **Measure HID Reports** 位于 Device Settings 底部。点击后连续画圈 4 秒，可以对照 USB 鼠标的实测移动报告频率和设定回报率。
- **Settings → Battery Alerts** 可同时勾选多个鼠标低电量提醒阈值。弹窗复用已有电量读数，充电时暂停提醒。
- **Logitech K780** 在侧栏单独显示。可查看估算电量，启用默认 F1–F12，并在键盘重连后恢复设置。
- **Settings → General** 可隐藏菜单栏图标，后台服务仍能处理手势和电量提醒。再次打开应用即可回到设置界面。

## 构建与使用

运行环境为 macOS 14 或更高版本。构建需要 Swift 6.2 或更新版本、Python 3 和 Apple 命令行工具。使用完整 Xcode 时另需 XcodeGen 2.45.3 或更新版本，可用 `brew install xcodegen` 安装。首次构建需要联网下载依赖。

```bash
git clone https://github.com/CLOUDUH/MoveSnek.git
cd MoveSnek
./OpenSnek/scripts/build_macos_app.sh --configuration release --build-channel dev --sign-identity adhoc
open OpenSnek/.dist
```

将生成的 `OpenSnek.app` 拖到“应用程序”。本项目保留原应用名称和标识符 `io.opensnek.OpenSnek`，与原版共用偏好设置。已安装原版的用户请先备份设置并退出原版及其后台服务，避免同时运行。上面的构建命令使用本地签名，关闭自动检查更新，后续可通过拉取源码重新构建。

首次启动后，在 **系统设置 → 隐私与安全性** 中为 OpenSnek 开启 **输入监控** 和 **辅助功能**。如果按钮旁出现 **Set Up…**，按提示按下并松开对应按键完成校准。部分按键会写入当前板载配置，停用或卸载前可通过 **Restore Device Binding** 恢复原绑定。手势和应用规则需要后台服务运行。

## Supported Devices

本次新增的按键规则主要面向以下设备。优先使用 2.4 GHz 接收器，蓝牙连接下能配置的按键较少。

| 设备 | 本版支持范围 |
| --- | --- |
| Basilisk V3 Pro | 中键、滚轮左右倾和前后侧键。拇指键、DPI 键及底部 Profile 键设置需 USB 有线或 2.4 GHz 接收器 |
| Basilisk V4 HyperSpeed | 中键、滚轮左右倾和前后侧键。额外的前侧键和拇指拨片校准需 2.4 GHz 接收器 |
| Logitech K780 | 通过 Unifying 接收器读取电量和管理 F1–F12，未验证蓝牙直连 |

<details>
<summary>展开查看沿用 OpenSnek 设备配置的其他型号</summary>

这些型号沿用上游已有功能，具体能力因型号和连接方式而异。本项目未逐一实机验证，新增的手势规则仅适用于上表中的两款鼠标。

| 设备 | 功能范围 |
| --- | --- |
| Basilisk V3 X HyperSpeed | 鼠标设置 |
| Basilisk V3 | 鼠标设置 |
| Basilisk V3 35K | 鼠标设置 |
| Basilisk Mobile | 鼠标设置 |
| Basilisk V3 Pro 35K Phantom Green Edition | 鼠标设置 |
| Orochi V2 | 鼠标设置 |
| Naga Pro | 鼠标设置 |
| Naga V2 Pro | 鼠标设置 |
| Naga V2 HyperSpeed | 鼠标设置 |
| Naga V3 Pro | 鼠标设置 |
| Basilisk (2017) | 鼠标设置，不支持按键重映射 |
| Lancehead Tournament Edition | 鼠标设置，不支持按键重映射 |
| Huntsman Mini | 灯效 |
| Tartarus Pro | 灯效 |
| Mouse Dock | 灯效 |
| Mouse Dock Pro | 灯效 |

</details>

## 来源与许可

- [OpenSnek](https://github.com/gh123man/OpenSnek) 提供 Swift 应用框架、雷蛇设备通信、板载配置和界面基础。
- [OpenLogi](https://github.com/AprilNEA/OpenLogi) 提供了手势与按应用配置的设计参考。K780 的 Swift 实现参考了其 [Fn 反转协议](https://github.com/AprilNEA/OpenLogi/blob/master/crates/openlogi-hidpp/src/feature/fn_inversion.rs) 和 [Fn Lock 处理逻辑](https://github.com/AprilNEA/OpenLogi/blob/master/crates/openlogi-device/src/write/fn_lock.rs)。
- 感谢 [OpenRazer](https://github.com/openrazer/openrazer) 对雷蛇设备协议的研究。

MoveSnek 由 CLOUDUH 独立维护，采用 [Apache License 2.0](LICENSE)。来源及改动说明见 [NOTICE](NOTICE)。本改版的问题请提交至 [MoveSnek Issues](https://github.com/CLOUDUH/MoveSnek/issues)。
