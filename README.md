# TNT go for macOS

为 Smartisan TNT go 有线版编写的 macOS 用户态输入驱动。当前设备标识为
`deltainno Smartisan TNT go`，USB VID/PID 为 `31CE:5101`。

显示和键盘继续交给 macOS 原生驱动；本应用负责 macOS 未处理的触屏与触控板
HID 报告。不需要内核扩展，不需要关闭 SIP，也不会修改显示或键盘驱动。

## 当前功能

- 菜单栏常驻 App、设备状态、权限检测、自动重试和热插拔处理。
- 触屏坐标映射到指定显示器，支持显示器旋转。
- 触屏单指点击/拖动、双指滚动、双指轻点右键、三指轻扫快捷键。
- 触控板单指移动、轻点点击、物理左右键、双指滚动和捏合缩放。
- 触控板三指轻扫切换桌面、打开调度中心或应用窗口。
- 指针/滚动速度、反转滚动、轻点点击、手势开关和登录时启动。
- 独立 `tntgo-probe` 原始报告诊断工具。

### 系统限制

macOS 没有公开的外部多点触屏事件 API。本应用把触屏转换成鼠标、滚轮和手势
事件，不会让第三方 App 获得 iOS/UIKit 原生触摸。捏合缩放使用隔离的私有
Quartz/IOHID 事件字段，未来 macOS 更新可能要求调整。三指轻扫通过 System
Events 发送系统快捷键，首次使用可能额外请求“自动化”权限。

## 运行

构建产物位于：

```text
dist/TNT Go.app
```

首次运行需要在“系统设置 → 隐私与安全性”中允许：

1. **辅助功能**：发送指针、点击、拖动、滚动和手势事件。
2. **输入监控**：读取触控板与键盘共用的 HID 接口。

应用只处理触控板报告 `2` 和相对鼠标报告 `10`，忽略键盘报告 `1`，不保存或
上传键盘输入。添加输入监控后，按系统提示退出并重新打开 App。

## 构建与测试

需要完整 Xcode。构建脚本会优先使用 `/Applications/Xcode.app`，不修改全局
`xcode-select` 设置。

```zsh
Scripts/build-app.sh release

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
```

也可以直接用 Xcode 打开 `Package.swift`。

默认使用 ad-hoc 签名，其 Designated Requirement 是二进制 cdhash。**重新构建后
可能需要重新授予辅助功能和输入监控权限。** 分发版本应改用固定的 Apple
Development 或 Developer ID 签名身份。

## 协议摘要

| 接口 | 报告 | 用途 |
| --- | --- | --- |
| Digitizer `0x0D/0x04` | `43`，54 字节 | 10 点触屏，每触点 5 字节，坐标范围 2160×1440 |
| 键盘复合接口 `0x01/0x06` | `2`，8 字节 | 触控板单触点，多个报告组成多触点序列 |
| 键盘复合接口 `0x01/0x06` | `10`，5 字节 | 相对鼠标回退模式 |
| 厂商接口 `0xFF00/0x01` | `17–20` | 厂商配置，本版本不写入 |

触控板 X/Y 为打包的 12 位小端值。设备可能在一份触点的报告中把
`ContactCount` 写成 0，因此手势引擎按触点 ID 和存活时间维护集合，不依赖该字段
统计手指数。

## 诊断

```zsh
Scripts/package-probe.sh
open -n "dist/TNT Go Probe.app" --args \
  --capture --raw --duration=30 --log=/tmp/tntgo-probe.log
```

触控板接口需要输入监控权限。触屏接口通常可独立读取。`Diagnostics/touch-test.txt`
可用于手动检查点击和坐标映射。

## 代码结构

- `Sources/TNTCore`：HID 报告解析及可测试的触屏/触控板手势状态机。
- `Sources/TNTGo`：菜单栏 App、HID 热插拔、权限、显示映射和 CGEvent 输出。
- `Sources/tntgo-probe`：只读原始报告工具。
- `Tests/TNTCoreTests`：解析、硬件样本和手势边界测试。

研究参考见 `THIRD_PARTY_NOTICES.md`。
