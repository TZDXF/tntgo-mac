# HID 协议与帧构建

本文是 TNT go 的原始报告格式与触控板分帧规则。使用说明见 [README](../README.md)，手势引擎的判定规则见 [trackpad-internals.md](trackpad-internals.md)，日志字段与判读见 [diagnostics.md](diagnostics.md)。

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

## 触控板报文

触控板 X/Y 为打包的 12 位小端值。设备可能在一份触点的报告中把 `ContactCount` 写成 0，因此手势引擎按触点 ID 和存活时间维护集合，不依赖该字段统计手指数。

触控板一个报文只带一个触点，同一 `scanTime` 的若干报文才是同一帧。手势引擎内部用 `TrackpadFrameBuilder`（`Sources/TNTCore/Interactions/TrackpadFrame.swift`）把它们按 `scanTime` 归帧，为双指几何提供输入。四指判定使用触点 ID，每轮等四个触点都上报后才比较坐标，以兼容 `scanTime` 停滞或每条报文都变化的情况。

`ScanTime` 的 Unit/Unit Exponent 被厂商写成了非法值，因此**扫描周期无法从描述符推断**，分帧不能依赖固定帧周期。两条退化路径都有明确行为：`scanTime` 停滞时 `TrackpadFrameBuilder.Limits`（默认 64 个样本或 50 ms）会强制关闭该帧，并把仍按下的触点带进新帧，避免帧无限增长；`scanTime` 每个报文都变时无法归帧，每条报文各自成单触点帧，此时两指几何为空——S2 不能假设它一定可用。

两指夹角按 contact ID 的最小/最大序计算，而不是按报文到达顺序，否则同一对手指只因设备在一个帧内换上报顺序就会让角度翻转 180°。

被 `Limits` 强制关闭的那一帧标记为 `isPartial`：慢速上报的正常多指帧也可能被时长上限截断，而残帧照样能给出两指间距/夹角，所以消费几何的一方必须要求 `isComplete` 且**报文级**触点数（`peakContactCount` / `peakPairIDs`）等于手势所需触点数：解析后的 `contactCount` 会在空槽报文盖掉真实手指时低报，用它做 gate 会让双指功能时有时无。

`isComplete` 同时要求「这一帧已被设备关闭」：`frames.currentTick` 是仍在填充的开帧，它可能只是一帧的前几条报文（三/四指帧中途看起来就像两指帧），因此 `currentTick` 的 `isComplete` 恒为 `false`，且不提供 `firstTwoContactDistance` / `firstTwoContactAngle`。诊断工具用 `diagnosticCaptureEndSnapshot()` 在采集结束时补一个闭合视图（它**不是**可识别的帧，残帧也会带上 `isComplete == true` 和可信的几何，只有 probe 的收尾汇总可以用）。

另有两处坑要显式处理：过继会让同一批报文同时出现在相邻两帧的 `samples` 里（设备只发了一次），按帧求位移/行程时要用 `activeContacts` 而不是遍历 `samples`；`Limits` 拆帧产生的两个 tick 共享同一个 `scanTime`，`TrackpadTick.isContinuationOf(_:)` 就是用来判「同一个物理接触的下半段」，避免一次手势触发两次。它的判据是三条同时成立：**同一个 `scanTime`**、**上一帧确实是被 `Limits` 截断的（`isPartial` 且不是又一次过继的半帧）**、**本帧的序号紧接上一帧且间隔不超过 `defaultContinuationGap`（50 ms，可注入）**。只比 `scanTime` 会在 `scanTime` 停滞时把整段帧都判成"同一接触的下半段"（实测 19 帧里有 18 帧被误判），从而静默抑制旋转。

`TrackpadFrameBuilder.diagnosticCaptureEndSnapshot()` 给采集结束时的汇总用：对**只报了部分触点**的帧也会返回 `isComplete == true`，名字里的 `diagnostic` 就是提醒它不能当可识别帧。需要可信帧的一方读真正的关闭事件（`TrackpadFrameUpdate.completedTick`）。

`TrackpadGestureEngine.lastCompletedTick` 是**闩锁**（关一帧后一直留着），`lastClosedTickEvent` / `lastClosedTickEventIndex` / `closedTickThisReport` 才是**事件**：只在关闭帧的那一次 `process(report:)` 调用里非 nil。逐报文轮询必须用后者，否则同一帧会被重复消费（实测连读 8 次）。`reset()` 两者都会清空。

手势的"哪个手势对应哪个动作、默认开还是关"集中在 `TrackpadGestureMapping`（`Sources/TNTCore/Interactions/TrackpadGestureMapping.swift`），阈值集中在 `TrackpadThresholds`。引擎出厂默认是 `currentBehavior`（回归基线），应用启动时 `AppModel.applyTrackpadMapping()` 以 `macBookReference`（MacBook 对齐基线）为底、按设置页开关组合出实际映射下发给引擎；两套预设与全部阈值都有单元测试钉住。引擎可用 `updateThresholds(_:)` 调整阈值，`reset()` 不会丢掉配置。
