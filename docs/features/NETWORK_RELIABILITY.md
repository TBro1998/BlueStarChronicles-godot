# 联网生命周期与可靠性（R0）

> **状态：已完成。** R0 已按用户确认收口：历史旁观者偶发断连（归档 `.cache/online-residents/20260921-092209-e3c13157/`）作为已接受的遗留风险保留，根因未查明，不标为修复，不阻塞开发。持久化、准入恢复与休眠见 [持久化、恢复与休眠](PERSISTENCE_SLEEP.md)。

## 晚加入与断线重连

入口 `scenes/network/lifecycle_session.tscn`；原 `block_session.tscn` 固定双人场景保留用于回归。

- 第一名玩家准入成功即可开始；后加入者先验证身份、区块／碰撞版本和 ready，再安装当前权威基线。
- 断线时立即撤销旧输入节点所有权并置零输入，按稳定玩家 UUID 保存位置、速度和跳跃保持状态。
- 释放按 `(deployment generation, player UUID, peer, epoch)` 比较：重复释放幂等，旧 epoch 的迟到释放不能踢掉新连接。
- 同一 Nakama 身份重新认证并兑换新票据后 epoch 递增，从服务器快照恢复原实体，不重生到出生点。票据绑定目标 epoch，旧会话未用的票据不能在下一代重放。
- 未确认当前基线及对应 epoch 前不激活输入；旧基线确认被拒绝。新节点路径包含 barrier 代次。

### 成员变化屏障（全区块短暂停）

1. 主服务兑换／释放连接，更新成员表；
2. 专服保存权威快照并停止网络时钟；
3. 通知所有成员冻结；各端停用旧节点，旧节点保留为静止、隐藏、无碰撞的失效实体，迟到包只能写旧状态；
4. 分发完整基线（UUID、peer、epoch、位置、速度、跳跃状态）；
5. 各端重建成员实体，丢弃旧输入／回滚历史，输入序号从新基线重新开始；
6. 全部确认后同步时钟；先创建同步节点并等待 **armed** 确认，再放行状态发送和模拟。

- 每次 barrier 超时 15 秒，失败即关闭，不使用部分基线继续。基线参与者断线则为剩余成员重建基线。
- 旧节点保留到部署结束，最多 **32 次 barrier**，超过后部署明确关闭。
- 暂停／恢复 netfox 信号依赖固定版本 1.35.3 的内部接口，升级 netfox 时必须复验。
- 服务端对新 peer 设置 ENet `set_timeout(5, 1000, 5000)`，确保静默失联能在屏障超时之前被检测到。
- 离线玩家的快照保留，但不作为动态碰撞体存在。

### 运行

```bash
docker compose -f server/nakama/docker-compose.yml up -d
python -m tools.verify_network_lifecycle --godot <Godot.exe> [--visual] [--graceful-leave]
python -m tools.verify_admission_live
go -C server/go test ./...
```

自动流程：A 单人开始 → B 晚加入 → 强杀 A → B 继续 → A 用同一设备 ID 重连（UUID 不变、epoch=2）→ 重连基线与服务器快照误差 ≤0.001m，运行后位置误差 ≤0.25m → 注入旧基线确认并检查拒绝。报告在 `.cache/network-lifecycle/`。本机默认端口：准入 `8768`，ENet `17938`，仅回环。手动运行沿用 [固定上海联网](../archive/network-prototypes/BLOCK_NETWORK.md) 的私有配置，场景改为 `lifecycle_session.tscn` 并设置 `auto:false`；客户端重新启动即为重连入口。

<a id="network-testing"></a>

## 网络故障验证

`tools/udp_impairment.py` 在客户端与 ENet 专服之间代理 UDP 数据报（真实 Nakama、上海同源地形，传输层双向注入，不修改第三方插件），每个客户端映射独立上游 socket。票据路由指向代理 `17939`，专服监听 `17938`；准入 HTTP（`8768`）不经过故障注入。固定 seed 只保证同一报文序列得到相同的注入决定，OS 调度和 ENet 重传仍会改变实际序列。

