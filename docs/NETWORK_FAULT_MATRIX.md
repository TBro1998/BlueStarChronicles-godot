# 多种子与阶段故障矩阵

本阶段扩展 [首轮弱网验证](NETWORK_WEAKNET.md)，使用真实 Nakama、上海地形和两名客户端。保留单项证据，区分正常恢复与预期关闭，不自动重试失败项。

## 一键运行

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

## 验收与报告

- 正向流程：单人开始、第二人晚加入、第一人强制掉线、原身份 epoch=2 恢复；恢复基线与保留快照一致，稳定状态位置证明 ≤0.25 米，无运行错误。
- 阶段断线：观察连接释放后，剩余玩家重新恢复单人基线并提交状态证明；不是仅检查进程还活着。
- 确认缺失：15 秒屏障门槛触发，运行器 25 秒内观察专服退出 1；没有越过未确认屏障继续运行，不能出现额外清理错误。
- HTTP 服务停止：主动杀死本次测试启动的准入服务；专服应在 20 秒观测窗口内因 `Admission lease lost` 退出 1，不能出现其他服务端错误。**这是安全关闭验证，不是服务中断后的自动恢复。**
- 代理 worker 出错、缺失报告、非预期退出和子用例失败均使矩阵失败。每个结果标为 `recovered` 或 `expected_shutdown`，不混算恢复成功率。

矩阵证据位于 `.cache/network-matrix/<时间-随机ID>/`。每个 case 包含日志、配置删除后的报告、报文统计；根 `summary.json` 在每个用例完成后更新，并列出 planned/completed、通过数、恢复数、预期关闭数及观测暂停范围。

单项运行现在也使用 `<profile-fault>/<seed-随机ID>/`，不会覆盖旧 seed 的证据。`--output-dir` 可显式指定新目录，已存在目录会拒绝使用。

`pause_ms` 仅计基线屏障暂停，不包括地形构建、认证、ENet 检测断线等待。三个 seed 是小样本回归，不足以承诺生产成功率或 P95/P99；固定种子也只保证相同报文序列下的注入决定可重复。

## 本轮发现与修复

第一轮 12 项矩阵保留在 `.cache/network-matrix/20260919-151032-2b76f3/`，其中时钟阶段断线用例失败：客户端强制退出后，ENet 默认失联检测未在 15 秒基线屏障前结束，专服先因屏障超时关闭。该次运行不是全通过，不能被后续结果覆盖。

服务端在新 peer 连接时配置 ENet `set_timeout(5, 1000, 5000)`，让传输层在静默失联时更早撤销连接，从而在屏障关闭前执行成员释放和剩余玩家重建。此参数是本阶段弱网窗口的选择，极长网络中断可能更早导致断线；并不承诺任意恶劣网络保持连接。

## 修复后验收结果

第二轮完整报告：`.cache/network-matrix/20260919-152132-1faddc/summary.json`。

- **12/12 符合预期**：10 项恢复成功、2 项预期关闭，二者分别统计。
- mild/lossy 各 3 个 seed 的完整生命周期均通过。
- freeze/baseline/clocks/arming 四个阶段断线后，剩余玩家均恢复并提交状态证明。
- 基线确认缺失按超时关闭；准入服务停止后约 **10.83 秒**因失去租约确认退出，未出现其他服务端错误。
- 收集 32 次服务端基线屏障暂停，观测范围 **434–2805ms**。这不是用户全程重连时延，也不是大样本分位数。
- 22 项 UDP/准入单测与 17 项真实 Nakama HTTP 回归检查通过。

这次全通过不抹去第一轮失败，也不能将三个种子的结果推广成任意网络条件下的保证。

## 仍需后续验证

- 暂时性准入 HTTP 故障的有界恢复已单独实现并验证，见 [准入恢复策略](ADMISSION_RECOVERY.md)：保留未过期 generation，超过租约仍安全关闭；不改写上述历史矩阵结果。Nakama 身份服务中断、会话撤销传播仍待验证。
- 多个玩家同时在不同屏障阶段掉线、长期网络分区、自动重试风暴及大样本随机事件序列。
- 无停顿加入、旧节点回收替代 32 代部署上限、持久化恢复以及大容量。

运行结果以保留的矩阵汇总为准；任何失败应先修复并作为新的运行归档，而不是覆盖原失败证据。
