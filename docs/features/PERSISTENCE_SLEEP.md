# 持久化、故障恢复与休眠交接（R0）

> **状态：已完成。** 下文中的 SQLite 文件（准入库、`players.sqlite3`、领域库）描述的是当时的实现；Go 游戏存档、准入与调度现已统一使用 PostgreSQL，旧 SQLite 游戏存档已弃用，见 [PostgreSQL 存档](../reference/deployment/POSTGRESQL.md)。检查点语义、租约、所有权与交接顺序仍然有效。正式玩家跨区块资产交接使用 `/player-transfer/*`，见 [资产协议](../reference/architecture/ASSET_PROTOCOL.md)。

<a id="checkpoint"></a>

## 角色检查点

- 快照按稳定 player UUID 保存 `position`、`velocity`、`jump_held`，绑定完整世界描述（区块、源数据、水体、高度场、碰撞、引擎版本）。peer、epoch、预测历史、输入 tick 不持久化；新进程使用新 generation，`last_command_tick` 重置为 -1。
- 私有接口 `POST /v1/internal/checkpoint/load|save`：校验服务端凭据、当前 generation、租约和世界版本；save 另校验 expected revision 与数值有限性，事务提交后才返回确认。
- 摘要不符、世界／碰撞版本不一致或格式错误时拒绝恢复，不静默重生；没有自动世界版本迁移。
- 响应丢失时必须以**原 revision 与原完整 payload** 重试；只有内容一致的已提交写入返回幂等确认。每个区块最多 128 个角色，达到上限时关闭部署，不丢弃旧角色。

Godot 生命周期（Docker 专服默认启用持久化；本机回归默认内存，可设 `persistent_state:true`）：

1. 地理与碰撞就绪后以 `ready:false` 注册新代次；
2. 加载并校验检查点（schema、revision、向量、区块边界）；
3. 恢复成功才声明 ready 并签发票据；
4. 每约 2 秒在帧边界提交一次，同时只有一个写请求，重试期间冻结待提交 payload；
5. 持续约 15 秒无法确认写入即安全关闭（`Checkpoint durability deadline exceeded`），租约截止另行检查；
6. Docker 自动重启后等待旧租约结束，取得新代次，再加载已提交快照。

这属于**检查点恢复**：崩溃通常回退约 2 秒，故障期间最多丢失 15 秒内未确认的进度；断电、磁盘损坏和多实例存储未实测。

<a id="admission-recovery"></a>

## 准入服务暂时故障

适用于准入 HTTP 短暂不可达或重启、专服仍存活的情况；专服自身崩溃走上面的检查点恢复。

- 部署路由（generation、世界版本、地址、ready、绝对租约截止）与票据消费、成员 epoch 一起持久化。重启读取原路由，不换代，不延长租约。
- 心跳 5 秒，服务端租约 20 秒；专服从请求**开始**的单调时钟起算 19 秒本地截止。心跳请求超时 2 秒；连接错误及 408／429／500／502／503／504 按 1／2／4 秒退避，同一时刻只有一个请求，日志 `ADMISSION_DEGRADED`／`ADMISSION_RECOVERED`。
- 每帧独立检查截止；迟到成功响应不能恢复已过期授权。401／403、代次不符、租约过期、无效响应不重试；已过期 generation 不能续租（`lease_expired`），只能启动新部署并重新准入。
- 断线释放可退避重试，受租约和该操作自身 19 秒预算约束。一次性票据兑换不盲目重试。

```bash
"<Godot.exe>" --headless --path . -s addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_block_checkpoint.gd,res://tests/godot/test_admission_recovery.gd -gexit
python -m tools.verify_checkpoint --godot <Godot.exe>
python -m tools.verify_network_lifecycle --godot <Godot.exe> --fault <authority_restart|authority_restart_leave|authority_stop>
```

