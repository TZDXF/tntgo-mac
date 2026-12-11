# 开发、构建与发布

使用说明与功能导览见 [README](../README.md)；HID 报告与帧构建规则见 [protocol.md](protocol.md)；触控板手势引擎的判定规则见 [trackpad-internals.md](trackpad-internals.md)；诊断工具见 [diagnostics.md](diagnostics.md)。

## 代码结构

- `Sources/TNTCore`：HID 报告解析、原生触屏路由及可测试的触控板手势状态机，悬浮触控原点的命中测试与坐标换算，以及系统辅助功能键盘的自动定位计算。
- `Sources/TNTGo`：菜单栏 App、HID 热插拔、权限、显示映射和 CGEvent 输出，在 `Sources/TNTGo/Virtual` 实现悬浮触控原点窗口，并通过辅助功能 API 控制 macOS 系统键盘的显示与位置。
- `Sources/tntgo-probe`：只读原始报告工具。
- `Tests/TNTCoreTests`：解析、硬件样本和手势边界测试。

研究参考见 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。

## 构建与测试

需要完整 Xcode。构建脚本会优先使用 `/Applications/Xcode.app`，不修改全局 `xcode-select` 设置。

```zsh
Scripts/build-app.sh release

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
```

软件音量使用仓库内的 BlackHole 源码构建。单独重建驱动和运行单元测试：

```zsh
Scripts/build-blackhole.sh
swift test
```

真机验证时，先安装并启用软件音量，确认系统设备名为 TNT Go、原 BlackHole 2ch 已消失，再播放短音频，检查系统音量和静音是否生效、默认麦克风是否仍为 TNT go，以及停用后输出是否回到物理扬声器。

也可以直接用 Xcode 打开 `Package.swift`。

### BlackHole 定制驱动

当前版本使用 **BlackHole v0.7.1 的 GPLv3 源码**构建产品专用的 **TNT Go** 虚拟声卡：

- `Audio/TNTGoBlackHole/Config.h` 在编译期设置 `kDevice_Name="TNT Go"`、`kDriver_Name="TNTGo"` 和独立 bundle ID，因此设备 UID 为 `TNTGo_UID`，系统中显示「TNT Go」，不是运行时聚合别名。修改方式与 BlackHole 官方 "Renaming BlackHole" 指南一致。
- 驱动只公开两声道输出及真实音量、静音属性，系统音量 UI、媒体键和 App 滑块读写同一份状态。混合后的 PCM 在 WriteMix 阶段按增益处理并写入私有共享环，App 再把共享环音频实时写到 TNT go USB 扬声器，不打开 AUHAL 输入单元。
- 安装时使用 `TNTGo.driver` 替换旧 `BlackHole2ch.driver`，因此原 BlackHole 2ch 不再出现在设备列表中。`TNTGoVirtualAudio.driver` 和 `TNTGoSoftwareVolume.driver` 也会一并清理。
- 不创建虚拟麦克风，也不需要麦克风权限。软件音量只读取驱动共享环，不采集任何音频输入；物理 USB 麦克风继续供其他 App 使用。

`Scripts/build-blackhole.sh` 直接编译仓库内的 BlackHole 源码和配置，生成 `dist/TNTGo.driver`；`Scripts/build-app.sh` 把它放入 App 的 Resources。不要额外重签这个 bundle，以免改变 linker 签名形式。

### 原生触屏

主 App 的发布版和调试版都包含 macOS 27 的 DriverKit 原生触屏驱动。

```zsh
Scripts/build-app.sh debug
```

将 `dist/TNT Go.app` 复制到「应用程序」文件夹并从那里打开，再到「触屏」设置页安装、更新或停用驱动。启用驱动后，macOS 直接向应用分发 `.direct` 触摸。触控板报文由 dext 从 WindowServer 路径过滤并经其用户客户端（共享环）转发给本 App；dext 未启用时，触控板仍走 IOHIDManager 直读路径。手写笔通过独立的 USB HID 报告提供压感及倾角。

原生驱动启用后，点击「触屏 → 原生触屏手势」中的链接即可打开系统设置的「触控显示屏」。双指缩放由支持原生触摸的应用处理。

构建时优先关联 TNT go 的 `RTK FHD` 面板；其他面板或多屏环境可通过 `DISPLAY_UUID="显示器-UUID"` 显式指定，避免把直接触控关联到错误的显示器。

原生触屏开始时隐藏系统指针，全部触点抬起后继续保持隐藏；只有真实鼠标移动、系统触控板移动或 TNT go 触控板指针移动才恢复。停用驱动、设备断开和退出 App 会恢复指针。

