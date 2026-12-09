# 触控板手势引擎与双指几何

协议与帧构建见 [protocol.md](protocol.md)，日志判读见 [diagnostics.md](diagnostics.md)。

## 双指几何（S2）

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

