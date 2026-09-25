# 开发文档导航

**M8 跨区块远征与败退重建已完成当前范围**，阶段规则与证据见 [M8](m8-expedition/README.md)。**M7 可重复据点防御已完成当前范围**，新增无区块认领的星舰／据点资产、重复攻防、农业医疗与倒地／死亡／重生；当前双客户端分段图形证据与跨区块自动化验证边界见 [M7](m7-repeatable-defense/README.md)。

**R0–M5 本轮计划已按用户确认完成，后续 M6 医疗与复苏已完成 2／3／1 正常入口与恢复验收。** 历史旁观者偶发断连作为已接受的遗留问题保留，不再阻塞开发；原收口范围为 2／3／1，后续已独立验收 **4 玩家／3 居民／1 完工仓台** 的正常入口混合长测与休眠返回；8 人仍超带宽预算，生产默认准入未改。当前状态和下一轮顺序统一维护在 [开发计划](DEVELOPMENT_PLAN.md)，长期玩法目标见 [主设计](../README.md)。

## 按开发阶段阅读

| 阶段 | 主文档 | 配套资料 |
|---|---|---|
| R0 可靠性 | [收口决定与验收记录](r0-reliability/README.md) | [生命周期](r0-reliability/NETWORK_LIFECYCLE.md)、[网络故障测试](r0-reliability/NETWORK_TESTING.md)、[故障恢复](r0-reliability/BLOCK_RECOVERY.md)、[全局角色存档](r0-reliability/GLOBAL_PLAYER_PERSISTENCE.md)、[区块与居民休眠](r0-reliability/SLEEP_HANDOFF.md) |
| M1 操控与入口 | [俯视操控、三模式及验收](m1-controls/README.md) | [地图选择](m1-controls/MAP_SELECTION.md)、[正常殖民地入口](m1-controls/COLONY_GAME_ENTRY.md) |
| M2 居民管理 | [管理模式与劳动闭环](m2-residents/README.md) | [在线居民](m2-residents/ONLINE_RESIDENTS.md)、[现场原型](m2-residents/FIELD_SIMULATION.md)、[现场权威](m2-residents/FIELD_AUTHORITY.md)、[多区块与抽象生产](m2-residents/MULTIBLOCK_COLONY.md) |
| M3 建造 | [建造契约与验收](m3-construction/README.md) | 规划、施工、退款、碰撞与存档恢复 |
| M4 生产与防御 | [生产链与防御验收](m4-production-defense/README.md) | 加工、射击、危险中断与恢复 |
| M5 综合验收 | [完整闭环与表现预算](m5-acceptance/README.md) | [容量基线及下一轮扩档](m5-acceptance/CAPACITY_PERFORMANCE.md) |
| M8 跨区块远征与败退重建 | [战略导航、携料远征与败退恢复](m8-expedition/README.md) | 双真实区块远征败退闭环与恢复分段验收；保留失败与修复证据 |
| M7 可重复据点防御 | [星舰、据点、农业医疗与重生](m7-repeatable-defense/README.md) | 无区块认领、重复攻防、跨区块生命／逃亡、正常入口验证 |
| M6 医疗与复苏 | [医疗消耗、治疗与战后复苏](m6-medical/README.md) | 迁移、命令幂等、材料守恒与正常入口恢复验收 |

每个阶段 `README.md` 先给当前结论，再保留带日期的实现与验收记录。历史段落中的“待验”“未关闭”“下一阶段”描述的是当时状态，以本页和开发计划的当前决定为准；原始失败和测试范围不改写。

## 共用技术资料

| 分类 | 文档 |
|---|---|
| 安装与自检 | [技术组件与安装状态](reference/SETUP.md) |
| 架构 | [联网与 netfox](reference/architecture/NETWORK.md)、[模拟与 AI](reference/architecture/SIMULATION_AI.md)、[后端职责与 PostgreSQL 存档方向（目标方案）](reference/architecture/BACKEND_PERSISTENCE.md) |
| 部署与迁移 | [Docker 架构](reference/deployment/DOCKER.md)、[Go 后端运行、迁移与部署验收](reference/deployment/GO_BACKEND.md) |
| 世界数据 | [来源与许可](reference/world/SOURCES.md)、[运行与 API](reference/world/RUNTIME.md)、[离线 OSM](reference/world/OFFLINE_OSM.md) |
| 地形与水体 | [Terrain3D](reference/world/TERRAIN3D.md)、[严格／静态水体](reference/world/WATER.md)、[上海预览](reference/world/SHANGHAI_PREVIEW.md) |
| 运维命令 | [Docker 操作](../server/docker/README.md)、[调度操作](../server/docker/SCHEDULER.md)、[Go 入口](../server/go/README.md) |

## 历史原型与证据

- `archive/network-prototypes/`：[静态角色实验场](archive/network-prototypes/ARENA.md)、[固定上海联网](archive/network-prototypes/BLOCK_NETWORK.md)。用于回归前置能力，不代表当前正式入口的全部功能或限制。
- `evidence/`：已审阅的历史脱敏摘要、日志与截图。原 `performance/` 内容迁移至此，文件内容保持不变；其内部源码摘要和旧路径属于原测试时间点。
- `.cache/`：本机运行日志、身份、数据库和完整验收产物，不纳入版本控制。`evidence/` 中未跟踪的本机材料同样保持忽略，不因文档整理而提交。

## 目录维护规则

1. `docs/` 根目录只放 `README.md` 和 `DEVELOPMENT_PLAN.md`；新增工作先在开发计划中登记，再归入对应阶段目录。
2. 每阶段只保留一份 `README.md` 作为总结入口，包含范围、实现入口、验收、版本和遗留限制。同主题跟进直接并入原章节，独立协议或复杂操作才拆分子文档。
3. 跨阶段稳定契约放 `reference/architecture/`，世界资料放 `reference/world/`，部署架构及迁移放 `reference/deployment/`。实际运维命令主要维护于 `server/docker/`，避免多处复制。
4. 被替代的原型放 `archive/` 并标明适用范围。测试失败、历史版本和未验证边界必须保留；风险豁免不能写成缺陷修复。
5. 新的原始日志、截图、存档、token 和冷备默认放 `.cache/`。只有确有长期引用价值、已脱敏且审阅过的证据才显式加入 `evidence/`，禁止整目录强制添加。
6. Markdown 链接相对所在文件；代码和命令中的路径默认相对仓库根目录。移动文件时同步更新仓库内引用与锚点，历史证据文件内的原始路径不追改。

## 本次合并索引

| 原文档 | 合并后位置 |
|---|---|
| `R0_RELIABILITY_BASELINE.md`、`COLONY_RELIABILITY_ACCEPTANCE.md` | [R0 主文档](r0-reliability/README.md) |
| `TOP_DOWN_MODES.md`、`M1_NORMAL_ENTRY_ACCEPTANCE.md` | [M1 主文档](m1-controls/README.md) |
| `BLOCK_SLEEP.md`、`RESIDENT_SLEEP.md` | [休眠交接](r0-reliability/SLEEP_HANDOFF.md) |
| `WATER_SOLVER.md`、`GAME_STATIC_WATER.md` | [水体方案](reference/world/WATER.md) |
| `GO_BACKEND_ROADMAP.md`、`FINAL_DEPLOYMENT_ACCEPTANCE.md` | [Go 后端](reference/deployment/GO_BACKEND.md) |

其余专题迁入上表目录，旧根路径不保留空壳跳转文档；Git 历史保留原文件演变。