- 角色崩溃恢复（2026-09-19）：Windows 客户端连 Linux Docker 专服，专服崩溃、重启换代后，同身份重入的基线与已提交位置完全一致（`.cache/checkpoint-verification/20260919-174149-90d33211/`，最终镜像复验 `…174950-c06648b5/`）。
- 准入恢复：`authority_restart`（停 HTTP 约 7 秒后原库重启，注册次数仍为 1，已有基线不变）、`authority_restart_leave`（中断期间有玩家离开）、`authority_stop`（20 秒内退出；接受租约丢失或更早的持久化截止，见 [R0 基线复核](NETWORK_RELIABILITY.md#baseline-20260924)）；持续中断约 18 秒后安全关闭。以上为单机回环小样本，不代表多实例高可用、数据库灾备、时钟大幅跳变或 Nakama 中断已经验证。

升级固定部署：镜像按内容 ID 锁定，同名标签不会自动更新动态专服。须在无玩家在线时执行 `tools.prepare_docker`、构建镜像、`tools.upgrade_block`（拒绝活跃会话，停控制面后复查，只替换 owner 匹配的专服并更新批准镜像 ID，保留所有卷）。备份必须覆盖整个存储，不能只拷贝单个区块。

<a id="global-player"></a>

## 全局角色存档

同一准入部署内，玩家存档在所有区块间是唯一权威；区块只持有临时模拟会话，不保存历史角色副本。Go 准入与 Godot 服务端／客户端必须同版本。

- **存储：** 全局玩家存储由所有区块准入共享；不同游戏世界使用不同存储。`player_records` 以认证玩家 ID 为键，保存 `current_block_id`、地形标识、运动状态、`character`（可随身携带的领域数据）、单调 `revision` 与 `writer_epoch` 及当前区块／代次／peer／会话；运动写入不能覆盖 character。`player_deployments` 保存区块代次与 20 秒租约，只有活动部署上的当前全局写者可以写。`player_receipts` 使获取、批量保存、释放的重试持久化，获取收据兼作转移记录（`transfer_id`）。区块检查点只保留兼容元数据和空的 `players`；居民、建筑、资源仍属区块。每个存储只有一个写进程，不是多主机共识。
- **进入、保存、离开：**
  1. 准入校验身份、部署、容量、票据与 peer／会话绑定；
  2. 兑换时原子获取全局所有权并返回 `player_save`，其他活动区块持有时返回 `player_already_active`；
  3. 同区块重连恢复全局运动状态；跨区块使用目标区块验证过的出生点，从不恢复历史位置；
  4. `POST /v1/internal/players/save` 在一个事务内提交 `players: {id: {revision, writer_epoch, state}}`；
  5. 离开时最终保存与撤销所有权为同一事务，离开按钮等待该持久确认后才回菜单，传输中断走同一释放路径；
  6. 新区块只能在释放或旧租约过期后获取，每次获取 writer epoch 递增。
- **重试与隔离：** 兑换只允许对原票据、原 peer、仍活动的会话重试。全局获取与本地准入提交之间崩溃会留下有租约的预留，由同一请求完成或租约过期回收；Godot 准入确认失败会停止专服。保存与成员变化单飞；模糊响应以原 payload／请求 ID 重试。源区块的迟到写入和重试的释放收据不能影响新所有者。重启准入不延长租约。
- **休眠：** 区块只有在会话／票据清空且没有全局玩家写者时才休眠；休眠意图不再嵌入玩家快照，唤醒旧区块不能回滚玩家。
- **迁移（历史）：** 首次启动时一次性导入各区块旧检查点，归档到 `legacy_player_archive` 并记录 `block-checkpoints-v1`；同一玩家出现在多个区块时以 `legacy_player_location_conflict` 失败，需用 `legacy_player_locations` 指定。旧区块写者提交非空检查点会得到 `player_checkpoint_removed`。不要在保留旧区块数据的同时重置全局存储；玩家与区块存储须作为一个备份集。
- **验证：** Go test／vet／race；GUT `test_player_save.gd`、`test_block_checkpoint.gd`、`test_admission_recovery.gd`；`verify_network_lifecycle --profile local [--graceful-leave]`；`verify_admission_live`；`tools.backend_diagnostics.admission_state`（`player_revisions` 按玩家，`block_revision` 为休眠元数据）。跨全局与区块两个所有权域的物品存取必须使用事务或持久幂等的跨域命令。

<a id="block-sleep"></a>

## 空区块休眠与唤醒

1. 成员、活动角色、待准入连接和成员请求都为空且没有基线任务时，Godot 开始计时。注册返回 `idle_sleep_seconds`：按需部署默认 60 秒，私有 admission 配置可设 10–3600 秒。本机／无调度器模式不自动休眠。
2. 专服把最后完整状态提交到 `/v1/internal/checkpoint/sleep`，与普通检查点共用凭据、generation、租约、版本和 revision 校验。
3. 准入在同一互斥边界内检查活跃会话和未消费、未过期的票据，任一存在即拒绝休眠。
4. 最后快照、路由 `ready=false`、租约撤销和持久化休眠意图**在同一事务中**提交，不存在“已准入但仍提交空服休眠”的窗口。
5. 专服收到确认后停止模拟；准入后台把意图发给调度器，调度器先记录 sleeping 再显式 `docker stop`（`unless-stopped` 仍处理崩溃）。
6. 准入或调度器重启后继续未完成的休眠；stop 失败持续重试；迟到的旧 allocation 休眠请求不能停止新容器。
7. 状态查询不唤醒，只有通过身份验证的准入请求才 ensure。唤醒时替换旧容器，新进程取得新 generation 并加载检查点。

休眠不删除持久卷；空闲时专服容器显示 Exited 属正常。运维见 [调度操作](../../server/docker/SCHEDULER.md)。验证 `python -m tools.verify_sleep --godot <Godot.exe>`（仅空闲开发环境）：在线超预算不休眠、未兑换票据阻止休眠、最终快照、控制服务重启不唤醒、16 路并发唤醒与位置恢复；2026-09-19 实测 5/5，报告 `.cache/sleep-verification/20260919-181339-df293acc/`。

<a id="resident-sleep"></a>

## 在线居民活动／休眠交接

条件：`prepare_docker --field` 镜像、服务器启用 `field_simulation` 与 `online_residents`、已配置调度器。玩家／准入存储与领域日志是两个独立持久化域，不宣称单个原子事务，而使用可恢复的持久交接记录：

1. 准入互斥锁内检查世界、generation、租约、角色 revision、活跃会话与有效票据，存在即返回 `sleep_blocked`；
2. 校验居民 writer、revision、快照守恒与命令 ID，非法快照在撤权前拒绝；
3. 持久化 `field_sleep_intent`（最终快照、领域命令、请求摘要、目标 revision），同时 `ready=false`、租约归零；
4. 领域库执行固定 ID 的 `field_sleep` 事件，原子保存最终交付与休眠投影，重复执行只重放原收据；
5. 写入最终角色快照，标记 sleeping，清除待交接记录；
6. 后台对账通知调度器停止旧容器。

第 3 步后旧写者与心跳均被租约拦截；第 4 步前崩溃则现场状态保留、不做抽象推进，第 4 步后崩溃由后台继续；重启后按同一 ID 完成剩余步骤。

- 最终快照中新增交付只入库一次；未领取 stock 与 dropped 退回资源池。
- 已携带 cargo 与已预订 reserved **不退回**，与位置、生命、冷却、场地布局一起保存在 `dormant_field.units`；任务、饥饿、疲劳、配方进度不清空。
- 以 60 秒为步长追赶：有待交付物资的居民先完成交付（不另扣资源），下一步才进入普通生产。第一个抽象步之前返回，携物与位置原样回到现场；已抽象交付的居民在仓库空手恢复。
- 已耗尽资源的殖民地仍可唤醒；唤醒每批最多重新分配 12 单位废料，保留的待交付单位计入该预算。这是既有抽象生产规则下的交接，不逐米模拟导航；旧的非 online 现场模式不自动休眠。

验收 `python -m tools.verify_resident_sleep --godot <Godot.exe> [--block-image … --backend-image …]`（真实 Nakama、独立 Linux Go 准入／调度器、Godot release 专服，临时网络和卷）：在线不休眠；最后一人离开后交接并停止容器；控制面重启保持休眠且按真实时间守恒推进；新分配恢复角色与居民任务；返回后停止的任务保持停止并可重放。首次通过 `.cache/resident-sleep/20260920-172009-6d3834f7/`，后续 M1 跟进与 R0 复核均复测通过。Go 与现场专服镜像必须成对部署。
