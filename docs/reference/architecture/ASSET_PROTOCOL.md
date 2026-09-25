# 区块资产快照与交接协议（隔离原型）

**状态：Go 持久化接口、Godot 传输层及基础库存 reducer 已实现，并通过隔离验证；尚未接入正常游戏入口。** 默认 `asset_protocol=false`。启用本开关不会自动迁移既有 Go 领域日志，也不能让两个执行器同时结算同一批资产。

## 职责与数据单位

Godot `InventoryAuthority` 执行拥有者、数量、容量和 revision 校验，并产生新快照，不修改已提交状态。它目前只实现按物品数量计容量的同一拥有者容器间转移，不包含装备、配方、生产、建筑、医疗或战斗。

Go `PlayerStore.Asset` 将带 schema 的快照视为不透明对象，只负责存档、唯一归属、代次、版本、幂等和交接，不解析物品数量或配方。需要一起恢复的背包和仓库放入一个一致快照。已增加原子拆分／合并接口：Godot 从区块一致快照中取出背包，Go 将更新后的区块快照与新携带资产同事务保存；目标接收后将背包并入目标快照，同时将携带资产标记 consumed 并清除其内容。仓库留在原区块。该流程已通过隔离测试，但尚未接入正常游戏入口。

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

传输层依赖调用方提供真实 HTTP Callable。当前生命周期专服和菜单命令尚未接入，配置开关保持关闭。进程崩溃后依靠 durable snapshot 与 transfer 记录恢复，不能以旧内存快照重新激活。

## 验证

```sh
# 先按 server/go/README.md 启动开发 PostgreSQL 并配置环境变量
python -m tools.verify_asset_protocol --godot <Godot可执行文件>
<Godot可执行文件> --headless --path . --script tests/godot/test_asset_persistence_transport.gd
<Godot可执行文件> --headless --path . --script tests/godot/test_inventory_authority_standalone.gd
```

Go 测试覆盖重复请求、冲突请求、并发保存、接收／取消竞态、过期目标、目标新代次、源端新代次仍保持封存、旧写者隔离、回执失败事务回滚、独立资产锁与 HTTP 凭据／开关。

真实 Godot → HTTP → PostgreSQL 测试在 Godot 内执行仓库到背包的数量转移，原子拆出背包后跨区块交接，仓库留在原区块；主动丢弃成功提交的 prepare 响应，验证原 ID 重试、源端保持不可用、目标接收与原子合并，以及携带资产撤销、跨区块总量守恒。通过报告：`.cache/asset-protocol/20260925-095805-a1a8355f/summary.json`。额外验证 80 KB 不透明扩展字段完整传输。含拆分／合并的 Go 全量测试、Linux `go test -race ./...`、`go vet ./...` 和 Python 全量 187 项测试均通过。

## 剩余迁移

1. 建筑、加工、医疗、防御已接入 Godot 现场执行器并通过差异测试，见 [玩法迁移进度](GODOT_GAMEPLAY_MIGRATION.md)；菜单命令、采集与离线追赶仍待迁移。
2. 将已验证的原子拆分、交接和目标合并接入玩家生命周期；固定生产环境资产 ID 与授权约定，并验证重启恢复与正常入口。
3. 接入生命周期、菜单命令和正常游戏入口，移除被替代的 Go 结算入口；每类玩法仅一个权威。
4. 进行正常入口、休眠、重启、网络故障和性能验收后才启用正式协议。
