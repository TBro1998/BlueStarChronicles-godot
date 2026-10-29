# 体素世界（1 米方块）

**当前结论：六项需求全部落地。体素世界已接入正式会话的渲染、碰撞与权威导航（第 1、2 项），采集、植被与挖掘改走体素，编辑已过网络同步（第 3、4、5 项），预览场景与渲染类用例也已迁到体素（第 6 项）。**
**但「落地」不等于「可玩」：本章的性能与图形数字来自一次 headless 基准与一次带显示设备的 157 视点巡检，其中**两个水域视点判为失败**（水岸台阶光晕、水面网格低于地形的条带），155 个视点保持待人工复核。`playable_admission` 仍为 **false**。**
`block_session.gd` 现在两端都建同一个 `VoxelWorldNode`，`FieldTerrainNavigation` 直接读体素柱顶，
`Terrain3D` 高度图碰撞已从会话路径移除。砍树与收割不再是一套平行的 MultiMesh 资源层：
目标 id 仍叫 `tree:tile_x:tile_z:index`，但 index 指向 tile 内的一根米柱，伐倒就是删除 `TRUNK`／`LEAVES` 方块。
挖掘不再按「建筑 id 挖两次」记账：镐子一次挥击点名的是米格坐标，奖励由**那个方块自己的产出表**决定，
已挖的米写进 `resources.dug` 台账，Go 侧按同一张表复核。玩家的挖掘与放置走可靠 RPC，
服务端把确认后的绝对编辑记进 `VoxelSync` 日志并广播，中途加入的端收到全量补发。
`ruin_field.gd`、`ruin_presentation.gd`、`land_cover_vegetation.gd`、`harvest_resources.gd` 已删除。

验收命令：

```powershell
# 底层：生成、网格、射线、挖／放、存档往返（21 项）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --script "res://tools/verify_voxel_world.gd"

# 接入层：体素表面读取、体素导航、挖／平／还原（33 项）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --script "res://tools/verify_voxel_terrain.gd"

# 编辑层：编辑日志、编码往返、挥击取块、按键记账与 Go 同源产出表（45 项）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --path . -s "res://tools/verify_voxel_sync.gd"
```

## 需求追溯

原始需求有四项。逐条记录到哪一步，避免把「底层已做」读成「玩法已换」。

| # | 原始要求 | 状态 | 落在哪 | 缺口 |
|---|---|---|---|---|
| 1 | 地形由 Terrain3D 改为 godot_voxel，一个体素方块 1 m | **已完成（会话＋预览）** | `block_session.gd::_build_voxel_world()` 两端建 `VoxelWorldNode`；`create_server_collision()` 已从会话路径移除，`_build_view()` 不再上传 Terrain3D；`shanghai_preview.gd` 与巡检脚本同轮迁到 `VoxelWorldNode` + `VoxelSurface` | 可读半径止于约 144 m（插件把 `lod_distance` 钳在 128 m），预览的远景视点因此收进 80 m 内 |
| 2 | 类似《方舟》+《MC》+《环世界》的体素世界 | **部分**：MC 式 1 m 可挖方块、体素存档与编辑同步已成；环世界式区块分区沿用现有 OSM 大区块＋区域内流式；方舟式的生物／驯养／生存数值未做 | 分区：现有 `grid-v1` 区块身份与调度不变，区内 `VoxelLodTerrain` 流式（`view_distance = 2`）；体素：`voxel_block_catalog.gd` 29 种方块 | 无生物、无生存数值、无跨区块体素连续；LOD 锁死 1 级，远距离未验 |
| 3 | 建筑物废墟改为地下可采集方块 | **已完成**：挖掘按方块记账 | `_index_ruins()` 把 30039 处 OSM 轮廓变成埋在地下的废墟体（混凝土／钢筋／矿渣），顶部留 1 m 土层；`_ruin_at()` 按轮廓旋转矩形判定；`voxel_mine.gd` 把镐子挥击变成米格目标；`industry_authority.gd` 的 `voxel` 分支按 `VoxelBlockCatalog.YIELD` 结算并写 `resources.dug` 台账；Go 侧 `voxel.go` 用同一张表复核 | 一栋楼的 `resources.ruins` 余额不再随挖掘下降（它只作为散落废料预留存在）；按建筑统计废墟余量需要另立口径 |
| 4 | 树木、水稻、小麦按体素设定重构刷新 | **已完成（生成＋采集＋表现，表现改为 Blender 模型）** | `_place_tree()` 树干＋树冠是真实方块（8 m 全局格保证跨块一致）；`_place_ground_cover()` 作物／灌木长在地表上一格；`voxel_harvest.gd` 按 id 找到那根米柱，砍／收就是删方块。绘制改为模型：`voxel_block_vegetation.gd` 把 Blender 资产装进一格、按颜色拆成最多两个 surface，`TRUNK`／`LEAVES`／`CROP_WHEAT`／`CROP_RICE`／`BUSH`／`STUMP`／`GRASS_TUFT` 都是网格模型；草叶由 `grass_field.gd` 铺在草类覆盖的 `DIRT` 米上 | 树木没有倒伏动画，砍完直接留 1 m 树桩；草叶只有随风摆动，没有踩踏交互 |
| 5 | 体素编辑同步到对端 | **已完成（编辑层，仅自动验收）** | `voxel_sync.gd`：绝对值编辑日志、序号、可靠广播、入会话全量补发；`lifecycle_session.gd` 的 `voxel_edits`／`request_voxel_catch_up`／`_flush_voxel_catch_up` | 无预测与回滚：客户端先等确认再落方块，手感比本地即时生效慢一个往返；**两端联机同步尚未在真实网络上实测**，只有单进程验收脚本 |
| 6 | 测试迁移：渲染类用例与预览改走体素 | **已完成** | `shanghai_preview.gd`、`preview_observer.gd`、`preview_readiness.gd`、`preview_inspection.gd` 改为 `VoxelWorldNode` + `VoxelSurface`；就绪策略 `voxel-streaming-v1`、报告 schema 4；`tests/godot/test_preview_readiness.gd` 与 `tests/test_preview_inspection.py` 的身份串改成 `godot_voxel` / `voxel-osm-1m-v1` / `voxel-streaming-v1`；`tools/review_preview_inspection.py` 同时接受 schema 3 与 4；新增 `tools/benchmark_voxel_world.gd` | `GeographicTerrain` 仍作为「世界数据的冻结副本 + 水体解算 + 区块边界」保留，不是待删项（见下节）；可读半径止于 144 m，远景看不到 |

**一句话概括追溯结果**：六项需求都已在代码与世界生成层面落地，并各自有自动验收。
**未验收的是玩法层面**：没有真实网络下的多人同步实测，没有长时间实玩，没有美术签收，
两个水域相关的观感缺陷仍开着（`water-57-near` 的水岸台阶光晕、`shore-return` 的水面条带），
另有 155 个视点等人看图。

## 一句话架构

一个体素 = 1 立方米；OSM 高程给出每米土柱，建筑轮廓变成**埋在地下的可挖掘废墟体**，矿脉与树木／作物都是真实方块。
客户端用 `VoxelLodTerrain` 渲染与碰撞，服务端用同一套生成器与同一份区块存档做权威，玩家改动以「与生成器的差异」形式落盘。
两端不交换地形：**确定性生成器本身就是同步机制**，只有玩家改动需要过网络。
采集也是这条规则的延伸：客户端不被告知「删哪个方块」，它从同一份 `resources.harvested` 计数算出同一棵树的同一根柱子。
挖掘与放置走另一条路：它们是玩家主动的、无法从计数器推导的编辑，所以服务端把确认后的绝对写
（`{position, block}`）记进 `voxel_sync.gd` 的日志并可靠广播；中途加入的端请求一次全量补发。
编辑是**绝对值而不是增量**，所以重放、重复广播、断线重连后重新补发都能叠加成同一个世界。

## 文件

| 文件 | 职责 |
|---|---|
| `scripts/world/voxel/voxel_block_catalog.gd` | 方块 id、产出、颜色、可挖／实心表。**id 只追加，不改号** |
| `scripts/world/voxel/voxel_block_library.gd` | 由目录生成运行时 `VoxelBlockyLibrary` 与方块材质 |
| `scripts/world/voxel/voxel_world_generator.gd` | `VoxelGeneratorScript`：OSM → 体素（土石地形／地下废墟／按覆盖加权的植被） |
| `scripts/world/voxel/voxel_world_node.gd` | `VoxelLodTerrain` 子类：mesher、材质、边界、射线拾取、挖／放 |
| `scripts/world/voxel/voxel_world_stream.gd` | `VoxelStreamScript`：按数据块保存「与生成器的差异」 |
| `scripts/world/voxel/voxel_surface.gd` | 米级读取层：柱顶高度缓存、跨流式边界回退 OSM、可站方块表。导航、警戒与采集都问它；`read_columns()` 用一次 `VoxelTool.copy` 批量读一片柱顶，可在工作线程调用 |
| `scripts/world/voxel/voxel_harvest.gd` | 采集层：按 `tree/crop` id 找到那根米柱、判定是否还站着、伐倒时删方块并留树桩。`reconcile()` 按计数器补删，两端都跑 |
| `scripts/world/voxel/voxel_mine.gd` | 挖掘层：镐子挥击的主射线命中哪个米格、邻域能一起破哪些、`x:y:z` 语法、车辆采集臂找最近废墟体 |
| `scripts/world/voxel/voxel_block_vegetation.gd` | 把 Blender 植被资产装进一格并拆成最多两个 surface，供方块库当网格模型用 |
| `scripts/world/voxel/voxel_water.gd` | 流动水规则（只在服务端跑）：被扰动的米才进队列，每 0.25 s 一步，按「下落优先、横向逐级减一、水源不动」决定每米的水，返回编辑由会话写入并广播 |
| `scripts/player/swimming.gd` | 游泳与浮力规则：脚下水面高度、涉水／游泳判定、浮力把身体托到头露出水面、按住跳上浮、水面新按一次跳跃出水面 |
| `scripts/art/voxel_water.gdshader` | 水的着色器：流体面的 UV 是流向数据而非贴图坐标，按世界坐标画沿流向移动的细纹，静水只有微弱波纹 |
| `scripts/world/voxel/grass_field.gd` | 草叶表现层：只在草类覆盖下、未被挖低、上方为空的 `DIRT` 米上铺草，按 24 m 瓦片流式、每瓦片一个 MultiMesh；读地面与摆草叶在 `WorkerThreadPool` 上做，主线程只收结果 |
| `scripts/art/grass_material.tres` | 草材质的按路径副本；插件原件写死 `uid://`，`addons/` 不入库，故覆盖 |
| `scripts/art/grass_singleton.tscn` | 草插件自动加载场景的按路径副本，`project.godot` 的 `SimpleGrass` 指向它 |
| `tools/preview_vegetation_models.gd` | 图形检查：一排植物模型与一截堆叠树干，看树皮／麦穗／稻穗是否读得对 |
| `tools/preview_grass_field.gd` | 图形检查：草叶铺在草地土上，麦田／地板／挖低的土上没有草 |
| `tests/godot/test_voxel_vegetation.gd` | 植被方块用例：网格模型、落在格内、不超过 2 个表面、碰撞契约、资产存在、草丛产出 |
| `tests/godot/test_grass_field.gd` | 草叶层用例：只长在草类覆盖的土上、挖低后跟着消失、无表面时不绘制、地面未流入时不缓存空瓦片、重建期间旧草叶不消失 |
| `tests/godot/test_voxel_water.gd` | 流动水用例：水位换算、水不是地面也不挡人、静水不动、逐米减一、先落后摊、断源排干、不覆盖方块、不写不可编辑处、单步上限、方块库流体模型 |
| `tests/godot/test_swimming.gd` | 游泳用例：真实物理下落水后浮起、按跳跃出水面越过岸、水下按跳上浮、浅水涉水减速 |
| `tools/preview_voxel_water.gd` | 图形检查：台地上的水池开口后，水沿沟流出、整列落下、落地后菱形摊开 |
| `tools/benchmark_voxel_walk.gd` | 有窗口实测：以冲刺速度走过体素世界的逐帧耗时（只有地形／加草叶），以及单个草叶瓦片射线读与批量读的耗时对比 |
| `tests/godot/test_voxel_terrain_layers.gd` | 地形分层用例：真实生成器写出的地下只有基岩／土／石／建筑废料，水底是土，废墟体不带矿层 |
| `scripts/network/voxel_sync.gd` | 编辑日志：记录去重、序号、`PackedInt32Array` 编码、全量补发（含压缩基线） |
| `tools/verify_voxel_world.gd` | 无头验收：生成、网格、碰撞、挖掘、存档往返（22 项；v5 起没有矿脉，band 缓存两项随之删除；读回的区块未改动部分须与生成器一致） |
| `tools/verify_voxel_terrain.gd` | 无头验收：体素表面、体素导航、挖／平／还原（33 项） |
| `tools/verify_voxel_sync.gd` | 无头验收：编辑日志、编码往返、挥击取块、reducer 结算（45 项） |
| `tools/census_voxel_world.gd` | 方块构成普查：均匀扫描 + 废墟轮廓定向扫描 + 农田定向扫描 |
| `scripts/world/ruin_catalog.gd` | 由 OSM 建筑轮廓生成 `WorldSamples.ruins`（原 `ruin_resources.gd`，只留数据、不留表现） |
| `scripts/simulation/resource_ledger.gd` | 散落废料 = 总废料 − 废墟预留。reducer、执行器、权威共用一处定义 |

## 方块目录

地形（生成器 v5 起只写这几种，`VoxelBlockCatalog.TERRAIN`）：`BEDROCK DIRT STONE` + 建筑废料 `RUIN_CONCRETE RUIN_REBAR RUIN_SLAG`
保留 id 但不再生成：`GRASS SAND GRAVEL CLAY SNOW ROCK COMPACTED RUBBLE`、矿脉 `ORE_SCRAP ORE_ALLOY ORE_PARTS`（id 只追加不复用，旧存档里可能有）
流体：`WATER`
植被：`TRUNK LEAVES CROP_WHEAT CROP_RICE STUMP BUSH GRASS_TUFT`（38 号，草丛，产出 `herbs`）
玩家建造：`BLOCK_FLOOR BLOCK_WALL BLOCK_WINDOW BLOCK_DOOR BLOCK_BEAM`

每一列都是：地表往下 4 m 土（含地表那一米）→ 石头 → `MIN_Y`（−24）以下基岩；OSM 建筑轮廓下，地表 2 m 土皮之下埋着废墟体。
水底也是土。**土地覆盖不决定任何地形方块**，只按 `VoxelBlockCatalog.GROWTH` 决定树／作物／草丛／灌木各有多少——
每种覆盖都给四类植物一个概率（林地树多、农田作物多、草地草丛多，城区与裸地也稀疏地长），不再有「此处禁止长某物」。
草叶表现层另按 `GRASS_COVER` 决定哪类覆盖铺草叶。

产出表 `YIELD` 的键与 `scripts/simulation` 的库存键一致（`scrap`／`alloy`／`parts`／`wood`／`wheat`／`rice`），
所以一次挖掘可以直接记入现有库存，不需要新的资源类型。

## 六个必须知道的约束

### 1. 方块库的数组下标就是方块 id

`VoxelMesherBlocky` 按数组位置解析 voxel 值，所以 `models[id]` 必须正好是 id 对应的模型。
因此方块库由目录代码生成，不在编辑器里手工编辑——手工拖动一次顺序就会让所有存档方块错位。
`voxel_block_library.gd::validate()` 会在装配时挡住数量不足或 0 号不是空气的情况。

### 2. `VoxelTool` 的默认值对本项目是错的

