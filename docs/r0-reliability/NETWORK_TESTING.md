# 网络故障验证

> 本机真实 Nakama、上海同源地形、Godot 4.7.2；UDP 传输层双向注入，不修改第三方插件。

## UDP 注入与屏障实现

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
go -C server/go test ./...
python -m unittest tests.test_udp_impairment -v
```

默认 seed `202609`，可通过 `--seed` 改变。报告现在位于 `.cache/network-lifecycle/<profile[-fault]>/<seed-随机ID>/summary.json` 和 `impairment.json`；每次独立归档，不覆盖旧结果。多种子及四阶段断线/HTTP 中断矩阵见 [故障矩阵](NETWORK_TESTING.md)。

| profile | 每方向基础延迟 | 抖动 | 丢包概率 | 额外延迟重排概率 |
|---|---:|---:|---:|---:|
| local | 0ms | 0 | 0 | 0 |
| mild | 40ms | ±15ms | 1% | 2% |
| lossy | 100ms | ±40ms | 3% | 5% |

实际 UDP 丢包不等于可靠 RPC 丢失，ENet 会重传。重排计数记录人为增加延迟的包数，不声称所有这些包都实际超越其他包。

## 首轮历史实测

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

## 首轮范围与后续进展

- 本文首轮仅测安装基线阶段断线；后续增加四阶段与准入 HTTP 停止测试，具体定义和结果见 [故障矩阵](NETWORK_TESTING.md)。准入 HTTP 短暂不可用后的有界恢复已单独实现并验证，见 [准入恢复](BLOCK_RECOVERY.md)；Nakama 中断与组合并发故障仍未验收，原票据过期/租约单测继续保留。
- 极高延迟、长时间断网、带宽限制、重复数据报、恶意流量及多随机种子大样本统计未验收。
- 保留旧 RPC 路径是有界的部署生命周期取舍；旧节点长期回收、无停顿晚加入仍需后续设计。
- 本页弱网矩阵使用 Windows 双客户端与本机专服；Linux 容器另见 [Docker 验收](../reference/deployment/DOCKER.md)，AOI 与 40 人容量仍未覆盖。

四阶段、多 seed 与准入 HTTP 故障矩阵已完成，结果见下文；持久角色快照见 [区块恢复](BLOCK_RECOVERY.md)。全区块暂停仍保留。


## 多种子与阶段故障矩阵

本节扩展上面的首轮弱网验证，使用真实 Nakama、上海地形和两名客户端。保留单项证据，区分正常恢复与预期关闭，不自动重试失败项。

### 一键运行

```bash
python -m tools.verify_network_matrix --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

默认 12 项：
- mild / lossy 各使用 `202609 202610 202611` 三个 seed，共 6 个完整生命周期案例；
- mild 下冻结、安装基线、同步时钟、准备同步节点四个阶段分别强制结束新客户端；
- mild 下故意不确认基线，验证有界关闭；
- 已入场后停止真实准入 HTTP 进程，验证专服丢失租约确认后有界关闭。

也可使用 `--profiles mild --seeds 1 2 --skip-faults` 缩小范围。矩阵按顺序执行，避免固定端口互相干扰。

独立运行示例：

```bash
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile mild --fault disconnect_freeze
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile mild --fault disconnect_clocks
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile mild --fault disconnect_arming
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile mild --fault authority_stop
```

阶段断线测试先通过仅自动化配置启用的 `hold_*` 钩子，将新客户端停在目标确认边界；观察到阶段日志后，运行器强制结束进程。它验证的是这些明确边界，不声称穷举一个阶段内所有纳秒级竞态。

### 验收与报告

- 正向流程：单人开始、第二人晚加入、第一人强制掉线、原身份 epoch=2 恢复；恢复基线与保留快照一致，稳定状态位置证明 ≤0.25 米，无运行错误。
- 阶段断线：观察连接释放后，剩余玩家重新恢复单人基线并提交状态证明；不是仅检查进程还活着。
- 确认缺失：15 秒屏障门槛触发，运行器 25 秒内观察专服退出 1；没有越过未确认屏障继续运行，不能出现额外清理错误。
- HTTP 服务停止：主动杀死本次测试启动的准入服务；专服应在 20 秒观测窗口内因 `Admission lease lost` 退出 1，不能出现其他服务端错误。**这是安全关闭验证，不是服务中断后的自动恢复。**
- 代理 worker 出错、缺失报告、非预期退出和子用例失败均使矩阵失败。每个结果标为 `recovered` 或 `expected_shutdown`，不混算恢复成功率。

矩阵证据位于 `.cache/network-matrix/<时间-随机ID>/`。每个 case 包含日志、配置删除后的报告、报文统计；根 `summary.json` 在每个用例完成后更新，并列出 planned/completed、通过数、恢复数、预期关闭数及观测暂停范围。

单项运行现在也使用 `<profile-fault>/<seed-随机ID>/`，不会覆盖旧 seed 的证据。`--output-dir` 可显式指定新目录，已存在目录会拒绝使用。

`pause_ms` 仅计基线屏障暂停，不包括地形构建、认证、ENet 检测断线等待。三个 seed 是小样本回归，不足以承诺生产成功率或 P95/P99；固定种子也只保证相同报文序列下的注入决定可重复。

### 本轮发现与修复

第一轮 12 项矩阵保留在 `.cache/network-matrix/20260919-151032-2b76f3/`，其中时钟阶段断线用例失败：客户端强制退出后，ENet 默认失联检测未在 15 秒基线屏障前结束，专服先因屏障超时关闭。该次运行不是全通过，不能被后续结果覆盖。

服务端在新 peer 连接时配置 ENet `set_timeout(5, 1000, 5000)`，让传输层在静默失联时更早撤销连接，从而在屏障关闭前执行成员释放和剩余玩家重建。此参数是本阶段弱网窗口的选择，极长网络中断可能更早导致断线；并不承诺任意恶劣网络保持连接。

### 修复后验收结果

第二轮完整报告：`.cache/network-matrix/20260919-152132-1faddc/summary.json`。

- **12/12 符合预期**：10 项恢复成功、2 项预期关闭，二者分别统计。
- mild/lossy 各 3 个 seed 的完整生命周期均通过。
- freeze/baseline/clocks/arming 四个阶段断线后，剩余玩家均恢复并提交状态证明。
- 基线确认缺失按超时关闭；准入服务停止后约 **10.83 秒**因失去租约确认退出，未出现其他服务端错误。
- 收集 32 次服务端基线屏障暂停，观测范围 **434–2805ms**。这不是用户全程重连时延，也不是大样本分位数。
- 22 项 UDP/准入单测与 17 项真实 Nakama HTTP 回归检查通过。

这次全通过不抹去第一轮失败，也不能将三个种子的结果推广成任意网络条件下的保证。

### 仍需后续验证

- 暂时性准入 HTTP 故障的有界恢复已单独实现并验证，见 [准入恢复策略](BLOCK_RECOVERY.md)：保留未过期 generation，超过租约仍安全关闭；不改写上述历史矩阵结果。Nakama 身份服务中断、会话撤销传播仍待验证。
- 多个玩家同时在不同屏障阶段掉线、长期网络分区、自动重试风暴及大样本随机事件序列。
- 无停顿加入、旧节点回收替代 32 代部署上限及大容量；角色检查点恢复已另行验收，完整领域存档仍待实现。

运行结果以保留的矩阵汇总为准；任何失败应先修复并作为新的运行归档，而不是覆盖原失败证据。
