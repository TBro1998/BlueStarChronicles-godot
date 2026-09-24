# R0 可靠性：收口决定与验收记录

> 本文合并同主题的协议、实现与验收资料。带日期的结果保留当时范围；当前阶段状态以 [开发计划](../DEVELOPMENT_PLAN.md) 为准。

## 当前收口决定

**R0 已按用户确认收口。** 用户明确要求忽略历史旁观者偶发断连，该问题作为已接受的遗留风险保留，不再阻塞开发或容量分档。没有查明根因，也没有把它标为修复；原失败归档保持不变。本轮诊断与验证器修正、12/12 退出回归及恢复结果见下文。

下方带日期的“未关闭／阻塞”是用户接受风险之前的历史结论，已由本节收口决定替代。当前容量和下一轮工作统一见 [开发计划](../DEVELOPMENT_PLAN.md)。

## 内容导航

- [R0 可靠性基线复核（2026-09-24）](#baseline-20260924)
- [殖民地可靠性验收跟进（2026-09-21）](#acceptance-20260921)

<a id="baseline-20260924"></a>

## R0 可靠性基线复核（2026-09-24）

### 当时结论与版本（收口决定前）

**R0 仍未关闭。** 本轮补齐了退出原因的诊断区分和失败参数归档，并复测退出、屏障与资源恢复路径；这些修改不构成历史旁观者断连的根因修复。按 [开发计划](../DEVELOPMENT_PLAN.md) 的完成标准，不能用通过次数替代根因证据，也不能解锁 M5 扩容。

源码基线为 `382756fa0d0c075bf49c1a9f2f9778f9995eb53c` 加本轮工作区修改。Linux 专服由本轮源码重新 staging、导入及 release 导出：`bsc-block:r0-diagnostics`，镜像 ID `sha256:ab302b0d991cd9ced94fa8b1b9dbb0683fd8dc928abac56fc754557198f461e2`。Go 测试使用当前源码；Linux 集成使用既有 `bsc-admission:m4-release`，本轮没有修改 Go 业务代码。客户端使用 Godot `4.7.2.stable.official.ed1daf0bf`。

### 历史失败重新核查

原归档 `.cache/online-residents/20260921-092209-e3c13157/` 保持原样。提取记录及 SHA-256 清单在 `.cache/r0/historical-evidence.json`；没有向原日志补写时间戳或把旧失败改为通过。

可由原始日志确认的顺序：

1. 专服 `server.log:81` 释放所有者；第 3 次屏障只有一个参与者。
2. 旁观者日志最后一次居民视图已看到交付 2 废料；之后报告 `BLOCK_FAIL Server disconnected`，没有第 3 次基线安装或恢复记录。
3. 专服随后释放旁观者，进入第 4 次空屏障；所有者以 epoch 2 返回，进入第 5 次屏障。
4. 当时测试最后因旁观日志含错误判为失败；资源重放通过不能抵消这次断连。

原日志没有 `NETWORK_TRACE`、冻结 ACK、ENet RTT/loss 或进程帧间隔记录；Go 日志为空。专服释放事件说明会话被释放，不能证明是谁先关闭传输，也不能证明 ENet 超时、屏障拒绝、进程停顿中的任何一个就是根因。不同进程没有完整统一时间戳，不能按文件行号拼接出精确跨进程时间线。

关键原文件摘要：

| 文件 | SHA-256 |
|---|---|
| `summary.json` | `1360a2d915283457e97fcd1377e16478dc00ce07a76bff2afcbf03b6605f578a` |
| `server.log` | `b12b513b5b2da87b35a39f837da2ee52ec36d6b62b2d0b49e2add87411f28a62` |
| `observer.log` | `59aa50445dbcc2055da1088824945e7d3b5d9ae0d8f11db284d3b2e60b51cb67` |

### 本轮修正

- `LifecycleSession.request_departure()` 原来调用 `_disconnected()`，导致主动菜单离开也输出 `transport_peer_disconnected / unknown_enet_signal`。现在主动退出输出 `departure_requested`；真正的 ENet 信号继续输出 `transport_peer_disconnected`。两者共用 `_queue_departure()` 撤销控制权、释放会话和处理被中断的屏障，不更改协议、租约或任何超时。
- 定向 GUT 覆盖旧 epoch 无权退出、重复退出只排队一次、主动退出不伪造传输信号，以及真实断线中断安装屏障后的清理。
- `verify_online_residents` 在身份认证之前先写入未完成报告，成功与失败均保留 seed、退出方式、弱网配置、运行平台及镜像参数。认证或启动前失败不会再没有测试参数。失败详情仍同时保留在执行日志。
- `verify_resident_exits` 支持显式 `--seed`、`--backend-image` 和非关窗场景的 `--headless`，矩阵逐项保存完整命令；一次失败不会因后续成功被覆盖。新增 Python 测试验证这个约束。

### 验证与隔离

使用临时 Nakama/PostgreSQL 身份容器、随机设备身份、每轮独立数据库及专服／准入容器。既有安装和真实殖民地没有参与测试。结束后已清理本轮测试容器与网络，身份备份在 `.cache/r0/identity-backup.dump`，日志与测试数据库保留在各轮归档；修改文件摘要在 `.cache/r0/source-manifest.json`。弱网为双向 100ms 延迟、±40ms 抖动、3% 丢包、5% 乱序；seed 仅固定给定报文到达顺序下的随机决策，不保证操作系统调度完全相同。

本轮部分验证同机并行，因此不作为容量或性能预算证据。图形退出矩阵运行独立居民验证场景，不冒称重新完成真实地图菜单的 M5 长测；正常入口的既有证据继续引用 [M5 验收](../m5-acceptance/README.md)。

已完成的自动化验证：

| 验证 | 结果 | 本机日志 |
|---|---|---|
| GUT 退出／准入定向 | 7/7 | `.cache/r0/gut-recovery.log` |
| GUT 全量 | 90/90 | `.cache/r0/gut-all.log` |
| Python 证据归档、时间线与弱网定向 | 10/10 | `.cache/r0/evidence-tests.log` |
| Python 全量（最终） | 171/171 | `.cache/r0/python-final.log` |
| Go 非缓存全量 | 通过 | `.cache/r0/go-all.log` |
| Linux 导入及 release 镜像构建 | 通过 | `.cache/r0/build.log` |

集成退出测试 **12/12 通过**；全部使用双 Windows 图形客户端，原生 Windows 与 Linux release 专服分别测试。每轮覆盖旁观权限拒绝、连续交付／相同库存、退出后旁观者存活与新交付、同身份 epoch 2 返回、携物停工和完整事件重放。

| 专服／网络 | seed | 场景与结果 | `.cache/` 下归档 |
|---|---|---|---|
| Windows / lossy | 2026092401 | kill、leave、window、network、simultaneous：5/5 | `resident-exit-matrix/20260924-094937-27e4c51c/` |
| Linux release / lossy | 2026092402 | 同上：5/5 | `resident-exit-matrix/20260924-095308-37c82c7e/` |
| Linux release / local | 2026092404、2026092405 | 与历史更接近的 kill：2/2 | `resident-exit-matrix/20260924-095856-2551f377/` |
| 成员屏障矩阵 | 2026092403 | 首次 6/7；失败及修正见下文 | `network-matrix/20260924-095414-3cf0ce/` |
| Linux 休眠／后端重启／唤醒 | 不使用 UDP 随机故障 | 5/5，在线／休眠库存守恒与日志重放 | `resident-sleep/20260924-095440-60548ded/` |

Windows leave 样本 `online-residents/20260924-095135-624eb496/server.log` 清楚区分了 `departure_requested → session_released → barrier_begin → 真正 transport_peer_disconnected`，旁观者随后完成屏障。没有把主动菜单请求记录成传输超时。

#### 新失败：authority_stop 验证器误报

原矩阵保持 **6/7 失败状态**，不重写为通过。`06-mild-2026092403-authority_stop/server.log` 记录了心跳重试，最后在租约还剩 3179ms 时，以 `Checkpoint durability deadline exceeded` 停服。代码已有 15 秒持久化确认截止保护，可能早于 19 秒租约确认截止触发；验证器却只允许租约丢失。因此这次失败的直接原因是验证器遗漏已有的、更早的安全退出路径，而非专服没有按期停服。

新增 `tests/test_network_lifecycle_report.py` 定向用例，覆盖两个允许原因、同原因 failure trace、唯一错误、非 1 退出码、超出 20 秒和意外脚本错误。修正前测试失败记录 `.cache/r0/authority-regression-before.log`；修正后 `.cache/r0/authority-regression-after.log` 6/6（含退出归档测试）。`authority_shutdown_reason()` 保持 20 秒上限和严格日志检查，只接受这两种已有保护，不改变服务器截止时间。

同 seed 的独立复测 `network-lifecycle/mild-authority_stop/2026092403-d15b276ee316fd02/` 通过：注入后 **13.243 秒**退出，原因仍是 `Checkpoint durability deadline exceeded`。矩阵其余 6 项没有因这次验证器改动重跑；初次失败与独立复测分别保留。这个已证实的测试缺陷同样**不是历史旁观断连的根因**。

复跑入口（须先提供隔离身份服务；不要把真实存档端口当作测试目标）：

```powershell
python -m tools.verify_resident_exits --godot E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe --repeat 1 --seed 2026092401 --udp-profile lossy
python -m tools.verify_resident_exits --godot E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe --repeat 1 --seed 2026092402 --udp-profile lossy --docker --block-image bsc-block:r0-diagnostics --backend-image bsc-admission:m4-release
python -m tools.verify_network_matrix --godot E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe --seeds 2026092403 --profiles lossy
python -m tools.verify_resident_sleep --godot E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe --block-image bsc-block:r0-diagnostics --backend-image bsc-admission:m4-release
```

### 根因调查留档（不再作为本轮关闭条件）

需要捕获与历史故障相符的、所有者退出后旁观者异常断连案例，并通过三端时间线或受控故障注入证明因果关系。必须保留对应 seed、退出注入时刻、专服成员／屏障状态、双方传输与帧间隔证据；必要时在隔离身份环境补充报文捕获。只有针对该因果链的修复在定向回归中成立，且资源闭环不退化，才能勾选根因修复并关闭 R0。

<a id="acceptance-20260921"></a>

## 殖民地可靠性验收跟进（2026-09-21）

### 结论与门槛

持续生产、正常入口 30 分钟混合操作、refill HTTP 崩溃窗口和全量测试的缺口已补齐。**整体可靠性仍未关闭**：历史归档 `20260921-092209-e3c13157` 的旁观者偶发断连未复现，不能给出经验证的根因或声称已修复。保留诊断和可重复回归，玩家同步优化继续阻塞。

没有增加居民上限、延长 ENet／屏障／租约超时、改预测或重连基线协议，也没有升级现有正常入口开发栈。历史失败与先前阶段记录保留在 [正常入口文档](../m1-controls/COLONY_GAME_ENTRY.md)，以下为后续补证，不覆盖旧失败。

### M5 复核补充（2026-09-24）

[本轮 M5 报告](../m5-acceptance/README.md) 保留历史故障并补充 30 分钟真实菜单混合长测，未以新通过覆盖旧失败。重读历史三端日志，只能确认所有者释放后 barrier 3 缺旁观者基线安装记录、随后旁观者被释放；缺少当时传输和确认细节，根因仍未关闭。

新弱网回归：Windows headless、lossy 100ms±40ms／3%丢包／5%乱序，leave seed=20260926、simultaneous seed=20260928 通过。network seed=20260927 首次旁观者存活、继续交付、返回及重放通过，但断网者 HUD 在 ENet 关闭帧查询 peer authority 导致错误；改为按准入 `own_id` 读权威生命，GUT 定向及同 seed 复测通过。失败档 `20260924-083255-b3e1e13d` 和修复复测 `20260924-083811-6de4f722` 均保留。这是生命周期 UI 清理问题，**不是历史旁观者断连的根因关闭**。没有调整任何超时、预测协议或正式容量。

### 正常入口长测

两个客户端都从 `project.godot` 主场景的地图进入 `grid-v1/6024/2426`，经正常殖民地菜单分别选玩家 1／玩家 2。使用已有持久身份与原有两名居民，未使用 fixture、测试任务 RPC 或测试命令文件。所有者由 Godot 编辑器运行，旁观者为独立 Windows 图形进程；专服为现有 Linux 动态开发容器，未热更镜像。

先实际点击所有者返回菜单，再同身份进入；之后用 Windows 鼠标消息执行四轮：等待携物 → 点击停止 → 数据库确认交付和停止 → 点击恢复 → 所有者离开 35 秒以上 → 旁观者继续看到交付 → 同身份返回。输入只发给指定进程，观察 UI、数据库和客户端日志交叉验证。

归档：`.cache/normal-entry-endurance/20260921-115956-10afd40f/`。

| 项目 | 结果 |
|---|---|
| 墙钟时长／采样 | 1803.2 秒／161 个采样点 |
| 库存废料 | 292 → 400 |
| 累计现场预算 | 36 → 144，跨 9 次补充 |
| 任务修订 | 0 → 8，四组携物暂停／恢复 |
| 居民 | 原有两名，ID 集合不变 |
| 部署 | 整轮 generation 不变，没有误休眠 |
| 活动会话 | 恰好两条；所有者 epoch 6、旁观者 epoch 1 |
| 守恒 | 每点 resources + 未交付托管 + inventory = 53176 |
| 本次现场交付 | inventory - delivered 始终为入场前基数 258 |
| 旁观者 working set | 521.24 → 525.88 MiB，峰值 525.90 MiB |
| 后 8 分钟内存 | 551419904–551444480 B，约 24 KiB 波动 |
| 服务端 Docker 内存 | 首尾约 143.1 → 145.2 MiB |

每次现场快照还验证 `stock + dropped + cargo + reserved + delivered = budget`，未将已有库存误当作本次交付。五次所有者离开／返回中旁观者保持在线；专服日志中的成员恢复暂停约 73–103 ms。长期无泄漏和无限重连不在本轮证明范围；当前仍有既有 32 次基线代次上限。

长测完成后正常离开两个客户端，专服提交 `BLOCK_SLEEP_COMMITTED 1891`。休眠后库存 408、资源 52766、两份 reserved 托管物资，总量仍为 53176；事件日志重放通过。`server-final.log`、`observer.log`、`active-sessions.json`、`replay-before-sleep.json`、`replay-after-sleep.json` 与采样文件均在该归档。测试启动的游戏进程已关闭；原有开发栈保留，采集任务保持进入测试前的工作状态。

四轮 UI 记录：`.cache/normal-entry-ui/progress.json`、`summary.json` 和截图。第一轮部分截图被并行测试窗口遮挡，**不作为 UI 证据**；后续修正为仅截图期间将目标窗口临时置顶。有效旁观截图另见 `.cache/normal-entry-observer-proof.png`、`.cache/normal-entry-midpoint.png` 和归档 `observer-final.png`。所有者编辑器游戏日志 run ID `r6687354-1` 有 107 条记录、无丢弃、无 error；包含 8 次成功任务回复和 epoch 1→6。正常入口专服是既有镜像，不声称它已包含本轮新增全部诊断字段。

工具：`tools/monitor_normal_entry.py` 为只读守恒／内存监控；`tools/exercise_normal_entry_ui.py` 操作已有窗口，**会推进真实殖民地生产**；`tools/native_game_input.py` 为 Windows 鼠标、键盘和截图辅助。使用前核对窗口 PID、布局及目标殖民地，不能把随机窗口坐标当通用无界测试。

### Godot refill HTTP 崩溃窗口

`tools/verify_refill_http_crash.py` 启动隔离 Go 服务和真实 Godot 专服，以本地 HTTP 代理拦截第一次 refill：

- `--phase before`：不转发 refill，立即终止 Godot；事件数 0，资源保持 88，已确认库存 9 保留。归档 `.cache/refill-http-crash/20260921-114201-before-1f2667cf/`。
- `--phase after`：上游事务提交成功，但响应不返回 Godot，立即终止 Godot；事件数 1，资源 76，确认库存 12。重启后继续交付至 21，未重复扣料。归档 `.cache/refill-http-crash/20260921-114201-after-ee91fd40/`。

两轮都检查恢复初始快照与持久快照完全一致、恢复不扣资源、居民守恒、已确认库存不回退、全链重放及 Godot 错误日志。恢复后的下一次 refill 仍在提交前拦住，避免把未提交交付宣称为已确认。代理单元测试证明 before 未到上游、after 已到上游但客户端未收到响应。

```powershell
python -m tools.verify_refill_http_crash --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --phase before
python -m tools.verify_refill_http_crash --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --phase after
```

这是 HTTP 边界和进程退出验证，不是磁盘损坏、断电或事务内部任意机器指令处的故障证明。此前 Go 子进程无清理退出、数据库重开幂等、13 单位真正耗尽和居民休眠回归仍保留。

### 补充弱网与指标

居民退出矩阵增加 `--udp-profile local|mild|lossy` 及固定 seed。lossy 为双向 100 ms 延迟、±40 ms 抖动、3% 丢包、5% 乱序；统计确认实际发生丢包与乱序。Linux release＋双图形 kill／network 各两轮 **4/4 通过**，归档 `.cache/resident-exit-matrix/20260921-120817-df5fe87b/`。与正常入口部分同机并行，不能当作独占性能测试。

现有可选 runtime metrics 增加 `field_checkpoint_commit_ms`、`field_refill_commit_ms`、`player_checkpoint_commit_ms`、`player_sleep_commit_ms`，计时包括快照编码、HTTP 重试和确认安装，不改变周期或持久化期限。客户端不持有部署租约，诊断中的剩余租约改为 `null`，避免把负值误认为过期。

原生 Windows 专服 60 秒指标短测通过，归档 `.cache/online-residents/20260921-121927-0d106538/`：居民与玩家检查点各 63 次，确认最大耗时分别 28.832 ms／37.093 ms。短测未触发 refill／sleep，不伪造这两项数字；并非 Linux 正常入口耗时或 SQLite 单独提交时间。更早的 Linux 30 分钟隔离运行 field HTTP 最大 393 ms 仍作为独立证据。汇总工具现区分原生与 Docker，短测标签也只报告实际确认的暂停／恢复命令数量。

### 测试与提交

- `7818b39`：退出矩阵、诊断和隔离长测工具。
- `751cbd9`：单独修复空 OSM atlas 区块漏识别 v6 提取器的问题。原测试已覆盖空／非空区块资源模型一致性，不改资源数量或世界数据来源。
- Python 全量 **136 项通过**：`.cache/reliability-final-python-all.log`。
- GUT **45 项通过**：`.cache/reliability-final-gut-all.log`。
- Go 全量 test 通过；此前 Linux 全量 race／vet 通过，本次 HTTP 工具没有修改 Go 运行逻辑。

**仍阻塞的事项只有不能用通过次数替代的根因证据**：历史旁观者偶发断连没有复现，不能选择一个推测作为修复。后续出现相同故障时，应保存已有三端诊断、ENet 统计、帧间隔与服务端时间线，必要时增加报文捕获。玩家实际发送分类计数与距离对照实验仍遵守原顺序，尚未启动。
