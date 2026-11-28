# 研究参考

本项目在协议与系统集成调研中查看了以下公开仓库：

- <https://github.com/huang-wangzuo/tntgo-touchpad>：确认 TNT go 触控板用户态
  HID 路径、Quartz 缩放事件字段和 System Events 快捷键方案。
- <https://github.com/electrie00/TNTgo-Boom>：了解旧式 VoodooI2C/kext 方案。
- <https://github.com/SkYFly2233/TNTGO-battery>：确认 USB 串口电量报告与查询方式。

本工程采用独立的 Swift Package、报告解析器、手势状态机和界面实现，没有将上述
仓库的源码或二进制文件打包进产物。旧式 kext、关闭 SIP 或在脚本中保存用户密码的
方案均未采用。上述项目名称和链接仅用于来源说明，不代表其作者背书。
