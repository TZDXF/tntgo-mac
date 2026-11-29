# TNT go DriverKit 原生触控实现与诊断

这里保留独立验证 Host、驱动源码和诊断脚本。主 App 使用同一驱动实现原生触屏；使用
`TNTGO_NATIVE_TOUCH=1` 构建时会嵌入主 App。HIDDriverKit 创建的触屏 Event Service
通过 `displayUUID` 与显示器关联，让 AppKit 收到真正的 `NSTouchType.direct`。

## 触控板报文转发通道

本驱动接管复合接口（键盘 + 触控板 + 相对鼠标）并把触控板 report 2 与相对鼠标
report 10 从 WindowServer 路径过滤掉——这些报文是主 App 触控板手势管线的唯一
输入。主 App 无法打开被本驱动独占的接口（`kIOReturnExclusiveAccess`），因此
驱动提供用户客户端转发通道：

- `TNTGoTouchDriverUserClient`（`IOServiceOpen` type 0）；
- `IOConnectMapMemory64(type 0)` 映射共享环形缓冲（`PadReportRingHeader` /
  `PadReportEntry`，见 `TNTGoTouchDriver.cpp`，App 侧镜像在
  `Sources/TNTGo/NativePadReportChannel.swift`）；
- 驱动在 `handleReport` 过滤触控板/鼠标报文时以 SPSC 环原样转发（包含报文 ID、
  长度、时间戳与原始字节），App 以 8 ms 轮询消费并走原有手势管线。

开发用驱动以 `IOUserClientEntitlements = true` 关闭客户端 entitlement 校验
（正式分发必须替换为真实 entitlement 字典）。App 侧需要
`com.apple.developer.driverkit.userclient-access`（`Host.entitlements`）。

## 已确认的基线

在本机 macOS 27.2.1、TNT go USB `31CE:5101` 上：

- Apple 的 `AppleUserHIDEventDriver` 已匹配 `PrimaryUsagePage=13`、
  `PrimaryUsage=4` 的触屏接口。
- Event Service 的 `SupportedHIDEventMask=2048`，即 Digitizer 事件。
- 显示器 `RTK FHD` 的 `NSScreen.touchCapabilities=1`。
- 显示器 UUID 为 `F1A219C2-D5E2-4E89-A801-D8E4BA127133`。
- 系统 Event Service 尚未看到 `displayUUID`。
- WindowServer 基线日志明确出现：

  ```text
  handle_digitizer_added: digitizer service has no usable displayUUID property; treating as no digitizer added
  ignoring digitizer event for display <main> from unsupported service: ... Smartisan TNT go
  ```

- 被忽略的事件已经含有绝对归一化 X/Y、Touch、Range 和抬起状态，证明 Apple
  自带驱动已完成 HID 报告解析，当前阻断点确实是显示器关联。

公开研究 <https://github.com/glasses666/macOS27-external-touch> 指出，WindowServer
可能因缺少 `displayUUID` 而拒绝关联 Digitizer。这是尚未被 Apple 公开文档确认的私有
行为，本实验只验证，不修改 Feature Flags、WindowServer、SIP 或系统文件。

## 复合接口指针过滤

macOS 27.2.1 下，TNT go 接入后，Apple 原生 HID Event Driver 可能把其他鼠标的
普通移动也生成为 `otherMouseDragged`。页面中的位置命中仍可能有效，但依赖完整
hover 状态的 `NSStatusItem.toolTip` 会被抑制；完全断开 TNT go 后恢复。

Dext 因此增加 `PrimaryUsagePage=1`、`PrimaryUsage=6` 的复合输入匹配，并接管
触屏接口。复合接口的触控板报告 `2` 和相对鼠标报告 `10` 会在 WindowServer 前
被过滤，键盘报告保持不变。主 App 继续从原始 HID 接口读取并转换这些报告，所以
启用驱动后应保持主 App 运行，才能使用 TNT go 触控板和相对鼠标输入。

两个接口均由本驱动接管。Dext 12 重新启用关联后，已在实机再次复现：鼠标移走后，
`NSStatusItem` 的电池 Help Tag 仍停留在旧位置。`TNTGO_HOVER_FILTER_ONLY=1` 可构建
不设置 `displayUUID` 的回退版本，从产物中同时删除 `displayUUID` 和 `DisplayIntegrated`；
普通鼠标移动恢复为 `mouseMoved`，菜单栏 hover 与提示保留。此回退模式使用主 App 的
兼容触屏，不提供原生直接触控。Dext 14 起默认构建恢复原生直接触控。

可用以下命令确认两个接口均已由本驱动接管：

```zsh
hidutil list | grep 'Smartisan TNT go'
systemextensionsctl list | grep dev.tntgo.mac.touchdriver
```

预期两个接口的 `UserClass` 都是 `TNTGoTouchDriver`，扩展状态为
`activated enabled`。停用或卸载驱动会恢复 Apple 原生输入路径，但上述 hover
问题也可能随之恢复。

## 构建

需要完整 Xcode。默认构建原生直接触控驱动：

```zsh
cd Experiments/DriverKitTouch
TNTGO_LOCAL_DEXT=1 Scripts/build.sh release
```

驱动优先选择 TNT go 的 `RTK FHD` 面板，找不到时回退到第一块非主屏显示器；
其他面板或多屏环境可显式指定：

```zsh
cd Experiments/DriverKitTouch
DISPLAY_UUID="显示器-UUID" Scripts/build.sh release
```

