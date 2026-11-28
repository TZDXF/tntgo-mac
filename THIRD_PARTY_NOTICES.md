# 研究参考

本项目在协议与系统集成调研中查看了以下公开仓库：

- <https://github.com/huang-wangzuo/tntgo-touchpad>：确认 TNT go 触控板用户态
  HID 路径、Quartz 缩放事件字段和 System Events 快捷键方案。
- <https://github.com/electrie00/TNTgo-Boom>：了解旧式 VoodooI2C/kext 方案。
- <https://github.com/SkYFly2233/TNTGO-battery>：确认 USB 串口电量报告与查询方式。

本工程采用独立的 Swift Package、报告解析器、手势状态机和界面实现，没有将上述
仓库的源码或二进制文件打包进产物。旧式 kext、关闭 SIP 或在脚本中保存用户密码的
方案均未采用。上述项目名称和链接仅用于来源说明，不代表其作者背书。

# BlackHole（TNT Go 定制驱动）

软件音量驱动基于 Existential Audio 的 BlackHole v0.7.1 源码构建：

- 上游项目：<https://github.com/ExistentialAudio/BlackHole>
- 对应源码提交：`e2b22aaaba4e507a097131704bf96dabc004d9cf`
- 源码：`Audio/TNTGoBlackHole/BlackHole.c`
- 许可证：`Audio/TNTGoBlackHole/LICENSE`（GNU GPL v3）
- 定制配置：`Audio/TNTGoBlackHole/Config.h` 和 `Info.plist`

定制内容包括产品名称、UID、bundle ID、工厂 UUID、界面元数据、可见性配置，以及
仅输出设备和私有共享环转发。
设备显示为 **TNT Go**，不使用 BlackHole 图标。仓库包含对应完整源码和许可证；
构建出的驱动也会携带 LICENSE。App 通过 Core Audio / AUHAL 与该独立驱动进程通信，
不把 BlackHole 源码链接进 App 可执行文件；共享环实现由驱动和 App 分别编译。

BlackHole 名称、标志、包设计、美术资源和商标归 Existential Audio Inc. 所有。
官方预制安装包不再作为 App 资源分发；当前安装的是本仓库从源码构建的定制版本。