`get_voxel_tool()` 默认 `channel = 1`、`mode = MODE_ADD`。方块 id 在 channel 0，`MODE_ADD` 会把两个 id 相加
得到一个不存在的方块。`VoxelWorldNode.tool()` 统一设成 channel 0 + `MODE_SET`，任何编辑都必须走它。

### 3. 数据块是 16 体素，网格块才是可配置的

`VoxelLodTerrain.get_data_block_size()` 固定返回 16；`set_mesh_block_size(32)` 只影响网格合并粒度。
存档里记录了写入时的边长，读到不同边长的块（例如 LOD 1 的 8 体素块）会明确报错而不是错位读取。

### 4. `VoxelBuffer.clear()` 会把尺寸清零

`clear()` 之后 `set_voxel` 全部报 `Invalid position`。清空内容要用 `fill(AIR, channel)`。

### 5. 流式回调返回的是 `VoxelStream::Result`，不是 `Error`

`RESULT_ERROR = 0`、`RESULT_BLOCK_NOT_FOUND = 1`、`RESULT_BLOCK_FOUND = 2`。
返回 `ERR_DOES_NOT_EXIST`（33）会打印 `Index res = 33 is out of bounds`。
这三个常量由 `VoxelStreamScript` 原生提供，**不要**在 GDScript 里重新声明——同名常量会导致整个流脚本解析失败。

### 6. 没有 `VoxelViewer` 就没有世界

体素数据只存在于观察者半径内。半径之外 `VoxelTool.raycast` 返回 `null`、`get_voxel` 返回 0，
**和「那里是空气」完全无法区分**。这不是 bug，是体素方案的运行方式。

因此：

- `VoxelWorldNode.configure()` 自己建一个 `VoxelViewer`，不依赖调用方另建；
- 移动它只能走 `follow()`（带 16 m 死区，避免每帧重排流式任务）；
- 任何把「读不到」当成「没有地面」的代码，必须先问 `covers()`。

实测（`verify_voxel_terrain.gd` 与一次探针脚本）：以观察者为中心，约 80 m 内在读，160 m 外全部读空。
`view_distance = 2`（2 × 32 m 网格块）对应约 64 m 的保证范围，所以 66 m 宽的规划网格边缘必然越界——
这就是 `VoxelSurface.stand_height()` 要回退 OSM 高程的原因。

**本轮修正**：`covers()` 过去按 `view_distance × 网格块` 算几何半径（48 m），而插件实际可读的
半径是由 `lod_distance`（被钳在 128 m）决定的，约 144 m。两者相差的那一圈里，地面确实是加载好的、
可以挖可以站，却被 `covers()` 判为未覆盖，于是 `flatten()` 跳过这些列、导航回退到 OSM 高程。
现在几何半径从 `get_lod_distance()` 推导（加一个网格块的余量），实测导航建网格时的
`uncovered` **从 20 降到 2**。真正保证正确性的仍然是同一函数里的 `loading_state == LOADED` 检查——
几何半径只是预筛，它偏小会让人无谓回退，偏大则由数据块状态挡住。

## 存档策略

`user://voxel-blocks/<block_id>/0/<x>_<y>_<z>.bin`，每块只存与生成器不同的体素：

```
u8  格式版本 (2)
u8  边长 (16)
u32 差异数量
重复：u8 x, u8 y, u8 z, u8 value
```

生成器是确定性的，所以「没有文件」就等于「原始 OSM 地形」。一次挖一条隧道只写几十字节到几 KB。
写入走临时文件 + 改名，避免崩溃留下半块——缺块会静默重新生成，坏块会让加载失败。

**注意**：`_save_voxel_block` 拿到的 buffer 是「生成器结果 + 玩家改动」的合并结果，
但存档**不再**重新跑生成器做差集：编辑路径自己记录差异（见下），保存只负责把它写盘。

### 差异是编辑时记录的，不是保存时反推的（本轮改动）

旧实现在保存时 `generate_block` 重算一遍原始块再逐格比对，每块多花一次完整生成
（实测 1.77 ms）加 8192 次 `get_voxel`，只为发现编辑路径本来就知道的几格差异。
现在：

- `VoxelWorldStream` 持有 `_journal`：`{数据块坐标: {块内线性索引: 方块 id}}`，带 `Mutex`，
  因为保存与加载在流式线程、编辑在主线程；
- `VoxelWorldNode.write()` / `note_edit()` 是唯一的写闸门，挖掘、放置、压平、还原、
  同步重放、伐木都走它；
- 加载档案时把文件内容**回填**进 `_journal`，否则重存会只写本次会话的编辑、丢掉上次的；
- 若某块没有记录差异但地形说它被改过，回退到旧的「重算 + 比对」并 `push_warning`——
  这条路径在游戏里不可达，是防止将来新编辑路径绕过闸门时**静默丢改动**的保险。

**实测**：存档 880 µs vs 旧路径 2168 µs（2.5×）。

**已知代价**：把一格改回原始值后，`_journal` 里会留下一条冗余条目（旧实现会因此删掉文件）。
几个字节换掉每块一次完整生成，这个取舍是明确选的。

## 世界尺寸的现实数字

内置上海区块 `grid-v1/3014/1212`：约 **9.5 km × 11.1 km**。
1 m 体素意味着完整实心填充需要约 **10^11 个体素**，不可能全部生成。
所以体素世界只在玩家周围流式生成，`view_distance = 2`（2 个网格块 ≈ 64 m 半径）起步。
这不是性能妥协，而是体素方案的前提：**世界是无限的，只有被观察和修改的部分存在。**

### 实测方块构成（`tools/census_voxel_world.gd`）

均匀扫描（全区块，56320 列 / 32.8 万非空气体素，平均列深 5.8 m）：

| 类别 | 占比 |
|---|---|
| 地表土壤（含压实地面） | 53.25% |
| 石头 | 26.31% |
| **地下废墟体** | **17.56%** |
| 水 | 1.74% |
| 植被（含作物与草丛） | 1.02% |
| 矿脉 | 0.39% |

关键数字：**地下废墟占约六分之一的体素总量**，是这个区块最值得挖的东西——符合「文明废墟当矿挖」的设定。
植被在均匀扫描里只有 1.02%，因为它只长在林地与农田上；定向补扫（全部 30039 处建筑轮廓 + 农田格）后废墟体升到 58.3%、植被升到 2.0%、小麦升到 1.27%。

> **v5 实测**（`voxel-osm-1m-v5`，均匀扫描 56320 列／330618 个非空气体素）：土 52.83%、石头 26.17%、
> 地下废墟 17.48%（`RUIN_CONCRETE` 14.63%、`RUIN_REBAR` 2.85%、`RUIN_SLAG` 均匀扫描里为 0）、水 1.72%、植被 1.80%、矿脉 0。
> 分层扫描（含全部废墟轮廓与农田）里 `RUIN_SLAG` 只有 2364 个（0.03%）——**合金的唯一来源几乎没有了**，见完成情况记录九。
>
> 下面这组是 `voxel-osm-1m-v3` 的实测数（`tools/census_voxel_world.gd`，56320 列／328010 个非空气体素）。
> 与 v2 相比植被从 0.93% 升到 1.02%，多出来的是 `GRASS_TUFT`（0.16%）与 `CROP_RICE`（0.03%）。
>
> **矿脉这一行修过一次真正的回归。** 2cad0ff 把矿脉的 6×4×6 m 格从「逐体素解算」改成「每 4 米推进一次的
> 缓存」时，首个 band 用 `(floor(base_y / 4) + 1) * 4 - base_y` 推出来，隐含假设 `base_y` 是非负的 4 的倍数。
> 块在 `y = 0` 以下时 `floor()` 朝远离块底的方向取整，首个 band 落在错的米上；`base_y ≤ -32` 的块更是整块
> 停在 band 0，于是**地下深处基本没有矿**。实测：缓存版均匀扫描矿脉 0.12%，逐体素解算 0.39%，
> 修法是首个 band 在建缓存时就解算、`next_band_at` 取「到下一个 4 的倍数还差几米」。修完两者一致。
> 这个数由 0.12% 回到 0.39%，不是种子波动——同一份 census、同一个提交，只改回逐体素解算就能复现 0.39%。
定向扫的是「有废墟的列」与「农田列」，所以那份占比描述的是「挖到废墟时废墟占多少」，不是全区块的物量占比——两者必须分开读，否则会把 17.6% 误读成废墟很少。

`COMPACTED`（压实地面，29 号）是必须单列的一个方块：建成区占这个区块 82.9% 的土地覆盖，如果压实地面复用 `RUBBLE`，
玩家就分不清脚下的街道和自己挖到的废墟，方块统计也会把两者混成一个数。

## 完成情况记录一：体素底层（2026-10-19）

本轮交付的代码版本、命令与结果，供后续复核：

| 项 | 内容 |
|---|---|
| 代码位置 | `scripts/world/voxel/`（5 个文件，约 870 行）；`tools/verify_voxel_world.gd`、`tools/census_voxel_world.gd` |
| 验收命令 | `--headless --script "res://tools/verify_voxel_world.gd"` |
| 验收结果 | **21 项检查，0 失败** |
| 普查结果 | 均匀扫描 56320 列／32.8 万非空气体素，平均列深 5.8 m；地下废墟 17.6%、土壤 53.3%、石头 26.0%、水 1.7%、植被 0.93%、矿脉 0.50%。（当前生成器 `voxel-osm-1m-v3` 的实测见「实测方块构成」一节：植被 1.02%、矿脉 0.39%，其中矿脉那行修过一个回归） |
| 编辑器加载 | 5 个 `class_name` 全部注册成功，无脚本报错 |
| 未做 | 图形实玩、性能实测、网络同步、服务端接入、Docker 重建与部署 |
| 遗留 | `project.godot` 曾因 CRLF 显示为已修改，经字节比对确认内容未变，已 `git checkout` 还原 |

### 本轮修正记录

按仓库「保留失败与复测」的口径，以下是本轮发现并修正的问题，不追写成一次通过：

1. `VoxelTool` 默认 `channel = 1` + `MODE_ADD`，导致读取到 `1140457471`（float 位模式）且挖掘会做加法。改为 channel 0 + `MODE_SET`。
2. 流式回调返回 `Error` 值（33）触发 `Index res = 33 is out of bounds`。改为 `VoxelStream::Result`。
3. 在 GDScript 重新声明 `RESULT_*` 常量导致整个流脚本解析失败。改为继承父类原生常量。
4. `VoxelBuffer.clear()` 把尺寸清零，之后 `set_voxel` 全部 `Invalid position`。改为 `fill(AIR, channel)`。
5. 存档格式按 32³ 写入而实际数据块是 16³，且 LOD 1 传的是 8³ 缓冲区。存档升级到 v2 记录边长并拒绝 LOD > 0 的读取。
6. 地表碎石与建成区压实地面共用 `RUBBLE`，导致街道与废墟无法区分、普查也混成一个数。新增 29 号 `COMPACTED`。
7. 先写树冠后写树干，树冠覆盖了树干顶部，每棵树都矮 1 m。改为先树干后树冠。
8. 树位置抖动 ±6 m 可越过 8 m 格边界，与邻格的树重叠。收敛到 ±2 m。

## 接入会话（本轮完成）

`BlockSession._attach_world()` 不再造 Terrain3D，而是两端建同一个 `VoxelWorldNode`：

| 环节 | 现在做的事 | 为什么不能沿用旧的 |
|---|---|---|
| 地形节点 | `_build_voxel_world()`：`VoxelWorldGenerator` + `VoxelWorldStream`（存档根 `user://voxel-blocks/<block_id>`）+ `VoxelWorldNode`，加入 `planning_ground` 组 | 旧的 `create_server_collision()` 是 4 m 高度图，和 1 m 方块不是同一个表面；两套碰撞并存时角色会掉进没被更新的那一套 |
| 出生点判定 | `_await_spawn_ready()`：三个探针列必须既在流式半径内、又读到真实柱顶，最多 240 个物理帧 | 旧的「等 4 帧再打射线」在 1 m 体素下等于没等：未加载的区域读出来就是空气，看起来和洞一样 |
| 流式中心 | `solid.follow(view_focus())`，**只在客户端**；服务端由 `FieldAuthority` 把 viewer 放到场地中心，另给每个角色挂一个只要碰撞的 viewer（`attach_viewer`），`covers()` 两者都认（见记录十三） | `VoxelViewer` 半径外所有读取都是空，服务端没有相机，跟着一个不存在的焦点走会让权威在未加载的柱子上做规划 |
| 渲染 | `_build_view()` 只加相机、水体、植被／废墟表现层 | 地形节点本身已经在流式生成网格，再 `upload()` 一份 Terrain3D 就是两层地面 |
| 地形改造 | `LifecycleSession._apply_voxel_terrain()`：按确认的补丁日志重放 `flatten()`；补丁被取消时用 `restore_column()` 回落到 OSM 地面 | 旧的 `repaint()`／`apply_patches()` 改的是高度图，方块世界不会跟着动 |

服务端与客户端仍然共用同一份 OSM 数据与同一份体素存档：**权威不是同步出来的，是两端各自从同一份确定性生成器算出来的**。
这也是第 3 项（网络同步）只在「玩家改动」这一层做文章的原因。

## 权威导航（本轮完成）

`FieldTerrainNavigation` 现在有两条路径，由 `configure()` 的第 4 个参数选择：

- 传 `VoxelSurface` → `uses_voxels = true`，所有高度与坡度问题问体素柱顶；
- 不传 → 旧的 4 m 高度图路径，测试、预览与本地实验室继续用它。

体素路径的四条规则：

1. **高度来自柱顶**：`VoxelSurface.height_at()` 向下打一条射线，命中「可站方块」（`VoxelSurface.stands_on`）才认。
   树叶、作物、灌木是 `culls_neighbors = false` 的非剔除方块，射线会先撞到它们，
   所以撞到非地面方块时要往下再打一次（最多 5 次）。没有这一步，森林里每一棵树都会被读成 2 m 高的土包。
2. **流式边界不是洞**：半径外所有读取都是空。`height_at()` 返回 `-INF` 并计入 `uncovered`，
   `stand_height()` 回退到 OSM 高程——没被挖过的地面本来就等于 OSM 高程。规划网格 66 m 宽，
   2 个网格块（64 m）的半径不足以全覆盖，这个回退是常态而非例外。
3. **地形补丁日志不重放**：体素世界里「补丁」就是已经发生的挖／放，重放会做两遍。
   `replay()`／`apply_edit()` 在体素路径是空操作。
4. **坡度用四点差分**：`_gentle_voxel()` 取东西南北 0.5 m 的柱顶，和高度图路径同样的 30° 上限。
   一个 1 m 的台阶因此读成台阶，而不是被双线性插值抹平。

`FieldAuthority` 相应改了三处：

- `start()` 先 `session.solid.follow(场地中心)` 再建网格，并把「网格边缘是否都在流式半径内」打印成
  `FIELD_GRID_PARTLY_UNSTREAMED`（不致命，但要能在日志里看见）；
- `_validate_terrain()` 在体素路径走 `_voxel_terrain_route()`：**真的把圆盘压平、问一次路径、再把每根柱子还原**。
  这是唯一能识别「1 m 方柱切断一格宽的通道」的办法；高度比较看不见柱子，而按高度差近似会放过真正的断路。
- 确认后的 `apply_voxel_terrain()` 才真正改方块；`rebuild_ground()` 在体素路径是空操作，
  因为碰撞由地形自己跟着方块重建，再叠一层高度图会把挖开的地面重新铺平。

## 尚未完成（按依赖顺序）

1. ~~**接入场景**~~：已完成。见上一节；`block_session.gd` 两端都建 `VoxelWorldNode`，
   会话路径上没有 Terrain3D 高度图碰撞了。预览场景（`shanghai_preview.gd`）仍走 Terrain3D，
   它不属于正式入口，本轮没动。
