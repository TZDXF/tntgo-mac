# TNT go for macOS

为 Smartisan TNT go 有线版编写的 macOS 用户态输入驱动。当前设备标识为
`deltainno Smartisan TNT go`，USB VID/PID 为 `31CE:5101`。

显示、摄像头和音频由 macOS 驱动处理。TNT go 提供 DriverKit 原生触屏驱动，
并处理触控板 HID 报告及实体键盘 Fn 快捷键。

本项目通过独立的 macOS App 分发，不再通过 Mac App Store 发布。App 随附基于 BlackHole 的音频驱动，可在设备设置中安装。

## GitHub 版本与更新

手动安装时，从 GitHub Releases 下载 DMG，打开后将 `TNT Go.app` 拖到「应用程序」。已安装的用户可在「设置 → 关于」查看版本、检查更新，以及调整后台检查和自动安装选项。Sparkle 会验证更新签名。[GitHub Releases](https://github.com/TZDXF/tntgo-mac/releases)

发布新版时，递增 `Scripts/build-app.sh` 中的 `VERSION`，提交后推送对应版本标签。GitHub Actions 自动完成测试、签名、公证及 GitHub Release 发布。首次使用需[配置发布机和 Apple 公证凭据](Docs/Notarization.md)。

生成更新使用发布机钥匙串中账号为 `dev.tntgo.mac` 的 Sparkle Ed25519 密钥。迁移发布机时须安全迁移同一密钥，以便已安装的客户端继续验证新版。

## 当前功能

- 菜单栏常驻 App、设备状态、权限检测、自动重试和热插拔处理。
- TNT go 实体键盘 Fn 快捷键：Esc 返回、F1 Spotlight、F2 切换应用、语音键系统听写、F7–F9 音量、F12 截图。
- 在设置页与菜单栏显示 TNT go 电量和充电状态，每 30 秒刷新。
- 原生 UVC 摄像头与 USB 麦克风检测、相机预览、麦克风实时电平和权限入口。
- 使用 BlackHole v0.7.1 源码构建的 **TNT Go** 虚拟声卡：系统默认输出可指向
  TNT Go，音量和静音在虚拟设备层作用于采样数据，再由 App 把回环音频写到
  TNT go 物理 USB 扬声器。原 BlackHole 2ch 会在安装时被替换移除。
- TNT Go 不创建虚拟输入设备，软件音量不需要麦克风权限；系统麦克风使用物理 USB 输入。
- macOS 27 的 DriverKit 将触屏关联到 TNT go 显示器，由 macOS 向支持的应用分发 `.direct` 触摸。
- 触摸时隐藏指针，移动鼠标或触控板可恢复。可开启触摸提示，在指尖显示圆点。
- 悬浮虚拟触控原点：默认位于屏幕右下角并保留边距，从原点拖动控制指针，支持
  单击、双击、长按、双击移动划选和长按移动划选。原地长按 5 秒可拖动原点并保存位置。
- 悬浮虚拟键盘：调用 macOS 辅助功能键盘（系统级虚拟键盘），支持系统布局和输入法；
  键盘显示在 TNT go 触屏上，自动弹出时会移动到聚焦输入框附近。
- Windows Precision Touchpad 风格：移动、轻点、双指右键、右下角物理右键。
- 应用内直接扫描、配对并连接 `Smartisan Pencil` 蓝牙手写笔，不依赖系统蓝牙列表；连接后订阅 GATT 特征、读取标准电量并显示原始通知/RFCOMM 报文。
- 解析触屏接口的笔报告 `45`：4096 级压感、笔尖/悬停状态、X/Y 倾角与坐标，并输出带压力和倾角字段的 macOS Tablet 鼠标事件。
- 独立识别笔身按钮与顶端按钮：两者均支持单击、双击，顶端按钮另支持长按；可绑定右键菜单、截图、Spotlight 或调度中心。默认不执行动作，已配对的笔会在启动和断线后自动重连。
- 双指惯性滚动/捏合、三指应用操作、三指轻点 Spotlight、四指桌面与通知中心。
- 指针/滚动速度、独立的触控原点速度、触控板反转滚动、轻点点击、手势开关和登录时启动。
- 独立 `tntgo-probe` 原始报告诊断工具。

### 系统限制

触屏通过 DriverKit 向支持的应用分发 AppKit `.direct` 触摸。触控板捏合缩放使用隔离的
私有 Quartz/IOHID 事件字段，未来 macOS 更新可能要求调整。部分设备快捷键和手势
通过 System Events 发送系统快捷键，首次使用可能额外请求“自动化”权限。

## 实体键盘 Fn 快捷键

Fn 键单击会切换指示灯和报告模式：灯亮时需要按住 Fn，并发送标准 F1–F12 usage；
灯灭时直接按功能键，发送专用功能 usage。例如灯灭时的截图键发送 Print Screen
`0x46`，多任务键发送左 GUI（在 macOS 中对应 Command）加 Tab。开启“键盘 → TNT go
实体键盘 → 启用 Fn 快捷键”后，应用只读取 `31CE:5101` 的键盘复合接口，再把已确认的
专用键值转换为 macOS 动作：

| 键 | macOS 行为 |
| --- | --- |
| Esc | 灯灭 `0xA5`：返回（Command-[）；灯亮单击 `0x29`：标准 Esc。灯亮 Fn+Esc 与单击报告相同，无法单独区分 |
| F1（应用列表图标，灯灭 `0xA6` / 灯亮 Fn+F1 `0x3A`） | Spotlight |
| F2（多任务图标，灯灭 `0xA7` / 灯亮 Fn+F2 `0x3B`） | Command-Tab 应用切换 |
| 语音键（`0xAC`） | macOS 听写；单击切换或按住说话、松手结束 |
| F7 / F8 / F9 | 灯灭直接按或灯亮 Fn 组合：静音 / 降低音量 / 提高音量；灯亮单按：标准 F7 / F8 / F9 |
| F10 / F11 | 不做快捷键映射：灯灭时直接按可由 macOS 原生调整亮度；灯亮时 Fn+F10/F11 为标准 F10/F11 |
| F12（截图图标） | 灯灭 `0x46`：按设置执行全屏、窗口或区域截图；灯亮 `0x45`：标准 F12 |

使用语音键前，请在“系统设置 → 键盘 → 听写”中启用听写，并按系统提示授予麦克风权限。
听写使用系统当前选择的输入设备，TNT go 的 USB 麦克风可继续由 macOS 原生驱动。
“键盘 → TNT go 实体键盘 → 语音键按住说话”可切换操作方式：关闭时按一下开始、
再按一下结束；开启时按住说话、松手结束。按住期间断连或关闭快捷键也会发送结束动作。

“键盘 → 快捷键 → F12 截图操作”可选择全屏（`⇧⌘3`）、窗口（`⇧⌘4` 后按空格）或
区域（`⇧⌘4`）截图。该方式同时用于手写笔按钮绑定的“截图”动作，选择会被保存。

应用优先尝试独占键盘，此时普通字母、数字、F 键、修饰键、Caps Lock 和长按重复均由
应用继续转发。当前 macOS 若返回 `kIOReturnNotPrivileged`，则自动使用非独占兼容模式：
普通输入和音量继续由 macOS 原生处理，只合成系统未支持的 Fn 动作。Command-Tab 等
标准组合键不会额外触发其他动作。灯灭时的原生亮度控制也不会被重复合成。

F3–F6 因官方键帽没有功能图标而不绑定动作，F10/F11 及灯亮时的 F12 也保留标准功能键行为。键盘不上报
Fn 是否正在按住，因此开启快捷键后，F1/F2 的 Fn 组合优先执行图标功能；Esc 则通过 `0xA5/0x29` 区分灯灭返回和灯亮
单击。需要标准 F 键时关闭“Fn 快捷键”。设备断开、关闭开关或撤销权限时会释放所有
已转发按键。

快捷键转换需要输入监控与辅助功能权限；未授权时自动退回 macOS 原生键盘。两种模式
都不会影响 Mac 自带键盘及其他外接键盘。报告只在内存中即时转换，不记录、保存或
上传输入内容。

## 摄像头与麦克风

TNT go 的摄像头和麦克风使用标准协议，macOS 会直接驱动，**无需安装额外的视频或
音频驱动**。当前识别到的设备为：

| 功能 | 系统设备 | 硬件/协议 |
| --- | --- | --- |
| 摄像头 | `ICT Camera` | USB `0BDA:0567`，UVC，最高 2592×1944 |
| 麦克风 | `Smartisan TNT go` | USB 音频输入，双声道，48 kHz |

在 FaceTime、会议软件或其他支持音视频输入的 App 中直接选择上述设备即可。本应用
不会改变其他 App 的设备选择，也不会把摄像头或麦克风独占为虚拟设备。

设置的“摄像头与麦克风”区域会显示连接状态。点击“测试摄像头与麦克风”后，可以
手动开启相机预览和麦克风实时电平；首次使用需要分别授予摄像头和麦克风权限。
只有测试期间才会采集，关闭面板即停止，不保存或上传音视频，也不回放麦克风声音。

系统默认音频输入始终使用 `Smartisan TNT go` 物理 USB 麦克风。软件音量需要读取
TNT Go 的输出共享环音频；回环数据只在本机实时转发，
不保存或上传，也不采集物理麦克风内容。

## TNT go 软件音量

TNT go 的 USB 扬声器只声明静音、不声明音量，且实测其静音命令不会真正停止播放。
当前版本使用 **BlackHole v0.7.1 的 GPLv3 源码**构建产品专用的 **TNT Go** 虚拟声卡：

- `Audio/TNTGoBlackHole/Config.h` 在编译期设置 `kDevice_Name="TNT Go"`、
  `kDriver_Name="TNTGo"` 和独立 bundle ID，因此设备 UID 为 `TNTGo_UID`，系统中显示
  “TNT Go”，不是运行时聚合别名。修改方式与 BlackHole 官方“Renaming BlackHole”指南一致。
- 驱动只公开两声道输出及真实音量、静音属性，系统音量 UI、媒体键和 App 滑块读写
  同一份状态。混合后的 PCM 在 WriteMix 阶段按增益处理并写入私有共享环，App 再把
  共享环音频实时写到 TNT go USB 扬声器，不打开 AUHAL 输入单元。
- 安装时使用 `TNTGo.driver` 替换旧 `BlackHole2ch.driver`，因此原 BlackHole 2ch 不再出现在
  设备列表中。`TNTGoVirtualAudio.driver` 和 `TNTGoSoftwareVolume.driver` 也会一并清理。
- 不创建虚拟麦克风，也不需要麦克风权限。软件音量只读取驱动共享环，不采集任何
  音频输入；物理 USB 麦克风继续供其他 App 使用。

`Scripts/build-blackhole.sh` 直接编译仓库内的 BlackHole 源码和配置，生成
`dist/TNTGo.driver`；`Scripts/build-app.sh` 把它放入 App 的 Resources。点击“安装 TNT Go 驱动”
后不需要联网，管理员授权会把驱动复制到 `/Library/Audio/Plug-Ins/HAL/TNTGo.driver` 并重启
`coreaudiod`。不要额外重签这个 bundle，以免改变 linker 签名形式。

点击“启用软件音量”后，系统默认输出切到 TNT Go，无需授予麦克风权限。启用前先建立完整回环链路，失败时不修改
默认输出。共享环若因音频服务尚未就绪而创建失败，驱动会在首个输出客户端启动 IO 时重试；
回环不可用时 App 也会回退物理扬声器，避免停在无声虚拟输出。停用、退出 App、物理扬声器
拔出或卸载驱动时，默认输出回退到 TNT go 物理扬声器；物理扬声器不在时回退到 Mac 内置
扬声器。从未启用软件音量时，启动或退出 App 不会修改系统默认输出。菜单栏图标菜单不显示
音频控件，这些操作只保留在设置页。

“卸载驱动…”会先切回物理输出，再删除 TNT Go 和旧驱动。手工清理前请先切回物理输出：

```zsh
sudo rm -rf /Library/Audio/Plug-Ins/HAL/TNTGo.driver \
  /Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver \
  /Library/Audio/Plug-Ins/HAL/TNTGoVirtualAudio.driver \
  /Library/Audio/Plug-Ins/HAL/TNTGoSoftwareVolume.driver
sudo killall coreaudiod
```

BlackHole 源码按 GPL v3 提供，完整许可证随源码和驱动分发。定制版本不使用 BlackHole
图标，也不把官方未修改二进制打包进 App；详见 `THIRD_PARTY_NOTICES.md`。

## 电池电量

应用通过 TNT go 的 USB CDC 串口以 115200 波特率读取 `+BATCG` 报告。正电流表示正在充电，
负电流表示正在放电，零电流表示未充电。
只打开 VID/PID 匹配的 TNT go 串口，不需要输入监控权限，不保存串口内容。电量每 30 秒
刷新；设备拔出后自动移除菜单栏百分比。

## 手势模型

触屏手势在 macOS「触控显示屏」设置中管理。以下说明适用于 TNT go 触控板和悬浮面板。

### 触控板

触控板手势按 MacBook（无 Force Touch 的传统多点触控板）对齐，可在「触控板」设置中调整。

| 输入 | 行为 |
| --- | --- |
| 单指移动 / 轻点 / 双击 / 三击 | 指针移动 / 左键单击 / 双击 / 三击（`clickState = 3`） |
| 双击后按住并移动 | 左键拖拽，抬起后释放；第二次轻点直接抬起仍为双击 |
| 双指轻点 / 右下角物理按压 | 右键 |
| 双指滚动 / 捏合 | 惯性滚动 / 缩放（捏合以两指间距为准） |
| 双指双击（默认关） | 智能缩放；合成字段未经真机验证，验证通过前不启用，见下 |
| 双指旋转（默认关，**很可能无效**） | 预览/照片旋转；`CGEventField 115` 在本机 round-trip 读回 0.0，真机上大概率不生效，见下 |
| 滚动轴向锁定（默认关） | 最近几帧明显单方向的滑动只生效该轴 |
| 双指快速横滑（默认开，可关） | 切换桌面/全屏应用；慢速移动仍为横向滚动。跟随手指方向，不受自然滚动反转影响 |
| 双指从右缘向左轻扫（默认开，可关） | 通知中心；接触必须起始于触控板右缘判定带 |
| 三指上滑 | 调度中心（Ctrl+↑） |
| 三指下滑 | App Exposé（Ctrl+↓） |
| 三指左右滑 | 切换桌面/全屏应用（Ctrl+←/→），不再绑定 Cmd+Tab |
| 三指轻点（默认关，可绑 Spotlight） | macOS 的「查找/数据检测器」没有公开触发方式，默认不绑定 |
| 三指拖移（默认关，可开） | 与 macOS 辅助功能一致：三指落地即按下左键并跟手，开启后三指轻扫族整体让位 |
| 四指上滑 / 左右滑 | 调度中心 / 切换桌面（左右滑是超出 MacBook 的保留便利项） |
| 四指捏合 / 张开 | 启动台 / 显示桌面 |
| 四指轻点（默认关，可绑通知中心） | MacBook 没有这个手势，默认不绑定 |

系统动作通过快捷键模拟：调度中心 Ctrl+↑、App Exposé Ctrl+↓、切换桌面 Ctrl+←/→、
Spotlight Cmd+Space、通知中心走 ControlCenter 菜单；启动台没有快捷键，直接打开
`com.apple.launchpad.launcher`（因此无法像 MacBook 那样再次捏合关闭）。

**与 MacBook 的差异（无法实现或未验证）：**

- 「查找/数据检测器」（三指轻点）无公开触发方式；设置页可改绑 Spotlight。
- Force Click 与触觉反馈依赖硬件，无法提供；掌部误触抑制只有时长/位移阈值近似。
- 双指旋转的合成字段（`CGEventField 115`）在本机 round-trip 读回 0.0，已确认无效。
- 智能缩放（双指双击）与网页翻页（NSEvent swipe 合成）依赖同类未验证字段；
  运行 `tntgo-probe --gesture-fields` 可重复验证（round-trip + 投递实测），结论
  记录在此处。默认两者都不启用。
- 指针加速与滚动惯性为自实现近似曲线，非 Apple 原曲线。

### 虚拟触控板与虚拟键盘

悬浮触控原点是常驻置顶的无边框悬浮窗（popUpMenu 层级，盖过聚焦搜索等系统浮层和
应用模态窗，不会被遮挡），可在菜单栏和设置页开关，也可以在设置页恢复默认位置。
原点的位置会被保存。触控原点固定尺寸，默认位于目标显示器右下角，右侧保留 48 pt、
底部保留 88 pt 间隔。原点由 TNT go 触屏驱动。窗口设置了原生触摸拦截，HID 报告负责
实际触屏操作，AppKit 的 `NSTouch` 只在面板内吞掉，避免原生触屏驱动把同一触点再次
投递给下层 App。

| 操作 | 效果 |
| --- | --- |
| 从原点或其周围开始拖动 | 原点移到手指起点，按相对位移移动指针，抬手后回原位 |
| 轻点 | 单击左键 |
| 连续两次轻点 | 双击左键 |
| 连续三次轻点 | 三击左键（发送 `clickState = 3`） |
| 原点单指按住或移动时，第二根手指点按 | 触发鼠标右键；第二指抬起后可再次点按 |
| 第二次点住后移动 | 按住左键划选或拖动窗口，使用普通拖拽鼠标状态；第二次轻点直接抬起仍为双击 |
| 原地长按 | 按住左键，抬起释放 |
| 长按后移动 | 按住左键划选，抬起结束 |
| 原地长按 5 秒后拖动 | 圆环变成橙色虚线，释放左键并调整触控原点位置，抬手保存 |

触控原点直径为 88 pt，圆环外另有 44 pt 的圆形抓取范围；从该范围内开始接触时，
原点会居中移动到触点，普通手势抬手后回到原来的悬浮位置。接触时圆环变亮；长按或双击移动
进入划选后，圆环和中心点使用系统强调色，明确提示左键正在保持。中心小点随手指方向
偏移，并限制在圆环内部，抬手后回到中心。长按由定时器驱动，手指静止、触屏不再上报
新坐标时也能正常触发。

触控原点显示时，原点外的触屏操作保持正常：仍可点击、拖动、滚动、使用系统触摸手势。
触点落在原点命中范围内时由原点接管，不会穿透到下层 App。

原生触屏连接后才会显示悬浮触控原点，断开后自动隐藏，重新连接时恢复之前的显示状态。
App 与驱动共享触屏报告。触控原点启用时，驱动会把原点接管的手势留给 App 处理，直到
所有手指抬起。从触控原点移动指针时，抬手后指针会留在当前位置。

“通用 → 悬浮触控原点”中的“触控原点速度”可独立调节移动速度，范围为 0.2×–3.0×，
默认 1.0×，与实体触控板指针速度独立，并会保存到下次启动。

#### 系统虚拟键盘（辅助功能键盘）

虚拟键盘不再由本应用绘制，而是调用 macOS 的**辅助功能键盘**（Accessibility
Keyboard，进程 `com.apple.AssistiveControl`）。菜单栏和设置页的“虚拟键盘”开关
直接显示、隐藏这个系统面板：

- 打开开关时，应用把 `com.apple.universalaccess` 的 `virtualKeyboardOnOff` 置为
  `true`，并重启 `com.apple.AssistiveControl` agent，系统键盘随后出现。
- 关闭开关时置为 `false` 并重启 agent；正常退出应用时也会关闭，避免键盘留在屏幕上。
- 该开关就是系统设置里的“辅助功能 → 键盘 → 辅助功能键盘”，属于系统级设置。
- 键盘使用当前 macOS 键盘布局和输入法，支持系统自带的预测、候选词、表情符号、
  修饰键和各语言布局；应用不再维护自绘键位表，也不合成按键事件。
- 键盘面板通过辅助功能 API 定位：自动弹出时，应用把面板移到 TNT go 触屏所在
  显示器、聚焦输入框的下方；下方放不下就放到上方，并保持在屏幕内。手动打开时
  放在该显示器底部的默认位置。
- 触点由 TNT go 原生驱动直接交给 WindowServer，因此系统键盘的按键可以被触屏点击。
  应用不会把键盘区域登记为自绘面板，否则驱动会把那里的触点从系统触摸流中扣下来。
- 系统键盘也不会放进屏幕最底部 6% 的 Dock 呼出保留带；否则落在那一带的触点会被
  驱动保留给 Dock 手势，键盘底排就收不到点击。

自动弹出的定位算法仍按系统面板的自然尺寸 **598×280 pt** 计算：优先输入框下方，
其次上方，必要时等比缩小到 180 pt 高，最后才接受遮挡。缩小的尺寸只属于本次聚焦；
下次显示时按新的输入框位置重新计算。

**与自绘键盘的区别**：长按变体、⇧ 手势、数字/符号层、中/英键、修饰键粘滞状态
都由 macOS 自己处理；应用只负责显示、隐藏和位置。因此不再提供 iPhone 风格 26 键
布局，也没有应用内的键盘拖动/缩放操作。键盘外观和大小由系统决定（默认约
598×280 pt），可以在系统“辅助功能键盘”的面板编辑器里调整。

#### 聚焦输入框时自动弹出

设置页可以打开「聚焦输入框时自动显示」：前台 App 有文本输入框获得焦点时，系统
键盘会自动出现，并放到输入框下方；下方放不下就放上方，水平居中对齐，整体收敛在
触屏显示器内，不会跨屏，也不会盖住输入框本身。另有「失焦后自动隐藏」。

**两侧都放不下时先缩小、再考虑遮挡。** 定位算法按可用高度等比缩小键盘，收缩下限为
`AutoKeyboardPlacement.shrinkFloorHeight = 180 pt`（与系统面板自己的最小高度一致）。
遮住输入框比按键偏小更糟；只有连 180 pt 都放不下时才接受遮挡，设置页会明确提示。
屏幕比缩放下限还窄时宽度优先，宁可矮于 180 pt，也不允许横向溢出。

**需要辅助功能权限。** 焦点检测通过 `AXFocusedUIElement` 读取控件的 **role、
subrole 和 frame**，用来判断它是否接受文本输入以及把键盘放在哪里；**不读取控件
的值、文本或选中内容**，因此这不是键盘记录。AX 调用在后台队列执行并设置了
250 ms 消息超时，主线程只接收结果，不会因为某个 App 卡住而拖住面板。系统键盘的
位置也通过同一个辅助功能 API 设置，因此自动定位同样需要这项权限。

**没有权限时的降级**：自动弹出不生效，设置页会显示提示；手动开关仍可显示、隐藏
系统键盘，但位置由系统决定（通常出现在鼠标指针所在的显示器）。授予权限后下一次
刷新（2 秒）会自动开始工作。

**焦点身份用元素句柄，不用几何**：判断「还是不是同一个输入框」靠 `AXUIElement` 的
`pid + role + CFHash` 身份，而不是 frame 相等。滚动会让 frame 位移几 pt，几何比较
会把同一字段误判成新字段（键盘被反复拉起）；反过来两个不同控件在同一位置也会被
几何误判成同一个。取不到身份时一律**保守视为同一字段**，因为错误重弹的代价大于
维持现状。

**「有键盘」的口径与按设备放行**：内置键盘不计入，TNT go 自身的复合键盘接口也不
计入，只有外接 USB / 蓝牙实体键盘存在时才不自动弹出（按 IORegistry 的
Generic Desktop usage page `0x01` / usage `0x06` 枚举，只看设备是否在，不打开
设备、不读按键）。**接收器还在、键盘已关机是常见状态，系统无法区分**，所以设置页
提供「忽略外接键盘检查」开关和**当前外接实体键盘列表**（默认关闭、选择持久化、
切换即时生效）：打开后只忽略列表中勾选的键盘，未勾选的实体键盘仍会阻止自动弹出。
列表只显示当前连接的外接设备，按 VID/PID 记住选择，重新连接后仍然有效。被拦住时
状态文案会列出**具体设备名与 VID:PID**
（例如 `8BitDo Retro Keyboard Receiver (0x2DC8:0x5201)`），方便用户判断要不要放行。
系统键盘的尺寸由系统面板决定，应用只改变它的位置。

**手动优先**：手动关掉键盘后，本次聚焦不再自动弹出，直到焦点离开该输入框；
手动打开的键盘不会被自动逻辑立刻覆盖，直到焦点移动到别的控件。系统键盘如果被
用户拖动，下一次自动定位会把它重新放回输入框附近。

焦点检测用轻量轮询（`AutoKeyboardCoordinator.pollInterval = 0.5` 秒）而不是
`AXObserver`：观察者需要按应用注册、并在前台 App 切换/退出/崩溃后重新挂载，
维护成本明显高于收益；轮询只在功能开启时运行，单次一次 AX 往返，且前台应用切换
时会立即补一次，不必等满一个周期。定位算法在
`Sources/TNTCore/Virtual/AutoKeyboardPlacement.swift`，状态机在
`AutoKeyboardTrigger.swift`，状态文案与判定在 `AutoKeyboardStatus.swift`，键盘
存在性判定在 `ExternalKeyboardPresence.swift`，系统键盘的显示/定位在
`Sources/TNTGo/Virtual/SystemKeyboardController.swift`，都有单元测试或实机验证。

**小尺寸下的可点性（已知限制）**：系统键盘缩到 180 pt 高时按键也会变小，但缩放和
最小尺寸由 macOS 决定，应用不再提供底部拖拽放大。需要更大触控目标时应调整系统
辅助功能键盘的面板大小；自动弹出仍优先保证不遮挡输入框。

#### 9 键输入的系统限制

**本版本不提供 9 键（T9）输入法。** 9 键输入依赖输入法自身的候选词与按键
映射，而 macOS 自带的简体中文输入法只提供拼音、双拼、笔画和五笔四种模式
（`/System/Library/Input Methods/SCIM.app` 的 `ComponentInputModeDict` 只列出
`SCIM.ITABC`、`SCIM.Shuangpin`、`SCIM.WBH`、`SCIM.WBX`，系统输入源列表里也没有
9 键模式），不存在可以被虚拟键盘驱动的 9 键输入模式。用九宫格按键向拼音输入法
发送数字只会得到数字本身，无法产生候选词。系统辅助功能键盘提供的是系统当前布局
（Mac ANSI 等），本应用不另外提供 9 键布局。

## 运行

构建产物位于：

```text
dist/TNT Go.app
```

首次运行需要在“系统设置 → 隐私与安全性”中允许：

1. **辅助功能**：发送指针、点击、拖动、滚动和手势事件。
2. **输入监控**：读取触控板与键盘共用的 HID 接口。

仅在使用音视频测试时，系统才会按需请求：

3. **蓝牙**：应用直接搜索并连接 `Smartisan Pencil`。
4. **摄像头**：显示 TNT go 相机预览。
5. **麦克风**：显示 TNT go 麦克风输入电平。

摄像头、麦克风与蓝牙权限不影响触屏、触控板，也不影响其他 App 使用这些设备。

## Smartisan Pencil

TNT go 的手写笔通过 USB 触屏 HID 上报 4096 级压力和倾角，蓝牙则负责电量与两颗
物理笔键事件。按住笔身按钮并用笔尖点击屏幕会执行右键；其短按和长按蓝牙报文相同，
因此只提供单击和双击。笔身和顶端按钮的双击分别由 `2088:80/91` 识别，顶端按钮另有
`2088:93/94` 长按开始和结束事件。macOS 系统蓝牙列表可能不会显示使用私有 GATT 或厂商协议的 LE 外设，因此
应用在“手写笔”页提供独立的双模搜索，不依赖系统列表：

1. 将笔与手机、Windows 等当前已连接的设备断开。
2. 唤醒笔并让它进入配对状态，靠近 Mac。
3. 在 TNT go 设置中打开“手写笔”，点击“搜索手写笔”。
4. 发现设备后连接；若经典蓝牙要求数字确认或 PIN，在页面内完成。

连接后应用会枚举并订阅全部 GATT 特征，在“手写笔电池”中显示电量和充电状态。

标准 Battery Service 只提供电量，不提供充电标志。应用依据厂商特征 `2090` 的周期
上报判断充电状态：充电时手写笔会出现 `20` 后持续上报 `21`，拔线后停止上报。收到
这些报告时显示“正在充电”；连接后或最后一次报告超过 30 秒没有心跳时显示“未充电”；
蓝牙断连时显示“状态未知”。该判断依赖已经验证过的厂商心跳，并不是 Bluetooth 标准
充电状态。

在“手写笔”页可独立启用笔输入，即使关闭“原生直接触控”，笔尖仍可通过 TNT go 的
USB 触屏接口工作。应用将 Report `45` 转换为带压力、倾角和 Tablet 子类型的鼠标事件，
使支持 `NSEvent.pressure` 的绘画和批注 App 能收到 0–1 的笔压。设置页的画板会随笔压
改变笔迹粗细。

应用处理触控板报告 `2` 和相对鼠标报告 `10`。开启 Fn 快捷键后，还在内存中处理
键盘报告 `1` 与 Consumer Control 报告 `9`，不保存或上传键盘输入；关闭时 macOS
直接处理这两类报告。添加输入监控后，按系统提示退出并重新打开 App。

在 macOS 27.2.1 上，Apple 原生 HID 驱动处理这些接口时，可能把其他鼠标的移动
也标记为 `otherMouseDragged`，导致菜单栏 hover 失效。Dext 接管复合输入与触屏
接口，在 WindowServer 前过滤报告 `2` 和 `10`，主 App 仍从原始 HID 接口接收并
转换它们；键盘报告不变。

Dext 14 默认设置 `displayUUID`，向支持的应用提供原生直接触控。已知的系统行为是
显示器关联可能让菜单栏电池 Help Tag 在鼠标移走后残留；`PointerHoverRepair` 只能把
误标的 `otherMouseDragged` 改写回 `mouseMoved`，不能解决 Help Tag 残留。该过滤只
改写没有点击序列和按键压力、且只读监听器确认没有按键按下的悬停事件；过滤 Tap 不
监听 down/up，因此不会干扰双击序列。启用驱动扩展后，应保持主 App 运行以使用
触控板和相对鼠标输入。

## 构建与测试

需要完整 Xcode。构建脚本会优先使用 `/Applications/Xcode.app`，不修改全局
`xcode-select` 设置。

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

真机验证时，先安装并启用软件音量，确认系统设备名为 TNT Go、原 BlackHole 2ch 已消失，
再播放短音频，检查系统音量和静音是否生效、默认麦克风是否仍为 TNT go，以及停用后输出
是否回到物理扬声器。

也可以直接用 Xcode 打开 `Package.swift`。

### 原生触屏

主 App 的发布版和调试版都包含 macOS 27 的 DriverKit 原生触屏驱动。

```zsh
Scripts/build-app.sh debug
```

将 `dist/TNT Go.app` 复制到「应用程序」文件夹并从那里打开，再到「触屏」设置页安装、
更新或停用驱动。启用驱动后，macOS 直接向应用分发 `.direct` 触摸。触控板报文由
dext 从 WindowServer 路径过滤并经其用户客户端（共享环）转发给本 App；dext 未启用时，
触控板仍走 IOHIDManager 直读路径。手写笔通过独立的 USB HID 报告提供压感及倾角。

原生驱动启用后，点击「触屏 → 原生触屏手势」中的链接即可打开系统设置的「触控显示屏」。双指缩放由支持原生触摸的应用处理。

构建时优先关联 TNT go 的 `RTK FHD` 面板；其他面板或多屏环境可通过
`DISPLAY_UUID="显示器-UUID"` 显式指定，避免把直接触控关联到错误的显示器。

原生触屏开始时隐藏系统指针，全部触点抬起后继续保持隐藏；只有真实鼠标移动、
系统触控板移动或 TNT go 触控板指针移动才恢复。停用驱动、设备断开和退出 App 会恢复指针。

#### 调度中心和 App Exposé 的触屏操作

2026-12-02 在 macOS 27.3（26C5056a）和 DriverKit 0.1.0（构建 19）实测。用触屏三指
上滑或键盘 `Control + ↑` 打开调度中心后，原生触摸无法选中窗口缩略图，鼠标可以。
触屏三指下滑打开 App Exposé（当前 App 的窗口总览）后也会出现同样的问题。
这两个界面都会显示目标屏幕大小的 WindowManager Exposé 遮罩（窗口层级 19）。
TNT Go 根据遮罩识别这两个界面，将单指轻点和拖动直接发送给 `com.apple.WindowManager`。
调度中心实测可以轻点选中窗口，也可以把窗口拖到另一个桌面，两种操作都没有闪现鼠标光标。
App Exposé 实测三指下滑后可轻点切换窗口，鼠标光标也没有闪现。

macOS 更新后，在启用原生触屏的 TNT go 屏幕上复查：

1. 分别用触屏三指上滑和键盘 `Control + ↑` 打开调度中心。等动画结束后，轻点窗口
   缩略图，确认能切到该窗口，且没有出现鼠标光标。
2. 重新打开调度中心，用一根手指把窗口缩略图拖到顶部的另一个桌面。确认窗口跟手、
   抬手后已移到目标桌面，并且全程没有出现鼠标光标。随后移动真实鼠标，确认指针恢复。
3. 在同一个 App 打开两个窗口，分别用触屏三指下滑和键盘 `Control + ↓` 打开 App Exposé。
   等动画结束后轻点其中一个缩略图，确认能切到该窗口，且没有出现鼠标光标。
4. 如有变化，保留 DriverKit 扩展、退出 TNT Go 主 App，再用键盘打开对应界面，复测原生
   触屏轻点和调度中心拖动。如果仍需由主 App 补发鼠标事件，检查 `Sources/TNTGo/ExposeWindow.swift`
   中的遮罩识别条件，以及 `EventPoster.swift` 中发给 WindowManager 的定向鼠标事件。

**面板优先，面板外保持原生直接触摸。** 驱动与 App 同时读取触屏 HID 报告。面板
接管的触点及同次手势的剩余触点都留给面板处理。面板外的普通触摸由 macOS 处理；
调度中心、App Exposé 和 Dock 底边由 App 补充鼠标事件。设备屏幕为 1080×720 时，
自动弹出的键盘底排会落在 Dock 边缘带内，路由器会把该区域的键盘触点留给面板。相关
测试位于 `Tests/TNTCoreTests/TouchRoutingTests.swift`。

后台全局隐藏通过 SkyLight 的私有 `SetsCursorInBackground` 连接属性实现，并在
原生触摸期间限频重新断言，防止系统触控模拟重新显示指针。该实现与 `displayUUID`
均依赖系统私有行为，后续 macOS 更新可能需要调整。

无付费开发者账号的本机实验需要临时关闭 SIP、执行
`sudo systemextensionsctl developer on`，并在系统设置中批准驱动扩展。显示器关联
使用私有 `displayUUID`，构建时写入目标显示器 UUID。详细验证记录见
`Experiments/DriverKitTouch/README.md`。

默认使用 ad-hoc 签名，其 Designated Requirement 是二进制 cdhash。**重新构建后
可能需要重新授予辅助功能和输入监控权限。** 可以通过
`TNTGO_SIGN_IDENTITY="签名身份名称" Scripts/build-app.sh release` 使用固定签名；
分发版本应使用 Apple Development 或 Developer ID。

没有开发者证书时，可运行 `Scripts/setup-local-signing.sh` 创建仅用于本机构建的
`TNT go Local Development` 自签名身份。脚本本身不会设置系统信任或修改 Gatekeeper；
首次从 ad-hoc 切换到该身份时需要重新授权，后续使用同一身份的构建则无需因
cdhash 变化而重复授权。

软件音量驱动在 App 构建时直接从源码生成，不使用官方预制二进制，也不需要用户另行准备
Developer ID。若安装后只有“虚拟设备未加载”，可用
`log show --last 5m --info --debug | grep TNTGo` 检查驱动加载日志。

## 协议摘要

| 接口 | 报告 | 用途 |
| --- | --- | --- |
| Digitizer `0x0D/0x04` | `43`，54 字节 | 10 点触屏，每触点 5 字节，坐标范围 2160×1440 |
| Digitizer `0x0D/0x04` | `45`，11 字节 | 手写笔，12 位压力、笔尖/悬停、X/Y 倾角、坐标与扫描时间 |
| BLE 特征 `2288` | 20 字节 | 笔身按钮 `01`、顶端按钮 `03` 及全零释放报告；`2088` 提供顶端按钮辅助事件 |
| BLE 特征 `2090` | 1 字节 | 充电心跳，插线时先 `20` 后持续 `21`；连接期间停止上报表示拔线 |
| 键盘复合接口 `0x01/0x06` | `1`，8 字节 | Boot Keyboard，Fn 快捷键关闭时由 macOS 原生处理 |
| 键盘复合接口 `0x01/0x06` | `2`，8 字节 | 触控板单触点，多个报告组成多触点序列 |
| 键盘复合接口 `0x01/0x06` | `9`，2 字节 | Consumer Control，音量、亮度和媒体操作 |
| 键盘复合接口 `0x01/0x06` | `10`，5 字节 | 相对鼠标回退模式 |
| 厂商接口 `0xFF00/0x01` | `17–20` | 厂商配置，本版本不写入 |
| USB CDC 串口 | `+BATCG` | 电池报告，第二个字段为电量百分比 |

触控板 X/Y 为打包的 12 位小端值。设备可能在一份触点的报告中把
`ContactCount` 写成 0，因此手势引擎按触点 ID 和存活时间维护集合，不依赖该字段
统计手指数。

触控板一个报文只带一个触点，同一 `scanTime` 的若干报文才是同一帧。手势引擎内部
用 `TrackpadFrameBuilder`（`Sources/TNTCore/Interactions/TrackpadFrame.swift`）把
它们按 `scanTime` 归帧，为双指几何提供输入。四指判定使用触点 ID，每轮等四个触点
都上报后才比较坐标，以兼容 `scanTime` 停滞或每条报文都变化的情况。

`ScanTime` 的 Unit/Unit Exponent 被厂商写成了非法值，因此**扫描周期无法从描述符
推断**，分帧不能依赖固定帧周期。两条退化路径都有明确行为：`scanTime` 停滞时
`TrackpadFrameBuilder.Limits`（默认 64 个样本或 50 ms）会强制关闭该帧，并把仍按下
的触点带进新帧，避免帧无限增长；`scanTime` 每个报文都变时无法归帧，每条报文各自
成单触点帧，此时两指几何为空——S2 不能假设它一定可用。

两指夹角按 contact ID 的最小/最大序计算，而不是按报文到达顺序，否则同一对手指只因
设备在一个帧内换上报顺序就会让角度翻转 180°。

被 `Limits` 强制关闭的那一帧标记为 `isPartial`：慢速上报的正常多指帧也可能被时长上限
截断，而残帧照样能给出两指间距/夹角，所以消费几何的一方必须要求 `isComplete` 且
**报文级**触点数（`peakContactCount` / `peakPairIDs`）等于手势所需触点数：解析后的
`contactCount` 会在空槽报文盖掉真实手指时低报，用它做 gate 会让双指功能时有时无。

`isComplete` 同时要求「这一帧已被设备关闭」：`frames.currentTick` 是仍在填充的开帧，
它可能只是一帧的前几条报文（三/四指帧中途看起来就像两指帧），因此 `currentTick`
的 `isComplete` 恒为 `false`，且不提供 `firstTwoContactDistance` / `firstTwoContactAngle`。
诊断工具用 `diagnosticCaptureEndSnapshot()` 在采集结束时补一个闭合视图（它**不是**可识别的
帧，残帧也会带上 `isComplete == true` 和可信的几何，只有 probe 的收尾汇总可以用）。

另有两处坑要显式处理：过继会让同一批报文同时出现在相邻两帧的 `samples` 里（设备只发了
一次），按帧求位移/行程时要用 `activeContacts` 而不是遍历 `samples`；`Limits` 拆帧产生的
两个 tick 共享同一个 `scanTime`，`TrackpadTick.isContinuationOf(_:)` 就是用来判「同一个
物理接触的下半段」，避免一次手势触发两次。它的判据是三条同时成立：**同一个 `scanTime`**、
**上一帧确实是被 `Limits` 截断的（`isPartial` 且不是又一次过继的半帧）**、**本帧的序号紧接
上一帧且间隔不超过 `defaultContinuationGap`（50 ms，可注入）**。只比 `scanTime` 会在
`scanTime` 停滞时把整段帧都判成"同一接触的下半段"（实测 19 帧里有 18 帧被误判），从而静默
抑制旋转。

`TrackpadFrameBuilder.diagnosticCaptureEndSnapshot()` 给采集结束时的汇总用：对**只报了部分
触点**的帧也会返回 `isComplete == true`，名字里的 `diagnostic` 就是提醒它不能当可识别帧。
需要可信帧的一方读真正的关闭事件（`TrackpadFrameUpdate.completedTick`，见下）。

`TrackpadGestureEngine.lastCompletedTick` 是**闩锁**（关一帧后一直留着），
`lastClosedTickEvent` / `lastClosedTickEventIndex` / `closedTickThisReport` 才是**事件**：
只在关闭帧的那一次 `process(report:)` 调用里非 nil。逐报文轮询必须用后者，否则同一帧会被
重复消费（实测连读 8 次）。`reset()` 两者都会清空。

手势的“哪个手势对应哪个动作、默认开还是关”集中在
`TrackpadGestureMapping`（`Sources/TNTCore/Interactions/TrackpadGestureMapping.swift`），
阈值集中在 `TrackpadThresholds`。引擎出厂默认是 `currentBehavior`（回归基线），
应用启动时 `AppModel.applyTrackpadMapping()` 以 `macBookReference`（MacBook 对齐
基线）为底、按设置页开关组合出实际映射下发给引擎；两套预设与全部阈值都有单元
测试钉住。引擎可用 `updateThresholds(_:)` 调整阈值，`reset()` 不会丢掉配置。

## 诊断

```zsh
Scripts/package-probe.sh
open -n "dist/TNT Go Probe.app" --args \
  --capture --raw --duration=30 --log=/tmp/tntgo-probe.log
```

触控板接口需要输入监控权限，触屏接口通常可独立读取。可使用任意长文档手动
检查点击、滚动方向和坐标映射。

**合成手势字段验证**（决定智能缩放与网页翻页能否启用）：

```zsh
open -n "dist/TNT Go Probe.app" --args --gesture-fields --request-permissions
```

前半段对候选私有字段（type 55、subtype 110、方向 116、相位 132，参照字段
113/115）做 set/get round-trip；后半段在授权后依次投递 1 个智能缩放事件和
4 个翻页事件（方向字段 0…3，间隔 2 秒）。在 Safari/预览/照片前台观察：有反应
即字段可用，哪个值触发"后退"即确认方向编码；全程无反应即字段无效，与
`CGEventField 115` 的结论同类。把结论（含实测方向顺序）更新到上文触控板
小节与 EventPoster 注释后，才允许翻转 `TrackpadActionGate` 的两个默认门。

多指取证时，每帧超过一个触点会额外打印一行 `TICK`（帧号取被关闭那一帧自己的序号，
残帧带 `partial=1`），包含该帧触点数和前两指的间距（`firstTwoSpan`，与几何同一套报文级
两点；两指从未同时在场的串行交接帧会带 `sequential=1`、`firstTwoSpan=-`）；`scanTime` 连续 32 条报文没有推进
会打一行 `PADSTALL`。结束时每个接口输出一行 `PADSTATS`，给出报文数、帧数、最大同时
触点数、被 `Limits` 强制关闭的帧数、出现过的 contact ID、X/Y 的实际范围，以及
`tipSwitch` × `confidence`（Touch Valid `0x47`）的四象限分布、`id=0 & tip=0` 空槽
报文条数（按 `confidence` 拆成 `emptySlotConf0` / `emptySlotConf1`）和最长的
`scanTime` 停滞长度。最后几项用于确认空槽位型；在确认之前帧层不会按 `confidence` 过滤。

`PAD` 行的 `tip`/`confidence`/`button` 打印成 `0/1`（不是 Swift 的 `true`/`false`），
因为外部分析脚本 `s0-analyze.py` 的正则要求单数字；这条契约由
`TrackpadProbeLogTests` 钉住。

`TICK` 行的 `contacts` 与 `ids` 取同一套集合：该帧**曾经**落下的 contact id（`peakContactIDs`）。
所以不会出现 `contacts=4 ids=[1,2,3]` 这种自相矛盾的行，也不会因为尾部空槽覆盖真实
手指 0 而少报。

判读口径：**判断能否同时落 4 指以 `PADSTATS maxContacts` 为准**（报文级口径，空槽补在
报文尾部也不会低报），`maxContactsInTick` 只是帧级参考；`rollovers` / `partial=1`
表示该帧被强制截断，几何不可信。若日志里出现 `PADSTALL`（同一 `scanTime` 连续 32 条
未推进），说明扫描计数器停住了，此时 `maxContacts` 可能偏高（同一 `scanTime` 里
「一只抬起、另一只落下」会被算成两只），这时请以 `PAD` 行手工核对，或换一段采集。

`PADSTALL` **一次停滞只打一行**（越过阈值那一刻），之后不再重复打。所以日志里只有一行
`PADSTALL` 并不代表只停滞了 32 条报文——真正的停滞长度看 `PADSTATS maxStallRun`。
`emptySlot*` 只统计 `id == 0` 的空槽/抬起报文，其他 id 的抬起只进四象限。

### 双指几何（S2）

`TrackpadTwoFingerTrack`（`Sources/TNTCore/Interactions/TrackpadTwoFingerTrack.swift`）只吃
**已关闭**的帧，四条 gate 都在它里面：`isComplete`（残帧与开帧一律不用）、
**报文级两点**（`peakContactCount == 2` 且 `peakPairIDs` 可解，三指及以上一律拒）、按
`scanTime` 去重（一次物理接触被 `Limits` 拆成两帧时只算一次，见
`TrackpadTick.isContinuationOf(_:)`）、以及配对连续性（相邻帧两指 id 集合变化就结束旋转
会话并重置基准，避免 id 复用换手指造成假旋转）。

**几何也从报文级样本取**（`TrackpadTick.peakPairAngle` / `peakPairDistance` / `peakPairIDs` /
`peakPairCentre`，每个 id 取自己最后一条 `tip == 1` 的样本，按 id 序），不读 `resolve()` 之后
的 `contactCount` / `firstTwoContactAngle`。设备用 `id=0 & tip=0` 的空槽报文盖掉真实手指时，
解析后的集合只剩 1 个触点、几何直接为 `nil`——gate 放行而几何为空，帧照样被丢，双指功能
就时有时无。只把 gate 改成报文级不改几何，等于没改。

`peakPair*` 还要求**两指同时在场**：后落下的那一指的首个 `tip=1` 必须早于先抬起那一指的
`tip=0` 报文。没有这条证据时"一抬一落、同一个 `scanTime`"的串行交接会被认成双指，两指
位置夹角可以到 90°，紧接着的真实帧就比出实测的 **−0.348 rad（−20°）** 假旋转——而单帧钳制
只挡得住大角度，漏出来的量正好等于两指位置夹角。`TrackpadTick.centroid` 在双指帧上也改用
这一对的中点（`peakPairCentre`），否则空槽帧的中点会跳到剩下那根手指，实测足以让 `axis`
从 vertical 翻 horizontal 再翻回。

两项功能默认全关（`TrackpadTwoFingerOptions.disabled`）：旋转、滚动轴向锁定。设置页
“触控板手势”里可分别开启；全关时 `TrackpadGestureEngine` 的输出与改动前逐条相同（有
单元测试钉住，另有一份 39 行构造流与改动前的二进制差分逐字节一致）。

旋转是**三态**动作（`.rotateBegan` / `.rotateChanged` / `.rotateEnded`，对应
`phaseField` 1/2/4）：结束相位即使数值为 0 也必须投递，否则目标 App 会一直停在"旋转中"。
关掉开关或 `reset()` 时若会话仍在，会**先发出 `rotateEnded`** 再清状态（`updateTwoFingerOptions`
`/ `reset` 现在返回这些动作，调用方必须投递）。角度带 **2° 死区**
（`defaultRotationDeadZone`，可注入），小步累积到死区之外才发一次事件，静止时 ±1 count 抖动
不会产生任何旋转。

单帧转角的上限是**条件化**的（`maximumRotationPerTick` ≈2.9°，可注入）：只有**拆帧帧**
（`continuationDepth > 0` 或 `isContinuationOf(previous)`）才按单帧幅度钳——它的基准比一个
帧周期更老，链长封顶后第 3 段起看起来像新接触，实测能算出 0.291 rad（≈17°）假旋转；正常帧
**不钳**，否则真机快转（3.5–10°/帧）会整段失声。

`maximumRotationPerSecond` 是**纯时间戳异常防护，不是物理上限**：默认 `400`（rad/s，
≈22918°/s），比人手能做的（200–500°/s，极端也就 1500°/s 上下）高一个量级。设在这么高
是故意的——3438°/s 那种量级会把"2 ms 周期 + 8°/帧（≈4000°/s）"误判成超速，而误判等于把
真实手势打成静音。防拆帧的主防线是上面那条单帧幅度钳；这道界只负责发现坏掉的时间差，
`timestamp` 参数因此是真参数，不是占位。

轴锁看的是**最近 `axisWindowFrames`（默认 6）帧**的质心位移，不是整个接触的累计。整段
累计会粘在第一个方向上：先横滑再竖滑时轴一直是水平，竖段全被滤成 `(0, 0)`，必须抬手重来
（`AXIS3 lock=ON` 实测后 5 帧竖向滚动全丢、OFF 时正常）。改成滑窗后旧方向滚出窗口即可跟随；
窗口内出现反向还会把累计抵消回"未定"，解锁而不是继续粘着。锁定与解锁用**不同阈值**做
迟滞（`axisLockRatio = 4` 锁定、`axisReleaseRatio = 3` 保持），否则比值正好压在 4 附近的
斜滑会逐帧翻转，次轴分量闪断（实测 `dx=6 dy=1..2` 交替时 10 帧里断 4 次）。

轴窗口是**帧计数**而非时间窗：跟随滞后固定为 5 帧，换算成时间是 8 ms/cadence → 40 ms、
30 ms → 150 ms、60 ms → 300 ms。若 S0 测出上报周期偏慢，再考虑改成时间窗（本轮未改）。

S2 的验收口径固定为三条：① 帧必须 `isComplete` 且**报文级**触点数与几何都等于手势所需；
② 旋转基准要求相邻帧两指 id 集合完全一致，否则结束会话（`rotateEnded`）；
③ **同一次物理接触只触发一次**——`Limits` 拆帧产生的两个 tick 共享同一个 `scanTime`
且时间上连续，第二个半帧即使 `isComplete` 也不再触发。这三条由
`TrackpadTwoFingerTrack` 内部实现并有单元测试覆盖，调用方无法绕过。

几何只能从 `TrackpadTwoFingerTrack.consume(tick:options:timestamp:)` 出。**不要直接读**
`engine.lastCompletedTick`、`TrackpadTick.peakPairAngle` / `firstTwoContactAngle` / `span` /
`centroid` 或 `TrackpadTwoFingerTrack.angle`：那些是原始测量，绕过它们就跳过了上面全部 gate
（残帧、三指帧、拆帧重复、单帧转角上限）。当前 `EventPoster` / `AppModel` 没有这样读，
但 public API 上做得到，所以这条写成约定。

投递开关（`gesturesEnabled` × `rotationEnabled`）和"哪些 rotate 动作可以投"都在
`TNTCore` 的 `TrackpadActionGate`：`EventPoster` 只能投 `rotationPosts(for:)` 返回的东西，
自己不做判断。这么放的原因是 `EventPoster` 属可执行 target、早期没有测试靶，把"数值为 0
就丢弃"的过滤留在那层时，改回去也全绿。

## 代码结构

- `Sources/TNTCore`：HID 报告解析、原生触屏路由及可测试的触控板手势状态机，虚拟触控板
  与虚拟键盘的布局、命中测试、缩放与坐标换算。
- `Sources/TNTGo`：菜单栏 App、HID 热插拔、权限、显示映射和 CGEvent 输出，
  在 `Sources/TNTGo/Virtual` 实现两个悬浮面板的窗口与绘制。
- `Sources/tntgo-probe`：只读原始报告工具。
- `Tests/TNTCoreTests`：解析、硬件样本和手势边界测试。

研究参考见 `THIRD_PARTY_NOTICES.md`。