| profile | 每方向延迟 | 抖动 | 丢包 | 额外延迟重排 |
|---|---:|---:|---:|---:|
| local | 0ms | 0 | 0 | 0 |
| mild | 40ms | ±15ms | 1% | 2% |
| lossy | 100ms | ±40ms | 3% | 5% |

实际 UDP 丢包不等于可靠 RPC 丢失，ENet 会重传。每轮报告保存 profile、seed、收发／丢弃／重排报文数和代理错误；出现代理错误即判失败。

```bash
python -m tools.verify_network_matrix --godot <Godot.exe>            # 默认 12 项
python -m tools.verify_network_lifecycle --godot <Godot.exe> --profile mild --fault <disconnect_freeze|disconnect_baseline|disconnect_clocks|disconnect_arming|hold_baseline_ack|authority_stop>
python -m unittest tests.test_udp_impairment -v
```

默认 12 项：mild／lossy 各用 seed `202609 202610 202611` 跑完整生命周期（6 项）；mild 下在 freeze／baseline／clocks／arming 四个阶段各强杀一次新客户端；故意不确认基线；停止准入 HTTP。阶段断线通过仅供自动化使用的 `hold_*` 钩子实现，不穷举阶段内所有竞态。结果分 `recovered` 和 `expected_shutdown` 两类分别统计；已存在的报告目录会被拒绝，不覆盖。

- **首轮单项（2026-09-19）**：各档通过，屏障暂停约 34–60／557–896／1143–2051ms（local／mild／lossy）；安装基线阶段断线能恢复剩余玩家，不确认基线时 15 秒后关闭。首次 mild 测试暴露 RemoteState 尚未创建时服务端就开始发状态，由此引入 arming → armed 屏障并移除 300ms 排空等待。
- **首轮矩阵** `.cache/network-matrix/20260919-151032-2b76f3/`：clocks 阶段断线**失败**，ENet 默认失联检测慢于 15 秒屏障；修复为 `set_timeout(5, 1000, 5000)`，原失败保留。
- **修复后矩阵** `…20260919-152132-1faddc/`：**12/12 符合预期**（10 恢复、2 预期关闭）；准入停止后约 10.83 秒退出；32 次屏障暂停 434–2805ms。

`pause_ms` 只统计屏障暂停，不含地形加载、认证和 ENet 失联检测。三个 seed 属于小样本回归，不代表 P95／P99 或成功率保证。

## 历史断连的已知事实

原始三端日志只能确认：所有者释放后，专服进入只有 1 名参与者的 barrier 3；旁观者最后看到交付 2 废料，随后报 `BLOCK_FAIL Server disconnected`，没有 barrier 3 基线安装记录；专服接着释放旁观者（barrier 4 空场），所有者以 epoch 2 返回。当时没有 `NETWORK_TRACE`、ACK、ENet RTT／丢包或帧间隔记录，无法区分传输丢失、客户端阻塞还是屏障顺序问题。原文件 SHA-256 清单见 `.cache/r0/historical-evidence.json`。若再次出现相同故障，需保留 seed、退出注入时刻、专服成员／屏障状态、两端传输与帧间隔，必要时抓包；只有针对该因果链的修复通过定向回归，才能改写为已修复。

<a id="baseline-20260924"></a>

## 基线复核（2026-09-24）

版本 `382756f` 加工作区修改；Linux 专服 `bsc-block:r0-diagnostics`（`sha256:ab302b0d991cd9ced94fa8b1b9dbb0683fd8dc928abac56fc754557198f461e2`），后端 `bsc-admission:m4-release`。

- 主动菜单离开原先也输出 `transport_peer_disconnected / unknown_enet_signal`，现改为 `departure_requested`；两者共用 `_queue_departure()`，协议、租约和超时不变。
- `verify_online_residents` 在认证前就写入未完成报告，保留 seed、退出方式、弱网配置与镜像；`verify_resident_exits` 支持 `--seed`、`--backend-image`、`--headless`，失败不会被后续成功覆盖。

