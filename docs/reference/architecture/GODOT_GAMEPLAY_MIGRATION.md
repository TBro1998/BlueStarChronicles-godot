# Godot 玩法权威迁移进度

## 当前接入状态

现场专服 `FieldAuthority` 已改用 Godot 执行以下规则；这不只是独立原型，现场建筑操作和 `IndustryExecutor.settle()` 已连接新保存接口：

| 领域 | Godot 规则 | 持久化入口 |
|---|---|---|
| 建筑 | 仓台／农田／医院规划、碰撞占地规则、扣料、取消退款、施工进度 | `construction_snapshot` |
| 加工 | 工位归属、工人可用性、原料领取、加工阶段、产物入库 | `industry_snapshot` |
| 医疗 | 旧制材料治疗／复苏；新制药品生产、领取、治疗、倒地／死亡／重生 | `industry_snapshot` |
| 农业 | 作物切换、产出间隔、库存上限 | `industry_snapshot` |
| 防御 | 重复攻防、射击与冷却、伤害、防盾、基地修复、奖励 | `industry_snapshot` |

几何、距离、视线、路径和玩家 RPC 身份仍在专服校验。Go 接收可信专服快照，不重新计算扣料、配方或伤害；它检查部署、writer、租约、sequence、幂等请求，以及当前迁移领域允许修改的状态范围。

## 防重与跨区块角色更新

- 请求成功前不把新状态发布为 committed。网络重试保留同一个快照与 command ID。
- 玩家重复 RPC 先按 command ID 和原操作内容查询 `snapshot_receipt`，防止已经执行的命令因重算时间或版本变化而再次结算。
- 加工／医疗执行前，通过 `industry_inputs` 获取新鲜快照及全局角色版本摘要。提交时原子检查摘要并更新角色投影和区块快照；跨区块角色变更不会被旧数据覆盖。
- 每个领域第一次成功保存快照时，事务写入 `domain_executors`。随后旧 Go `field_build_*` 或 `field_industry_*` 入口被拒绝；旧服务不能继续结算已迁移的领域。
- 重放新事件直接恢复专服提交的状态，不重新运行旧规则。显式 repair 会恢复领域执行器标记；只读重放发现标记缺失会报错，而不是默许旧执行器。
- 旧 Go reducer 仍用于历史事件和差异测试，也服务尚未接入新客户端的旧区块。这是分领域切换，不是两个权威同时执行同一操作。

## 测试

```sh
# 配置真实 PostgreSQL，参考 server/go/README.md
python -m tools.verify_construction_migration --godot <Godot可执行文件>
```

该脚本导出 Go oracle 向量，在 Godot 中对比完整结果／错误码，并验证输入未被修改：

- 建筑 **159** 个用例：新旧资产模型、三类建筑、占地、扣料退款、进度、完工后拒绝取消、代次与版本错误。
- 加工／医疗／防御 **1,408** 个用例：19 种操作 × 多种工序、库存、生命状态、冷却、建筑状态、目标和写者错误。
- 真实 Godot → Go HTTP → PostgreSQL：材料入库、规划、退款、施工完工、加工领取／加工／交付、持久化重试、拒绝旧 Go 执行器、数据库事件重放。
- Go 存储测试：快照范围越权、旧版本、租约过期、提交回滚、全局角色版本冲突、执行器标记丢失与 repair、重复请求查询。
- GUT：**110/110**。

真实验收报告：`.cache/construction-migration/20260925-103335-cdea5f5c/summary.json`。专服原检查点／进程崩溃／断联关闭回归：`.cache/field-authority/20260925-102233-0aa9c4da/summary.json`。

已修复导出白名单遗漏，Linux 专服镜像 `bsc-block:godot-authority-migration` 和 Go 镜像 `bsc-admission:godot-authority-migration` 构建通过，导入／导出日志无 SCRIPT ERROR 或 ERROR。Python 187/187、Go 全量、Linux race 及 go vet 通过。这些不是新镜像的正常图形入口全流程验收；正常菜单操作和完整多人 UI 尚需复验。

## 尚未迁移，不得标为完成

1. 地图菜单中的星舰部署、据点建立、装卸货物及居民管理仍调用 Go Domain 命令。
2. 采集预算、补货、居民任务和区块休眠／离线追赶仍由旧 Go 领域规则处理。
3. 新资产拆分／交接／合并协议已通过隔离测试，但玩家正常离开／进入尚未接入它，原有全局角色存档协议继续使用。
4. 需要在以上路径完成单一权威切换后，才能移除旧 Go 玩法实现并声明后端职责迁移完成。

地理缓存与 OSM 索引继续使用 SQLite，游戏权威存档、准入和调度使用 PostgreSQL；此边界不变。