2. ~~**权威改造**~~：已完成。`FieldTerrainNavigation` 有体素路径，`_validate_terrain()` 的断路判定改成了
   「压平→问路→还原」。**仍留有旧结构**：`ConstructionAuthority` 的 `field_terrain_edit` 补丁日志没有删除，
   它现在是「两端一致地重放一次压平」的记录，而不是地面本体。服务端 Go 侧校验（`layout.terrain == world.heightfield`）
   也还在用 `world.heightfield`，本轮没有改协议。
3. ~~**网络同步**~~：已完成（编辑层）。见完成情况记录四。镐子挥击与放置走已有的 `industry` 命令通道
   （`melee` 的 `voxel` 目标、`place` 动作），确认后服务端把绝对编辑记进 `VoxelSync` 日志并可靠广播；
   入会话与发现序号缺口时全量补发。**未做预测与回滚**：客户端等确认后才落方块，
   手感比本地即时生效慢一个往返，详见下一节的「同步为什么不做预测」。
4. ~~**植被与采集重构**~~：已完成。见完成情况记录三；`voxel_harvest.gd` 取代 `harvest_resources.gd`，
   id 语法与 Go 校验未动。
5. ~~**废墟表现**~~：已完成。`ruin_field.gd`／`ruin_presentation.gd` 已删除；`ruin_resources.gd` 改名
   `ruin_catalog.gd` 只留 OSM 目录，散落废料算法搬到 `resource_ledger.gd`。
6. ~~**测试迁移**~~：已完成。预览场景 `shanghai_preview.gd` 与 `preview_observer.gd`／
   `preview_readiness.gd`／`preview_inspection.gd` 已改走 `VoxelWorldNode` + `VoxelSurface`，
   就绪判定换成 `voxel-streaming-v1`（流式可读 + 数据块 `loading_state == 2`），默认策略串与
   schema 升到 4；`tests/test_preview_inspection.py` 的 fixture 同步改成体素身份，
   `tools/review_preview_inspection.py` 同时接受 schema 3 与 4。详见下一节记录五。
   地形渲染类用例中保留的部分（4 m 高度图路径）仍然有效，因为本地实验室还在用它。
7. **图形与性能**：本轮做了，但**没有全部通过**。157 视点自动检查全过、无超时，
   两个水域视点的人工复核判为失败（`water-57-near` 的水岸台阶光晕、`shore-return` 的
   水面网格低于地形造成条带），剩下 155 个待人工复核。见记录五。

## 为什么保留 `WorldSamples` 和 `GeographicTerrain`

体素生成器的输入仍然是 `WorldSamples`（OSM 高程 + 土地覆盖 + 建筑轮廓）。它是一份**只读的世界数据**，
不是地形渲染方案。保留它意味着：

- 现有的世界数据服务、校验、水体求解、建筑轮廓提取全部继续有效；
- 体素只是换了一种「把世界数据变成可见几何」的方式；
- 服务端不需要重新实现一遍地理数据处理。

`GeographicTerrain` 则是 Terrain3D 专用（它直接构造 `Terrain3DRegion`），体素路径不使用它。
迁完预览之后，它在**会话与预览里都已不再是地面**，留着它只因为三件事：`WorldSamples` 的冻结副本、
水体解算、`contains()` 的区块边界判定。这三件都是**数据**，不是渲染方案；
把它删掉只会让「区块边界在哪」和「水面在哪」要重新实现一遍。
`TERRAIN3D.md` 因此改为历史记录，不再是现行方案。

## 与现有验收口径的关系

本轮通过的是**自动化无头验收**，两层：

- `verify_voxel_world.gd`（21 项）：生成出了方块、网格数非零、向下射线命中地表且高度与 OSM 高程一致、
  挖掘后该体素为空气、放置被占格拒绝、存档往返后仍是放下的方块；
- `verify_voxel_terrain.gd`（33 项）：体素柱顶与 OSM 高程一致、流式半径外不冒充地面、导航在体素上建网格并找到路线、
  路线每一格都在流式范围内、挖掉一格柱顶立刻降 1 m、压平后柱顶等于目标高度、重复压平不产生改动、
  `fill` 不会下挖、`restore_column` 能把每根柱子还原到压平前的高度。

这**不等于美术验收，也不等于可玩**：没有图形实玩检查，没有性能实测，没有网络同步，没有 Docker 重建与部署。
按仓库既有口径，这些都要单独列出，不合并成「已完成」。

## 完成情况记录二：接入与权威（本轮）

| 项 | 内容 |
|---|---|
| 代码 | `voxel_surface.gd`（新，约 160 行）；`voxel_world_node.gd` +124 行（`follow`／`covers`／`flatten`／`column_top`／`restore_column`）；`block_session.gd`（体素世界装配、出生点等待、`_build_view` 精简）；`field_terrain_navigation.gd`（体素路径）；`field_authority.gd`（体素预检与确认后改方块）；`lifecycle_session.gd`（客户端重放压平、取消时回落 OSM） |
| 验收 | `verify_voxel_world.gd` 21/21、`verify_voxel_terrain.gd` 33/33、GUT 全量 304 项中 300 通过、2 失败、2 待定 |
| 导航实测 | 66 m 网格（33×33 格、2 m 格距）建在体素上耗时 **约 2.8 s**、读取 4442 根柱子、其中 20 根在流式半径外（回退 OSM） |
| GUT 失败归属 | `test_harvesting.gd` 的 2 项：`MultiMesh` 变换回读，在本轮改动**之前**就是同样的 2 项失败（用 `git stash` 复测确认），与体素无关；`test_vegetation_art.gd` 的 2 项是无渲染器下的 `pending` |
| 未做 | 图形实玩、性能实测、网络同步、服务端接入、Docker 重建与部署、Go 侧协议字段调整 |

### 本轮发现并修正的问题

沿用「保留失败与复测」的口径，以下是本轮真的踩到的，不是一次通过：

1. **树叶被当成地面**：`VoxelTool.raycast` 返回第一个「实心或非剔除」方块，树叶／作物是非剔除模型，
   于是森林里每根柱子都被读成树冠高度（+2 m 的假土包）。改为命中非地面方块时向下继续打射线（`MAX_SKIPS = 5`）。
2. **流式半径外被当成空气**：`VoxelViewer` 半径外所有读取为空，和「这里是个洞」无法区分。
   导航网格 66 m 宽而 `view_distance = 2` 只覆盖约 64 m，边缘必然越界。改为 `covers()` 先判范围、
   越界时 `stand_height()` 回退 OSM 高程，并单独计数 `uncovered`。
3. **`fill` 把未改动的列也算进 `changed`**：先自增再判断 `fill_only`，导致「只填不挖」的压平在纯下挖场景里
   报告了 49 根柱子已改动，测试据此判定失败。改为先判断再自增。
4. **服务端也跟着一个不存在的焦点**：`_process` 里两端都 `follow(view_focus())`，服务端没有相机与本地角色，
   这会把流式中心从场地中心拖回出生点。改为只在客户端跟随，服务端由 `FieldAuthority` 定位。
5. **体素路径仍在重建高度图碰撞**：`rebuild_ground()` 与 `_rebuild_ground_collision()` 会在确认地形后
   重新挂一层 `create_server_collision()`，把挖开的地面重新铺平。体素路径改为空操作。
6. **`VoxelSurface.refresh()` 第一次没写进去**：`invalidate()` 被误替换，导致测试里调用 `refresh()` 直接报
   `Nonexistent function`。补回后测试从「0 失败但脚本报错中断」变成真的 33 项跑完。

## 完成情况记录三：采集改走体素与旧表现层删除（本轮）

| 项 | 内容 |
|---|---|
| 新增 | `scripts/world/voxel/voxel_harvest.gd`（约 300 行）：id 解析、树柱／作物柱定位、冠层收集、`fell()`／`reconcile()`；`scripts/simulation/resource_ledger.gd`（散落废料唯一实现） |
| 修改 | `industry_executor.gd`（`harvest()`／`harvested()` 两个访问器；`resolve_melee()` 与 `vehicle_bite()` 改问体素；提交成功后 `reconcile()`）；`block_session.gd`（`harvest_layer`、`_build_view()` 删除植被与废墟层）；`lifecycle_session.gd`（`resident_state` 里按计数器补删，替换掉 `harvest_vegetation` 组调用）；`field_authority.gd`／`gameplay_authority.gd`（改用 `resource_ledger`） |
| **删除** | `world/land_cover_vegetation.gd`、`world/ruin_field.gd`、`world/ruin_presentation.gd`、`world/harvest_resources.gd`、`tools/preview_vegetation.gd`；`tests/godot/test_ruin_presentation.gd`、`tests/godot/test_vegetation_art.gd` |
| 改名 | `world/ruin_resources.gd` → `world/ruin_catalog.gd`（只留 `catalog()`；`available()` 搬到 `resource_ledger.gd::loose_scrap()`） |
| 验收 | GUT 全量 **38 个脚本 / 296 项全通过**（原 304 项：删掉 5 项废墟表现、2 项植被美术、1 项植被预算，新增 4 项体素采集）；`verify_voxel_world.gd` 21/21；`verify_voxel_terrain.gd` 33/33；`verify_world_generation.gd` 通过（末尾改成真的建一个体素世界读柱顶）；`go build ./...` 通过 |
| 未做 | 图形实玩、网络同步（体素编辑 RPC）、废墟余额改按方块记账、Docker 重建与部署 |

### 为什么 id 语法一个字都没改

`tree:tile_x:tile_z:index` 这套四段式被三处独立实现同时校验：`industry_authority.gd` 的 reducer、
Go 的 `harvest.go`／`melee.go`／`vehicle_cargo.go`、以及客户端面板。改成裸体素坐标意味着
同时动 reducer、四个 Go 校验函数和它们的测试，而换来的只是「坐标换个写法」。
所以 index 的含义变了，语法没变：

- **树**：一个 24 m tile 正好是 3×3 个 8 m 格，抖动不越格，所以 index `0..8` 就是格子在 tile 内的行主序位置；
- **作物**：作物是逐米的，tile 内 576 根米柱，index 就是 `local_x * 24 + local_z`。

两端因此能**只凭 id 和世界**算出同一根柱子，不需要交换任何坐标。

### 为什么最后一刀才删方块

reducer 的计数器本来就是「三次斧头、最后一刀给 3 木材」。如果第一刀就删方块，画面会先亮一次再消失三次，
而且 `resources.harvested[id] = 1` 的存档会与「树已经没了」矛盾。
现在的分工是：

1. `industry_authority.harvest_command()` 只管计数与结算（未改）；
2. 提交成功后 `industry_executor` 调 `harvest_layer.reconcile(harvested())`，把到顶的目标删掉；
3. 客户端在每次 `resident_view` 上跑**同一个** `reconcile()`——所以中途加入的客户端也能补齐，
   不需要为「删树」单独发明一条 RPC。这一条只覆盖采集；自由挖掘的同步仍是第 3 项。

### 本轮发现并修正的问题

1. **`fell()` 在无工具时把目标标记成已伐**：桩表面上没有 `VoxelTool`，`_tool()` 返回 null，
   但 `_felled[id]` 已经被置位，于是体素世界到位后那棵树永远删不掉。改为 `clear_block()` 遇 null 一律返回
   「没改动」，`fell()` 只有在真的改了方块时才记 `_felled`。
2. **`GridHarvest` 继承了不能覆写的私有方法**：测试原本想替换 `_tool()`／`_clear()`，
   但 GDScript 里下划线只是约定，真正的问题是 `fell()` 把逻辑写死在自身内部。
   改为把两个可替换点提成公开方法（`clear_block()`／`stump()`），测试只覆写这两个，
   其余（哪个 id 是哪根柱子、冠层是哪些米、什么时候算采尽）跑的都是生产代码。
3. **`test_equipment.gd` 的挥击测试在新路径下必然为空**：它给 `FieldTerrainNavigation` 只塞了 `samples`，
   没有 `voxel_source`，于是 `harvest()` 返回 null，一次挥击什么也找不到——这本身是正确行为
   （高度图路径没有植被），但测试想验证的是「一次挥击能命中多根作物柱」。
   改为给会话挂一个 `CropSurface` 桩，并把断言改成「解析回的 id 确实指向扇区内那根柱子」。
4. **`presentation_budget.gd` 删掉 `vegetation()` 后测试仍在引用**：`test_presentation_budget.gd`
   里那一项整个删掉，同时去掉只服务于它的 `PublicLandCover` 桩和 grass 材质预加载。
5. **`verify_world_generation.gd` 原本用 `land_cover_vegetation` 断言草和树的数量**：
   改成真的建一个 `VoxelWorldNode`，等流式就绪后断言「柱顶 = OSM 高程 + 1」。
   这比原来强：它同时验证了生成器、方块库、mesher 和流式四层。

## 完成情况记录四：挖掘按方块记账与编辑同步（本轮）

| 项 | 内容 |
|---|---|
| 新增 | `scripts/network/voxel_sync.gd`（编辑日志：记录去重、序号、`PackedInt32Array` 编码、压缩基线、全量补发）；`scripts/world/voxel/voxel_mine.gd`（镐子挥击取块、`x:y:z` 语法、车辆采集臂找最近废墟体）；`server/go/internal/backend/voxel.go`（按方块守恒校验）；`tools/verify_voxel_sync.gd`（45 项）；`tests/godot/test_voxel_sync.gd`（7 项）；`server/go/internal/backend/voxel_test.go`（14 项） |
| 修改 | `voxel_block_catalog.gd`（`DIGGABLE`／`RUIN_BODY`／`PLACEABLE`／`PLACE_COST`）；`industry_authority.gd`（`voxel` 挥击目标与 `place` 动作，按 `YIELD` 结算并写 `resources.dug`）；`industry_executor.gd`（`resolve_melee` 的镐子候选改问世界、`mining()`／`mine_world()`、提交后 `broadcast_voxel_edits`）；`lifecycle_session.gd`（`voxel_edits`／`request_voxel_catch_up`／`_flush_voxel_catch_up`）；`top_down_controller.gd`（右键放置、Q 切换方块）；`voxel_world_generator.gd`（`ruin_id_at()`）；`melee.go`／`vehicle_cargo.go`／`ruins.go`（新增 `voxel` 分支，`ruin` 目标改为显式拒绝） |
| 验收 | `verify_voxel_world.gd` 21/21、`verify_voxel_terrain.gd` 33/33、`verify_voxel_sync.gd` 45/45；GUT **39 脚本 / 305 项全通过**；`go build ./...` 通过，新增 14 项单测通过（Go 全量仍有 92 项因缺 `BSC_TEST_DATABASE_URL` 失败，改动前同样是 92 项） |
| 未做 | 图形实玩、性能实测、编辑预测（客户端等确认）、Docker 重建与部署、预览场景迁体素 |

### 挖掘怎么变成按方块记账

旧口径有两处把「建筑」当记账单位：镐子挥击遍历 30039 个 OSM 轮廓并给每个候选算一个 `ruin` id；
reducer 每挖一次扣 `resources.ruins[建筑id]` 与总废料各 1。这个口径描述不了玩家实际挖掉的东西——
一栋楼的地下体有几百个米格，而计数器上限是 2。

新口径把**方块本身**当记账单位：

1. `resolve_melee()` 不再遍历建筑，它问世界：`VoxelMine.swing()` 先打主射线，只有准星真的命中的方块
   和它的邻域才是候选。这同时修掉一个旧问题——纯扇区判定会让玩家隔着 3 m 石头挖到后面的东西。