GUT 90/90、Python 171/171、Go 非缓存全量、Linux release 构建通过。双 Windows 图形客户端退出集成测试 **12/12**：Windows lossy（seed 2026092401）与 Linux release lossy（2026092402）各 kill、leave、window、network、simultaneous 5/5；Linux local kill 2/2；Linux 休眠／后端重启／唤醒 5/5。成员屏障矩阵（2026092403）**首次 6/7**：`authority_stop` 实际是先触发已有的 15 秒 `Checkpoint durability deadline exceeded` 保护（早于 19 秒租约截止），验证器只接受租约丢失；修正后同 seed 独立复测通过（13.243 秒退出），原矩阵记录仍为 6/7，其余 6 项没有重跑。这是测试缺陷，不是历史断连的根因。lossy 为双向 100ms、±40ms 抖动、3% 丢包、5% 乱序。

```powershell
python -m tools.verify_resident_exits --godot <Godot.exe> --repeat 1 --seed 2026092401 --udp-profile lossy
python -m tools.verify_resident_exits --godot <Godot.exe> --repeat 1 --seed 2026092402 --udp-profile lossy --docker --block-image bsc-block:r0-diagnostics --backend-image bsc-admission:m4-release
python -m tools.verify_network_matrix --godot <Godot.exe> --seeds 2026092403 --profiles lossy
python -m tools.verify_resident_sleep --godot <Godot.exe> --block-image bsc-block:r0-diagnostics --backend-image bsc-admission:m4-release
```

必须使用隔离身份服务，不要指向真实存档端口。

<a id="acceptance-20260921"></a>

## 殖民地可靠性验收跟进（2026-09-21）

更早的退出矩阵、30 分钟隔离生产与首轮诊断见 [正常殖民地入口](CONTROLS_ENTRY.md#colony-entry)。

**正常入口 30 分钟长测**（`grid-v1/3009/1214`，已有身份和两名居民，无 fixture；归档 `.cache/normal-entry-endurance/20260921-115956-10afd40f/`）：四轮“携物停工 → 恢复 → 所有者离开 35 秒以上 → 旁观者继续看到交付 → 同身份返回”。1803.2 秒／161 点；库存 292→400，累计预算 36→144（跨 9 次补充）；generation 不变，所有者 epoch 6；每点 resources + 未交付托管 + inventory = 53176；旁观者内存 521→526 MiB。成员恢复暂停约 73–103ms。结束后专服提交 `BLOCK_SLEEP_COMMITTED 1891`，休眠后总量仍为 53176，重放通过。第一轮部分截图被其他窗口遮挡，不作为 UI 证据。`tools/exercise_normal_entry_ui.py` 会推进真实殖民地生产，使用前核对 PID 与目标殖民地。

**refill HTTP 崩溃窗口**（`tools/verify_refill_http_crash.py`）：`--phase before` 不转发并终止 Godot，事件 0、资源 88 不变、已确认库存 9 保留；`--phase after` 上游已提交但响应不返回，事件 1、资源 76，重启后继续交付未重复扣料。两轮都校验恢复快照、居民守恒、库存不回退和全链重放。只验证 HTTP 边界与进程退出，不证明断电或磁盘损坏安全。

**弱网与指标：** 退出矩阵增加 `--udp-profile` 与固定 seed，Linux release＋双图形 kill／network lossy 4/4。新增可选指标 `field_checkpoint_commit_ms`、`field_refill_commit_ms`、`player_checkpoint_commit_ms`、`player_sleep_commit_ms`（Windows 60 秒短测居民／玩家检查点最大 28.8／37.1ms）。2026-09-24 弱网回归中 leave seed 20260926 与 simultaneous seed 20260928 通过；network seed 20260927 首次因断网者 HUD 在 ENet 关闭帧查询 authority 报错，改为从准入 `own_id` 读取生命后通过（失败档 `20260924-083255-b3e1e13d` 保留），不是历史断连的根因。提交 `7818b39`（退出矩阵、诊断与长测工具）、`751cbd9`（空 OSM atlas 区块漏识别）；当时 Python 136、GUT 45、Go 全量通过。

## 限制与未覆盖

成员变化会暂停全区块，不是无停顿热加入；一次性票据兑换不盲目重试，兑换响应丢失后的对账和客户端自动重新登录未实现。未覆盖：Nakama 中断、会话撤销传播、多名玩家在不同屏障阶段同时掉线、长期网络分区、重试风暴、极端延迟／带宽限制／恶意流量、大样本统计，以及替代 32 代上限的旧节点回收。
