# Godot 玩法权威迁移进度

## 当前实现

菜单、采集、休眠规则以及正式玩家资产交接已接入运行路径。**代码迁移、自动化回归及本轮两人/两区块正常图形入口发布验收已完成。** 实际验证范围、故障场景和容量基线见 [正常入口与容量验收](GODOT_GAMEPLAY_ACCEPTANCE.md)。

| 领域 | 唯一规则执行者 | 持久化与实际接入 |
|---|---|---|
| 建筑 | 现场 Godot `ConstructionAuthority` | `FieldAuthority` → `construction_snapshot` |
| 加工、农业、医疗、防御 | 现场 Godot `IndustryAuthority` | `IndustryExecutor` → `industry_snapshot` |
| 星舰部署、据点建立、装卸、居民登记/分配/注销 | Godot `GameplayAuthority` | 正常地图菜单 → Go 鉴权 → 私有 Godot worker → 快照事务 |
| 采集预算、交付记账、补货、居民任务 | Godot `GameplayAuthority` | 现场 field API 使用相同 worker；Go 不重新计算库存或预算 |
| 休眠交接、离线追赶、唤醒、失效写者回收 | Godot `GameplayAuthority` | 保留持久 sleep intent、分批追赶及租约隔离；新事件保存结果快照 |
| 正式玩家跨区 | 源/目标 Godot `PlayerTransfer` | 生命周期离开与准入 → 原子拆出/封存 → 接收/合并/消费携带资产 |

活跃场景的距离、视线、路径、地形、RPC 身份仍由专服校验。Go 负责鉴权、部署、租约、版本、幂等、事务与快照范围校验。

## 菜单与休眠执行器

- `AdmissionService` 为领域日志安装 `GodotGameplay`，通过私有 stdin/stdout 调用纯规则 worker。没有公共规则端口，也不向 worker 提供数据库凭据。
- 配置为 `gameplay_godot` / `gameplay_project`，或环境变量 `BSC_GAMEPLAY_GODOT` / `BSC_GAMEPLAY_PROJECT`。容器已包含独立最小 Godot 项目，不加载客户端插件和场景。
- worker 不可用、超时或返回无效结果时，事务不提交；**不回退到 Go 规则**。重试沿用原 command ID。
- `godot_gameplay_snapshot` 同事务保存原始意图、结果、全局角色投影和 `gameplay` 执行器标记。回放恢复已存快照，不重算规则。
- 已迁移区块由不带 Godot 执行器的旧调用尝试写入时，返回 `gameplay_executor_required`。只读回放检查执行器标记，repair 恢复标记。
- Go `Apply` 保留用于历史事件回放、固定 oracle 和隔离测试夹具。正式服务写路径不再使用它结算玩法。
- 离线语义没有扩张：旧殖民地模型保留需求/配方的分步追赶；campaign 模型仅完成已经预留/携带的货物，不额外生成离线作物、治疗或攻防奖励。

## 正式玩家跨区

采用已确认的交互：**先选择目标并启动目标专服，再离开当前区块**。

1. 现场“选择目的地 / 跨区块出发”输入目的地经纬度，准备地理数据并取得目标 generation。准备期间可以取消，角色仍在源区块。
2. 源专服停止该玩家输入，Godot 从区块角色集合拆出完整 campaign profile（含随身物品、生命及扩展字段）。仓库、建筑与居民留在源区块。
3. Go 在同一 PostgreSQL 事务中保存源快照、最终移动检查点、撤销玩家写者、创建 frozen 携带资产与指定目标的 transfer 记录。请求丢失后可按原 ID 确认提交。
4. 目标准入发现待接收资产时先返回 handoff，不发放可激活的 player save。目标 Godot 生成合并快照，数据库原子接收并合并，携带资产变为 consumed、内容清空；随后正常准入与 baseline 才继续。
5. 未接收时可重连源区块，通过同一合并路径取消并恢复。目标 generation 更换后不得接收旧交接；需先回源恢复，再发起新交接。没有超时自动解冻。
6. 旧 `player_records` 仅保留准入/位置检查点 fencing；它不能让 campaign 玩家从原区块直接领取新区块写权，跨区绕过返回 `player_transfer_required`。返回本区块菜单、断线和同区重连继续可用。