2. 每个候选带着自己的方块 id 上报（`{kind: "voxel", id: "x:y:z", block: 12}`）。
3. reducer 按 `VoxelBlockCatalog.YIELD[block]` 结算：废料从 `resources.scrap` 池里出，**只出池子里有的**，
   矿脉的合金／零件不占池子（它们本来就不在池子里，世界才是上限）。
4. 挖过的米写进 `resources.dug`，第二次挖同一格返回 `block_already_mined`。
5. 提交成功后才真的删方块，并从删除结果生成编辑列表。

`resources.ruins` 因此不再随挖掘变化。它现在只表示「这些建筑还预留着多少散落废料」，
`resource_ledger.gd::loose_scrap()` 与居民 `gather_scrap` 仍然按它算可动用的量。

### Go 为什么要有第二份产出表

`voxel.go` 里的 `voxelYield` 是 `voxel_block_catalog.gd` 的镜像。这看起来是重复，但拆开看：

- Godot 是**执行**方：它知道哪个方块在哪、玩家够不够得着、背包满不满；
- Go 是**校验**方：它只有提交上来的快照与 intent，没有世界。要判断「这次挥击的账平不平」，
  它必须能只凭 `block` id 重算收益。

所以镜像的是**规则**而不是状态，和 `harvest.go` 里硬编码「树 3 下、作物 1 下」是同一类决定。
代价是改产出表要改两处；收益是伪造一次挥击的收益会在 Go 侧被拒。

### 同步为什么不做预测

编辑是绝对写（`{position, block}`），做预测本该容易：本地先写，服务端确认后如果坐标或方块不同再纠正。
没做的原因是**拒绝的代价不对称**：

- 预测错了要回滚一个可能已经被后续编辑覆盖的米格，回滚本身又会产生一条编辑，
  两条广播的顺序就成了新的不变量；
- 不做预测只是慢一个往返（本地 20~60 ms），而拒绝时世界从头到尾没动过。

体素世界已经有一套「客户端先等确认」的先例：采集删树是按 `resources.harvested` 计数器补删，
而不是本地先删。同步沿用同一条约定，代价一致、bug 类型也一致。

顺带一提，仓库里另外两处本地即时表现（`present_shot`／`present_melee`）是纯表现，
不影响世界状态，所以它们可以先播。

### 本轮发现并修正的问题

1. **`class_name` 在无头脚本里解析不到**：`VoxelSync` 用全局类名声明后，`verify_voxel_sync.gd`
   报 `Could not find type "VoxelSync"`——`class_name` 要等编辑器重扫类缓存，而验收脚本直接跑。
   改为 `preload` 常量，与仓库其他脚本一致。
2. **`enemy` 分支被误删**：插入 `voxel` 分支时把 `elif kind_hit == "enemy"` 的条件行吃掉了，
   `enemy_damage()` 变成了 `voxel` 分支的尾巴。`verify_voxel_sync.gd` 的「a mine settles」失败暴露了它。
3. **同一作用域重复声明 `at`**：reducer 的 `equipment_command()` 已有 `var at := int(cmd.now)`，
   新分支又写了 `var at: Vector3i`，整个脚本编译失败。改名为 `metre`。
4. **`STONE`／`SNOW` 不在可挖表里**：挖到基岩以上最后两层石头时镐子什么都挖不动，
   而 `YIELD` 里本来就写着 `STONE: {"scrap": 0}`。补进 `DIGGABLE` 与 Go 的 `voxelYield`。
5. **`place` 在非 campaign 状态下没有接进 reducer 分派**：`run()` 只把 `chop`／`harvest`／`seed_ruins`／`dig`
   分给了专用函数，`place` 落到 `legacy()` 里什么也没做——记账与扣款都被静默跳过。
   验收脚本的「placing costs one scrap」失败暴露了它。
6. **`view_hint.flash()` 本身就不存在**：`Label` 没有 `flash()` 方法，`top_down_controller.gd` 里
   切视角那一行是既有的运行时错误。本轮新增的方块提示没有照抄它，改为只改文本；
   既有那一处未修（不在本轮范围），记录在此以免下次误以为是新引入的。

## 完成情况记录五：测试迁移、性能实测与图形巡检（本轮）

| 项 | 内容 |
|---|---|
| 迁移 | `shanghai_preview.gd`（257 行重写）、`preview_observer.gd`、`preview_readiness.gd`、`preview_inspection.gd` 从 Terrain3D + `GeographicTerrain` 迁到 `VoxelWorldNode` + `VoxelSurface`；水面仍用 `GeographicWaterMesh`（水是解算好的静态面，不是体素） |
| 身份串 | 巡检报告 schema 3 → **4**；`backend`／`plugin_version` = `godot_voxel`，`generator_version` = `voxel-osm-1m-v1`，就绪策略 = `voxel-streaming-v1`，路线 = `shanghai-inspection-v3`／`shanghai-focus-v3` |
| 新增工具 | `tools/benchmark_voxel_world.gd`（可读半径、settle、网格／数据块数、冷热读取、挖块成本，输出 `user://voxel-benchmark.json`） |
| 测试 | GUT **39 脚本 / 306 项全通过，5578 断言**；`verify_voxel_world` 21/21、`verify_voxel_terrain` 33/33、`verify_voxel_sync` 45/45；`python -m unittest tests.test_preview_inspection` **8 项 OK** |
| 图形巡检 | 157 视点全跑完，**0 超时**，`review.json` 的 `automated_checks_passed = true`；人工复核 **2 失败、155 待复核**；`playable_admission = false` |
| 未做 | 真实网络下的双端同步实测、长时间实玩、美术签收、LOD > 1 |

### 性能实测（headless，`tools/benchmark_voxel_world.gd`）

环境：Windows、Godot 4.7.2-stable、headless、区块 `grid-v1/3014/1212`、原点 `(4758, 0, 5565)`、
`mesh_block_size = 32`、`lod_count = 1`。**headless 数字只包含生成／网格／存档，不含渲染帧时间。**

两次运行的区间（同一台机器、同一区块、同一存档起点；`dig` 与缓存读的重现性很好，冷读不是）：

| `view_blocks` | `covers()` 声称 | 实测可读半径 | settle | 网格块峰值 | 数据块峰值 | 1156 列冷读 | 缓存读 | 32 次挖 |
|---|---|---|---|---|---|---|---|---|
| 2 | 48 m | **144 m** | 3.74–3.92 s | 145–149 | 3200 | 1124–1203 ms | 260–265 µs | 5.31–5.37 ms |
| 3 | 80 m | **144 m** | 3.43–3.83 s | 127–147 | 3200 | 1302–1677 ms | 261–269 µs | 5.29–5.35 ms |
| 4 | 112 m | **144 m** | 3.38–3.63 s | 124–133 | 2916–3200 | 766–1783 ms | 260–261 µs | 5.27–5.28 ms |

引擎静态内存三次运行都在 **375–386 MiB**。冷读这一列跨度接近 2.3 倍，因为它取决于
操作系统页缓存和流式任务与基准循环的交错，不是稳定指标；**要判定导航建网格的成本，
应看同一运行内的冷热比（约 3000 倍），而不是跨运行比较冷读绝对值**。

三个读数必须分开看：

- **可读半径全是 144 m**，不随 `view_blocks` 变。原因已定位：插件的 `set_lod_distance` 把
  129 m 及以上一律钳回 **128 m**（`lod_count` 1/4/8、`mesh_block_size` 16/32/64 均如此），
  而 `voxel_bounds` 是 9.5 km × 128 m × 11.1 km。所以 `view_blocks = 2` 时半径就已经触顶，
  再多加块只是多分配数据块、不多生成世界。
- **`covers()` 仍按几何半径回答**（48/80/112 m），它比实测保守，不是乐观：多报「不可读」不会
  让人掉进虚空，只会多回退几次 OSM。真正不能当就绪判据的是 `is_area_meshed()`，
  它在半径外也返回 true——可靠判据是 `VoxelTool.get_voxel` 加 `debug_get_mesh_block_info`
  的 `loaded`／`meshed`／`visible`，`covers()` 里那个 `loading_state == 2` 检查就是为此加的。
- **冷读 1156 列 0.77–1.30 s、缓存读约 260 µs**，两者差 3000 倍：导航建网格时第一遍是冷读，
  之后重算几乎免费。这也是为什么 `VoxelSurface` 只缓存命中、不缓存 `-INF` 未命中——
  一次流式期间的未命中会被冻结成「这里永远没地面」。

### 图形巡检实测（带显示设备，1152 × 648）

| 项 | 数值 |
|---|---|
| 视点 | 157 / 157 完成，0 超时，超时预算 12 s |
| 就绪耗时 | 中位 **1.18 s**，范围 0.75–1.59 s |
| 帧时间 P95 | 中位 **18.78 ms**，范围 16.85–20.52 ms（19041 个采样） |
| 引擎静态内存 | 中位 **316 MiB**，范围 283–324 MiB |
| 视距 | near 38 m / far 80 m（受可读半径 144 m 约束，不再有 650 m 远视点） |
| 报告 | `user://preview-inspections/2026-10-20T13-34-08-3570/report.json`，157 张 PNG + 14 张 contact sheet |

**判为失败的两个视点（未修，写入日志而不是抹掉）**：

1. `water-57-near`：1 m 方块岸与粗粒度水面多边形之间有阶梯状缝隙／光晕。水面是锁定解算的静态网格，
   地形是方块，两者边界不可能像素级吻合；要修只有两条路——按方块柱裁水面顶点，或把水面也方块化。
2. `shore-return`：水面上出现长条白带，相机半沉在水里。原因是该处水面网格低于地形表面，
   地形方块顶盖住了水面但水面仍被渲染在前。属于水面与地形的深度／高度关系问题，不是流式问题。

其余 155 个视点保持 `pending`，**没有批量签收**。按仓库口径，巡检通过 ≠ 联机准入，
报告里 `playable_admission` 保持 **false**。

### Docker 重建（本轮）

`python -m tools.rebuild_backend -y`（不带 `--with-data`，保留 `bsc-block_game-data-pg18`、
`bsc-block_identity-data-pg18`、`bsc-block_world-data`、`bsc-block_world-payloads` 与 `.cache/docker-private` 凭据）。
`bsc-block_world-tiles` 存下载的 Copernicus 整幅 GeoTIFF，属输入数据而非存档，任何重建路径都不删除。

这一轮失败了**五**次才成功。前三次是镜像自身的真实问题，后两次是本机网络：

1. **白名单缺文件**：`prepare_docker.py` 的 `SCRIPTS` 里没有 `network/voxel_sync` 与
   `world/voxel/voxel_mine`，而 `lifecycle_session.gd`、`top_down_controller.gd`、
   `industry_authority.gd`、`industry_executor.gd` 都 `preload` 它们。镜像的 `--import`
   步骤会解析每个 preload，于是任何一个缺失都会先把镜像卡在构建期——这正是它应该失败的地方。
   第一次失败的报错是 `Cannot infer the type of "applied"`／`"last_seq"`，那是
   `apply_batch` 解析不到导致的次级错误，真正的第一因是缺文件。
2. **体素扩展没装进镜像**：白名单补完后又卡在 `Could not find base class "VoxelStreamScript"`。
   镜像只拷 Terrain3D 的 Linux 库，`addons/zylann.voxel` 一个字节都没进去，
   所以 `VoxelWorldNode` 没有基类、`voxel_world_stream.gd` 没有父类。补上后只拷 x86_64 的
   `editor` 与 `template_release` 两份 `.so`（与 Terrain3D 同等处理）；
   `.gdextension` 用源文件头（保留 `entry_symbol` 与 `compatibility_minimum`）重写库表，
   并保留图标块。库文件名**必须与库表完全一致**：第一次改写成 `libvoxel.linux.release.x86_64.so`
   后导出报 `Failed to copy shared object`，因为导出器是按表里的路径去找文件的。
3. **规则进程的镜像一直是坏的，只是没人发现**：`stage_gameplay()` 手写复制 4 个 reducer，
   而 `gameplay_authority.gd` 早已 preload 了 `resource_ledger.gd`；admission 的
   `--check-only` 又**退出码为 0**，于是镜像里带着一个编译不过的规则进程照样构建成功。
   两处都修了：`stage_gameplay()` 改成沿 `preload` 求依赖闭包（手写清单会持续腐烂，
   闭包不会），`--check-only` 改成和 block 一样把 `SCRIPT ERROR:` 当失败。
   闭包变窄是正确结果——`ruin_catalog.gd` 只被 `world_samples.gd` 用到，规则进程不需要它。
   补闭包时又暴露出两处隐藏耦合：`voxel_mine.gd` 用全局类名引用 `VoxelBlockCatalog`
   （规则镜像没有编辑器类缓存，解析不到，改为显式 `preload`），以及它把
   `surface` 标注成 `VoxelSurface`——那个类型会把 `VoxelWorldNode` 和整个体素扩展拖进镜像。
   改为 `RefCounted` + 显式局部类型（`var block: int`、`var terrain: Variant`），
   并把 `MIN_Y`／`SCAN_CEILING` 从生成器移到方块目录：纯数据不该依赖插件。
4. **本机连不上 `deb.debian.org`**：宿主到 Fastly 的 TCP 直接超时（容器里表现为
   `Connection refused`，走 Docker Desktop 代理则变成 403）。这不是镜像问题，但会让人
   以为是。三个 Dockerfile 的 apt 步骤加了 `ARG APT_MIRROR` ＋ 一行 `sed` 重写
   `debian.sources`，默认仍是上游；compose 透传 `BSC_APT_MIRROR`。
   注意**用 http 镜像**：`debian:bookworm-slim` 里没有 `ca-certificates`，https 镜像会先
   `Certificate verification failed`。每个 `FROM` 阶段各有自己的 sources 文件，要各写一次。
5. **pip 同样超时**：`world-data` 下 39 MB 的 rasterio 跑到 46 分钟才
   `TimeoutError: The read operation timed out`。同样加了 `ARG PIP_INDEX_URL`／
   `PIP_TIMEOUT`／`PIP_RETRIES`，默认上游，compose 透传 `BSC_PIP_INDEX_URL`。

最终结果：四个镜像全部构建成功，`docker compose up` 后 **6 个容器全部 healthy**
（admission／scheduler／nakama／world-data／game-postgres／postgres），
四个数据卷 `bsc-block_game-data-pg18`、`bsc-block_identity-data-pg18`、
`bsc-block_world-data`、`bsc-block_world-payloads` 均保留，日志以
`Rebuilt; save data preserved.` 结束；`python -m unittest tests.test_docker_deployment
tests.test_go_deployment` **13 项全过**，`go build ./...`／`go vet ./...` 通过，
Go 侧体素测试通过。

**没有验证的部分**：这次重建没有接入真实客户端跑一次联机会话，因此「镜像能构建、容器能起」
不等于「联机可玩」。`playable_admission` 仍为 false。

## 完成情况记录六：生成器正确性、存档与地表读取（本轮）

本轮的起因是一次代码审查，结果是**一个真正的功能 bug 加四项优化**。全部数字都在本机 headless 上
用一次性探针量过，不是估算。

| 项 | 内容 | 结果 |
|---|---|---|
| 修正 | 地表取整在生成器里用 `roundi`、植被与采集用 `floori`，两者在 49.62% 的米列上差 1 m | 作物从**命中后 0/300 种上**变成 275/300；树干可读从**0/80** 变成 77/80（其余 3 例是废墟格与水边列，正确行为） |
| 修正 | 存档保存时重跑 `generate_block` 反推差异 | 编辑路径记录差异，存档 **880 µs，旧路径 2168 µs（2.5×）**，并保留「未记录编辑」的告警兜底 |
| 优化 | 矿脉 hash 逐体素查 | 按列复用 y 段（6×4×6 m 格），每块 `_vein_in` 从约 4096 次降到 1024 次 |
| 优化 | `VoxelSurface._probe` 外层 `for` 是死循环体 | 删除，`MAX_SKIPS` 现在真的只表示下行格数 |
| 优化 | `refresh()` 清全表 | 新增 `refresh_area()`，挖掘/伐木/采集只失效受影响列 |
| 优化 | `covers()` 几何半径按 `view_distance` 算（48 m），实测可读 144 m | 改从 `get_lod_distance()` 推导；导航建网格的 `uncovered` 从 **20 降到 2** |
| 替换 | 生成器依赖 GDScript `hash()` | 改用 `VoxelBlockCatalog.stable_value` 自有混合，消除升引擎导致存档错位的风险 |