### 调度中心和 App Exposé 的触屏操作

2026-12-02 在 macOS 27.3（26C5056a）和 DriverKit 0.1.0（构建 19）实测。用触屏三指上滑或键盘 `Control + ↑` 打开调度中心后，原生触摸无法选中窗口缩略图，鼠标可以。触屏三指下滑打开 App Exposé（当前 App 的窗口总览）后也会出现同样的问题。这两个界面都会显示目标屏幕大小的 WindowManager Exposé 遮罩（窗口层级 19）。TNT Go 根据遮罩识别这两个界面，将单指轻点和拖动直接发送给 `com.apple.WindowManager`。调度中心实测可以轻点选中窗口，也可以把窗口拖到另一个桌面，两种操作都没有闪现鼠标光标。App Exposé 实测三指下滑后可轻点切换窗口，鼠标光标也没有闪现。

macOS 更新后，在启用原生触屏的 TNT go 屏幕上复查：

1. 分别用触屏三指上滑和键盘 `Control + ↑` 打开调度中心。等动画结束后，轻点窗口缩略图，确认能切到该窗口，且没有出现鼠标光标。
2. 重新打开调度中心，用一根手指把窗口缩略图拖到顶部的另一个桌面。确认窗口跟手、抬手后已移到目标桌面，并且全程没有出现鼠标光标。随后移动真实鼠标，确认指针恢复。
3. 在同一个 App 打开两个窗口，分别用触屏三指下滑和键盘 `Control + ↓` 打开 App Exposé。等动画结束后轻点其中一个缩略图，确认能切到该窗口，且没有出现鼠标光标。
4. 如有变化，保留 DriverKit 扩展、退出 TNT Go 主 App，再用键盘打开对应界面，复测原生触屏轻点和调度中心拖动。如果仍需由主 App 补发鼠标事件，检查 `Sources/TNTGo/ExposeWindow.swift` 中的遮罩识别条件，以及 `EventPoster.swift` 中发给 WindowManager 的定向鼠标事件。

**面板优先，面板外保持原生直接触摸。** 驱动与 App 同时读取触屏 HID 报告。面板接管的触点及同次手势的剩余触点都留给面板处理。面板外的普通触摸由 macOS 处理，程序坞唤出也完全走原生触控。调度中心和 App Exposé 仍由 App 补充鼠标事件。相关测试位于 `Tests/TNTCoreTests/TouchRoutingTests.swift`。

后台全局隐藏通过 SkyLight 的私有 `SetsCursorInBackground` 连接属性实现，并在原生触摸期间限频重新断言，防止系统触控模拟重新显示指针。该实现与 `displayUUID` 均依赖系统私有行为，后续 macOS 更新可能需要调整。

无付费开发者账号的本机实验需要临时关闭 SIP、执行 `sudo systemextensionsctl developer on`，并在系统设置中批准驱动扩展。显示器关联使用私有 `displayUUID`，构建时写入目标显示器 UUID。详细验证记录见 [Experiments/DriverKitTouch/README.md](../Experiments/DriverKitTouch/README.md)。

## 签名

默认使用 ad-hoc 签名，其 Designated Requirement 是二进制 cdhash。**重新构建后可能需要重新授予辅助功能和输入监控权限。** 可以通过 `TNTGO_SIGN_IDENTITY="签名身份名称" Scripts/build-app.sh release` 使用固定签名；当前公开开发者版会使用本机自签名，若以后具备开发者账号并需要 Apple 的系统信任，再改用 Developer ID。

没有开发者证书时，可运行 `Scripts/setup-local-signing.sh` 创建仅用于本机构建的 `TNT go Local Development` 自签名身份。脚本本身不会设置系统信任或修改 Gatekeeper；首次从 ad-hoc 切换到该身份时需要重新授权，后续使用同一身份的构建则无需因 cdhash 变化而重复授权。

软件音量驱动在 App 构建时直接从源码生成，不使用官方预制二进制，也不需要用户另行准备 Developer ID。

## 发布与更新

发布新版时，递增 `Scripts/build-app.sh` 中的 `VERSION`，提交后推送对应版本标签。GitHub Actions 自动完成测试、开发者签名、DMG 打包、Sparkle 更新签名及 GitHub Release 发布，不调用 Apple 公证。发布机与首次启动说明见 [GitHub Release 与开发者版发布](Notarization.md)。

生成更新使用发布机钥匙串中账号为 `dev.tntgo.mac` 的 Sparkle Ed25519 密钥。迁移发布机时须安全迁移同一密钥，以便已安装的客户端继续验证新版。