产物：

```text
dist/DriverKitTouch/TNT Touch Validation.app
```

没有签名身份时，脚本使用 ad-hoc 签名，只验证代码、IIG 生成和 App/Dext 打包；
Host 不携带系统扩展安装 entitlement，可以运行并采集基线，但不能激活 Dext。
**内嵌 Dext 不能在 SIP 开启的系统上安装。** 实际加载需要 Apple Development 或
DriverKit 授权的 Developer ID 签名：

```zsh
TNTGO_SIGN_IDENTITY="签名身份名称" Scripts/build.sh release
```

若账号要求 Xcode 管理的 provisioning profile，需要把同一源码加入 Xcode 的 App 和
Driver Extension target 后自动签名。当前机器检查结果为 `0 valid identities found`。

## 无账号本地开发模式

仅在用户明确选择降低安全保护的测试机上使用。先在 macOS 恢复模式中运行
`csrutil disable` 并重启；正常系统里无法直接关闭 SIP。重启后运行：

```zsh
cd Experiments/DriverKitTouch
Scripts/start-local-development.sh
```

脚本会请求管理员权限执行 `systemextensionsctl developer on`，然后使用
`TNTGO_LOCAL_DEXT=1` 对 Host 和 Dext 做本地 ad-hoc 签名，包含系统扩展安装和
DriverKit entitlements。它不会自动修改 SIP 或重启。

只构建本地开发包而不开启开发模式：

```zsh
TNTGO_LOCAL_DEXT=1 Scripts/build.sh debug
```

验证结束后，先在 Host 中卸载 Dext，再运行
`sudo systemextensionsctl developer off`，最后在恢复模式中执行 `csrutil enable`
并重启。重新启用 SIP 后，本地签名 Dext 不应被视为可持续运行的正式方案。

## 验证顺序

1. 保持 Dext 未安装，退出 `TNT Go.app`，打开 `TNT Touch Validation.app`。
2. 在测试区域分别单指、双指触摸。记录是否出现 `NATIVE ... type=direct`。
   这一步用于确认 Apple 自带驱动是否已经足够。
3. 若基线没有直接触控，点击“安装 / 更新 Dext”，在系统设置中批准系统扩展。
4. 批准后重新插拔 TNT go，使 IOHIDInterface 重新匹配。
5. 点击“系统扩展状态”，再执行 `Scripts/diagnose.sh`。
6. 检查 Event Service 是否由 `TNTGoTouchDriver` 提供、是否保留 `displayUUID`，
   并再次在测试区域触摸。
7. 点击“卸载 Dext”并重新插拔设备即可恢复原驱动。

判定标准：

- Dext 日志有 Digitizer、AppKit 没有 `.direct`：HID 报告正常，显示器关联仍失败。
- `displayUUID` 未出现在 Event Service：属性类型或公开 DriverKit 设置路径不成立。
- AppKit 出现 `.direct`：原生链路打通，再检查多指、抬起、屏幕映射和系统手势。
- 只看到普通鼠标行为：不算原生触控验证通过。

日志：

- Host 与原生触点：`/tmp/tntgo-touch-validation.log`
- Dext 与 WindowServer：`Scripts/diagnose.sh`

## 当前状态（2026-11-24）

- Dext C++/IIG、Host、签名结构和打包构建通过。
- 现有主工程 26 个测试全部通过。
- 用户已在本机临时关闭 SIP、开启 System Extension Developer Mode，并批准本地签名 Dext。
- `systemextensionsctl list` 显示 `dev.tntgo.mac.touchdriver` 为
  `[activated enabled]`，Dext 进程已运行。
- `TNTGoTouchDriver` Event Service 已保留目标 `displayUUID`，WindowServer 日志明确显示：

  ```text
  Services added: ... Smartisan TNT go ... displayUUID: F1A219C2-D5E2-4E89-A801-D8E4BA127133
  init: <BKDirectTouchState ... touchScreen ... displayIntegrated: YES ...>
  ```

- AppKit 原生观察器已收到 `NSEventTypeDirectTouch`（`eventType=37`）和
  `type=direct`。双指具有独立触点 ID，连续移动坐标正常，两指抬起为 `phase=8`。
- 初次观察器测试因读取直接触控不支持的 `NSTouch.normalizedPosition` 触发
  `NSTouch.m:82` 断言；已改为 `location(in:)` / `previousLocation(in:)`，并修复多指
  抬起状态跟踪。修复后未再出现新的手势异常。
- 结论：**DriverKit + 创建 Event Service 时提供 `displayUUID` 的技术路线已验证可行。**
  该实现已集成为主 App 的原生触屏功能，独立 Host 继续用于回归验证与诊断。

## 实现范围

- `TNTGoTouchDriver` 继承 `IOUserHIDEventDriver`，复用 Apple 的报告解析。
- 在 `RegisterService()` 前设置字符串类型的 `displayUUID`。
- 记录并继续调用父类 `dispatchDigitizerTouchEvent`。
- Host 使用公开 `OSSystemExtensionManager` 安装/卸载。
- `DirectTouchRecognizer` 只接收 `.direct`，不发送鼠标或键盘事件。

`CGDisplayCreateUUIDFromDisplayID` 和 `displayUUID` 均不是公开的开发接口；主 App 与
独立验证 Host 共用这一实现，系统升级后应重新验证显示器关联和直接触控。