**生成成本代价（诚实记录）**：`stable_value` 每块比原生 `hash()` 多 **0.23 ms**（1.85 → 2.08 ms/块，+12%）。
试过三种写法：纯函数调用 2.33 ms、逐体素 2.57 ms、块级缓存 2.31 ms、字典缓存 2.15 ms，都不如就地按带计算。
保留 2.08 ms 并接受这个代价——换来的是存档格式不再依赖引擎内部实现。

**同时修掉的两个静默失效**：

1. `_place_tree` 的 land-cover 白名单漏了 `100`（moss），而 `soil_from_cover` 认它；现在两处都用
   `VoxelBlockCatalog.TREE_COVER` / `COVER_COVER` 常量。
2. `_place_tree` 的「有废墟就不种树」判断调的是 `_ruin_at()`，它为每棵树多算两次 hash 只为了一个空判断；
   改为直接问 `_find_ruin_site()`。

**验收**：`verify_voxel_world` 21/21、`verify_voxel_terrain` **33/33（本轮开始前是 32/33，失败项正是取整 bug）**、
`verify_voxel_sync` 45/45；GUT **40 脚本 / 313 项 / 5605 断言全通过**；
`python -m unittest tests.test_preview_inspection` 8 项 OK；`go build ./...` 与 Go 体素单测通过。

**生成器身份升到 `voxel-osm-1m-v2`**：地表米变了、作物出现了、矿脉与树位置随 hash 全变。
旧存档仍然可读——存档存的是**绝对值**而不是相对生成器的差值，基线变化只会让部分条目变成空操作。

### 三项复验（本轮补齐）

**图形巡检**：157 个视点，**0 超时、0 未就绪**，自动检查全过；就绪中位 1.21 s，
帧时间 P95 16.81–17.14 ms，引擎静态内存中位 320 MiB，显存中位 173 MiB。
目视复核了 6 张接触表（约 72 个视点）与两张单张：地表台阶、树木、作物都在，
水面与浅水呈现正常。**两个已知缺陷仍在**：`water-57-near` 的水岸台阶光晕（体素水面与
`GeographicWaterMesh` 在同一高度上互相穿插）与 `shore-return` 的白色条带（水面低于地形处
露出底面）。两者都不是本轮改动引入的，也都还没修。`playable_admission` 仍为 false。

**真实联机会话**：`tools/verify_network_lifecycle.py --profile local --graceful-leave`
通过——真实 Nakama 认证、真实 ENet/UDP、两个真实 Godot 客户端进程、acknowledged leave、
同身份 epoch-2 重连并恢复服务端快照。这验证的是**会话层**，不含体素编辑。

**体素编辑跨网络**：会话层脚本不含体素同步，所以新增 `tools/verify_network_voxel.py`：
起 admission + 区块服务端 + 两个客户端，一个客户端挥镐挖掉一格，另一个**从未发过任何请求**
的客户端读到那一格变成空气。为此给 `lifecycle_session.gd` 的探针通道加了 `voxel`／
`equipment`／`watch` 三个命令和 `position`／`voxel` 两个只读状态字段。

**这个验证立刻抓到一个真实缺陷**：`resolve_melee` 对 voxel 候选调用的是
`clear_line(eye, 方块中心)`，而这段射线必然先穿过该方块自己的近面，于是每一下挥镐都被判为
"被墙挡住"——**真实会话里镐子挖不动任何地表方块**。改用 `clear_to_metre` 后修复；判定抽成
纯函数 `strike_reaches` 并补了两个回归用例。旧的单测直接调 `mine.swing`，绕过了这一层，
所以 313 项全绿也没发现它。

**Docker 重建**：四个镜像重建成功，6 个容器全部 healthy，数据卷保留，13 项部署契约测试通过。
过程中修掉一个真实缺陷：`73e9751` 给 `block_session.gd` 加了 `player/pointer_authority` 的
preload，但 `prepare_docker.py` 的白名单没跟上，镜像在 import 阶段就失败，报错还是
"Could not resolve class BlockSession"——报的是受害者而不是缺的那个文件。仓库里本来就有
`test_server_preloads_do_not_require_excluded_client_ui` 能抓到它，但那一轮没跑 Python 侧测试。

## 远景地形与区块外圈（2026-10-25）

体素只在流式中心约 144 m 内存在，过去 150 m 外和区块边界外直接是天空底色。现在客户端多一层
**只显示**的远景地形（`scripts/world/far_terrain.gd`）：无碰撞、无导航、不进体素存档，玩家走不到
——`BlockActor` 把身体限制在区块内。

| 部分 | 数据 | 说明 |
|---|---|---|
| 区块内 150 m 外 | 锁定快照，经 `WorldSamples.water_column_at()` | 与体素生成器读同一组数，水面画在水位 |
| 区块外 2 km 外圈 | payload 的 `surroundings`（`surroundings-v1`） | 世界数据服务从已缓存的 Copernicus 1° 瓦片按块内节点间距向外延伸采样，WorldCover 按节点取分类 |

- **网格对齐**：外圈沿用区块 257 节点的间距，外圈节点 `margin_nodes` 就是区块节点 (0, 0)，两套网格直接叠合、
  不重采样。上海块外圈为 365 × 349 节点（各边 54 / 46 个），块内部分与锁定快照差值 ≤ 0.005 m（两位小数舍入）。
- **不进锁定快照**：`surroundings` 与 `terrain`、`water` 并列，不影响快照 revision；Go 准入层按原始字节转发，无需改动。
  世界数据服务把完整外圈缓存在 SQLite `surroundings` 表；地表分类读不全时照样下发但不缓存，下次准备重试。
  外圈生成失败只记日志、payload 里为 `null`，不挡世界准备；客户端遇到不匹配的外圈只画区块本身。
- **与体素的交接**：着色器在区块内、流式中心 112 m 内丢弃片元，交给体素；112–144 m 是重叠带，远景整体下沉 1 m，
  始终在体素顶面（`floori(ground) + 1`）之下。区块外没有体素，远景一直画到边界。
- **配色**：与体素材质同口径——调色板颜色按线性值直接作反照率（体素材质没开 `vertex_color_is_srgb`），
  再乘泥土贴图的线性平均亮度 0.76。每类地表都是泥土底色偏向其植被色。
- **视距**：`BlockSession.FAR_VIEW_M = 4000`，相机远裁剪面随之放远（瞄准射线仍用 `Equipment.CAMERA_FAR`）；
  环境加深度雾，400 m 起、3800 m 收进天空色。
- **成本**：网格在 `WorkerThreadPool` 上构建，上海块 127,385 顶点约 0.5 s；服务端生成外圈约 18 s（瓦片已缓存，
  WorldCover 走 Range 读取），JSON 约 1.27 MB。

**已知局限**：远景只有地形，没有废墟建筑与树木，150 m 外的城区看起来是平地；外圈高程是 Copernicus DSM 约 40 m 节点，
不是 1 m 体素。

## 复现命令

```powershell
# 底层（21 项检查）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --script "res://tools/verify_voxel_world.gd"

# 接入层（33 项检查，约 1 分钟）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --script "res://tools/verify_voxel_terrain.gd"

# 方块构成普查（约 1 分钟）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --script "res://tools/census_voxel_world.gd"

# 体素导航与体素地形预检的 GUT 用例
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gtest="res://tests/godot/test_voxel_navigation.gd" -gexit
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gtest="res://tests/godot/test_defense_terrain.gd" -gexit

# 编辑层（45 项，需要 --path . 才能启用 globals）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --path . -s "res://tools/verify_voxel_sync.gd"

# GUT 全量（40 脚本 / 313 项 / 5605 断言）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gdir=res://tests/godot -gexit

# Go：按方块记账的守恒校验（14 项，不需要数据库）
cd server/go; go test ./internal/backend/ -run "TestMine|TestPlace" -count=1

# 性能基准（headless；输出 user://voxel-benchmark.json）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --path . -s "res://tools/benchmark_voxel_world.gd"

# 体素编辑跨网络（真实两客户端；需要 BSC_TEST_DATABASE_URL 指向可连的 PostgreSQL）
# 会自己起 Nakama 之外的全部进程，但 Nakama 需要先起：
#   docker compose -f server/nakama/docker-compose.yml up -d
python -m tools.verify_network_voxel --godot "<godot console 可执行文件>"

# 会话层联机（真实 Nakama + 真实 ENet，两个真实客户端进程）
python -m tools.verify_network_lifecycle --godot "<godot console 可执行文件>" --profile local --graceful-leave

# 远景地形外观（需要图形窗口；外圈 JSON 由世界数据服务的 surroundings() 生成）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --path . --script tools/preview_far_terrain.gd --resolution 1280x720 -- <ring.json>

# 预览巡检（需要图形窗口，headless 会被拒绝）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --path . res://scenes/preview/shanghai_preview.tscn -- --inspect-preview
python -m tools.review_preview_inspection "$env:APPDATA\Godot\app_userdata\BlueStarChronicles\preview-inspections\<run>\report.json" --contact-sheets

# Python 侧报告身份校验（无 pytest，用 unittest）
python -m unittest tests.test_preview_inspection

# 镜像与容器（保留数据卷；本机网络受限时先设 BSC_APT_MIRROR / BSC_PIP_INDEX_URL）
python -m tools.rebuild_backend -y
```

验收脚本会在 `user://voxel-blocks/verify/` 与 `user://voxel-blocks/verify-sync/` 下留下存档块。重跑前若想从干净状态开始：

```powershell
Remove-Item -Recurse "$env:APPDATA\Godot\app_userdata\BlueStarChronicles\voxel-blocks"
```

## 完成情况记录七：贴图、异形方块、水面单绘与 LOD 层数（本轮）

起因是一个方向性问题：**当前体素像《我的世界》，要不要换成《雾锁王国》那种细体素。**
结论是**不换**，理由是这套 1 米方块已经承担了账本职责，不是单纯的渲染单位：

- `VoxelBlockCatalog.YIELD[block]` 是挖掘结算单位，`voxel.go` 里有它的镜像用于复核守恒；
- `resources.dug` 按米坐标记账，重复挖返回 `block_already_mined`；
- 砍树＝删掉那几根 `TRUNK`／`LEAVES` 米柱，id 语法一个字没改；
- `VoxelSurface.stand_height()`、`flatten()`／`restore_column()`、坡度的四点差分全部按米算。

换成雾锁王国式的细体素（0.25–0.5 m）意味着：体素数量 ×8–64、reducer 与 Go 四个校验函数重写、
同步日志格式与 45 项 `verify_voxel_sync` 全部失效，而换来的形状自由度**可以用异形方块拿到**。
本轮按这个判断做了四件事。

### ① 贴图图集：从纯色立方体到有质感的方块

之前整个世界的材质只有 `vertex_color_use_as_albedo = true`，**没有一张贴图**——这是它读起来像
Minecraft 早期的真实原因，不是体素尺寸。

| 项 | 实现 |
|---|---|
| 图集 | `assets/art/voxel/block_atlas.png`，512×512，16×16 格×32 px，38 个槽位 |
| 生成 | `tools/build_block_atlas.gd`：确定性程序化绘制，同机重跑字节一致 |
| 单一口径 | `voxel_block_tiles.gd` 同时供绘制与装载，`SLOTS`／`CONTENT`／`TILES`／`ALIASES` 一处定义 |
| 上色 | 图集只画**明度细节**（近白），色相仍来自 `VoxelBlockCatalog.COLOR` 的顶点色 |
| 逐面 | 草方块三种瓦片（顶／侧／底），实测 `set_tile` 逐面生效 |
| 半透明 | 水与玻璃走第二个材质，实测成为独立 mesh surface |

**两个只有实测才知道的约束**：

1. **UV 内缩是固定的 1/1000 个瓦片**（不是半个纹素）：`atlas_size_in_tiles = N` 时内缩恒为
   `0.001/N`，实测 N = 2/4/8/16/32 全部一致。所以 mipmap 安全，不必为接缝做 padding。
2. **`VoxelBlockyModelMesh` 的材质挂在网格上，不在模型上**。给模型 `set_material_override(0, m)`
   而网格自身没有 surface 材质时，`bake()` 会往材质表塞一个 **null** 槽，那个方块画出来是空的。
   改成 `mesh.surface_set_material(s, m)` 后 null 消失。

### ② 异形方块：8 个新 id，账本一行没改

| id | 方块 | 形状 |
|---|---|---|
| 30 | `SLAB_STONE` | 半砖（`VoxelBlockyModelCube.set_height(0.5)`，实测真的矮一半且 bake 后保留） |
| 31 / 36 | `STAIR_STONE` / `STAIR_WOOD` | 楼梯（两级 box） |
| 32 | `RAMP_STONE` | 斜坡（三棱柱网格＋ 3 段盒子碰撞） |
| 33 / 37 | `RAIL_METAL` / `RAIL_WOOD` | 栏杆（双柱＋横杆） |
| 34 | `RIDGE_ROOF` | 屋脊（**故意无碰撞**，屋顶可以站人） |
| 35 | `FRAME_DOOR` | 门框（四柱，中间可穿） |

- 网格由 `voxel_block_shapes.gd` 程序化生成，碰撞是**显式 AABB 列表**而不是 trimesh：
  实测 `set_collision_aabbs()` 只接受 `AABB`，传 `Vector3` 报
  `Unable to convert array index 0 from Vector3 to AABB`。
- 这 8 个 id 同步进了 `PLACEABLE`、`YIELD`（空）、`SOLID`、`DIGGABLE`、Go 的 `voxelYield`／
  `voxelPlaceable`，以及 `VoxelSurface.GROUND_IDS`（屋脊除外）。
- **坐标系实测**：mesher 输出的是体素**角落**坐标，索引 4 的方块输出 y 3..4；对裸 buffer
  `build_mesh()` 还带一格的 padding 偏移。所以校验按“方块之间互相比较”写，不按绝对米数写。

### ③ 水面：两个已签收失败的缺陷，根因是**同一片水被画了两遍**

两条失败视点（`water-57-near` 岸边台阶光晕、`shore-return` 水面低于地形的条带）来自两件事叠加：

1. **高度不共面**：水面多边形用解算出的原始水位（例如 0.169 m），而生成器把 `WATER` 填到
   `floori(level)`，方块顶面在 `floori(level) + 1`。水面比它上面的方块低了将近一米。
2. **岸线不在米格上**：解算网格是 601×601 覆盖 9516.8×11131.9 m，一格 **15.86×18.55 m**，
   没有任何节点落在米格线上，所以多边形边与方块边必然错开。

修法：高度统一量化到 `floori(level) + 1`；**岸线顶点**（裁剪产生的那些）吸附到米格线并把
`extent` 的**下取整**作为上界（这个区块宽 9516.835 m，按 extent 钳会把顶点推到米格外半米）；
水面其余顶点保持原位——它们在水下，没有方块边会和它们相接。

**然后是根因**：`block_session.gd` 既挂 `GeographicWaterMesh`，体素生成器又写 `WATER` 方块，
所以 144 m 内同一片水被画了两遍。这个构建的 `StandardMaterial3D` **没有 polygon offset 属性**
（查过 `ClassDB`），所以只能让其中一处不画。`WATER` 方块改为 `VoxelBlockyModelEmpty`：id 保留、
生成器照写、存档照存、`VoxelSurface` 照跳过，只是不再出几何——多边形的覆盖范围是整块
（9.5×11 km）而体素水只在流式半径内，且两者现在同高，所以拿掉方块面视觉上什么都不少。

