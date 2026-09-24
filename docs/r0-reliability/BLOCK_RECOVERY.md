# 区块故障恢复与持久化

> 已实现固定上海区块的角色检查点持久化、Docker 专服进程崩溃后加载、同身份新会话恢复。当前实际玩法只有角色移动/跳跃，本阶段不宣称建筑、经济事务、地形修改或跨区块事件日志已完成。

空区块计划停止与唤醒另见 [休眠协议](SLEEP_HANDOFF.md#block-sleep)。

## 数据与恢复边界

角色快照按稳定 Nakama player UUID 保存 `position`、`velocity`、`jump_held`，同时绑定完整世界描述（区块、源数据、水体、高度场、碰撞与引擎版本）。传输 peer、成员 epoch、预测历史、输入 tick 不持久化；新进程使用新 generation，玩家重新认证/兑换票据，安装新基线，`last_command_tick` 重置为 -1。

存储位于准入服务现有 `/state/admission.sqlite3` 的独立 `checkpoints` 表，由 `admission-data` 命名卷保留整个 SQLite/WAL 目录。每个区块保留最新完整检查点及递增 revision、摘要与提交时间。现场状态仍由 Godot 产生；准入侧承担本阶段的持久化边界，玩家不能调用存档接口。

- `POST /v1/internal/checkpoint/load`：服务端凭据、当前有效 generation、世界版本验证后读取检查点。允许尚未 ready 的新专服加载。
- `POST /v1/internal/checkpoint/save`：同样校验当前租约与世界绑定，并校验 expected revision、玩家数据和有限数值；SQLite `BEGIN IMMEDIATE` 事务提交，`synchronous=FULL`，只有提交成功才返回确认。
- 存档摘要不匹配、世界/碰撞版本不一致、格式错误时拒绝恢复，不能静默清空重生。升级世界版本需要明确迁移，本阶段没有自动迁移工具。
- 写入成功但响应丢失时，客户端重试**原 revision 与原完整 payload**；只允许内容一致的前一次已提交写入返回幂等确认。旧 generation、过期租约、不同内容的旧 revision 都被拒绝。
- 快照最多保存 128 个不同角色，用于当前双人开发区块的有界存储；不是正式长期人口容量承诺，达到上限会关闭部署而非丢弃旧角色。

## Godot 生命周期

Docker 私有专服默认启用持久化；本机回归默认仍使用内存，也可在服务端配置显式设置 `persistent_state:true`。

1. 地理数据与碰撞就绪后，先以 `ready:false` 注册新代次。
2. 加载检查点，验证 schema、revision、向量和位置是否在区块边界内，恢复按 player UUID 索引的 `saved`。
3. 成功后心跳声明 ready，才开始签发准入票据。未恢复状态时专服不接受新成员。
4. 在主线程的帧边界采集完整权威状态，正常每约 2 秒尝试一次提交；每次只有一个写请求，重试期间冻结待提交 payload，不把新状态冒充旧 revision。
5. 瞬时 HTTP 故障有界重试。持续无法确认写入约 15 秒会安全关闭，避免无限期产生无法保存的游戏进度；租约截止仍独立检查。
6. Docker 自动重启后，等待旧有效租约结束、取得新代次、加载已提交快照。同一身份重连时从保存位置建立基线；未在线的角色也保留。

这是**检查点恢复**：正常进程崩溃可能回退到约 2 秒前的已提交状态，故障期间可能丢失更多未确认进度（受 15 秒关闭预算约束），不保证零数据丢失或精确持续的 2 秒 RPO。主机断电、磁盘损坏、备份恢复和多实例存储不在本轮实测范围内。

本阶段没有持久化每个移动输入，也没有把短期 netfox 回滚历史当作领域事件日志。后续建筑、库存和经济命令需要各自的持久事件/事务 ID、去重和快照截断协议，在这些玩法加入时另行实现。

## 显式升级当前固定部署

服务镜像按内容 ID 锁定，因此新增代码不会通过同名标签自动更新动态专服。先构建，再在**没有玩家在线**时执行：

```bash
python -m tools.prepare_docker
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml -f server/docker/scheduled.yml --profile manual build
python -m tools.upgrade_block
python -m tools.verify_scheduler
```

`upgrade_block` 先拒绝活跃会话，停止调度与准入后再次查询持久化占位，避免检查后又有玩家进入的竞态；仅替换 owner 匹配的固定专服，更新批准镜像 ID，保留准入、身份与调度卷。工具不会做活跃玩家迁移、滚动升级或世界版本转换。下一次准入请求创建新容器并加载原检查点。

检查点不放在专服容器可写层，删除/重建专服仍可恢复。请备份整个准入数据库而非仅其主文件，常规停服不要删除 `admission-data` 卷。保留旧数据库并不意味着可随意回滚世界版本。

## 角色恢复验收与命令

```bash
go -C server/go test ./...
python -m unittest tests.test_docker_deployment tests.test_go_deployment -v
"E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_block_checkpoint.gd -gexit
python -m tools.verify_checkpoint --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

验证工具仅用于空闲开发部署，会启动自己的玩家、自动移动并故障终止专服，测试结束清理客户端、保留服务与快照。真实恢复报告：`.cache/checkpoint-verification/20260919-174149-90d33211/summary.json`。

- 真实 Windows 客户端 → Linux Docker 专服，初始位置 `[1600, 7, 126]`。
- 移动后提交位置 `[1606.15112304688, 6.90094137191772, 125.999984741211]`。
- 专服进程崩溃、Docker 自动重启并换代后，同身份重新入场的基线与该快照位置完全一致。
- 43 项 Python 单测通过，涵盖新代次/服务重启恢复、写入幂等、过期与旧写者隔离、损坏/版本拒绝、非法数值和事务写入失败保留旧快照。
- 2 项 Godot 序列化/校验测试通过，确认传输历史被排除、非有限数值与错误版本被拒绝；原 5 项 Godot 租约/生命周期测试及 17 项真实 Nakama HTTP 回归亦通过。
- 最终镜像再次进行角色崩溃恢复，报告 `.cache/checkpoint-verification/20260919-174950-c06648b5/summary.json` 通过，且恢复客户端与服务器无运行错误。
- 完整调度模式故障回归 `.cache/docker-verification/20260919-174531-323673af/summary.json` 4 项通过；原 Windows 本机生命周期 `.cache/network-lifecycle/local/202609-a6f8b187944815de/summary.json` 通过。

首次额外打开 Windows headless 编辑器导入时遇到已有编辑器占用原生 DLL 的错误；未修改第三方库。独立 Linux 构建导入/导出、正常 Windows 客户端运行和 Godot 测试已通过，未将该次编辑器导入误记为成功。


## 准入服务暂时故障后的恢复

### 策略与安全边界

此策略用于固定单区块部署的准入 HTTP 服务短暂不可达或进程重启，适用于 `BlockSession` 与 `LifecycleSession`。**不是专服进程崩溃后的世界恢复，也不是无限期离线运行。**

服务端已确定采用 [Docker 一活动区块一专服容器](../reference/deployment/DOCKER.md) 的部署方案（固定上海按需启动已实现，多区块调度待实现）。Docker 负责容器进程异常重启，本策略负责重启窗口内的业务连续性，二者同时保留。若重启的是区块专服进程而非准入服务，必须恢复存档并取得新 generation，不能沿用这里“专服仍存活”的透明恢复条件。

- 准入服务将部署路由（generation、世界版本、地址、ready 与绝对租约截止时间）写入原 SQLite 数据库，与票据消费及成员 epoch 一起保留。重启读取原路由，不生成新代次、不延长租约。
- 恢复必须使用同一数据库及部署配置/凭据。服务进程由运维或监督进程重启；游戏进程不会自行启动 HTTP 服务。
- 正常心跳每 5 秒一次，服务端租约 20 秒。专服从注册/心跳**请求开始**的单调时钟计算 19 秒本地截止时间，保留 1 秒安全余量，不能把响应耗时加入授权期限。
- 心跳请求超时 2 秒。连接/传输失败以及 HTTP 408、429、500、502、503、504 使用 1 / 2 / 4 秒封顶退避；同一时刻仅一个心跳请求。日志为 `ADMISSION_DEGRADED`，确认恢复后为 `ADMISSION_RECOVERED`。
- 每帧独立检查截止时间，即使 HTTP 尚未完成也会安全关闭。迟到成功响应不得恢复已过期的本地授权。401/403、代次不符、服务端租约过期和无效成功响应不重试。
- 服务端拒绝为已过期 generation 续租（`lease_expired`）。过期或数据库丢失不能透明恢复现有部署；必须显式启动新部署并重新准入。新注册仍会更换 generation，使旧部署失效。客户端不通过自动注册规避这一限制。
- 有效租约内保留现有玩家与模拟状态，仅 HTTP 恢复不会重建基线。新玩家仍需在线取得并兑换票据，没有匿名/离线准入旁路。
- 生命周期的断线处理立即撤销 peer 输入权威；幂等释放请求可退避重试。重试同时受租约和该操作自身 19 秒预算限制，成功后继续原有成员基线重建。迟到旧 epoch 的释放不能驱逐新会话。
- 一次性票据兑换**不盲目重试**；响应丢失时的兑换结果对账、客户端自动重新登录仍是后续工作。

### 验证命令

```bash
go -C server/go test ./...
python -m unittest tests.test_udp_impairment -v
python -m tools.verify_admission_live

"E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_admission_recovery.gd -gexit

python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault authority_restart
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault authority_restart_leave
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault authority_stop
```

两个新增恢复案例独立运行，不改变原 12 项矩阵的历史定义：

1. `authority_restart`：单人入场后杀死 HTTP 服务，约 7 秒后使用原数据库重启；必须观察到降级/恢复、注册次数仍为一次、已有基线不变，然后完成晚加入与同身份 epoch=2 重连验证。
2. `authority_restart_leave`：双人运行时停止 HTTP 服务并结束第一名客户端，约 7 秒后重启 HTTP；验证释放恢复、剩余玩家基线与原身份 epoch=2 状态恢复。
3. `authority_stop`：不重启服务，验证 20 秒观测窗口内退出 1。允许租约丢失或先于租约到期触发的 `Checkpoint durability deadline exceeded`；要求只有一条对应错误且存在同原因的 `NETWORK_TRACE failure`。2026-09-24 捕获旧验证器误报及定向修正见 [R0 基线复核](README.md#baseline-20260924)。

### 准入恢复首轮验收

- 22 项准入单测 + 4 项 UDP 单测通过。覆盖重启保留租约/epoch/消费状态、幂等释放、ready=false、过期边界及替代代次隔离。
- 4 项 Godot 策略测试、27 个断言通过：请求起始时间、在途超时关闭、单飞与调度、可重试错误分类。
- 17 项真实 Nakama HTTP 检查通过。
- 三个真实 Nakama + 上海地形 headless 进程案例通过；持续中断约 18.05 秒后安全关闭。

保留报告：

- `.cache/network-lifecycle/local-authority_restart/202609-f6d59f7d064ce2a9/summary.json`
- `.cache/network-lifecycle/local-authority_restart_leave/202609-d8f8c62072912909/summary.json`
- `.cache/network-lifecycle/local-authority_stop/202609-4167d37179614a28/summary.json`

以上是单机回环、小样本故障回归，不代表多专服/多准入实例高可用、数据库灾备、系统时钟大幅跳变、Nakama 中断、会话撤销传播或重试风暴已经验收。Godot 启动仍有既有草地插件 UID 回退警告，策略测试全部通过。