`player_handoffs` 与领域日志、`asset_snapshots` / `asset_transfers` / `asset_receipts` 和全局位置记录处于同一 PostgreSQL 数据库的不同 schema。跨 schema 事务要求数据库相同，启动时检查该前提。交接期间全局 profile 是只读投影，任何修改被拒绝，防止菜单或旧现场快照同时消费随身物品。

正式交接不依赖实验性的通用 `asset_protocol` HTTP 开关；内部专用接口按区块服务器凭据、admitted 身份或目标 ticket 授权。通用资产协议仍供独立资产使用。

## 自动化验证

```sh
# 真实 PostgreSQL 配置见 server/go/README.md
python -m tools.verify_gameplay_migration --godot <Godot可执行文件>
python -m tools.verify_construction_migration --godot <Godot可执行文件>
```

本轮验证：

- 剩余玩法新旧规则差异 **993** 个用例，全结果/错误码对比并检查输入不变。
- 原建筑 **159**／现 **171**（2026-10-17 建造粒度改为 2×2m 单格后新增 12 项间距用例）、加工/医疗/农业/防御 **1,408** 个差异用例继续通过。
- 真实 Godot worker + Go HTTP + PostgreSQL：采集/补货、菜单重试、SQL 回滚、worker 故障不回退、执行器标记及日志重放。
- 正式交接真实 Godot HTTP：源拆出/封存、丢弃成功响应后重试、目标合并前不激活、完整背包保留、源旧重试不撤销目标写者。
- 存储故障测试：拆出和合并事务失败全部回滚、非法范围、目标 generation 更换、源恢复取消、旧跨区存档入口隔离。
- Go 全量、`go vet`、Linux `go test -race ./...` 通过。GUT **113/113**、Python **187/187** 通过。
- 现场专服检查点/杀进程/数据库重开恢复/断联关闭回归通过：`.cache/field-authority/20260925-112029-33177bc8/summary.json`。
- 本轮规则/正式交接 HTTP 报告：`.cache/gameplay-migration/20260925-112723-62b9901c/summary.json`，建筑回归：`.cache/construction-migration/20260925-111710-8f91a871/summary.json`。
- 实机后续修复后的现场断联期限回归也通过：`.cache/field-authority/20260925-135245-6fb82e61/summary.json`；最终规则/交接回归：`.cache/gameplay-migration/20260925-135856-921eb88c/summary.json`。
- Linux 镜像 `bsc-admission:godot-gameplay-complete`、`bsc-block:godot-gameplay-accepted` 已构建验证；后者包含实机发现的租约重试修复。上述独立验收时未替换现有部署，后续开发部署升级见下节。

## 正常入口与容量验收

已在独立空数据库环境中用两个真实图形客户端完成正常菜单建立星舰/居民、装载、选择目的地、多人 ENet 入场和往返交接。准入服务短暂中断恢复、目标专服被杀后两人重连、源区休眠唤醒、携带资产消费、库存守恒及两个区块日志重放均通过。

实机发现并修复目的地弹窗确认按钮超出窗口问题，新增界面边界回归。已测量 Godot worker 单操作与 1–32 区块并发 HTTP/数据库保存基线；32 区块 p95 为 211.2 ms。本轮证据、重复执行命令及测量限制见 [验收记录](GODOT_GAMEPLAY_ACCEPTANCE.md)。这些结果不等于无限人数、任意广域网或更大区块负载的容量承诺。

上述独立验收未替换当时的现有部署；后续 **2026-09-27 已完成开发部署配套升级和两人／两区块分段冒烟**。身份与游戏库备份恢复、实际镜像、失败记录及验证范围见[开发部署升级记录](../deployment/POSTGRESQL.md#开发部署升级2026-09-27)。

地理缓存与 OSM 索引继续使用 SQLite；游戏权威存档、准入、调度及资产交接使用 PostgreSQL，此边界不变。
