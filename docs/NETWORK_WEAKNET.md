# 生命周期弱网验证与加固

> 本机真实 Nakama、上海同源地形、Godot 4.7.2；UDP 传输层双向注入，不修改第三方插件。

## 实现

`tools/udp_impairment.py` 在客户端与 ENet 专服之间代理原始 UDP 数据报。每个客户端映射独立上游 socket，双向应用延迟、均匀抖动、概率丢包和额外延迟（导致重排）。固定 seed 对同一数据报到达序列产生相同注入决定；OS 调度、ENet 重传和进程时序仍会改变实际报文序列，**不承诺跨运行逐包完全确定**。

运行器将票据路由设为代理 `17939`，实际专服监听 `17938`；准入 HTTP 仍走 `8768`，不经过 UDP 故障注入。每次保存 profile、seed、收到/丢弃/交付报文数、重排额外延迟数和代理错误；代理错误不能视为测试通过。

第一次 mild 测试发现：服务端已发送状态，新客户端却尚未创建 RemoteState，出现找不到 RPC 节点。修复为额外的 **arming → armed acknowledgement → resume** 屏障：各端先创建同步节点、关闭状态发送，全部确认后才放行。

另外移除旧的固定 300ms 排空等待：
- 旧 barrier 的节点保留为静止、隐藏、无碰撞的失效实体，断开输入采集、回滚、状态同步及插值的时钟信号；迟到包只能写旧状态，不能写新基线。
- 新节点路径包含新 barrier 编号；业务控制消息继续校验编号、epoch 和阶段。
- 旧节点直到本次部署结束才释放；最多 **32 个 barrier**，超过后明确关闭部署，限制保留节点的内存增长。这是首版实现取舍，不是无限期运行的回收机制。
- 暂停/恢复 netfox 信号使用固定 1.35.3 的内部接口，正常失败退出前恢复配对连接供插件清理；升级 netfox 必须重新验证这些接口。
- 基线确认缺失时仍在 15 秒超时后关闭专服；客户端不能用部分基线继续模拟。基线参与者断线则重新建立剩余成员基线。

## 运行矩阵

```bash
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile local
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile mild --visual
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile lossy
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile mild --fault disconnect_baseline
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile mild --fault hold_baseline_ack
python -m unittest tests.test_udp_impairment tests.test_admission -v
```

默认 seed `202609`，可通过 `--seed` 改变。报告现在位于 `.cache/network-lifecycle/<profile[-fault]>/<seed-随机ID>/summary.json` 和 `impairment.json`；每次独立归档，不覆盖旧结果。多种子及四阶段断线/HTTP 中断矩阵见 [故障矩阵](NETWORK_FAULT_MATRIX.md)。

| profile | 每方向基础延迟 | 抖动 | 丢包概率 | 额外延迟重排概率 |
|---|---:|---:|---:|---:|
| local | 0ms | 0 | 0 | 0 |
| mild | 40ms | ±15ms | 1% | 2% |
| lossy | 100ms | ±40ms | 3% | 5% |

实际 UDP 丢包不等于可靠 RPC 丢失，ENet 会重传。重排计数记录人为增加延迟的包数，不声称所有这些包都实际超越其他包。

## 实测结果

本轮各档完整执行单人开始 → 晚加入 → 强制结束 A → B 恢复 → 相同身份 A epoch=2 重连。对应四次服务端基线暂停：

| 运行 | 四次暂停耗时（ms） | 结果 |
|---|---|---|
| local/headless | 34 / 46 / 39 / 60 | 通过 |
| mild/双可视客户端 | 896 / 557 / 598 / 730 | 通过 |
| lossy/headless | 1776 / 2051 / 1143 / 1682 | 通过 |
| mild/安装基线阶段杀掉新客户端 | 首次 689，恢复剩余玩家 523 | 通过，剩余玩家重新收到可用基线 |
| mild/故意不确认基线 | 专服 15 秒门槛触发，运行器 25 秒内观察到退出 1 | 按预期关闭，未恢复未确认基线的模拟 |

- lossy 本次 9536 个收到的数据报中丢弃 286 个、470 个增加重排延迟；代理无错误。
- 正向场景稳定后的客户端/服务器位置证明误差最大 0m，满足 ≤0.25m；这是停止移动后的证明，不是运动期间校正幅度统计。
- 恢复位置与保存的权威快照逐坐标比较；旧基线确认拒绝日志存在。
- UDP 4 项测试 + 准入 18 项测试共 22 项通过；包括种子决策重现、全丢包边界、参数校验和双客户端双向路由。

`pause_ms` 量的是服务端从开始基线屏障到恢复运行的时间，**不包含**地形加载、身份验证和 ENet 发现断线的等待。报告也记录整个运行总耗时。不能将单轮观察当成 P95/P99 或成功率保证。

## 尚未覆盖

- 本文首轮仅测安装基线阶段断线；后续增加四阶段与准入 HTTP 停止测试，具体定义和结果见 [故障矩阵](NETWORK_FAULT_MATRIX.md)。准入 HTTP 短暂不可用后的有界恢复已单独实现并验证，见 [准入恢复](ADMISSION_RECOVERY.md)；Nakama 中断与组合并发故障仍未验收，原票据过期/租约单测继续保留。
- 极高延迟、长时间断网、带宽限制、重复数据报、恶意流量及多随机种子大样本统计未验收。
- 保留旧 RPC 路径是有界的部署生命周期取舍；旧节点长期回收、无停顿晚加入仍需后续设计。
- 只验证两名真实客户端，未覆盖 AOI、Linux 或 40 人容量。

下一阶段优先扩展故障阶段矩阵与多 seed 统计，并完善超时后保留现有玩家的恢复策略，再考虑去除全区块暂停。