**试过并放弃的方案（保留记录）**：把水面**逐米重建**以彻底对齐。第一次 132 s／区块，
用解算网格做粗判后 13.5 s，顶点 574 万。而网格三角形路径约 **7 s**（含整个 `prepare()`）、
18.9 万顶点、6.3 万三角形。慢十几倍换不到可见收益，因为量化高度之后水下顶点没有边可以错开。

### ④ LOD 层数：实测能看更远，但 `covers()` 必须继续只认 1 米精度

`lod_distance` 无论请求多少、`mesh_block_size` 取 16/32/64、`lod_count` 取 1/2/4，**一律钳在 128 m**
（实测，`tools/probe_voxel_lod.gd` 已删，结论留在本节）。所以“加层数＝看得更远”这个假设本身不成立，
但实测里两层确实看得更远——因为多出来的那层在 128 m 之外仍然生成数据：

| `lod_levels` | 射线命中地表的最远距离 | `covers()` 承认半径 | settle | 数据块峰值 | 1156 列冷读 |
|---|---|---|---|---|---|
| 1 | **152 m** | 144 m | 3.4–4.1 s | 3142–3200 | 0.79–1.26 s |
| 2 | **264 m** | 144 m | 6.9–8.0 s | 7344 | 2.4–3.2 s |

`covers()` **故意保持 144 m**：远处的数据是 2 m 一块，而导航、建造预检、`flatten()` 问的是
“这里有没有 1 米精度”，2 m 的块不是玩家站的那个面。远近两层读数不同这件事写进了
`voxel_world_node.gd` 的注释，免得下次有人把它当 bug 修掉。

`lod_levels` 现在是 `configure()` 的参数，默认 **1**（默认值不变，因为两层把 settle 从 3.4 s 拉到
6.9 s、冷读 3 倍，也没有任何已签收的图形巡检在两层下跑过）。

### 验收

| 命令 | 结果 |
|---|---|
| `verify_voxel_atlas.gd`（新） | **56 / 56** |
| `verify_water_alignment.gd`（新） | **13 / 13** |
| `verify_voxel_world.gd` | 21 / 21 |
| `verify_voxel_terrain.gd` | 33 / 33 |
| `verify_voxel_sync.gd` | 45 / 45 |
| GUT 全量 | **42 脚本 / 328 项 / 5728 断言全通过** |
| `go build ./...`、`go vet`、体素单测 | 通过 |
| `benchmark_voxel_world.gd` | 可读半径 144 m、settle 3.05–3.87 s、冷读 1.6–2.0 s、缓存读 260–278 µs、32 次挖 6.1–6.2 ms、静态内存 433–442 MiB |

**本轮发现并修正的问题**（不是一次通过）：

1. 图集里新加 5 个槽位后没重建 PNG，新瓦片是全黑的 → 先重建图集，并在校验里加“瓦片不能是常量”的检查。
2. `SLAB_STONE` 被错放进 `SEE_THROUGH`，于是半砖被当成可穿过 → 拆出 `PASSABLE` 列表，
   `SEE_THROUGH`（剔除）与 `PASSABLE`（碰撞）回答的是两个问题。
3. `VoxelBlockyModelMesh` 缺 surface 材质 → 材质表里出现 null 槽 → 方块画不出来。
4. 水面吸附用的是 `extent`（9516.835，非整数），顶点被推到米格外 → 改为 `floorf(extent)`。
5. 岸线顶点取两侧较低水位 → 边缘比旁边开阔水面低 3 m → 改为取**湿节点**的水位。
6. 水面逐米重建 132 s → 13.5 s → 放弃，回到网格三角形路径。
7. 我自己的校验写错过三次：把“有意的瓦片复用”当冲突、把“屋脊无碰撞”当缺陷、
   把水的方块列算成楼梯列。三处都是校验的问题，不是代码的问题，记录在此以免下次照抄。

### 未做

- **真实图形实玩与美术签收**：本轮全部是 headless 与几何校验，没有开窗口看过。
  贴图好不好看、台阶走上手感、水面单绘之后的观感，都还没人看过。
- **`lod_levels = 2` 的图形巡检**：没有在两层下跑过 157 视点。
- **`VoxelBlockyModelMesh` 只烘前 2 个表面**（插件警告原文：“Mesh has more than 2 surfaces, extra
  surfaces will not be baked”）。这条限制现在是植被绘制的设计前提，而不是遗留问题：
  `voxel_block_vegetation.gd` 先把一个资产的颜色聚成两个锚点（占比最大的两种），其余颜色并入最近的
  锚点，再拆 surface，所以树皮＋亮树皮、叶两色能保留，小麦的麦秆／麦穗／高光三色会并成两色。
  `verify_voxel_atlas.gd` 对这条已经是**断言**而不是 `NOTE`，`test_voxel_vegetation.gd` 也单独盯着它。

### 完成情况记录八（2026-10-23）：植被改回 Blender 模型

需求：世界里的草、树、水稻、小麦是体素方格，改回 Blender 建模的表现。

**做法**（与方块语义完全兼容，不是把表现层加回来）：

- `TRUNK`／`LEAVES`／`CROP_WHEAT`／`CROP_RICE`／`BUSH`／`STUMP` 的方块模型由
  `VoxelBlockyModelCube` 换成 `VoxelBlockyModelMesh`，网格来自 `assets/art/vegetation/`。
  砍树、收割、存档、编辑同步一个字没改：删的仍是那几米方块，只是画出来的是模型。
- 树按米切分：新做 `trunk_segment`（1 m 可首尾相接的树皮段）与 `leaf_clump`（1 m 叶簇）。
  树干 1 米一格、树冠一格一簇，砍掉一米就真的少一段，不会出现「碰不到树冠」或「砍根整棵消失」。
- 新增 `rice.glb`：0.95 m、稻穗下垂、比小麦更绿，与水田对应；`CROP_RICE` 用它。
- 作物密度从 0.55 降到 0.42：一束模型需要周围有空气，否则整片田糊成一块。
  （后续：实际游玩时 0.42 仍过密，再降到原来的 1/10，即 0.042，生成器升到 `voxel-osm-1m-v4`。）
- 草分两层（都是需求里选的）：
  - 表现层 `grass_field.gd`：只在顶方块是 `GRASS` 且上方为空的米上铺草叶，24 m 瓦片流式，
    每瓦片一个 MultiMesh，用 SimpleGrassTextured 的网格与风动材质。
  - 可割方块 `GRASS_TUFT`（38 号，追加）：草地／灌木地／湿地按 10% 生成，镐子可割，产出 `herbs`，
    走既有方块产出表，**不新增第三种采集协议**。
- 生成器 `VERSION` 升到 `voxel-osm-1m-v3`（作物密度与草丛都改变了生成结果，即存档基线）。

**实测踩到的三件事**（都不是猜的）：

1. `VoxelBlockyModelMesh` 的网格顶点**原样使用**，不居中、不缩放：模型必须自己落在 `[0,1]³`。
   方块位置与网格位置无关这一点是量出来的（`bake_mesh_geometry` 前后的 AABB 对比）。
2. 网格器会用模型的 `color` 覆盖网格自带的 `COLOR_0`，所以 Blender 里画的顶点色到不了屏幕；
   能保留的是**每 surface 的材质**。这就是「按颜色拆 surface」的来源。
3. headless 下 `MultiMesh.set_instance_transform()` 之后读回来永远是零变换（实测），
   所以草叶层自己记录每瓦片的草叶数（`stats()`／`count_for()`），验收不靠读回 MultiMesh。

**验收**：GUT **43 脚本／336 项／146888 断言全通过**（新增 `test_voxel_vegetation.gd` 9 项、
`test_grass_field.gd` 8 项）；`verify_voxel_atlas.gd` 56/56（其中表面数一条由 `NOTE` 改成断言）、
`verify_voxel_world.gd` 23/23（新增矿脉 band 缓存两条）、`verify_voxel_terrain.gd` 33/33、`verify_voxel_sync.gd` 45/45；
`tools/blender/check_vegetation.py` 14 个资产通过；`go build ./...` 通过。
图形检查：`tools/preview_vegetation_models.gd` 与 `tools/preview_grass_field.gd` 各出一张截图，
麦／稻／树／草都按模型画出来了。

**旁支问题：草插件资源改成按路径加载（`scripts/art/`）**。`addons/` 与 `*.uid` 都在 `.gitignore`
里，所以插件资源若靠写死的 `uid://` 引用自己的着色器，本地一旦 `.uid` 与引用不一致就会刷
`invalid UID ... using text path instead`，GUT 把它算成「Unexpected Errors」整片变红。做法是复制两份
覆盖资源到 `scripts/art/`，**只写 `path=`、不写 `uid=`**：`grass_material.tres`（草材质，
`grass_field.gd::install_material()` 抢在插件之前 `take_over_path` 占住原路径）与
`grass_singleton.tscn`（自动加载的场景，`project.godot` 的 `SimpleGrass` 从 `uid://` 改为路径）。
按路径引用不存在失配的可能，插件升级时失效会被 `test_grass_field.gd` 两条用例抓到：
节点树必须与插件原件同构，材质必须不含 `uid=`。

**一处需要更正的说法**（先前记过、实测不成立）：说「`.uid` 每次克隆都重新生成、所以必然失配」
是不对的。实测删掉 `.uid` 与 `.godot/uid_cache.bin` 后由编辑器重建，生成出的值与 `grass.tres`／
`singleton.tscn` 里写死的完全一致（如 `distance` 回到 `uid://dcvj76ooldlrm`）——UID 由路径决定，
正常克隆＋一次导入后并不会出现警告。早先观察到的「全新克隆必炸」是我删了缓存却没重建造成的假象。
所以覆盖资源的定位是**消除对 `.uid` 一致性的依赖**（防御性），而不是修一个每次克隆都复现的故障；
真正需要它的是「本地 `.uid` 被改过或插件被部分覆盖」这种状态。

**未做**：没有真实网络多人实测，没有长时间实玩；树木仍无倒伏动画；草叶不会因踩踏而倒伏。

### 完成情况记录九（2026-10-24）：地形只剩基岩／土／石／建筑废料

需求：地表下是实心方块（确认如此）；不应有农田等地表类型格子，地形方块只需要基岩、土、石头、建筑废料；
土地覆盖只决定区域内哪类可采集物多。矿脉全部去掉（需求里选的）。

**做法**：

- `_block_at` 只剩「4 m 土 → 石 → 基岩」与废墟体；水底改为土；砾石层、矿脉、废墟底部矿层全部删除。
  `soil_from_cover`、`percent`、`TREE_COVER`／`COVER_COVER`／`TUFT_COVER` 删除，换成 `GROWTH` 加权表。
- `_place_ground_cover` 每米一次掷骰，按 `[作物 | 草丛 | 灌木 | 空]` 首尾相接的区间取值；树仍按 8 m 格掷骰，上限取 `GROWTH[cover].tree`。
  主导值沿用原先的独占值（林地树 0.55、其他林类 0.18、农田作物 0.1、草丛 0.10、灌木 0.12），其余是稀疏的「也可能长」。
- 生成器 `VERSION` 升到 `voxel-osm-1m-v5`。存档存的是改动米的绝对值，与 v3 起的口径一样不需要迁移。
- 草叶层改为：覆盖在 `GRASS_COVER`、地面方块是 `DIRT` 且就在生成时的地表那一米、上方为空。

**顺带修掉的一个旧 bug**：`grass_field.gd` 用 `surface.top_block(...) != GRASS` 判定，但 `top_block()` 返回的是顶方块的
**高度 y**，不是方块 id——真实世界里只有地表恰好在 y = 3 的米才长草叶。测试桩把 `top_block` 改写成返回方块 id，
所以一直没测出来。现在改用 `block_at` 读方块，测试桩只替换 `height_at`／`block_at`，`top_block` 走真实实现。

**验收**：GUT 44 脚本／340 项全通过（新增 `test_voxel_terrain_layers.gd` 4 项，跑的是真实生成器）；
`verify_voxel_world.gd` 21/21、`verify_voxel_terrain.gd` 37/37、`verify_voxel_atlas.gd` 56/56、`verify_voxel_sync.gd` 45/45；
普查结果见「实测方块构成」。普查的「无矿」警告换成「出现地形集合以外的方块」警告。

**遗留（需要决定）**：合金只剩 `RUIN_SLAG`（工业废墟体最上 2 m）一个来源，全区块分层扫描只有 2364 个。
零件仍有 `RUIN_REBAR`（5.94%），废料有 `RUIN_CONCRETE`。未做图形实玩：远景不再有绿色草方块，
草叶只画到约 72 m，更远处的地面会是一片土色。

### 完成情况记录十（2026-10-24）：走动卡顿——草叶瓦片改到工作线程

现象：玩家走动时周期性卡顿，怀疑是地形流式加载。

**测量**（新增 `tools/benchmark_voxel_walk.gd`，有窗口、关垂直同步，以 9 m/s 冲刺 20 s／180 m）：

| 场景 | 最长一帧 | >33 ms 帧数 |
|---|---|---|
| 只有地形（建成区路线） | 5.3 ms | 0 |
| 地形 + 草叶层，改前 | 1215 ms | 6 |
| 地形 + 草叶层，改前且叠加 v5 草叶规则（每列多两次 `get_voxel`） | 20 s 只跑 5 帧 | — |

地形本身（GodotVoxel clipbox 流式，生成／网格化在插件线程，主线程 8 ms 预算）不是元凶。卡顿来自草叶层：每个 24 m 瓦片
在主线程逐列 `VoxelTool.raycast`，实测每列 0.65–1.9 ms，一个瓦片 0.4–1.1 s，每帧最多两块——每跨一条瓦片边界卡一次。
`get_voxel` 每次约 7.5 µs，所以换成逐格读也省不下来；`VoxelTool.copy` 一次取 25×120×25 只要 41 ms，且结果与逐列射线
576/576 一致。

**做法**：

- `VoxelSurface.read_columns()`：一次 `copy` 读整片，再在普通 `VoxelBuffer` 上按 `_probe` 同样的规则找柱顶，并带出地面方块与其上一格。
  `copy` 自带锁，可在工作线程调用；不碰主线程拥有的缓存与计数器。
- `GrassField`：主线程只做三件事——按 8 m 一个探针确认瓦片地面已流入、向 `WorkerThreadPool` 派任务（同时最多 2 个，近处优先）、
  把完成的实例缓冲一次赋给 `MultiMesh.buffer`（单块落地 0.4 ms）。`invalidate()` 只抬版本号，旧瓦片继续显示直到新结果到达，
  过期结果丢弃重派；`_exit_tree()` 等所有任务结束，地形不会在读的途中被释放。
- 读的高度只取该瓦片生成地表的最低 −8 m 到最高 +16 m（按 OSM 采样逐列算，工作线程上 <1 ms）：全高 120 m 大半是空气，
  `copy` 持锁期间曾实测把插件自己的主线程处理拖出 185–377 ms 的帧；改成带状后单块读 13 ms，三轮未再出现。
- 顺带修掉：地面还没流入时旧实现照样建瓦片、得到空瓦片后一直缓存为「这里没草」，直到下一次编辑。现在不建，过 400 ms 再问；
  任务读到整片皆空（未流入）也同样重试。

