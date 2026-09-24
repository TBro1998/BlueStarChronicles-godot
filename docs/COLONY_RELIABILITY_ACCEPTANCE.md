# 殖民地可靠性验收跟进（2026-09-21）

## 结论与门槛

持续生产、正常入口 30 分钟混合操作、refill HTTP 崩溃窗口和全量测试的缺口已补齐。**整体可靠性仍未关闭**：历史归档 `20260921-092209-e3c13157` 的旁观者偶发断连未复现，不能给出经验证的根因或声称已修复。保留诊断和可重复回归，玩家同步优化继续阻塞。

没有增加居民上限、延长 ENet／屏障／租约超时、改预测或重连基线协议，也没有升级现有正常入口开发栈。历史失败与先前阶段记录保留在 [正常入口文档](COLONY_GAME_ENTRY.md)，以下为后续补证，不覆盖旧失败。

## M5 复核补充（2026-09-24）

[本轮 M5 报告](M5_ACCEPTANCE.md) 保留历史故障并补充 30 分钟真实菜单混合长测，未以新通过覆盖旧失败。重读历史三端日志，只能确认所有者释放后 barrier 3 缺旁观者基线安装记录、随后旁观者被释放；缺少当时传输和确认细节，根因仍未关闭。

新弱网回归：Windows headless、lossy 100ms±40ms／3%丢包／5%乱序，leave seed=20260926、simultaneous seed=20260928 通过。network seed=20260927 首次旁观者存活、继续交付、返回及重放通过，但断网者 HUD 在 ENet 关闭帧查询 peer authority 导致错误；改为按准入 `own_id` 读权威生命，GUT 定向及同 seed 复测通过。失败档 `20260924-083255-b3e1e13d` 和修复复测 `20260924-083811-6de4f722` 均保留。这是生命周期 UI 清理问题，**不是历史旁观者断连的根因关闭**。没有调整任何超时、预测协议或正式容量。

## 正常入口长测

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

## Godot refill HTTP 崩溃窗口

`tools/verify_refill_http_crash.py` 启动隔离 Go 服务和真实 Godot 专服，以本地 HTTP 代理拦截第一次 refill：

- `--phase before`：不转发 refill，立即终止 Godot；事件数 0，资源保持 88，已确认库存 9 保留。归档 `.cache/refill-http-crash/20260921-114201-before-1f2667cf/`。
- `--phase after`：上游事务提交成功，但响应不返回 Godot，立即终止 Godot；事件数 1，资源 76，确认库存 12。重启后继续交付至 21，未重复扣料。归档 `.cache/refill-http-crash/20260921-114201-after-ee91fd40/`。

两轮都检查恢复初始快照与持久快照完全一致、恢复不扣资源、居民守恒、已确认库存不回退、全链重放及 Godot 错误日志。恢复后的下一次 refill 仍在提交前拦住，避免把未提交交付宣称为已确认。代理单元测试证明 before 未到上游、after 已到上游但客户端未收到响应。

```powershell
python -m tools.verify_refill_http_crash --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --phase before
python -m tools.verify_refill_http_crash --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --phase after
```

这是 HTTP 边界和进程退出验证，不是磁盘损坏、断电或事务内部任意机器指令处的故障证明。此前 Go 子进程无清理退出、数据库重开幂等、13 单位真正耗尽和居民休眠回归仍保留。

## 补充弱网与指标

居民退出矩阵增加 `--udp-profile local|mild|lossy` 及固定 seed。lossy 为双向 100 ms 延迟、±40 ms 抖动、3% 丢包、5% 乱序；统计确认实际发生丢包与乱序。Linux release＋双图形 kill／network 各两轮 **4/4 通过**，归档 `.cache/resident-exit-matrix/20260921-120817-df5fe87b/`。与正常入口部分同机并行，不能当作独占性能测试。

现有可选 runtime metrics 增加 `field_checkpoint_commit_ms`、`field_refill_commit_ms`、`player_checkpoint_commit_ms`、`player_sleep_commit_ms`，计时包括快照编码、HTTP 重试和确认安装，不改变周期或持久化期限。客户端不持有部署租约，诊断中的剩余租约改为 `null`，避免把负值误认为过期。

原生 Windows 专服 60 秒指标短测通过，归档 `.cache/online-residents/20260921-121927-0d106538/`：居民与玩家检查点各 63 次，确认最大耗时分别 28.832 ms／37.093 ms。短测未触发 refill／sleep，不伪造这两项数字；并非 Linux 正常入口耗时或 SQLite 单独提交时间。更早的 Linux 30 分钟隔离运行 field HTTP 最大 393 ms 仍作为独立证据。汇总工具现区分原生与 Docker，短测标签也只报告实际确认的暂停／恢复命令数量。

## 测试与提交

- `7818b39`：退出矩阵、诊断和隔离长测工具。
- `751cbd9`：单独修复空 OSM atlas 区块漏识别 v6 提取器的问题。原测试已覆盖空／非空区块资源模型一致性，不改资源数量或世界数据来源。
- Python 全量 **136 项通过**：`.cache/reliability-final-python-all.log`。
- GUT **45 项通过**：`.cache/reliability-final-gut-all.log`。
- Go 全量 test 通过；此前 Linux 全量 race／vet 通过，本次 HTTP 工具没有修改 Go 运行逻辑。

**仍阻塞的事项只有不能用通过次数替代的根因证据**：历史旁观者偶发断连没有复现，不能选择一个推测作为修复。后续出现相同故障时，应保存已有三端诊断、ENet 统计、帧间隔与服务端时间线，必要时增加报文捕获。玩家实际发送分类计数与距离对照实验仍遵守原顺序，尚未启动。
