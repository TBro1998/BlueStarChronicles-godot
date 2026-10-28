# 《蓝星纪》开发计划

> 目标玩法：**第一／第三人称 3D、单角色直接操控、居民自动劳动、可切换建造与管理模式**（2026-10-16 路线调整：原设定为俯视镜头；2026-10-17 建造定位调整：塔防式平地放置，不做自由拼接与多层建筑）。
> 主设计见 [项目说明](../README.md)，文档分类见 [文档导航](README.md)。本页维护当前阶段状态、后续顺序和验收要求；`features/` 按功能保存已完成工作的实现契约与历史证据，M8 之后的功能迭代见 [玩法专题迭代](#m8-之后的玩法专题迭代)。

## 1. 本轮计划已完成

按用户确认，**R0–M5 本轮计划全部收口**。已具备的首个可玩闭环为：

> 正常地图／殖民地入口 → 直接操控角色勘探 → 居民回收与搬运 → 规划并完成仓台 → 加工材料 → 小规模防御 → 离开并返回后状态保持一致。

收口决定与测试事实分别记录：

- **R0**：历史旁观者偶发断连按用户要求忽略，作为已接受的遗留问题归档，不再阻塞后续开发。根因没有查明，不宣称已修复；历史失败和回归记录继续保留。
- **M5**：按当前已验证规模完成本轮验收；原计划中的进一步容量扩档移入下一轮，不将本次收口当作扩容测试通过。
- 原收口范围为 **2 玩家／3 名现场居民／1 个完工仓台**；后续已独立完成 **4 玩家／3 名现场居民／1 个完工仓台** 正常图形入口 1800 秒混合长测与休眠恢复。8 人仍超带宽预算；40 人、公网、多主机及更大实体混合负载仍需独立验证。生产准入默认配置未修改，传输压缩需客户端／专服配套升级。

## 2. 已完成阶段与文档归属

| 阶段 | 交付内容 | 完成口径与证据 | 文档 |
|---|---|---|---|
| R0 | 可靠性诊断、退出与恢复基线 | 完成；历史断连风险已接受。12/12 退出回归、Linux 休眠恢复；屏障矩阵首次 6/7，验证器修正后失败项同 seed 复测通过 | [联网可靠性](features/NETWORK_RELIABILITY.md)、[存档恢复与休眠](features/PERSISTENCE_SLEEP.md) |
| M1 | 俯视角色操控与行动／建造／管理三模式 | 实现、正常入口双客户端操作、输入路由、角色独立控制及 Linux 恢复已验收 | [操控与入口](features/CONTROLS_ENTRY.md) |
| M2 | 居民自动劳动与管理界面 | 3 居民、所有者可写／旁观者只读、携物暂停恢复、连续生产与库存守恒已验收 | [居民](features/RESIDENTS.md) |
| M3 | 最小权威建造 | 仓台规划、扣料／退款、自动设备施工、碰撞屏障、休眠与进程恢复已验收 | [建造](features/CAMPAIGN.md#construction) |
| M4 | 一条生产链与一次小规模防御 | 2 废料 → 1 加工材料、连续搬运加工、单发射击、敌机防御及恢复已验收 | [生产与防御](features/CAMPAIGN.md#industry) |
| M5 | 完整闭环、表现预算及跨平台交付 | 当前档双客户端 1800.75 秒混合长测、表现分级、性能预算、Windows release 入场及 Linux 导出／重放已验收；扩档转下一轮 | [容量与性能](features/CAPACITY.md) |

最近一次 R0 代码回归：GUT **90/90**、Python **171/171**、Go 非缓存全量通过。下一轮容量诊断及四玩家扩档回归：GUT **90/90**、Python **181/181**、Go 非缓存全量及 Linux release 构建通过，详见 [容量诊断实现](features/CAPACITY.md#下一轮容量诊断实现)。历史报告中的测试数属于对应版本，不抹去早期失败。

## 3. 后续开发顺序

历史断连不再是启动后续工作的前置门槛。以下为下一轮待办，不属于上表已收口范围；实施前先固定目标规模和验收预算。

| 顺序 | 工作 | 验收要求 | 文档位置 |
|---|---|---|---|
| 1 | 容量分档、必要优化与四人完整玩法验收（已完成） | 独立测量三维分档，优化建筑刷新和 ENet 压缩；正常入口 **4／3／1** 1800.763 秒、158 守恒点、四端一致与休眠恢复通过。8 玩家及 128／256 地形居民诊断超预算；四人混合发送峰值 125.223KB/s，余量有限，不继续直接扩容 | [四玩家验收](features/CAPACITY.md#四玩家扩档验收2026-09-24)、[容量结果](features/CAPACITY.md) |
| 2 | 现有入口与操控体验完善（已完成；原合并阻塞已解除） | 菜单过期恢复、同一命令重试；正常入口 **2 玩家／3 居民**、两渲染器三档窗口三模式、失焦及返回通过；300m 高崖另经夹具验证。本项原版本 GUT **98/98**、Python **183/183**、Go 通过；并行美术接入曾为 **182/183**，依赖补齐后的 M6 合并工作区为 **184/184**，专服导出通过，保留原失败记录 | [入口与操控完善](features/CONTROLS_ENTRY.md#entry-polish)，管理可读性归 [居民管理](features/RESIDENTS.md#management) |
| 3 | M6 医疗与复苏（已完成） | 安全期消耗 1 加工材料治疗 50 生命或复苏至 50；正常入口 **2／3／1** 的自救、移动、治疗、旁观者复苏及休眠返回 **19/19 项通过**。GUT **104/104**、Python **184/184**、Go 全量／Linux race 及专服导出通过；迁移、幂等、守恒和冷备重放覆盖 | [医疗与复苏](features/CAMPAIGN.md#medical) |
| 4 | M7 可重复据点防御（已完成当前范围） | 无区块认领、独立星舰／据点、多舰敌对、重复 PvE/PvP、基地败退、三作物与医院制药、倒地／死亡／回舰重生；Go 全量、GUT 107/107、Python 185/185，双客户端连续两轮胜利及 PvP 重生／休眠返回分段验收，跨区块规则由权威测试覆盖 | [可重复据点防御](features/CAMPAIGN.md#campaign) |
| 5 | M8 跨区块远征与败退重建（已完成当前范围） | 两玩家两真实区块携料远征、据点独立生产、实际星舰败退后异区重新生产；四节点离返／休眠／服务重启 8/8、断线重连分段 4/4、冷备重放与守恒 5/5；修复崩溃恢复交付计数整数编码 | [跨区远征](features/CAMPAIGN.md#expedition) |

**M8 跨区块远征与败退重建已完成当前范围**，保持现有容量与功能模型，完成双真实区块分段实玩与恢复验收；细节及保留失败见阶段文档。M7 的已完成范围和未覆盖边界保持原记录。

**M6 医疗与复苏已完成当前规模验收**，实现契约、正常入口证据和失败记录见 [医疗与复苏](features/CAMPAIGN.md#medical)。前一阶段 **M7 可重复据点防御已完成当前范围**：取消区块认领、以玩家星舰／据点资产隔离库存权限，加入重复攻防、星舰逃亡、农田医院、医药道具与回舰重生；当前实现与实际验收范围见 [可重复据点防御](features/CAMPAIGN.md#campaign)。**原合并工作区的美术依赖阻塞已解除**：本次当前合并版 Python **184/184**、GUT **104/104**、Go 全量及 Linux 专服导出通过；此前 **182/183** 的失败仍保留在 M1 历史记录，不把后续通过追写成此前全绿。入口与操控完善已在 Windows 正常图形入口完成两渲染器、960×640／1152×768／1600×900 客户区验收；极端地形使用独立图形夹具补充，不冒充正常地图实测。任意 DPI／Linux 图形、超出 1200m 查询预算或任意细小悬挑仍不在本轮证明范围。更大容量另行固定目标、优化同步扇出并完整验收；不把各个诊断维度的最大值合成未经测试的负载。

### 后端职责与存档迁移（已完成当前范围及开发部署升级）

已明确目标边界：**Godot 区块专服负责玩家背包、库存及区块内资产变化；Go 在资产业务上只负责跨区块转移协调，并保留准入、调度、存档权限校验与持久化接口职责。** PostgreSQL 作为长期在线存储的首选方向。完整决定见 [后端职责边界与 PostgreSQL 存档方向](reference/architecture/BACKEND_PERSISTENCE.md)。

Go 游戏存档、准入与调度已切换为 PostgreSQL 唯一存储，并通过真实备份恢复验证；未上线的旧 SQLite 游戏存档直接弃用，不保留导入或回退。地理数据服务与离线 OSM 明确保留 SQLite。存储实施与验证见 [PostgreSQL 实施记录](reference/deployment/POSTGRESQL.md)。

建筑、加工、医疗、农田与防御规则已迁入 Godot 现场执行器；菜单命令、采集与休眠追赶已通过私有 Godot worker 执行，Go 不再在正式写路径重复结算玩法，worker 故障不回退到 Go 规则。正式玩家跨区块已接入源端拆出／封存、目标合并／消费及失败恢复。建筑 **159**、加工等 **1,408**、剩余玩法 **993** 个差异用例通过；Go 全量、`go vet`、Linux race、GUT **113/113**、Python **187/187** 通过，详见 [玩法迁移进度](reference/architecture/GODOT_GAMEPLAY_MIGRATION.md)。

本轮在独立空数据库环境完成 **2 玩家／2 真实区块** 正常图形入口往返、准入服务中断恢复、目标专服重启重连、源区休眠唤醒、携带资产消费、库存守恒与日志重放验收，并测量 worker 及 1–32 区块并发保存基线，见 [正常入口与容量验收](reference/architecture/GODOT_GAMEPLAY_ACCEPTANCE.md)。**实现与本轮验收已完成；2026-09-27 已完成现有开发部署的配套升级与两人／两区块分段冒烟。** 升级前实际没有运行中的旧服务，保留身份和地图卷后修正旧 SQLite 配置、构建并启动当前服务；备份、恢复验证及失败复验记录见[开发部署升级记录](reference/deployment/POSTGRESQL.md#开发部署升级2026-09-27)。 通用资产协议已实现并通过隔离测试，其开关仍独立控制，不将正式玩家交接验收扩大为任意资产或完整玩法覆盖。多实例、多主机及更大玩法负载不在本轮验收范围内；保存基线不改变现有现场容量上限。

### M8 之后的玩法专题迭代

以下工作不属于某个编号里程碑，按功能主题并入 [`features/`](README.md#已完成功能) 等目录。各项验收均为下表所列范围；除据点核心外均未更新运行中的部署，也都**未做生产区块双客户端联网实玩**，不得把自动化或隔离夹具结果当作正式实玩验收。

| 日期 | 工作 | 验收范围与边界 | 文档 |
|---|---|---|---|
| 2026-09-27 | 地表覆盖植被、可挖掘废墟与 Blender 树木／小麦资产 | 独立工程副本与临时数据库；GUT 真实渲染器 122 通过／1 headless 守卫跳过；玉米只交付资产，无倒树动画与植被碰撞 | [区块植被与废墟](reference/world/VEGETATION_RUINS.md)、[植被交付](art/VEGETATION_DELIVERY.md) |
| 2026-09-27 | 近战砍树收割、四类工具与枪械、100 格背包与拖放快捷栏、F1/F2/F3 模式键 | 自动化回归与隔离输入／画面夹具；上线需同时更新客户端、专服与 Go 快照校验 | [玩家操作、背包、装备与采集](features/EQUIPMENT.md) |
| 2026-09-27 | 据点核心建筑替代菜单据点与装卸废料 | Go 全量／vet、Python 191、真实渲染器 GUT 143 通过；本机开发部署已切换镜像并完成规则冒烟，未宣称更新后双客户端实玩 | [据点核心与人物背包](features/CAMPAIGN.md#outpost-core) |
| 2026-09-28 | 首次启动自动恢复角色所在区块；镜头缩放上限扩大 | 记录在操控与入口文档；当前缩放 20–100m，装备侦察头部后 200m | [地图选择](features/CONTROLS_ENTRY.md#map-selection)、[镜头](features/CONTROLS_ENTRY.md) |
| 2026-09-28 | OSM 提取统一保留废墟建筑点与水域几何 | Python 单元测试；已有锁定快照与已初始化废墟不自动更新 | [离线 OSM](reference/world/OFFLINE_OSM.md) |
| 2026-09-29 | 毛绒核心初始外观、装备工坊与躯体优先的六部位组装 | 相关 GUT 76 项、工具栏夹具 27 项、Go 全量、部署契约 13 项通过；**未重建 Docker 镜像或部署** | [毛绒核心与部位组装](features/EQUIPMENT.md#assembly) |
| 2026-09-29 | 可自由组合载具 V0：网格＋连接面规则内核、16 种部件、三个模板、占位几何与预览 | 载具 GUT 22/22；全量真实渲染器 GUT 184 通过／1 pending。只含纯规则与预览，**未接入游戏入口**；V1 工厂、设计器、排产与自主行驶为下一步，V2／V3 仅为计划 | [可自由组合的载具](features/VEHICLES.md) |
| 2026-09-29 | 可自由组合载具 V1：载具工厂、蓝图设计器与 8 个槽位、排产扣料与退料、服务端寻路和轮式／履带行驶、车队命令；Blender 制作 16 种部件与工厂模型并接入 | 载具生产 GUT 13/13；全量真实渲染器 GUT 197 通过／1 pending；部署契约等 Python 18 项通过。足式只能保存不能排产；载具无物理碰撞；**未做双客户端实玩，未重建 Docker 镜像或部署** | [可自由组合的载具](features/VEHICLES.md#v1-record)、[载具部件交付](art/VEHICLE_PARTS_DELIVERY.md) |
| 2026-09-30 | 可自由组合载具 V2：部件耐久、脱落与残骸、按剩余部件重算属性、工厂维修与就地回收；机枪塔参与防御并打敌对玩家，采集臂采树木／作物／废墟入货箱并回厂卸货；足式开放排产 | 载具 GUT 24/24（新增 `test_vehicle_combat.gd` 11 项）；全量真实渲染器 GUT 211 通过／1 pending；Go vet／全量（含新增 `vehicle_cargo_test.go`）与部署契约 7 项通过；**未做双客户端实玩，未重建 Docker 镜像或部署** | [可自由组合的载具](features/VEHICLES.md#v2-record) |
| 2026-09-30 | 可自由组合载具 V3：悬浮垫与旋翼两种移动方式及两个模板（水面与飞行各自的地形）；LimboAI 状态机执行采集／护卫任务；居民登车驾驶；停放载具随玩家跨区块携带；Blender 终版部件（连接面、挂点标记与碰撞代理）；载具视图分组增量同步 | 载具 V3 GUT 22/22（443 断言），含满 12 台区块的容量与网络预算：步进 ≤0.11ms、决策 ≈1.2ms、寻路 <1ms、每名玩家稳态 2.09 KB/s（未压缩）；全量 headless GUT 230 通过／2 pending／2 已知 headless 失败；Go vet／全量（含新增 `vehicle_carry_test.go`）通过。**未做带车队的 4 人网络长测与双客户端实玩，未重建 Docker 镜像或部署** | [可自由组合的载具](features/VEHICLES.md#v3-record)、[容量预算](features/CAPACITY.md) |
| 2026-10-23（第六轮，最新） | **植被改回 Blender 模型。** 用户反馈世界里草／树／水稻／小麦是体素方格，要求改回 Blender 建模。做法不改方块语义：① `TRUNK`／`LEAVES`／`CROP_WHEAT`／`CROP_RICE`／`BUSH`／`STUMP` 的方块模型换成 `VoxelBlockyModelMesh`，网格来自 `assets/art/vegetation/`，砍树、收割、存档与编辑同步一律不变；② 树按米切分，新做 `trunk_segment`（1 m 可首尾相接的树皮段）与 `leaf_clump`（1 m 叶簇），砍一米少一段；③ 新增 `rice.glb`（0.95 m、稻穗下垂）供 `CROP_RICE`；④ 作物密度 0.55→0.42；⑤ 草分两层：`grass_field.gd` 只在 `GRASS` 米上铺 SimpleGrassTextured 草叶（24 m 瓦片流式、每瓦片一个 MultiMesh），新增可割方块 `GRASS_TUFT`（38 号、追加、产出 `herbs`、走既有方块产出表而不新增采集协议）；生成器 `VERSION` 升 `voxel-osm-1m-v3`。实测三条：网格顶点原样使用（模型须自己落在 `[0,1]³`）；网格器用 `model.color` 覆盖 `COLOR_0` 但保留每 surface 材质（故按颜色拆两色）；headless 下 MultiMesh 变换读回恒为零（故草叶层自己记账）。草插件资源改为按路径加载：`scripts/art/` 下放 `grass_material.tres` 与 `grass_singleton.tscn` 两份不含 `uid=` 的副本，`install_material()` 抢占插件材质路径、`project.godot` 的 `SimpleGrass` 改指副本（`addons/` 与 `*.uid` 都不入库，写死 `uid://` 一旦失配就刷 warning 且被 GUT 判成 Unexpected Errors） | GUT **43 脚本／336 项／146888 断言全通过**（新增 `test_voxel_vegetation.gd` 9 项、`test_grass_field.gd` 8 项，其中 2 项防覆盖资源漂移）；`verify_voxel_atlas` 56/56（表面数由 `NOTE` 改断言）、`verify_voxel_world` 23/23（新增矿脉 band 缓存两条）、`verify_voxel_terrain` 33/33、`verify_voxel_sync` 45/45；`check_vegetation.py` 14/14；`go build ./...` 通过。图形：`preview_vegetation_models.gd`、`preview_grass_field.gd` 出图确认。另修 2cad0ff 引入的矿脉回归：`_fill_column` 的 6×4×6 m 矿脉 band 缓存用 `(floor(base_y/4)+1)*4-base_y` 推首个 band，隐含假设 `base_y` 是非负 4 的倍数；`base_y ≤ -32` 的块整块停在 band 0，地下深处几乎无矿（均匀扫描 0.12% → 修复后 0.39%，与逐体素解算一致）。**未做真机多人实测与长时间实玩；树无倒伏动画；草叶无踩踏交互** | [体素世界](reference/world/VOXEL_WORLD.md#完成情况记录八2026-10-23植被改回-blender-模型) |
| 2026-10-23（第五轮，最新） | **方块贴图、异形方块、水面单绘与 LOD 层数。** 回答“体素要不要改成雾锁王国式”：**不换**，因为方块 id 是挖掘结算、`resources.dug` 台账与 Go 守恒复核的单位，细体素会让账本、同步日志与米柱导航全部重写，而形状自由度可以用异形方块拿到。① 新增 `voxel_block_tiles.gd`＋`tools/build_block_atlas.gd`：512×512 图集、16×16 格、38 槽位，逐面瓦片、草方块顶／侧／底三瓦片、水与玻璃走第二材质；实测 UV 内缩恒为 1/1000 瓦片（mipmap 安全），`VoxelBlockyModelMesh` 的材质必须挂在**网格**上（挂模型会烘出 null 材质槽、方块画不出来）。② 新增 8 个异形 id（半砖／两级楼梯／斜坡／金属与木栏杆／屋脊／门框），网格与碰撞由 `voxel_block_shapes.gd` 程序化生成，碰撞是显式 AABB（`set_collision_aabbs` 只收 `AABB`），8 个 id 同步进 `PLACEABLE`／`YIELD`／`SOLID`／`DIGGABLE`／Go 镜像／`GROUND_IDS`。③ 修两个已签收失败视点：水面高度量化到 `floori(level)+1`、岸线顶点吸附米格线并按下取整 extent 钳位；**根因是同一片水被画了两遍**（`GeographicWaterMesh` 与体素 `WATER` 方块），该构建的 `StandardMaterial3D` 无 polygon offset，故把 `WATER` 改为 `VoxelBlockyModelEmpty`（id／存档／生成器不变，只是不出几何）。逐米重建水面试过 132 s→13.5 s 后放弃。④ `lod_distance` 实测一律钳在 128 m，`lod_levels` 成为 `configure()` 参数（默认 1）：两层把射线命中距离从 **152 m 提到 264 m**，但 settle 3.4→6.9 s、冷读 3 倍，`covers()` 故意仍只认 144 m 的 1 米精度 | 新增 `verify_voxel_atlas.gd` **56/56**、`verify_water_alignment.gd` **13/13**；`verify_voxel_world` 21/21、`verify_voxel_terrain` 33/33、`verify_voxel_sync` 45/45；GUT **42 脚本／328 项／5728 断言全通过**；`go build`／`go vet`／体素单测通过；新增 `tools/benchmark_voxel_lod.gd`（1 层 vs 2 层视距、settle、内存）。**未做图形实玩与美术签收、未在两层 LOD 下跑 157 视点巡检**；另发现并行植被工作的模型网格有 3 个表面而插件只烘前 2 个（第三个被静默丢弃），已在校验里报 `NOTE`，修点在 `voxel_block_vegetation.gd` | [体素世界](reference/world/VOXEL_WORLD.md#完成情况记录七贴图异形方块水面单绘与-lod-层数本轮) |
| 2026-10-20（第四轮，最新） | **预览场景迁到体素，补性能实测与图形巡检。** `shanghai_preview.gd`／`preview_observer.gd`／`preview_readiness.gd`／`preview_inspection.gd` 从 Terrain3D 高度场改到 `VoxelWorldNode` + `VoxelSurface`（水面仍 `GeographicWaterMesh`），就绪策略换成 `voxel-streaming-v1`（流式可读 + 数据块 `loading_state == 2`），报告 schema 升到 4，身份串 `godot_voxel`／`voxel-osm-1m-v1`，路线 `shanghai-inspection-v3`／`shanghai-focus-v3`（near 38 m／far 80 m，超时 12 s）。新增 `tools/benchmark_voxel_world.gd`；`prepare_docker.py` 白名单补上 `network/voxel_sync`、`world/voxel/voxel_mine` 并把 `zylann.voxel` 的 Linux x86_64 库装进镜像 | GUT **39 脚本／306 项全通过（5578 断言）**；`verify_voxel_world` 21/21、`verify_voxel_terrain` 33/33、`verify_voxel_sync` 45/45；`python -m unittest tests.test_preview_inspection` 8 项 OK。性能（headless）：`view_blocks` 2/3/4 的可读半径均为 **144 m**（插件把 `lod_distance` 钳在 128 m），settle 3.6–3.8 s，1156 列冷读 0.77–1.30 s／缓存读约 260 µs，32 次挖 5.3 ms。图形巡检 157 视点 **0 超时**，帧时间 P95 16.85–20.52 ms，引擎静态内存中位 316 MiB，就绪中位 1.18 s；**人工复核 2 失败（`water-57-near` 水岸台阶光晕、`shore-return` 水面低于地形的条带）、155 待复核，`playable_admission` 保持 false**。Docker：**四个镜像重建成功，6 个容器全部 healthy，数据卷保留**；过程中修掉三处真实缺陷（白名单缺 `voxel_sync`／`voxel_mine`、镜像没装 `zylann.voxel` 扩展、`stage_gameplay()` 依赖闭包漏文件而 `--check-only` 又放行了它），另加 `BSC_APT_MIRROR`／`BSC_PIP_INDEX_URL` 两个可选构建参数绕开本机连不上 `deb.debian.org` 与 PyPI 的问题。**仍未接入客户端跑真实联机会话**，`playable_admission` 保持 false | [体素世界](reference/world/VOXEL_WORLD.md#完成情况记录五测试迁移性能实测与图形巡检本轮)、[上海预览](reference/world/SHANGHAI_PREVIEW.md) |
| 2026-10-19（第三轮） | **挖掘按方块记账，体素编辑过网络同步。** 镐子挥击不再遍历 30039 个 OSM 轮廓：`voxel_mine.gd` 先打主射线，只有准星命中的方块及其邻域才是候选，目标 id 是 `x:y:z`，奖励按 `VoxelBlockCatalog.YIELD[方块]` 结算，废料从 `resources.scrap` 池里出且只出池子里有的；挖过的米写进 `resources.dug`，重复挖返回 `block_already_mined`。新增 `voxel_sync.gd`：服务端把确认后的绝对编辑（`{position, block}`）记进带序号的日志并可靠广播，入会话与发现序号缺口时全量补发（超限自动折成压缩基线，不丢米）；客户端右键放置、Q 切换方块，放置扣 1 废料。Go 侧新增 `voxel.go`，用镜像的产出表复核 `mine`／`place` 的守恒，`ruin` 目标改为显式拒绝 | `verify_voxel_sync.gd` **45/45**；`verify_voxel_world` 21/21、`verify_voxel_terrain` 33/33；GUT **39 脚本／305 项全通过**（新增 `test_voxel_sync.gd` 7 项、2 项体素采集，改写 2 项旧废墟用例）；`go build ./...` 与新增 14 项单测通过（Go 全量仍有 92 项因缺 `BSC_TEST_DATABASE_URL` 失败，改动前同样是 92 项）。**未做图形实玩、性能实测、编辑预测（客户端等确认才落方块）、Docker 重建与部署、预览场景迁体素** | [体素世界](reference/world/VOXEL_WORLD.md#完成情况记录四挖掘按方块记账与编辑同步本轮) |
| 2026-10-19（第二轮） | **采集与植被改走体素，删除旧表现层。** 新增 `voxel_harvest.gd`（id → 米柱、冠层收集、`fell()`／`reconcile()`）与 `resource_ledger.gd`（散落废料唯一实现）；`industry_executor` 的 `resolve_melee()`／`vehicle_bite()` 改问体素，提交成功后按 `resources.harvested` 计数器补删方块，客户端在每次 `resident_view` 跑同一个 `reconcile()`（不为删树另开 RPC）；删除 `land_cover_vegetation.gd`、`ruin_field.gd`、`ruin_presentation.gd`、`harvest_resources.gd`、`preview_vegetation.gd`；`ruin_resources.gd` → `ruin_catalog.gd`。**资源 id 语法与 Go 校验一字未改**（`tree:tile:tile:slot`，index 现在指向 tile 内的米柱） | GUT **38 脚本／296 项全通过**（删 5 项废墟表现、2 项植被美术、1 项植被预算，新增 4 项体素采集）；`verify_voxel_world` 21/21、`verify_voxel_terrain` 33/33、`verify_world_generation` 通过（末尾改成真的建体素世界读柱顶）；`go build ./...` 通过。**未做图形实玩、网络同步（体素编辑 RPC）、废墟余额改按方块记账、Docker 重建与部署** | [体素世界](reference/world/VOXEL_WORLD.md)、[区块植被与废墟](reference/world/VEGETATION_RUINS.md) |
| 2026-10-19（第一轮） | **1 米体素接入正式会话与权威导航。** `BlockSession` 两端都建同一个 `VoxelWorldNode`（`VoxelWorldGenerator` + `VoxelWorldStream`），`create_server_collision()` 与 Terrain3D 上传已从会话路径移除，出生点改为「三个探针列都读到真实柱顶」；新增 `VoxelSurface` 米级读取层（柱顶缓存、流式边界回退 OSM、可站方块表、**跳过树叶／作物**）；`FieldTerrainNavigation` 增加体素路径，`FieldAuthority` 的地形预检改为「压平→问路→还原」，确认后由 `flatten()` 改方块，`rebuild_ground()` 在体素路径为空操作 | 新增 `tools/verify_voxel_terrain.gd` **33/33 通过**；`verify_voxel_world.gd` 仍 21/21；GUT 全量 304 项中 300 通过、2 失败（`test_harvesting` 的 MultiMesh 回读，**改动前即失败**，用 `git stash` 复测确认）、2 待定（`test_vegetation_art` 无渲染器 pending）；体素导航 66 m 网格建网格约 2.8 s／4442 根柱子。**未做网络同步（体素编辑 RPC）、植被与采集改体素、废墟表现层删除、图形实玩、性能实测、Docker 重建与部署** | [体素世界](reference/world/VOXEL_WORLD.md) |
| 2026-10-19 | **世界方案改造为 1 米体素（godot_voxel 1.7），本轮只交付底层。** 新增方块目录（29 种，id 只追加）、运行时方块库、`VoxelGeneratorScript` 生成器（OSM 高程→米级土柱；建筑轮廓→**地下可挖掘废墟体**；矿脉；树木／小麦／水稻→真实方块）、`VoxelLodTerrain` 世界节点（挖／放／射线拾取）、按 16 m 数据块存「与生成器差异」的流式存档。**地块仍是原 OSM 区块（9.5×11.1 km），区域内流式生成；区块身份与调度框架不变** | 新增 `tools/verify_voxel_world.gd` **21/21 通过**（生成出方块、网格数非零、向下射线命中地表且高度与 OSM 高程一致、挖掘后为空气、放置被占格拒绝、存档往返仍是放下的方块）；新增 `tools/census_voxel_world.gd` 实测地下废墟占体素总量 **17.6%**。**未接入任何场景／网络／服务端**（`BlockSession`、`FieldAuthority`、`ConstructionAuthority`、植被与采集仍走 Terrain3D，两套地形并存）；**未做图形实玩、未测性能、未重建镜像或部署** | [体素世界](reference/world/VOXEL_WORLD.md) |
| 2026-10-18 | **更多防御建筑与地形改造。** 新增路障（2 废料，横扫阻挡但射线可越过）、掩体（6 废料，紧邻防守方受到 PvE 伤害减半）、警戒设施（4 废料，同业主炮塔射程 +6m、上限 +12m）；地形改造新增 `field_terrain_edit`／`field_terrain_cancel`，铲平／填土按 1–4 格半径、±8m 单次高差、2 废料、64 条上限受理，写入 `construction.terrain` 补丁日志 | 新增 `test_defense_terrain.gd` 11 项（成本表、扣料与退款、地形 reducer、导航重放与回滚、炮塔加成上限、掩体减伤、地形预检）；建造对照向量保持 **171/171**（地形命令不进 Go 冻结对照，见下）；全量 headless GUT **295 项 291 通过**／2 项 `test_harvesting` 既有 headless MultiMesh 失败／2 pending；Python 289 项保留 2 项既有失败（缺 `shaders` 目录、`network/arena_actor` 预加载清单，已在 `git stash` 后复现）。**未做图形实玩验收，未重建 Docker 镜像或部署** | [建造](features/CAMPAIGN.md#construction)、[Terrain3D 与地形改造](reference/world/TERRAIN3D.md#terrain-edits) |
| 2026-10-17 | **建造改为塔防式平地放置，取消自由拼接方向。** 建筑吸附量化网格，粒度由 4×2m 细化为 **2×2m 单格**（旋转只决定朝向，不再改占地）；新增炮塔与围墙两类防御建筑，炮塔在 PvE 中以 20m 射程、每步一发、15 伤害参与防御；不做地基／墙体／屋顶／门／梯的自由拼接，不做多层建筑 | 建造对照向量 **159→171**（新增 12 项间距用例，两侧 171/171 一致）；新增 GUT 3 项（单格间距、防御建筑表现、炮塔齐射结算）；全量 headless GUT **284 项 280 通过**／2 项 `test_harvesting` 既有 headless MultiMesh 失败／2 pending；Python 289 项保留 2 项既有失败（缺 `shaders` 目录、专服预加载清单）。**未做图形实玩验收，未重建 Docker 镜像或部署** | [建造](features/CAMPAIGN.md#construction)、[Terrain3D](reference/world/TERRAIN3D.md) |
| 2026-10-16 | **路线调整：俯视镜头改为第一／第三人称可切换射击视角**。三个模式共用新镜头；V 切视角、C 蹲伏、屏幕中心准星瞄准；侦察头部改为决定肩镜臂长上限 5→9m | 新增 `test_view_mode.gd` 7/7；全量 headless GUT 281 项 277 通过／2 项 `test_harvesting` 已知 headless MultiMesh 失败（已用 `git stash` 在改动前复现）／2 pending；输入协议、服务端 reach／angle 与预测模型未改。**未做图形实玩验收，未重建 Docker 镜像或部署** | [第一／第三人称镜头](features/CONTROLS_ENTRY.md#first-third-person) |
| 2026-10-13 | 背包与据点存取（废料／加工材料／木材／小麦，基地或完工仓台 8m 内）；`dug_scrap` 与存取账目补全区块守恒公式；移除 10 倍调试移速与视野倍率，恢复 4.5m/s、100／200m | 新增 GUT 7 项；全量 headless GUT 262 项中 258 通过、2 项 `test_harvesting` 为已知无界面 MultiMesh 失败（真实渲染器复测通过）、2 pending；Go 全量（真实 Godot 规则进程＋临时 PostgreSQL）与 vet 通过；Python 278/278。**未重建 Docker 镜像或部署，未做双客户端实玩** | [背包与据点存取](features/EQUIPMENT.md#stash) |
| 2026-10-13 | 星舰生成居民：管理面板选择雄性／雌性，消耗主星舰 20 食物 + 2 废料，居民在星舰旁待命并直接加入现场（每区块 3 名上限），可分配采集；Go 钉死名册与现场增量并计入区块守恒 | 新增 GUT 6 项；全量 headless GUT 268 项中 264 通过、2 项 `test_harvesting` 为已知无界面 MultiMesh 失败、2 pending；Go 全量（真实 Godot 规则进程＋临时 PostgreSQL）与 vet 通过；Python 279/279。**未重建 Docker 镜像或部署，未做双客户端实玩** | [星舰生成居民](features/RESIDENTS.md#spawn) |

**建造已按 2×2m 单格实现（2026-10-17）。** 每次规划占用一个 2×2m 单格，格心原限在 2–30 的 29×29 区域，2026-10-28 起放开到整个区块（据点核心与载具工厂除外），建筑之间保留一个空格，128 建筑上限与旋转四档不变；旋转只决定朝向，占地与碰撞盒恒为 2×2×2m。`server/go/internal/backend/construction.go` 与 `scripts/simulation/construction_authority.gd` 同时改为按格距判定，中间夹着 `construction_parity_test.go` 的 **171** 项对照向量。防御建筑首批为**炮塔**与**围墙**：炮塔在 PvE 中按射界与视线开火，围墙是独立占地的阻挡体。

**防御建筑与地形改造已实现（2026-10-18）。** 路障 `barricade`、掩体 `bunker`、警戒设施 `sentry` 加入同一套 2×2m 单格流程，成本分别为 2／6／4 废料；地形改造提供受约束的**铲平／填土**命令，作为 `construction.terrain` 的追加式补丁日志持久化，导航与服务端高度碰撞按日志重放，客户端重传受影响的 Terrain3D region。**仍明确不再做自由拼接**：地基／墙体／屋顶／门／梯的任意拼接、部件级连接面校验与稳定性规则均不纳入路线，也不做多层建筑；拆除退款只有「未完工取消」一种，与旧口径一致。

仍不默认开展：自由建造拼接与多层建筑、直接接管居民或机甲、母舰内部与星际旅行、全部配方与完整社会模拟、大规模 PvP 平衡、多主机扩容、后端重写、全球无缝地形及整套最终美术制作。（第一人称／近身第三人称原在此列，2026-10-16 已转入实现。）

## 4. 阶段实施与验收规则

1. **范围先行**：先锁定阶段范围、依赖、具体数值和验收案例，再改代码；不凭设计目标承诺性能。
2. **复用权威链路**：沿用现有角色准入、生产与权限接口。客户端不自建库存；Go 与现场专服不得重复结算。
3. **状态契约完整**：新增领域状态必须说明迁移、幂等、扣料／退款、进程恢复和休眠交接；地形／建筑碰撞变化需协调预测边界与导航失效。
4. **测试隔离**：自动化不得覆盖真实殖民地或身份数据；涉及真实存档推进、停服或部署升级时明确影响与备份步骤。
5. **真实入口验收**：界面、镜头和手感必须通过图形操作验收；独立场景或 headless 测试不能替代正常地图／殖民地入口。
6. **结果可追溯**：每阶段记录代码版本、测试入口、产物位置、通过范围及遗留限制；保留失败、seed 和后续复测，不用重跑成功覆盖失败。
7. **容量按证据开放**：不把空连接、离线 AI 基准或插件能力等同于正式容量；先定位瓶颈，再决定优化和扩档。
8. **文档随功能维护**：完成的工作并入 `features/` 中对应的功能文档；同主题补充结果并入原章节，不新增零散的 `FINAL`、`FOLLOWUP` 或 `ACCEPTANCE` 文档。共用技术资料与运维命令按 [目录维护规则](README.md#目录维护规则) 归档。