**验收**：GUT 44 脚本／342 项全通过（`test_grass_field.gd` 新增 2 项；`_settle` 改为等 `settled()`，因为重建不改变瓦片数）。
草地路线（`--grassland`）实测：草叶主线程每帧最多 1.6 ms；1190 个实例的打包缓冲与 `blades_for()` 逐一相符；
同一批次里加草叶与只有地形的最长帧相当（54／43 ms 对 52／49 ms，相机随走动移动）。

**遗留**：剩下约 40 ms 的帧在两种场景里都有，位置固定在 32 m 网格块边界（x≈32／65／128 m），属于 GodotVoxel 网格块切换本身，
本轮没动。全图一次性加载不可行：9.5 km 见方 × 128 m、1 m 体素约 115 亿格，而且地形加载本身并不卡。

### 完成情况记录十一（2026-10-24）：水改为可流动的体素方块

需求：水和《我的世界》一样是方块，可以流动；范围选的是「只有玩家扰动时才流动」。

**做法**：

- **方块**：`WATER`（7）仍是水源，生成器照旧用它填海、河、湖。追加 `WATER_FLOW_1..7`（39–45）与 `WATER_FALLING`（46），`MAX_ID` 升到 46。
  全部可穿过、不剔除邻面、不是地面、不可挖不可放；Go 端只镜像产出与可放置两张表，水不在其中，不用改。
- **绘制**：每个水 id 一个 `VoxelBlockyModelFluid`，共用一个 `VoxelBlockyFluid`（插件按相邻水位抬高顶角，画成斜面），
  透明序号 1、无碰撞。材质是 `voxel_water.gdshader`。会话与预览不再画 `GeographicWaterMesh` 平面（两层同深度正是之前签收失败的原因）；
  水面数据仍照常构建，生成器的水柱和预览的探针范围都还用它。
- **模拟**（`voxel_water.gd`，只在服务端）：`VoxelWorldNode.on_edit` 是所有编辑路径都经过的一处（挖、放、平整、伐树、还原），
  服务端在这里把被改的米和六个邻居放进队列。每步按步首的世界状态决定队列里每个空气或流动水米：头顶有水就是下落水；
  否则取四邻里「自己不能往下落」的那些水的水位减一；水源从不自己变。水位严格递减，所以断源后会逐步排干。
  一步最多 512 米，每次 `advance` 最多一步（写入在返回后才发生，连跑两步会读到旧世界）。
  写入复用 `VoxelSync.apply`（进存档日志），再走 `broadcast_voxel_edits`，客户端不模拟，只画日志。
- **故意不做**「两个水源夹出新水源」：上海地面普遍只比水面高几米，有了这条，一处决口就会把一片低地逐米变成海。
- **放置**：方块可以放进水里，把水挤掉——筑坝要靠这个（`VoxelWorldNode.open_for_placing`，服务端校验与客户端选格一致）。
- **客户端**：一批只含水的编辑不再清空整个柱顶缓存；草叶层只重读这批编辑碰到的瓦片（`invalidate_at`），
  并改为「旧读数照样上屏、瓦片保持待重读」，持续的水编辑不会让瓦片永远等不到结果。

**顺带发现并修掉的两个问题**：

1. **岸边漏水**：实测这个地块的解算水面几乎处处高于岸边 OSM 地面（第一处找到的岸：水面 5.36 m、旁边干地 3.66 m），
   以前水是一张不会动的平面所以看不出来。生成器升到 `voxel-osm-1m-v6`：离水 1.5 m 以内（含对角）的干地抬到水面那一米，
   形成 1 m 宽的岸堤（`BANK_REACH`、`bank_surface()`）。在真实地块上挖开一段岸堤，水从缺口按 7→1 级流进内陆、第 9 米变干；
   缺口那一列上方溢水、下方是下落水，与规则一致。
2. **地形统一材质覆盖了所有方块**：`VoxelWorldNode.configure()` 原来把方块库第一个材质设为 `VoxelLodTerrain.material`，
   实测它不是兜底而是覆盖：水被画成不透明灰色（流向 UV 被当成图集坐标采样），植被模型也丢了按原作配色拆出的材质。
   现在不设，每个面用自己方块的材质（`validate()` 本来就保证每个模型都有材质）。植被颜色因此会和之前看到的不同——这才是植被交付时的配色。

**验收**：GUT 45 脚本／355 项全通过（新增 `test_voxel_water.gd` 11 项、`test_grass_field.gd` 2 项）；
`verify_voxel_world` 21/21、`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45、`verify_water_alignment` 13/13、
`verify_voxel_atlas` 56 项通过（水的 4 项改为检查流体模型、无碰撞、独立表面、水源顶面略低于整米）。
图形检查：`tools/preview_voxel_water.gd` 的池水—沟—落水—摊开，以及真实地块决口前后两张截图。
`verify_voxel_atlas` 里「共享图集格都是声明过的别名」一项早已报脚本错误（`ALIASES` 的 `rail → ribs` 指向图案名而非槽位名），本轮未动。

**未做**（游泳、居民避水、重启续流见记录十二）：没有真实多人联机实测；
解算水面不再绘制后，超出体素流式半径（约 144 m）的远处水面也随地形一起不画。

### 完成情况记录十二（2026-10-24）：游泳与浮力、居民避水、服务端重启后水继续流

**游泳与浮力**（`scripts/player/swimming.gd`，接在 `ArenaActor._rollback_tick` 里，服务端模拟与客户端预测走同一份规则）：

- 脚下那一米是水就读出水面高度（顶上那格水按水位算高度，与网格器画的一致）。水深不足 0.5 m 是涉水：照常走路、跳跃，速度 ×0.75。
- 更深就是游泳：重力换成浮力，把身体托到脚在水面下 1.35 m（头露出水面）；横向速度 ×0.55；按住跳以 2.5 m/s 上浮；
  在水面新按一次跳以 8 m/s 跃出，能越过高出水面约 0.06 m 的岸堤。没有下潜键，所以不会憋气、溺水。
- 角色模型新增 `"swim"` 姿态：前倾、双臂交替划水、腿打水；远端玩家按画面位置判断，同样会游。

**居民寻路**：`VoxelSurface` 探柱顶时顺带记下"地面上紧挨着的是不是水"（射线穿过水，所以要单独读一格），与高度一同缓存；
`FieldTerrainNavigation.wet()` 在 OSM 水域之外也认这份体素水。服务端每写一批水就刷新这些柱子的缓存，并把受影响的寻路格
（`cells_touching`，按整格 1.5 m 采样加坡度探针的范围）交给场地权威；后者每秒最多重算一次这些格（`cell_safe`），有变化就重铺网格、
清掉途经新水面的居民路线让其重新规划。站在新水里的居民不会被瞬移，走出来为止。

**服务端重启后继续流动**：

- `VoxelWater` 不再丢弃读到未加载区域的格子：先确认这格与六邻都已流入再判定（否则未加载的水源会被读成空气、把水判干），
  未流入的先暂存，每 2 秒重试（最多暂存 65536 格）。`export_queue()`／`import_queue()` 导出导入待处理队列。
- `VoxelSync.export_state()`／`import_state()`：编辑日志折叠成每格最终值加最后序号；重启后作为补发基线。此前服务端重启后
  新加入的玩家拿到的补发是空的，看不到重启前的任何改动。
- 会话 `_persist_world()`：`save_modified_blocks()` 落盘区块，并在存档目录旁写 `water-queue.bin` 与 `edit-log.bin`（临时文件加改名）。
  运行中有改动时每 10 秒一次；休眠交接前写入并等待区块落盘完成；服务端失败退出时尽力写一次。启动时读回两份文件。

**顺带修掉的存档读取缺陷**：`VoxelWorldStream._load_voxel_block` 读有改动的区块时先把整块填成空气再写改动，
却没先让生成器生成原始地形——任何被编辑过的区块一旦卸载再加载，除改动以外全是空气。`_derive_diff` 把区块坐标当体素坐标传给生成器，
也错了。现在先按 `区块坐标 × 边长` 生成原始区块再叠加改动；`verify_voxel_world` 新增一项：读回区块里存档未记录的格子须与生成器一致
（2837 格全部一致）。旧存档里可能残留旧版 `_derive_diff` 写进去的大量"改动"，读回时会盖在新生成的地形上。

**验收**：GUT 366 项全通过（新增 `test_swimming.gd` 7 项、`test_voxel_water.gd` 3 项、`test_voxel_navigation.gd` 1 项）；
`verify_voxel_world` 22/22、`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45、`verify_water_alignment` 13/13、`verify_voxel_atlas` 56 项通过。
真实地块重启验证（一次性脚本，未入库）：挖开岸堤、水流三步后落盘并导出队列，销毁地形后在同一存档上重建、导入队列，
读回的海水与沟完好，水从断点继续流到与不中断时完全相同的 7→1 级结果。

**未做**：没有真实多人联机实测；游泳动作没有专门的美术动画，只是程序姿态；居民不会游泳，水只是不可走；
服务端被强杀时最多丢最近 10 秒的世界改动。

### 完成情况记录十三（2026-10-28）：玩家可在整个地图区块内活动

移动本身早已不受场地限制（客户端 viewer 跟随本地角色，服务端给每个角色挂碰撞 viewer），但三处仍把玩家实际能做的事留在场地中心附近：

- **服务端 `covers()` 只认场地中心**：离开场地约 144 m 后，挖、放、采集都被判 `block_out_of_range`。现在 `covers()` 也认
  `attach_viewer()` 挂在角色身上的 viewer（同样是 LOD 0、1 m 精度的数据，最终仍由 `loading_state == LOADED` 把关）；
  角色被释放后它的 viewer 自动从名单剔除。
- **客户端丢弃未加载区域的编辑**：`VoxelSync.apply` 在区块未加载时直接返回，别人在远处挖的坑、加入时补发日志里远处的改动都会丢，
  走过去看到的是生成器原样地形。客户端改走 `VoxelSync.apply_or_defer()`：写不进去的编辑按数据块暂存在
  `VoxelWorldNode`（`defer_edit`），`flush_deferred()` 每 200 ms 检查一次，区块加载后立即写入并刷新柱高缓存与草叶。
  同一格后来的编辑直接写入时会清掉暂存的旧值（`forget_deferred`），避免旧值回写。服务端仍用 `apply`：
  它的写入就是权威，水流只广播真正写进去的格子。
- **客户端地基补丁只重放一次**：`flatten()` 跳过未加载的列，玩家不在场地时别人压的地基，回来后也不会出现。
  没完全落地的圆盘（压平或取消后的还原）按顺序记入 `_terrain_waiting`，其中任一圆盘流入后整队按原顺序重放；两种操作都是幂等的。
  `_reseed_disc` 也不再往未加载的列写整列方块。

建造仍限制在场地建造网格内，这是玩法规则，不属本次范围。

**验收**：GUT 49 脚本 / 383 项全通过（新增 `test_voxel_roaming.gd` 4 项：角色 viewer 下 `covers()` 成立且随角色释放失效、
未加载区块的编辑在加载后落地、新编辑覆盖暂存旧值、离开到区块卸载再回来编辑仍在；`test_block_edge.gd` 原断言
「角色 viewer 加载的地面 `height_at()` 读不到」改为能读到）；`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45。

**未做**：没有真实多人联机实测（两人分处区块两端互相挖掘、补发）；客户端的暂存编辑只在内存里，重连靠服务端全量补发。

### 完成情况记录十四（2026-10-28）：地面改为 SDF 平滑地形，顶面草地、侧面岩石

参考 godot_voxel 的 Smooth terrains 文档，地面不再是 1 m 方块，改为带符号距离场（SDF）、由 `VoxelMesherTransvoxel` 出网格。**验证状态**（在影子工程里实测，因为编辑器占着扩展 DLL，主工程无法直接跑 Godot）：`verify_voxel_world` 22/22、`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45、GUT 全量 391/391、`tests/test_docker_deployment.py` 9/9 全部通过。对象层射线曾占一列读取 2 ms 里的 1.8 ms，现由存档流记录哪些列写过方块（`has_column`），没有方块的列跳过射线，`height_at` 约 123 µs，导航建网格从 9.7 s 降到 0.83 s。图形观感用 `tools/preview_world_generation.gd` 截图确认：草地丘的陡坡是岩石、平顶与周围是草地、农田与裸地是土色，植物脚插进地面不悬空。网格在工作线程生成，预览要等约 10 s 才画全。

- **两层世界**：`VoxelWorldNode` 本身是地面（SDF 通道 + 索引通道里的材质 id，节点整体偏移 0.5 m，所以体素 (x,y,z) 是米格 (x,y,z) 的中心，距离为负即该米是实心）。树、作物、草丛、灌木、水和玩家放的方块留在子节点 `VoxelObjectLayer`（blocky 层，无偏移）。`block_at()` 对两层统一作答，所以 `x:y:z` 挖掘目标、按方块记账、`resources.dug` 与 Go 侧复核表都没改。
- **生成器**：`voxel_world_generator.gd` 只写 SDF 与材质，身份串升到 `voxel-osm-sdf-v1`；表面是 OSM 高度本身，最高实心米为 `surface_of(ground) = ceili(ground - 0.5) - 1`；顶层一米由 `skin_of(覆盖类)` 决定（草地为 `GRASS`，农田与裸地为 `DIRT`，水底为 `SAND`，雪为 `SNOW`）。新增 `voxel_object_generator.gd` 生成树、作物与水。
- **草地在顶、岩石在侧**：`scripts/art/voxel_terrain.gdshader` 读顶点材质 id（`CUSTOM1.x`），按法线 y 在草地与岩石之间过渡，阈值用世界坐标噪声打散，所以草舌边界不是一条直线；`GRASS` 才铺草、`COMPACTED`（压平的地基）不长草。
- **编辑**：挖掘改为 `carve()`——以被点名的米为球心做 SDF 减法，只开被点名的米，周围圆滑；`flatten()` 改写距离场并返回撤销表，建造预检靠它整体还原。一次地面编辑在日志、存档日志与暂存表里是一个整数（第 30 位标记，8..23 位是 1/256 m 的距离，0..7 位是材质），`VoxelSync` 一行未改格式，只在 `apply_edit()` 里分层写入。
- **存档**：根目录改为 `user://voxel-sdf/<block_id>/{ground,objects}/`，格式版本 3（值扩到 32 位），旧 `voxel-blocks` 存档不会被叠到新地面上。
- **读取层**：`VoxelSurface` 的柱顶是 SDF 的连续高度（或其上放置方块的顶面），`read_columns()` 同时拷贝两层；草叶、采集、出生点回退高度都改用同一个 `VoxelWorldGenerator.column_height()`。
- **部署**：`tools/prepare_docker.py` 的白名单补上 `voxel_object_generator`、`voxel_object_layer`、`voxel_terrain_material` 与 `voxel_terrain.gdshader`。

**需要在能运行 Godot 后先确认的几处风险**：Transvoxel 射线的 `position`/`previous_position` 在平滑地面上的含义（探针里 `raycast pos` 与物理射线差一个偏移，需要核对 `aim()` 与 `ground_top()` 的坐标）；`VoxelFormat` 在 `configure()` 里设置后对已创建缓冲区与 `read_columns()` 的影响；`covers()` 要求两层都已加载，服务端首批就绪时间可能变长；`carve()` 的圆滑效果与 `CARVE_*` 常量；服务端 Go 侧只认 id 38 以内的产出表，新增的 `GRASS`（3）与 `SAND`（4）已在表内，`SNOW` 也在。

**仍未验证**：真实游玩下的第一人称观感、`carve()` 的 `CARVE_*` 常量手感、服务端首批就绪时间（`covers()` 要求两层都已加载）、真实多人联机。

### 完成情况记录十五（2026-10-28）：水体改为挖进地形，不再堆堤

问题：水叠在地形上。一是岸边 1.5 m 内的干地被抬到水面以上（`BANK_REACH`），二是服务端 v2 的 `ground_offset_m` 本身就带高出水面 0.1 m 的岸台和最多约 9 m 的填岸，三是顶层水取 `floori(水位)`，画出来比水位最多高 1 m。三者合起来就是一圈堤坝托着水。

