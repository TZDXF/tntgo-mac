# 研究参考

本项目在协议与系统集成调研中查看了以下公开仓库：

- <https://github.com/huang-wangzuo/tntgo-touchpad>：确认 TNT go 触控板用户态
  HID 路径、Quartz 缩放事件字段和 System Events 快捷键方案。
- <https://github.com/electrie00/TNTgo-Boom>：了解旧式 VoodooI2C/kext 方案。
- <https://github.com/SkYFly2233/TNTGO-battery>：确认 USB 串口电量报告与查询方式。

本工程采用独立的 Swift Package、报告解析器、手势状态机和界面实现，没有将上述
仓库的源码或二进制文件打包进产物。旧式 kext、关闭 SIP 或在脚本中保存用户密码的
方案均未采用。上述项目名称和链接仅用于来源说明，不代表其作者背书。

# 打包的第三方组件

**无。** 产物中不含任何第三方源码或二进制文件。

# 虚拟音频驱动（TNTGoSoftwareVolume.driver）

`Audio/TNTGoSoftwareVolume/` 下的 HAL AudioServerPlugIn 是本工程的自有实现
（Copyright © 2026 TZDXF），随本仓库一同分发；仓库目前没有单独的 LICENSE 文件，
因此驱动不对第三方单独授权，只在本项目内使用。它没有复用 BlackHole、Loopback 或
任何其他第三方音频驱动的代码或二进制；此前的 `Audio/TNTGoVirtualAudio`（BlackHole
派生）已从仓库移除，也没有从历史提交（例如 `0387a16`）中恢复。

实现依据 Apple 公开文档与 SDK 头文件（`CoreAudio/AudioServerPlugIn.h`、
`CoreAudio/AudioHardware.h`、`CoreAudioTypes`）。这些头文件只作为 API 说明使用，
其内容不随产物分发。Apple、macOS、CoreAudio 为 Apple Inc. 的商标。

驱动与 App 共用的共享环形缓冲区（`Sources/TNTGoRingC/`）同样为本工程自有实现，
并同时编译进驱动 bundle 与 App，以保证两端的内存布局来自同一份代码。
