# 正常殖民地入口、连续现场生产与开发栈升级

> **阅读范围：** 本文保留入口操作及历次开发栈验收。R0–M5 已按当前计划收口；历史可靠性阻塞已按用户决定解除，文末旧进度不作为当前待办。 见 [开发计划](../DEVELOPMENT_PLAN.md)。

> 后续验收与当前门槛见 [可靠性验收跟进](../r0-reliability/README.md#acceptance-20260921)：正常入口 30 分钟混合操作和 refill HTTP 崩溃窗口已补齐，历史偶发断连根因仍未关闭。本文保留各阶段的原始证据与当时限制。

> 2026-09-23 源码客户端已接入俯视镜头及行动／建造预览／管理三模式：按 **3** 打开原有居民面板，按 **1** 返回行动。旋转、缩放及完整按键见 [M1 记录](README.md#initial-implementation)。本轮补齐的隔离正常地图／菜单实操和 Linux 休眠复测见 [M1 跟进验收](README.md#normal-entry-acceptance)，原开发栈未升级；下文历史报告仍按当时版本理解。

## 使用方式（不运行验证脚本）

在项目根目录启动两次正常游戏，或在 Godot 编辑器运行主场景：

```powershell
& 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe' --path .
```

1. 地图选择区块 → **进入区块世界** → 殖民地菜单。菜单先经 Nakama 验证身份，再准备并下载该区块真实数据，不使用测试存档或离线身份。
2. 同机双客户端分别选择 **玩家 1** 和 **玩家 2**。槽位对应持久的 `user://colony-player-1.json` / `colony-player-2.json`。重新启动仍选择原槽位；同时选择同一槽位不是两个玩家。
3. 未认领区块可认领，也可先进入观察。已认领但无人时，所有者在菜单登记居民，再进入。当前现场仍最多 3 人；存在现场托管时暂锁定登记，所有玩家离开并休眠后可再登记。
4. 所有者进入后选择居民，点击 **分配 / 恢复采集废料**。停止任务会先交付手中物资。旁观者可以看居民和库存，但不能认领、登记或修改任务。
5. 点击 **离开殖民地 / 返回区块菜单**，或关闭客户端。最后一人离开后，专服按原空闲预算持久交接并休眠。菜单的库存／运行模式是读取时快照，点击刷新取得最新状态。
6. 从同一菜单重新进入，或重新启动游戏、选择原身份槽位和区块。网络故障时正常入口返回菜单并显示错误，不直接退出整个游戏。

本轮真实 UI 操作使用 `grid-v1/6024/2426`（中心 121.225°, 31.325°）：原先未认领，现由本机玩家 1 认领并有两名居民。没有重置该区块资源，也没有覆盖原有上海殖民地所有权。不要删除身份文件，否则不能用新身份管理这个殖民地。

**只读地形预览入口及专用实现已删除**，正式界面只走身份验证与联网准入。菜单建立据点、装载/卸下废料也已删除；据点改由现场建筑施工完成后建立，材料从人物背包扣除，见 [据点建筑](../OUTPOST_CONSTRUCTION.md)。独立测试用的本地居民实验仍不是持久经济入口。

## 行为与权威边界

- 公共领域读取允许已验证的旁观者读取；写入仍受 Go 所有权检查。`can_claim` / `can_manage` 只是 UI 提示，不替代服务端授权。
- 认领／登记的请求 ID 和内容在发送前写入本机待确认记录；传输失败后刷新重试相同内容，不另发新 ID。新建居民使用稳定随机 ID。一般认领／登记不绑定后台推进序号，以免每分钟追赶导致正常操作误报 CAS 冲突；唯一登记、所有权和命令幂等检查仍在 Go 事务内执行。现场任务保留独立 `task_revision` CAS。
- 开启 online 的专服先读取殖民地。未认领或没有可进入现场的居民时保持等待，不申请无效现场写权，角色准入和普通休眠仍可运行。每 2 秒检查是否可激活；真正布局／世界版本错误仍失败关闭，不用“等待”吞掉数据损坏。
- 普通客户端只显示专服状态，不运行搬运 AI，也不计算入库或资源扣除。

## 连续批次

新增内部 `field/refill`，不向客户端开放服务器凭据。

1. 专服等待旧批次无待领取、无携带和无预订，且有存活居民执行采集任务。
2. 冻结模拟，用当前 writer、generation、revision 和最终快照请求补充。
3. Go 校验原预算守恒、计数单调、写租约和 CAS，在**同一个事件／SQLite 事务**中结算未确认交付、扣除下一批有限区块资源、增加累计预算及现场 stock。
4. 请求 ID 重试只返回原收据；响应丢失或进程恢复不会重复扣资源。专服仅在确认后安装新的 stock。
5. 区块资源不足 12 时分配剩余量；零余量不伪造补给，居民仍可进入观察和停止。累计 delivered/budget 不按批次清零，从而保留已有检查点、休眠和回收守恒协议。遗留 dropped 仍占用未交付托管容量，不因补充被删除或复制。

界面分别显示 **本批待领取数**、**区块余量**、**本批已完／等待补充**、**区块资源耗尽**、**已暂停／待命**和**恢复采集**。仍只覆盖废料现场生产，不提高 3 人上限。

## 定向优化与实测

未更换数据库、调度层、网络库或部署架构。

- 敌人查询：每步建阵营索引，跳过同阵营，查询时检查实时生命值；保留原插入顺序的等距择敌规则。混合阵营测试逐居民对照原全扫描结果。该优化主要消除全友军场景的无效扫描；**混合敌对阵营最坏情况仍可能近平方，不声称实现了空间网格索引**。
- 居民广播：只构造一次嵌套表现视图，每接收者浅复制权限字段；诊断编码长度只计算一次。不减少更新频率或隐藏检查点工作。
- 玩家可见性与分类：记录 owner rollback 对数、remote pose 对数、居民 Variant payload 和消息数、HTTP control / field / player checkpoint 的请求数及双向 body bytes。玩家姿态仅给出语义大小估算，**不是 ENet 包级分类字节数**；没有更改 AOI 或声称减少玩家同步流量。8 人基准确认为 8 对 owner rollback、56 对 remote pose。
- 检查点：不同区块／类型的首个提交使用稳定偏移，此后维持原 2 秒间隔和原持久化截止时间。仅错开初始相位，不保证故障恢复后永不对齐。
- Go 日志：同一份规范化投影字节同时用于结果摘要和 SQL 写入，省去一次完整序列化，事件摘要与重放语义不变。

同一居民基准，2400 步／每档（120 预热、2280 测量），一次 before/after 开发机样本：

| 居民 | 无地形 p95 前 → 后 ms | 地形＋碰撞 p95 前 → 后 ms |
|---:|---:|---:|
| 1 | 0.013 → 0.015 | 0.046 → 0.041 |
| 3 | 0.025 → 0.022 | 0.090 → 0.090 |
| 16 | 0.100 → 0.085 | 0.275 → 0.248 |
| 64 | 0.742 → 0.190 | 1.588 → 1.079 |
| 128 | 2.587 → 0.385 | 4.516 → 2.024 |
| 256 | 9.899 → 0.791 | 13.103 → 4.107 |

每档前后交付数量相同，100000 单位守恒断言通过。不是线上容量开放依据。

Linux 命名卷 Go Journal 保存基准各 3 次，中位时间约 **2.193 → 2.003 ms**；分配 **138568 → 113464 B/op** 左右，约 **2827 → 2306 allocs/op**。墙钟受 I/O 和开发机噪声影响，分配减少更直接。

真实 1/2/4/8 客户端各一轮 20 秒前后基准均通过。后版增加了资源／批次状态，居民 payload 约由 4.0KB/s/人增至 4.55KB/s/人；**不把功能增加后的总流量宣称为性能改善**。本轮网络工作的结果是可解释的分类和扇出证据，不是已经解决 N×(N−1) 同步。

原始与精简测量归档见 `docs/evidence/colony-entry/`。完整本机报告：

- `.cache/capacity/20260920-224607-3495254b/summary.json`（前）
- `.cache/capacity/20260920-225020-03ffb12b/summary.json`（后）
- `.cache/entry-go-before/`、`.cache/entry-go-after/`

## 备份、部署与回滚边界

新增 `python -m tools.upgrade_colony_entry --apply`，只操作现有 `bsc-block` 多区块开发栈：

- 拒绝仍运行的动态区块和活动玩家；停止 admission/scheduler 后再次检查。
- 保留旧镜像标签及私有配置；冷复制两服务完整 `/state`（含 SQLite/WAL），对备份做 integrity_check；另用 `pg_dumpall` 备份本栈身份数据库。
- 更新批准的 Godot 不可变镜像 ID，并在调度规格中开启 `BSC_ONLINE_RESIDENTS=1`；同时更新 Go admission/scheduler。保留全部持久卷、世界数据、凭据及独立 `bsc-nakama` 栈。
- 升级前失败会恢复原控制面。**开始写入 field_refill 事件后不能只退回旧 Go 镜像**：旧版本不认识新事件；应向前修复，或在全部写者停止时整套恢复兼容冷备份／配置／镜像，恢复前再次备份新数据。工具不会自动覆盖存档做破坏性回滚。

已执行备份：

- 首次启用前：`.cache/colony-entry-upgrade/20260920-225927-2d73698c/`
- 最终源码升级：`.cache/colony-entry-upgrade/20260921-092138-19cd3909/`

这些目录含私有凭据和身份备份，**不可提交 Git 或公开分发**。`summary.json` 记录旧标签、目标摘要和检查结果。世界数据持久卷原地保留，以上不是离机灾备认证。

首次备份曾因 PostgreSQL 未设置 POSTGRES_USER、错误使用 root 而中止；工具自动恢复原控制面，修正默认用户 postgres 后重新备份升级成功。没有跳过身份备份。

## 验收证据与限制

### 正常入口 UI 操作（现有开发栈，无 fixture 建殖民地）

使用两个独立图形客户端、实际鼠标点击地图／菜单／任务按钮：

- 未认领区块直接进入成功，再离开到菜单认领并登记两名居民。
- 所有者分配任务，旁观者按钮禁用；同检查点库存一致。
- 持续生产越过首批，两个客户端库存均为 18，区块余量由 53164 变为 53152，证明已续补。
- 两客户端离开，日志出现 `BLOCK_SLEEP_COMMITTED 455`，调度器停止专服；返回后库存继续增长。
- 关闭并重启所有者客户端，从正常地图入口同身份重新进入，epoch 2，两个客户端库存均为 40。

截图：`.cache/entry-unclaimed.png`、`.cache/entry-two-clients.png`、`.cache/entry-two-refilled.png`、`.cache/entry-reconnected.png`。这是 UI 自动操作的实测记录，不冒称用户亲自验收。原地形渲染仍是现有表现，不属于美术验收。

### 隔离自动化回归（不作为正常入口替代）

- Go test / Linux race / vet / build 通过：`.cache/entry-go-race-offline.log`。网络下载失败的首次记录保留，重试使用既有 Go 模块缓存，不跳过 race。
- Godot GUT 45 项通过，Python 118 项通过：`.cache/entry-final-gut.log`、`.cache/entry-final-python.log`。
- 新 Go 测试覆盖旁观只读／拒绝写、重复认领登记、旧批次未耗尽／仍携带物资拒绝、补充事务故障不扣资源、8 路相同补充只一事件、数据库关闭重开后重试同收据、ID 内容冲突、旧代次拒绝、换 writer 恢复、最后不足 12 批次、零资源与全链重放。
- 双客户端 headless：`.cache/online-residents/20260921-092442-7aa4b161/summary.json`，5 项通过。
- 双客户端图形：`.cache/online-residents/20260921-092837-d5c10dc3/summary.json`，5 项通过。
- 居民休眠：`.cache/resident-sleep/20260921-092559-b5931ca5/summary.json`，5 项通过。
- 原现场崩溃恢复：`.cache/field-authority/20260920-231440-72d4d879/summary.json`。

**保留的失败与未覆盖项：**图形回归 `.cache/online-residents/20260921-092209-e3c13157/` 在所有者退出阶段发生旁观客户端断连，后续 headless 与图形复验均通过；根因未确认，不能据此宣称消除偶发断连。未做长时弱网、公网、混合阵营大规模、AOI 分流、包级 ENet 分类或全量生产配方验证。正常入口当前固定连接本机开发端口 Nakama 7352 / admission 8769。

### 可靠性收口跟进（仍未关闭）

优先级固定为断连根因与回归 → 持续生产长时验收 → 玩家实际发送分类计数；期间不增加居民、不扩架构、不延长 ENet／屏障／租约超时。

旧失败归档显示：所有者释放后，服务端开始 barrier 3（1 名参与者），未见该屏障基线安装，随后旁观者也被释放。专服继续提交检查点，之后接受所有者 epoch 2 重连。该证据不能证明传输超时，亦不能确定屏障失败；不按“专服退出”归因。

新增诊断：

- `NETWORK_TRACE` 带 Unix 毫秒、进程单调时钟、generation、成员、屏障阶段、ACK、待处理成员变更和租约剩余时间。记录连接、主动拒绝、成员释放、freeze／baseline／各阶段确认、恢复、心跳重试、失败与本地离开。
- `network_trace=true` 启用每秒 ENet 物理连接 RTT／方差／丢包统计；客户端只采样服务器连接，不能将 SceneMultiplayer 中继玩家 ID 当作物理 ENet peer。记录较长帧间隔以辅助排查主线程阻塞。
- ENet 断连信号没有给出原因时保留 `unknown_enet_signal`，不伪装为 timeout；结合两端事件、主动拒绝与屏障失败定位。跨主机墙钟应同步，进程内先后顺序以单调时钟为准。
- 验证器退出时合并 `network-timeline.jsonl`，含源日志与行号；Docker 验收也扫描实际服务端容器日志。诊断不记录凭据、票据和 HTTP 请求体。

隔离回归强化为：杀死所有者后，先等待旁观者恢复到新单人屏障，并看到新增交付、现场写权仍在线，才允许所有者重连。原先固定等待 3 秒即重连不足以证明此条件。

```powershell
python -m tools.verify_online_residents --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --network-trace --visual --docker --block-image bsc-block:reliability-trace
python -m tools.network_timeline <本轮输出目录>
```

`bsc-block:reliability-trace` 是从本轮源码独立构建的测试镜像，不是开发栈已升级的声明。已通过的短回归各 6 项：

- Windows 专服＋headless 双客户端：`.cache/online-residents/20260921-101014-a180c3d2/`。
- Windows 专服＋图形双客户端：`.cache/online-residents/20260921-101236-055a4251/`。
- Linux release 专服＋图形双客户端两轮：`.cache/online-residents/20260921-101604-7ed8c312/`、`.cache/online-residents/20260921-101928-3f9c9f95/`。

首轮新采样实现错误地读取中继玩家的 ENet peer，日志检查判失败；归档 `.cache/online-residents/20260921-100727-3e443a0e/` 保留，修正后才取得上述通过结果。此诊断错误不是旧偶发断连的根因。单独 editor 导入检查遇到现有 GDExtension DLL 复制／加载错误，不列为通过；实际客户端运行及 Linux release 构建通过。

**仍需关闭（本段为首轮状态，后续进展见下）：**原偶发故障的可复现根因及修复；正常菜单离开、窗口关闭、断网、双客户端近同时离开的重复矩阵；正常入口 30–60 分钟混合操作；跨多个批次及补充提交前后崩溃的资源守恒、携物暂停／离开、真正耗尽仍可进入／停止／重连；内存与检查点耗时趋势。上述短回归不是正常入口或长时验收的替代。玩家同步优化继续等待这些门槛，不因本轮重跑通过而解锁。

### 继续验收：退出矩阵与 30 分钟隔离生产

本轮仍不增加居民、不改架构或任何超时。测试使用独立身份、数据库和容器，没有升级正常入口开发栈。新增命令：

```powershell
python -m tools.verify_resident_exits --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --repeat 2 --docker --block-image bsc-block:reliability-trace
python -m tools.verify_online_residents --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --visual --docker --network-trace --block-image bsc-block:reliability-trace --soak-seconds 1800 --exit-mode leave
python -m tools.verify_online_residents --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --visual --docker --network-trace --block-image bsc-block:reliability-trace --exhaustion --exit-mode leave
python -m tools.summarize_resident_endurance <本轮输出目录>
```

- Linux release＋Windows 双图形退出矩阵 **10/10**：kill、leave、window、network、simultaneous 各两轮。归档 `.cache/resident-exit-matrix/20260921-104459-bf5f0f06/summary.json`，每次独立归档，失败不被重试覆盖。`leave` 是本地测试命令调用实际返回菜单函数，不冒称鼠标点击正常地图入口；`window` 为 OS `WM_CLOSE`；`network` 在 UDP 代理中只丢弃所有者双向报文；`simultaneous` 验证两人退出后空屏障完成及同身份返回，并非声称无人期间旁观者仍在线。
- 弱网屏障矩阵 **7/7**：正常、freeze/baseline/clocks/arming 阶段参与者断线后剩余玩家恢复，以及 hold-baseline-ack、authority-stop 的预期失败关闭。归档 `.cache/network-matrix/20260921-110235-bd9750/summary.json`。
- 最终测试代码额外检查活动会话恰好两条、不同玩家且所有者 epoch 2，重连居民 ID 集合不变。此断言在矩阵运行中加入，不能追溯声称较早轮次已执行；最终额外 Windows leave/network 回归通过，见 `.cache/reliability-final-leave.log`、`.cache/reliability-final-network.log`。
- 30 分钟生产 **7 项通过**：`.cache/online-residents/20260921-104314-19c4466d/`，完整报告 `endurance-report.json`。287 个约 6 秒间隔采样点均满足：stock＋dropped＋cargo＋reserved＋delivered＝budget，resources＋未交付托管＋inventory＝100，inventory＝delivered，居民集合稳定。真实模拟未加速，累计预算 12→60，库存采样 2→54，后续离开／重连／停止后最终库存 55。任务修订 1→27 表明执行了 13 组携物暂停／恢复；随后所有者离开，旁观者仍观察到新增交付。原始 summary 中“一次任务分配”文字沿用了短测标签，已在后续验证器修正，不能将其解释为长测只分配一次。
- 生产内存：所有者 working set 526.5→531.0 MiB，旁观者 524.1→543.4 MiB；服务端 Docker 内存 277.2→278.3 MiB，峰值 284.4 MiB。客户端有增长，不据此宣称无泄漏。954 个 field HTTP 测量最大 393 ms；这是 HTTP 墙钟延迟，**不是 SQLite 单独检查点耗时或全局 p95**。生产与隔离退出矩阵曾在同机并行，不作独占性能基准。
- 真耗尽 **7 项通过**：`.cache/online-residents/20260921-105108-2cd86aa9/`。新建 13 单位废料 fixture，实际采完 12＋1 两批；旁观状态出现 `resource_exhausted`，零资源时仍可继续观察、所有者同身份重连并停止，最终库存 13，全链重放通过。fixture CLI 仅允许新建数据库，拒绝覆盖已有存档。
- 居民休眠 **5 项通过**：`.cache/resident-sleep/20260921-105616-5a1ae493/`；现场进程崩溃、数据库重开、写者恢复及 HTTP 中断失败关闭通过：`.cache/field-authority/20260921-110033-2bc34636/`。
- 新 Go 子进程测试在 refill 提交前／提交成功后 `os.Exit`，不执行 Close 或清理；验证 SQLite/WAL 恢复、已确认交付保留、相同 ID 重试只扣一次、事件重放。它是实际进程退出持久化测试，**不是 Godot refill HTTP 请求在事务内部任意点断电的集成测试**。

验证：GUT 45 项通过；新增／相关 Python 定向 12 项通过；Go 全量 test、Linux race（非缓存）及 vet 通过，日志 `.cache/reliability-go-race.log`。Windows race 因无 gcc 无法运行，改用现有 Linux 镜像与模块缓存执行。Python 全量最新运行 127 项有 1 failure、1 error（OSM 资源 model v1/v3 断言、世界数据 Mock terrain JSON 序列化），日志 `.cache/reliability-python-final.log`；这些文件在本轮由其他工作修改，没有在网络任务中覆盖或回滚，**不能声称全量 Python 通过**。

**该阶段收口状态（后续进展见文首链接）：仍未关闭。**原偶发旁观者断连没有复现，尚无可证实根因及修复；正常地图／菜单入口的 30–60 分钟双客户端混合验收尚未执行，以上隔离场景不替代正常入口。内存增长需更长对照检查，检查点内部耗时及 Godot refill HTTP 崩溃窗口仍需补证。玩家同步优化继续阻塞。