现在的规则（生成器 `voxel-osm-sdf-v2`）：

- **陆地不抬高**：干地一律取源 DEM（`VoxelWorldGenerator.terrain_height` → `WorldSamples.height_at`），不再叠加 `ground_offset_m`，删掉 `BANK_REACH`。
- **水位贴合岸边**：`WorldSamples._build_water_levels()` 在水体网格上，把每个紧邻陆地的湿节点限制在相邻陆地的最低高程，再以 `WATER_LEVEL_SLOPE`（1 m/km）向水域内部传播，水位取求解水位与该上限中较低者。水面因此基本是平的，且不高于岸。上海区块 22774 个湿节点里有 16575 个被压低（求解水位是岸边 25% 分位数，本来就有约四分之一的岸低于水面）。计算耗时约 134 ms，只在载入水体时做一次。
- **往下挖，深度与宽度成正比**：河床 = 水位 − `water_depth(离岸距离)`，`DEPTH_PER_SHORE_METRE = 0.25`，最少 1 m、最多 12 m。河心离岸是半宽，所以中心深度 ≈ 0.125 × 宽度。
- **顶层水四舍五入**：`water_top = floori(水位 + 0.5) − 1`，画出的水面与水位相差不超过 0.5 m。
- **水向下多伸一米进河床**：地面和水方块在两个地形节点里，方块层无法按地面剔除水的底面和侧面，透过水面会看到一圈圈条带。现在每列水从河床最高实心米开始，这些面都埋在地面里。被埋住的水只是画面：`block_at()` 在该米答地面材质，`dig()` 挖地面而不是把水当方块挖走（`buried_water()`）。
- **水底沙的侧面画成岩石**：着色器里 `SAND` 与其他材质一样，顶面沙、侧面岩石，河岸不再出现发白的斑块。
- 水体范围网格（`GeographicWaterMesh`）、对齐验收与巡检就绪判定都改为调用同一个 `water_top()`；巡检判定曾在旧水顶那一米找水，导致每个水域视点卡满 12 s，已修。

**验收**：GUT 393/393；`verify_water_alignment` 13/13、`verify_voxel_world` 22/22、`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45；`--inspect-preview-focus` 10 个水域视点全部约 1 s 稳定。截图确认水面平整、无条带、无堤，岸壁为岩石。

**仍未处理**：水面一般比岸低 0.5–1 m（水位取岸边最低点），所以沿岸会露出一圈岩壁；浅水边缘偶有一条细窄的水方块侧面露出（`water-22-near` 左岸）。未做真实游玩与多人验证。

**同日修订：水面改为直接跟随 DEM。** 上面的"水位限制在岸边最低陆地"会把从高处流向低处的河整条压到下游的高度，上游就成了峡谷。现在 `WorldSamples.water_level_at()` 直接返回该点的源 DEM，删除了 `_build_water_levels()` 与 `WATER_LEVEL_SLOPE`；河床仍在水面下按离岸距离 ×0.25 挖深。复验：GUT 393/393，`verify_water_alignment` 13/13、`verify_voxel_world` 22/22、`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45；重点水域巡检截图确认水面与岸齐平、没有岩壁和堤。代价是水面每跨过一个整米会出现一道 1 m 的台阶，台阶处露出一条细的水方块侧面；要消掉它需要把顶层水换成按小数高度取级的流体方块，尚未做。

**同日再修订：顶层水按小数高度分级，消掉 1 m 台阶。** 水面跟随 DEM 后，每跨过一个整米就有一道 1 m 的水台阶。新增 7 个静态水面方块 `WATER_SURFACE_1..7`（id 47–53，`MAX_ID` 升到 53），表示顶层那一米只满 1/8..7/8：`water_top()` 是 DEM 所在的那一米（小数部分四舍五入到 0 时取下一米），`water_top_block()` 按小数部分给级别。它们与水源共用同一个流体，网格器把每个顶角抬到相邻格的最高水位，所以相邻列连成斜面。它们和水源一样不会被 `VoxelWater` 自行改动（`is_flowing_water` 为假），被扰动时按自身级别向外流。Go 侧不需要改：水不可挖、不可放。

复验：GUT 394/394（新增静态水面不流动用例）、Go `TestMine*` 11/11、`verify_voxel_atlas` 56/56（脚本里 `ribs` 的报错在本次改动前就有）、`verify_water_alignment` 13/13、`verify_voxel_world` 22/22、`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45。新增 `tools/preview_water_slope.gd`（20 m 宽、6 % 坡的合成河，近景截图）。

**仍残留**：跨整米处有一道约 0.1–0.2 m 的细台阶线。godot_voxel 的流体角点只看同一层邻格的最高水位，满格水源顶部固定留约 6 cm 的边，上一列顶层那一小截水的侧面在这里露出来；这是网格器的规则，不改插件或不换水面画法消不掉。

### 完成情况记录十六（2026-10-29）：植物按 SDF 地表摆放，挖地连带移除

问题：植物是物件层方块，模型只能贴着所在那一米的底面；平滑地面在一米格内可以比底面高或低半米，坡面下坡一侧的植物就悬在空中。挖掉植物脚下的地面后，植物也留在原处悬空。

- **数据仍是方块，画面换人**：树干、树冠、作物、草丛、灌木、树桩继续作为物件层方块。准星命中、树干碰撞、伐木删方块、同步日志、存档、服务端权威都不变。方块库给这些方块换上隐形网格：`voxel_hidden.gdshader` 把顶点移出裁剪空间，碰撞和射线行为与原网格完全一样。真正的模型由新的 `PlantField`（`scripts/world/voxel/plant_field.gd`）画。
- **`PlantField` 的摆放规则**：读出物件层方块和 SDF 地面，每株植物按"锚点列的真实地表高度 − 该列最低植物方块的底面"上下平移，最多 1 m。作物、草丛、灌木、树桩以自己所在列为锚点；树干和整片树冠以树干列为锚点，所以整棵树一起移动；树干已被伐掉的树叶留在原位。这相当于 godot_voxel `VoxelInstancer` 在平滑地形上做的事，但没有用它：实例生成器会自己决定长在哪，而且依赖服务端不会构建的网格，这里由方块决定、两端一致。
- **流式**：沿用草叶层的瓦片机制，24 m 一块、半径 5 块（覆盖 144 m 可读半径），工作线程上一次拷贝两层，物件层按原始字节扫描，实例数据在工作线程打包成 `MultiMesh.buffer`。每次编辑都经过 `VoxelWorldNode._record()`，由它通知受影响的瓦片重建。只在有显示设备时创建，专用服务器和所有无头运行都没有这一层。
- **挖地连带移除（`VoxelWorldNode.uproot()`）**：`carve()` 之后检查被改动的列，植物底面高出新地表超过 0.6 m 就移除；树连同整片树冠一起移除。移除作为物件编辑（写空气）并入挖掘的编辑列表，会广播、会存档。不发放产出，伐木计数不变，采集层只是再也找不到这棵树。
- **生成器不在陡坡上种植物**：坡度超过 1（45°）的列不长树、作物、草丛和灌木（`VoxelObjectGenerator.steep()`）。
- 巡检就绪判定加入 `plants_ready`，等植物瓦片填完才截图。

**验收**：GUT 403/403（新增 `test_plant_field.gd` 9 项：缓坡上作物贴地、低洼处下沉、整棵树一起平移、无树干的树叶不动、平移上限、非植物不画、挖地移除作物并产生编辑、旁边浅挖不误删、连根拔起带走树冠）；`verify_voxel_atlas` 56/56、`verify_water_alignment` 13/13、`verify_voxel_world` 22/22、`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45；`test_docker_deployment` 9/9。`tools/preview_plant_slope.gd`（40% 山坡近景）截图确认植物贴地，重点水域巡检截图远近的树都在。

**代价**：
- 植物瓦片填满半径需要时间。真实区块近景视点约 6 s 填满，远景约 1.5–2 s；单块稳定后约 25 ms，大头是两层的 `VoxelTool.copy`。
- 帧时间 P95 中位数从 16.9 ms 升到 19.0 ms。植物顶点现在算两遍：方块层的隐形网格一遍，`PlantField` 一遍。要省掉一遍，需要让方块层完全不出植物网格，同时用别的方式保住树干碰撞和准星命中。

### 完成情况记录十七（2026-10-29）：地面材质不再随地表类型变化，平地不再一块草一块土

问题：144 m 可玩范围内的平地一块绿一块土。原因是顶层一米的材质由地表类型决定（`skin_of(cover, wet)`）：耕地（40）和裸地（60）是 `DIRT`，雪（70）是 `SNOW`，80 类即使在干地上也是 `SAND`。地表类型栅格每块 600×600 格、按众数重采样、不插值（`server/world_data/rasters.py`），一格约 15×18 m，`WorldSamples.class_at()` 每格只返回一个类型，所以草地格与耕地／裸地格相邻处，地面就是边缘笔直的十几米见方的土色块。

现在的规则（生成器 `voxel-osm-sdf-v3`）：

- **地表类型只决定地面上长什么**：作物、树、草丛、草叶层仍按地表类型（`GROWTH`、`grows_grass`），不再影响地面材质。不存在耕地地面、裸地地面和雪地地面。
- **顶层一米只分两种**：`skin_of(wet)`，水底是 `SAND`，其余一律 `GRASS`。着色器不变：平坦处画草地，陡坡和侧面画岩石。
- 生成器里 `_fill_column()` 与 `ground_at()` 两处调用同步改为只传是否在水下。
- `test_voxel_terrain_layers.gd` 的 `test_the_skin_follows_the_cover` 改为 `test_the_skin_ignores_the_cover`：任何地表类型的干地顶层都是 `GRASS`。水底是沙的断言（`the bed under the water`）原本就有。
- `tools/review_preview_inspection.py` 的生成器版本白名单加入 `voxel-osm-sdf-v3`。

**验收**：GUT 403/403（`test_voxel_terrain_layers.gd` 10/10）；`verify_voxel_terrain` 37/37。`tools/preview_world_generation.gd` 截图确认耕地带的地面已是草地、只有作物不同，土丘陡坡仍是岩石。未在 grid-v1/3193/1254 实机复看，也未做多人验证。

**注意**：存档目录是 `user://voxel-sdf/<区块>`（`VoxelWorldStream.directory_for`），不随生成器版本变化。已有存档里记录过的地面编辑仍带旧材质，只有未被编辑过的地面会按新规则生成。

### 完成情况记录十八（2026-10-29）：灾后百年的地表

问题：区块地表像无人干预数千年后长回来的草原，不像文明毁灭一百年后的废城。建筑全埋在地下、建成区植被最稀、农田还长着成片作物、地面是均匀的绿色。

现在的规则（生成器 `voxel-osm-sdf-v4`）：

- **地表残墙**：建筑足迹最外一米留下断续的残墙（`RUIN_WALL`，id 54，高 1 到 3 米，约 55% 的列留有墙），四个角是钢筋框架（`RUIN_FRAME`，id 55，高 2 到 5 米）。由 `VoxelWorldGenerator.remnant_at()` 按列算出，是纯函数，物件层在植物之前写入。两个 id 可挖、无产出（Go 侧产出表也是空条目），所以废料的唯一来源仍是地下的废墟体。
- **站立与导航**：`VoxelWorldNode.may_hold_blocks()` 在残墙所在的列也返回真，否则地表读取会跳过这些列，残墙有碰撞但站立高度读不到。
- **撂荒植被**：`GROWTH` 里建成区（50）树 0.03 到 0.30、灌木 0.02 到 0.22，农田（40）作物 0.10 到 0.02、树 0.02 到 0.14、灌木 0.01 到 0.16。林地仍是树最密、农田仍是作物最密。
- **地面混色**：`voxel_terrain.gdshader` 里 `GRASS` 材质按世界坐标噪声混入裸土、碎石与锈迹。只看位置，不看地类栅格，所以不会回到一块草一块土。

**验收**：GUT 405/405（新增残墙形状与零产出两条用例），Go 侧 `TestMine*`／`TestPlace*` 通过。

**未做**：

- 道路已接入，见记录十九。
- 没有实机看过画面。着色器混色的比例、残墙的疏密与高度都是估值，需要截图后调整。
- 新增的 54、55 在图集里复用混凝土与钢筋的贴图槽，没有单独的残墙贴图。

### 完成情况记录十九（2026-10-29）：道路

- **数据**：`retain_playable_features` 现在保留铺装道路线（只留 `highway` 等级），提取器标记升到 `osm-blocks-v9-paved-roads`，`local_osm.py` 的空区块模型白名单已加入它。见 [离线 OSM](OFFLINE_OSM.md)。
- **客户端**：`scripts/world/road_catalog.gd`。载入时只把道路线段按 32 m 块分桶（`index`），某块第一次被问到时才算出它的 32×32 路面表（`tile`），缓存在 `WorldSamples` 里，由互斥锁保护（生成器在工作线程上）。路宽按等级定：主干道半宽 4–6 m，小路 1.5 m。`WorldSamples.road_at(x, z)` 按米查询，没有道路返回 −1。
  - 不做整块 1 米栅格的原因：实测区块 `grid-v1/3193/1254` 有 1,642 km 道路、69,041 条线段、路面 836 万米（8.29%）。整块栅格化要 9,100 万次内层循环，用字典存要几百 MB。
  - 实测（Godot headless，同一区块）：建索引 260 ms，57,155 个块；单块路面表平均 61 µs。
- **生成器**（`voxel-osm-sdf-v5`）：干地上的路面列顶层改为 `COMPACTED`，水下仍是沙；草叶按 `GRASS` 判定，所以路面不长草。路面上作物和草丛不长，灌丛概率 3%，树只在四分之一的格子里长。粗 LOD（每格超过 2 m）不画道路，免得一个远景块连带算出几十个路面块。
- **数据实测**：用 v9 提取器从 `japan-260919.osm.pbf` 重提 `grid-v1/3193/1254`，耗时约 1 小时 24 分，输出到 `server/data/osm-roads-v9`，没有覆盖现有图集。15,325 条铺装道路线，跳过的 3 个 relation 与现有图集一致。
- **上海预览**：内置快照是旧版导出，本来就带完整道路线，所以验收脚本与普查直接看得到道路。均匀普查里干地顶层 10% 是路面（`COMPACTED` 5,047 / `GRASS` 45,188）。
- **生成耗时**（同一批 144 个块，有道路 / 无道路）：地面块首遍 1.807 / 1.735 ms（+4%，含路面表计算），缓存后 1.750 ms（+0.9%）；物件块 2.09 / 2.12 ms，无差别。
- **验收**：GUT 全量通过（新增：路面材质、线转路面格并忽略人行道、宽路压过窄路）；`verify_voxel_world` 22/22、`verify_voxel_terrain` 37/37、`verify_voxel_sync` 45/45；Python 侧 `test_world_data`、`test_local_osm`、`test_docker_deployment`、`test_preview_inspection` 通过。
- **已切换（2026-10-29）**：用 v9 全量重建日本图集（约 3 小时，5,064 个非空区块，与 v8 相同）。`grid-v1/3193/1254` 有 14,705 条道路线，废墟点与资源统计与 v8 完全一致。旧图集改名为 `server/data/osm-v8` 留作备份，新图集放到 `server/data/osm`。随后用 `tools.rebuild_backend` 重建（保留存档卷），部署契约 15 项通过；world-data 容器从新图集读到道路，区块镜像的暂存脚本与仓库一致。切换前本机与 Docker 都没有锁定快照，所以不涉及 revision 迁移。
- **未做**：没有实机看过画面，路宽与植物概率是估值。
