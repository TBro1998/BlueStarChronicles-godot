# 开发文档导航

**当前状态：R0–M8 均已完成当前范围；之后的工作按玩法专题迭代（植被与采集、装备与背包、据点核心建筑、身体部位组装、载具组装）。** 当前状态、各阶段完成口径和下一轮顺序统一维护在 [开发计划](DEVELOPMENT_PLAN.md)，长期玩法目标见 [主设计](../README.md)。

- **2026-10-20（第四轮）预览场景迁到体素，补上性能实测与图形巡检**：`shanghai_preview.gd` 与巡检三件套不再建 Terrain3D 高度场，改走正式会话那一个 `VoxelWorldNode` + `VoxelSurface`（水面仍是 `GeographicWaterMesh`），就绪判定换成 `voxel-streaming-v1`，报告 schema 升到 4。新增 `tools/benchmark_voxel_world.gd` 实测：1156 列冷读 0.77–1.30 s、缓存读约 260 µs，32 次挖 5.3 ms，settle 3.6–3.8 s，**可读半径恒为 144 m**（插件把 `lod_distance` 钳在 128 m，预览远景因此收进 80 m）。带显示设备跑完 157 视点无超时，帧时间 P95 16.85–20.52 ms；**人工复核 2 失败、155 待复核，`playable_admission` 保持 false**。GUT **306 项全通过（5578 断言）**。Docker：**四个镜像重建成功、6 个容器 healthy、数据卷保留**；顺带修掉白名单缺 `voxel_sync`／`voxel_mine`、镜像没装体素扩展、`stage_gameplay()` 漏依赖且 `--check-only` 放行了编译错误三处缺陷，并加了可选的 apt／pip 镜像源参数（本机连不上 `deb.debian.org` 与 PyPI）；**未跑真实联机会话**；见 [体素世界](reference/world/VOXEL_WORLD.md#完成情况记录五测试迁移性能实测与图形巡检本轮)。
- **2026-10-16 路线调整：地面镜头由俯视改为第一／第三人称可切换的射击视角**。已实现且自动化测试通过，**未做图形实玩验收**；详情与边界见 [第一／第三人称镜头](features/CONTROLS_ENTRY.md#first-third-person)。
- **2026-10-19（第三轮）挖掘按方块记账，体素编辑已过网络同步**：镐子挥击点名米格坐标（`x:y:z`），奖励由 `VoxelBlockCatalog.YIELD` 决定，挖过的米写进 `resources.dug` 台账，重复挖被拒；服务端把确认后的绝对编辑记进 `voxel_sync.gd` 的序号日志并可靠广播，中途加入的端收到全量补发，客户端右键放置、Q 切换方块。Go 新增 `voxel.go` 用镜像产出表复核守恒，旧的 `ruin` 目标显式拒绝。`verify_voxel_sync.gd` **45/45**，GUT **39 脚本／305 项全通过**，`go build ./...` 通过。**仍未做图形实玩、性能实测、编辑预测与 Docker 部署**；见 [体素世界](reference/world/VOXEL_WORLD.md#完成情况记录四挖掘按方块记账与编辑同步本轮)。
- **2026-10-19（第二轮）采集与植被改走体素，旧表现层已删除**：新增 `voxel_harvest.gd`——资源 id 语法不变（`tree/crop:tile_x:tile_z:index`，index 现在指向 tile 内的米柱），砍树／收割就是删 `TRUNK`／`LEAVES`／`CROP_*` 方块；提交成功后服务端按 `resources.harvested` 计数器删方块，客户端在每次视图更新跑同一个 `reconcile()`（不为删树另开 RPC）。删除 `land_cover_vegetation.gd`、`ruin_field.gd`、`ruin_presentation.gd`、`harvest_resources.gd`；`ruin_resources.gd` 改名 `ruin_catalog.gd`，散落废料算法独立成 `resource_ledger.gd`。GUT **38 脚本／296 项全通过**，`go build ./...` 通过。**仍未做体素编辑的网络同步、废墟余额改按方块记账、图形实玩与性能实测**；见 [体素世界](reference/world/VOXEL_WORLD.md#完成情况记录三采集改走体素与旧表现层删除本轮)。
- **2026-10-19（第一轮）世界改造为 1 米体素：会话与权威已接入**：地形方案由 Terrain3D 高度场改为 godot_voxel 1.7 体素（一个方块 1 米）。底层（方块目录、生成器、流式存档、挖掘工具）通过无头验收 21 项 0 失败；本轮把 `BlockSession` 两端换成同一个 `VoxelWorldNode`、移除高度图碰撞，并把 `FieldAuthority` 的导航改读体素柱顶（新增 `tools/verify_voxel_terrain.gd` 33 项 0 失败）。**仍未做体素编辑的网络同步、植被／采集改体素、废墟表现层删除，也无图形实玩与性能实测**；见 [体素世界](reference/world/VOXEL_WORLD.md)。
- **2026-10-18 更多防御建筑与地形改造**：路障（2 废料，挡人不挡枪）、掩体（6 废料，紧邻减伤 50%）、警戒设施（4 废料，炮塔射程 +6m、上限 +12m）接入同一套 2×2m 单格流程；地形改造新增受约束的高度场铲平／填土命令，作为追加式补丁日志持久化并按日志重放，客户端只重传受影响的 Terrain3D region。**只有自动化测试，未做图形实玩验收，未重建镜像或部署**；见 [建造](features/CAMPAIGN.md#defense-batch)、[地形改造](reference/world/TERRAIN3D.md#terrain-edits)。
- **2026-10-17 建造改为塔防式平地放置，取消自由拼接方向**，不做地基／墙体／屋顶／门／梯的自由拼接，也不做多层建筑；建造粒度已由 4×2m 细化为 2×2m 单格，并新增炮塔与围墙两类防御建筑。**只有自动化测试与对照向量，未做图形实玩验收，未重建镜像或部署**；见 [建造](features/CAMPAIGN.md#construction)。

- 历史旁观者偶发断连作为已接受的遗留问题保留，不再阻塞开发，也不宣称已修复。
- 已验收的现场规模为 **4 玩家／3 居民／1 完工仓台** 正常入口混合长测与休眠返回；8 人仍超带宽预算，生产默认准入未改。
- 正式玩法规则以 [装备与采集](features/EQUIPMENT.md) 和 [据点核心](features/CAMPAIGN.md#outpost-core) 为准；各功能文档中较早日期的菜单据点、装卸废料、F/G/H 采集等描述属于当时版本。

## 已完成功能

已完成工作（R0–M8 及之后的玩法专题）按功能汇总在 `features/`，每份文档先给当前结论，再保留带日期的实现与验收记录。

| 文档 | 涵盖阶段 | 内容 |
|---|---|---|
| [联网可靠性](features/NETWORK_RELIABILITY.md) | R0 | 连接生命周期、成员屏障、网络故障测试、历史断连决定与基线 |
| [存档恢复与休眠](features/PERSISTENCE_SLEEP.md) | R0 | 检查点与准入恢复、全局角色存档、区块与居民休眠交接 |
| [操控与入口](features/CONTROLS_ENTRY.md) | M1，2026-10-16 路线调整 | **现行：第一／第三人称镜头与准星射击**（三个模式共用，V 切视角／C 蹲伏）；其后为已被取代的俯视操控与镜头、三模式、地图选择、入口完善与正常入口验收 |
| [居民](features/RESIDENTS.md) | M2 | 多区块与抽象生产、现场模拟、现场权威、在线居民、管理界面 |
| [容量与性能](features/CAPACITY.md) | M5 | 表现预算、正常入口长测、四玩家扩档、诊断分档与失败记录 |
| [建造、生产、医疗与战役](features/CAMPAIGN.md) | M3、M4、M6、M7、M8 | 仓台建造、加工与防御、医疗复苏、星舰据点攻防、跨区远征、据点核心 |
| [装备、背包与采集](features/EQUIPMENT.md) | M8 之后 | F1/F2/F3 模式键、100 格背包与快捷栏、工具与枪械、砍树／收割／挖废墟、毛绒核心与部位组装 |
| [可自由组合的载具](features/VEHICLES.md) | M8 之后（V0–V3） | 网格＋连接面组装方案与定案、部件目录、校验与属性推导、内置模板、载具工厂与设计器、排产与自主行驶、部件损伤与维修、炮塔／采集臂／货箱、悬浮与旋翼、LimboAI 任务与居民驾驶、跨区块携带、增量同步与预算 |

历史段落中的“待验”“未关闭”“下一阶段”描述的是当时状态，以本页和开发计划的当前决定为准；原始失败和测试范围不改写。

## 美术资产

| 文档 | 内容 |
|---|---|
| [Blender 美术资产制作清单](art/ASSET_CHECKLIST.md) | 美术方向、P0–P2 资产清单、首批开工清单与交付规范 |
| [首批资产交付与验收](art/BATCH_01_DELIVERY.md) | 33 个角色／建筑／资源／环境模型、骨骼动作、游戏接入与复现命令 |
| [防御工事资产交付](art/DEFENSE_DELIVERY.md) | 路障／掩体／警戒设施三个成品模型、接入、图形验收与 Docker 镜像重建 |
| [农田作物与树木交付](art/VEGETATION_DELIVERY.md) | 小麦、玉米、三种树木及 LOD、树桩的 Blender 资产；**MultiMesh 接入层已于 2026-10-19 删除**，世界改用体素方块 |
| [载具部件与载具工厂交付](art/VEHICLE_PARTS_DELIVERY.md) | 18 种载具部件与载具工厂模型、占格与三角面数、连接面／挂点标记与碰撞代理、复现命令、预览与游戏接入 |

Blender 工作流约定见仓库根目录 [AGENTS.md](../AGENTS.md)。

## 共用技术资料

| 分类 | 文档 |
|---|---|
| 安装与自检 | [技术组件与安装状态](reference/SETUP.md) |
| 架构 | [联网与 netfox](reference/architecture/NETWORK.md)、[模拟与 AI](reference/architecture/SIMULATION_AI.md)、[后端职责与 PostgreSQL 存档方向](reference/architecture/BACKEND_PERSISTENCE.md) |
| 玩法权威迁移 | [Godot 玩法迁移进度](reference/architecture/GODOT_GAMEPLAY_MIGRATION.md)、[正常入口与容量验收](reference/architecture/GODOT_GAMEPLAY_ACCEPTANCE.md)、[区块资产快照与交接协议](reference/architecture/ASSET_PROTOCOL.md) |
| 部署与迁移 | [Docker 架构](reference/deployment/DOCKER.md)、[Go 后端运行、迁移与部署验收](reference/deployment/GO_BACKEND.md)、[PostgreSQL 存档与开发部署升级](reference/deployment/POSTGRESQL.md) |
| 世界数据 | [来源与许可](reference/world/SOURCES.md)、[运行与 API](reference/world/RUNTIME.md)、[离线 OSM](reference/world/OFFLINE_OSM.md)、[区块植被与废墟](reference/world/VEGETATION_RUINS.md) |
| 地形与水体 | [**体素世界（1 米方块，会话与预览均已接入）**](reference/world/VOXEL_WORLD.md)、[Terrain3D（已被取代，仅剩本地实验室与历史记录）](reference/world/TERRAIN3D.md)、[严格／静态水体](reference/world/WATER.md)、[上海预览（体素）](reference/world/SHANGHAI_PREVIEW.md) |
| 运维命令 | [Docker 操作](../server/docker/README.md)、[调度操作](../server/docker/SCHEDULER.md)、[Go 入口](../server/go/README.md) |

## 历史原型与证据

- `archive/network-prototypes/`：[静态角色实验场](archive/network-prototypes/ARENA.md)、[固定上海联网](archive/network-prototypes/BLOCK_NETWORK.md)。用于回归前置能力，不代表当前正式入口的全部功能或限制。
- `evidence/`：已审阅的历史脱敏摘要、日志与截图。原 `performance/` 内容迁移至此，文件内容保持不变；其内部源码摘要和旧路径属于原测试时间点。
- `.cache/`：本机运行日志、身份、数据库和完整验收产物，不纳入版本控制。`evidence/` 中未跟踪的本机材料同样保持忽略，不因文档整理而提交。

## 目录维护规则

1. `docs/` 根目录只放 `README.md` 和 `DEVELOPMENT_PLAN.md`；新增工作先在开发计划中登记，再归入对应目录。
2. 已完成的功能（无论属于编号里程碑还是之后的玩法专题）并入 `features/` 中主题最接近的文档，以带日期的章节追加实现、验收、版本和遗留限制；不按阶段新建目录，不新增零散的 `FINAL`、`FOLLOWUP` 或 `ACCEPTANCE` 文档。只有主题确实无法归入现有文档时才新增功能文档，并登记到上表。
3. 规则变更使较早章节过时时，在该章节开头标注并链接到现行章节，不改写历史记录。
4. 美术制作清单与各批交付记录放 `art/`。跨阶段稳定契约放 `reference/architecture/`，世界资料放 `reference/world/`，部署架构及迁移放 `reference/deployment/`。实际运维命令主要维护于 `server/docker/`，避免多处复制。
5. 被替代的原型放 `archive/` 并标明适用范围。测试失败、历史版本和未验证边界必须保留；风险豁免不能写成缺陷修复。
6. 新的原始日志、截图、存档、token 和冷备默认放 `.cache/`。只有确有长期引用价值、已脱敏且审阅过的证据才显式加入 `evidence/`，禁止整目录强制添加。
7. Markdown 链接相对所在文件；代码和命令中的路径默认相对仓库根目录。移动文件时同步更新仓库内引用与锚点，历史证据文件内的原始路径不追改。

## 文档合并与迁移索引

| 原文档 | 现位置 |
|---|---|
| `r0-reliability/README.md`、`NETWORK_LIFECYCLE.md`、`NETWORK_TESTING.md`；更早的 `R0_RELIABILITY_BASELINE.md`、`COLONY_RELIABILITY_ACCEPTANCE.md` | [联网可靠性](features/NETWORK_RELIABILITY.md) |
| `r0-reliability/BLOCK_RECOVERY.md`、`GLOBAL_PLAYER_PERSISTENCE.md`、`SLEEP_HANDOFF.md`；更早的 `BLOCK_SLEEP.md`、`RESIDENT_SLEEP.md` | [存档恢复与休眠](features/PERSISTENCE_SLEEP.md) |
| `m1-controls/README.md`、`MAP_SELECTION.md`、`COLONY_GAME_ENTRY.md`；更早的 `TOP_DOWN_MODES.md`、`M1_NORMAL_ENTRY_ACCEPTANCE.md` | [操控与入口](features/CONTROLS_ENTRY.md) |
| `m2-residents/README.md`、`FIELD_AUTHORITY.md`、`FIELD_SIMULATION.md`、`ONLINE_RESIDENTS.md`、`MULTIBLOCK_COLONY.md` | [居民](features/RESIDENTS.md) |
| `m5-acceptance/README.md`、`CAPACITY_PERFORMANCE.md` | [容量与性能](features/CAPACITY.md) |
| `m3-construction/`、`m4-production-defense/`、`m6-medical/`、`m7-repeatable-defense/`、`m8-expedition/` 的 `README.md`；`gameplay/OUTPOST_CONSTRUCTION.md` | [建造、生产、医疗与战役](features/CAMPAIGN.md) |
| `gameplay/PLAYER_EQUIPMENT.md`、`HARVESTING.md`、`gameplay/EQUIPMENT_ASSEMBLY.md` | [装备、背包与采集](features/EQUIPMENT.md) |
| `WATER_SOLVER.md`、`GAME_STATIC_WATER.md` | [水体方案](reference/world/WATER.md) |
| `GO_BACKEND_ROADMAP.md`、`FINAL_DEPLOYMENT_ACCEPTANCE.md` | [Go 后端](reference/deployment/GO_BACKEND.md) |
| `WORLD_GENERATION_RESOURCES.md` | [区块植被与废墟](reference/world/VEGETATION_RUINS.md) |
| `BLENDER_ART_ASSET_CHECKLIST.md`、`BLENDER_BATCH_01_DELIVERY.md`、`BLENDER_VEGETATION_DELIVERY.md` | [美术资产](art/ASSET_CHECKLIST.md) 目录 |

原阶段目录与 `gameplay/` 已并入 `features/`，旧路径不保留空壳跳转文档；精简与合并前的完整原文见 Git 历史。
