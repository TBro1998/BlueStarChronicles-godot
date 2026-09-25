# 区块资产快照与交接协议

**状态：通用资产协议与正式玩家生命周期均已实现。** 通用 `/assets/*` 接口继续由 `asset_protocol` 开关控制；正式玩家使用独立授权的 `/player-transfer/*` 接口，复用同一资产表及冻结/消费语义，并与领域日志、最终位置检查点进行跨 schema 原子提交。两人/两区块正常图形入口、故障恢复和容量基线已验收，见 [玩法迁移进度](GODOT_GAMEPLAY_MIGRATION.md)。

## 职责与数据单位

Godot `InventoryAuthority` 执行拥有者、数量、容量和 revision 校验，并产生新快照，不修改已提交状态。它目前只实现按物品数量计容量的同一拥有者容器间转移，不包含装备、配方、生产、建筑、医疗或战斗。

Go `PlayerStore.Asset` 将带 schema 的快照视为不透明对象，只负责存档、唯一归属、代次、版本、幂等和交接，不解析物品数量或配方。需要一起恢复的背包和仓库放入一个一致快照。已增加原子拆分／合并接口：Godot 从区块一致快照中取出背包，Go 将更新后的区块快照与新携带资产同事务保存；目标接收后将背包并入目标快照，同时将携带资产标记 consumed 并清除其内容。仓库留在原区块。通用拆分/合并已通过隔离测试；正式玩家的正常离开和准入使用下述原子组合接口，仓库留在源区块。

表保存在全局玩家 schema：

- `asset_snapshots`：每个稳定 `asset_id` 一个当前快照及摘要。
- `asset_receipts`：以资产和请求 ID 唯一绑定请求摘要与结果。
- `asset_transfers`：持久化源区块、源代次与版本、目标区块和代次、schema、快照摘要及交接状态；历史 ID 不允许重用。

事务按资产加 PostgreSQL advisory lock，拆分／合并按排序后的两个资产 ID 加锁，无关资产可并行。部署代次记录通过共享行锁保持到事务结束，避免检查归属后被并发更换。提交前重新检查租约，事务等待设有 8 秒超时。现有准入和调度仍是单实例设计。

## 内部 HTTP

接口为 `POST /v1/internal/assets/<action>`，多区块部署使用现有 `/b/<block-id>` 前缀。必须提供区块服务器凭据、有效 `generation` 和完整 `world`。客户端不能直接调用。最大请求体 1 MiB。

| action | 前置条件与结果 |
|---|---|
| `create` | 新资产 ID；创建初始有效归属、epoch 和 revision |
| `read` | 当前归属或最近一次交接参与区块；返回当前快照 |
| `save` | 当前有效写者、匹配版本、未封存；原子保存完整快照与回执 |
| `prepare` | 与 save 相同，且目标代次有效；同事务保存最终快照并封存 |
| `accept` | 指定目标代次、匹配 transfer ID 和 revision；切换归属并递增 epoch |
| `cancel` | 源端仍持有匹配写者和版本、尚未接收；持久化取消并解封 |
| `split` | 当前有效写者，原资产版本匹配；原子更新源快照并创建新携带资产 |
| `merge` | 两资产均由当前有效写者持有且版本匹配；更新目标快照并撤销携带资产 |
| `recover` | 同归属区块的新部署代次；递增 epoch，已封存状态保持封存 |
| `transfer` | 查询历史 transfer ID，供源／目标故障对账 |

目标重启后不能用新的 generation 接收旧交接；源端必须先确认取消，再用新 ID 为新目标代次发起交接。超时不自动解封。接收与取消竞争时最多一个提交成功。

所有变更携带稳定 `request_id`；同 ID 不同内容返回冲突。重试响应包含原回执及**当前**归属状态，因此旧 prepare 回执不会恢复源端使用权。

## Godot 激活约束

`AssetPersistence` 仅在响应中的归属、generation、active 状态和租约都有效时允许 `active()`。发生未确定的请求结果后保留原请求内容和 ID；禁止用 read 绕过待确认变更。调用者先停止使用，再提交变更，收到有效成功结果后才发布新状态。

通用传输层依赖调用方提供真实 HTTP Callable。正式玩家由 `LifecycleSession` 调用 `PlayerTransfer` 纯 reducer 和专用组合接口；不要求开启通用资产 API。进程崩溃后依靠 durable snapshot 与 transfer 记录恢复，不能以旧内存快照重新激活。

## 验证

```sh
# 先按 server/go/README.md 启动开发 PostgreSQL 并配置环境变量
python -m tools.verify_asset_protocol --godot <Godot可执行文件>
<Godot可执行文件> --headless --path . --script tests/godot/test_asset_persistence_transport.gd
<Godot可执行文件> --headless --path . --script tests/godot/test_inventory_authority_standalone.gd
```

Go 测试覆盖重复请求、冲突请求、并发保存、接收／取消竞态、过期目标、目标新代次、源端新代次仍保持封存、旧写者隔离、回执失败事务回滚、独立资产锁与 HTTP 凭据／开关。

真实 Godot → HTTP → PostgreSQL 测试在 Godot 内执行仓库到背包的数量转移，原子拆出背包后跨区块交接，仓库留在原区块；主动丢弃成功提交的 prepare 响应，验证原 ID 重试、源端保持不可用、目标接收与原子合并，以及携带资产撤销、跨区块总量守恒。通过报告：`.cache/asset-protocol/20260925-095805-a1a8355f/summary.json`。额外验证 80 KB 不透明扩展字段完整传输。含拆分／合并的 Go 全量测试、Linux `go test -race ./...`、`go vet ./...` 和 Python 全量 187 项测试均通过。

## 正式玩家接入

玩家先选择目标并启动目标专服，再离开源区块：

- `POST /v1/transfers/target`：玩家身份鉴权，准备目标部署并返回目标 generation。
- `POST /v1/internal/player-transfer/inputs`：源 admitted 玩家/peer/epoch 校验，返回最新源快照、profile 和版本摘要。
- `POST /v1/internal/player-transfer/prepare`：同一 PostgreSQL 事务内提交 Godot 源快照、最终位置、写者撤销、携带资产拆出和封存；写入 `split_prepare` 回执。
- 目标 `/redeem` 在存在 pending handoff 时只返回交接输入，不分配可用玩家状态。
- `POST /v1/internal/player-transfer/arrive`：绑定目标 ticket、代次、资产版本和日志 sequence；原子接收/合并，资产置 consumed 并清空内容，写入 `accept_merge` 回执；之后才继续正常准入。

角色完整 campaign profile（随身物品、生命、扩展字段）随资产移动；源区块仓库不移动。全局 profile 在 pending 时为只读投影。`player_records` 保留准入和位置检查点，不再允许 campaign 玩家凭它直接跨区；不带 transfer 的跨区准入被拒绝。

源/目标字段、资产内容、原始请求和 command ID 均持久化。未接收时回源重连执行取消/合并恢复；目标换代后不能接收旧 transfer，需要先回源恢复再重发。源写者崩溃后不会凭超时自动解冻。领域日志与玩家资产 schema 必须在同一个 PostgreSQL 数据库内。

正式路径测试覆盖真实 Godot HTTP、丢失 prepare/merge 成功响应、旧源重试、源/目标事务回滚、目标换代、回源恢复、范围越权和旧跨区入口隔离。运行 `python -m tools.verify_gameplay_migration --godot <路径>`。正常图形入口、两人 ENet 往返、准入中断/目标专服重启与容量基线已有独立实机证据，见 [验收记录](GODOT_GAMEPLAY_ACCEPTANCE.md)。
