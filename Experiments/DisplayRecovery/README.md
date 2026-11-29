# TNT go DisplayPort 恢复实验

目标：Mac 重启时 TNT go 只关屏而不关机，恢复后没有重新拉高 HPD，导致
`InactiveSink`、10 秒后的 `DisplayRelease` 和无信号。这里验证能否从 Mac 端软件
重新触发显示链路，不修改主 App，也不调用猜测出来的私有 external-method selector。

## 故障时执行

保持 TNT go 和线材不动，先记录状态：

```zsh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun swift Experiments/DisplayRecovery/recover.swift status
```

确认 USB-C 口为 `HPD_State=0` / `Active=No` 后，依次尝试苹果服务实现的公开
`IOServiceRequestProbe`：

```zsh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun swift Experiments/DisplayRecovery/recover.swift probe
```

再检查用户客户端是否允许本地进程打开（只打开并关闭，不发送命令）：

```zsh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun swift Experiments/DisplayRecovery/recover.swift open
```

默认检查 `Port-USB-C@2`，可用 `--port N` 覆盖。`probe` 和 `open` 在任一目标已经
报告 HPD 有效时会拒绝执行，防止误重连正常显示器。`--force` 只用于明确控制的
正常链路测试。

`kIOReturnUnsupported (0xe00002c7)` 表示该服务没有实现重探测；权限错误则表示需要
更高权限或专用 entitlement。即使返回成功，也必须以 HPD、EDID、USB 枚举和实际画面
恢复为准，不能仅凭返回码判定有效。

## 判定

执行后检查：

```zsh
ioreg -r -c IOPortTransportStateDisplayPort -l -w 0
system_profiler SPDisplaysDataType
hidutil list | grep 'Smartisan TNT go'
```

若 `probe` 全为 unsupported，下一步才是根据 `IODPPortUserClient` /
`IOPortTransportUserClient` / `AppleHPMUserClient` 的实际接口研究显式 DisplayRequest。
未经确认的方法编号和输入结构不能直接调用。

## 显式 PortMessage（macOS 27.2.1 本机实验）

反汇编本机 `IODPPortUserClient` 后确认 dispatch entry `3` 为 `_setPortEvent`，只读取一个
`scalarInput[0]` 并转发给当前 `IODPPortService`。本机 `PortMessage` 名称表为：

| 值 | 名称 |
| --- | --- |
| 0 | None |
| 1 | ConfigChange |
| 2 | Plug |
| 3 | Unplug |
| 4 | IRQ |

因此可发送已确认语义的配置变更，而不是猜测方法编号：

```zsh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun swift Experiments/DisplayRecovery/recover.swift event config
```

`plug` / `unplug` 会伪造显示插拔状态，只在物理 HPD 缺失且其他恢复方法无效时测试；
`irq` 表示中断热插拔事件。命令同样受 HPD 健康检查保护。这些接口和编号是版本相关的
私有实现，不能直接进入发布版主 App。


## USB-PD VDM（需要 root）

`AppleHPMUserClient` 要求 root 或 `com.apple.USBCEntitlement`。本机 AppleHPMLib 的
`startStatic` 使用连接类型 42；`sendVDM` 的五个标量依次为 RID、SOP 类型、字节长度、
缓冲区地址和 flags。`apple_hpm_vdm.c` 直接加载 AppleHPMLib 并调用这些导出函数，避免
重新实现用户态内存映射。

TNT go 所在 `Port-USB-C@2` 对应 HPM RID 1。只读验证：

```zsh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun clang -arch arm64e -fmodules -framework IOKit -framework CoreFoundation \
  Experiments/DisplayRecovery/apple_hpm_vdm.c -o /tmp/apple-hpm-vdm
sudo /tmp/apple-hpm-vdm discover
```

已验证 `Discover Modes` 返回成功。DP 模式重协商使用 SVID `0xff01`、mode 1：

```zsh
sudo /tmp/apple-hpm-vdm cycle
```

该命令发送 `Exit Mode (0xff018804)`，等待 2 秒，再发送
`Enter Mode (0xff018803)`。只在故障状态执行；返回成功仍需以 HPD、EDID 和实际画面为准。

## 实测结论（2026-11-28，macOS 27.2.1）

在 Mac 重启、TNT go 只关屏而未关机的故障状态下：

- HPM `requestProbe` 返回成功，但没有恢复。
- `ConfigChange`、`Plug`、`Unplug → Plug` 均被 DCP 接受并重新触发显示请求，仍无 EDID。
- AppleHPMLib 的 `Discover Modes` 能得到 SOP 响应，发布 DP mode 1。
- `Exit Mode → Enter Mode` 的请求均能提交，Enter 有实际 DP 响应，但 HPD 仍为 0。
- Enter 后再次发送 `ConfigChange` / `DisplayRequest` 也无效。

结论：用户态可以驱动 Mac 的显示流程并与 USB-PD 对端通信，但不能解除 TNT go 的关屏状态或
强制它恢复物理 HPD。继续断电重协商需要未公开的 HPM 内核电源控制接口，尚无可验证且
安全的用户态恢复方案。当前可靠恢复仍是完整重启 TNT go。
