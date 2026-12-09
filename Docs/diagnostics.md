# 诊断与原始报告

使用说明见 [README](../README.md)，协议与帧构建见 [protocol.md](protocol.md)。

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

