# 体素世界（1 米方块）

**当前结论：体素世界底层已落地并通过无头验收（21 项检查，0 失败），尚未接入任何场景、网络或服务端。**
现有 `BlockSession`／`FieldAuthority`／`ConstructionAuthority` 仍全部走 Terrain3D 高度场，两套地形当前并存，切换尚未开始。

验收命令：

```powershell
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --script "res://tools/verify_voxel_world.gd"
```

## 需求追溯

原始需求有四项。逐条记录到哪一步，避免把「底层已做」读成「玩法已换」。

| # | 原始要求 | 状态 | 落在哪 | 缺口 |
|---|---|---|---|---|
| 1 | 地形由 Terrain3D 改为 godot_voxel，一个体素方块 1 m | **底层完成，接入未开始** | `voxel_world_node.gd`（1 m 体素地形 + 碰撞 + 挖／放）、`voxel_world_generator.gd`（OSM 高程→米级土柱） | `block_session.gd` 仍 `create_terrain()` 造 Terrain3D；场景、网络、服务端都没换 |
| 2 | 类似《方舟》+《MC》+《环世界》的体素世界 | **部分**：MC 式 1 m 可挖方块与体素存档已成；环世界式区块分区沿用现有 OSM 大区块＋区域内流式；方舟式的生物／驯养／生存数值未做 | 分区：现有 `grid-v1` 区块身份与调度不变，区内 `VoxelLodTerrain` 流式（`view_distance = 2`）；体素：`voxel_block_catalog.gd` 29 种方块 | 无生物、无生存数值、无跨区块体素连续；LOD 锁死 1 级，远距离未验 |
| 3 | 建筑物废墟改为地下可采集方块 | **生成器完成，权威与表现未接** | `_index_ruins()` 把 30039 处 OSM 轮廓变成埋在地下的废墟体（混凝土／钢筋／矿渣），顶部留 1 m 土层；`_ruin_at()` 按轮廓旋转矩形判定 | 仍按旧路径发采集奖励（`ruin_resources.gd` 的 `remaining`）；`ruin_field.gd`／`ruin_presentation.gd` 地表碎石贴片还在，应删除而非改造 |
| 4 | 树木、水稻、小麦按体素设定重构刷新 | **生成器完成，采集与表现未接** | `_place_tree()` 树干＋树冠是真实方块（8 m 全局格保证跨块一致），`_place_ground_cover()` 作物／灌木长在地表上一格 | `land_cover_vegetation.gd`（MultiMesh 贴片）与 `harvest_resources.gd`（按 tile 的 `resource_id`）仍是旧路径 |

**一句话概括追溯结果**：四项需求的**世界生成部分**都已按体素实现并通过无头验收；
四项需求的**接入部分**（场景、网络同步、权威裁决、采集奖励、旧表现层删除）全部未开始。
这是有意的顺序——先确认 1 m 体素在本项目的数据下生成正确，再改 19 个 GDScript 与 11 个测试。

## 一句话架构

一个体素 = 1 立方米；OSM 高程给出每米土柱，建筑轮廓变成**埋在地下的可挖掘废墟体**，矿脉与树木／作物都是真实方块。
客户端用 `VoxelLodTerrain` 渲染与碰撞，服务端用同一套生成器与同一份区块存档做权威，玩家改动以「与生成器的差异」形式落盘。

## 文件

| 文件 | 职责 |
|---|---|
| `scripts/world/voxel/voxel_block_catalog.gd` | 方块 id、产出、颜色、可挖／实心表。**id 只追加，不改号** |
| `scripts/world/voxel/voxel_block_library.gd` | 由目录生成运行时 `VoxelBlockyLibrary` 与方块材质 |
| `scripts/world/voxel/voxel_world_generator.gd` | `VoxelGeneratorScript`：OSM → 体素（地形／地下废墟／矿脉／植被） |
| `scripts/world/voxel/voxel_world_node.gd` | `VoxelLodTerrain` 子类：mesher、材质、边界、射线拾取、挖／放 |
| `scripts/world/voxel/voxel_world_stream.gd` | `VoxelStreamScript`：按数据块保存「与生成器的差异」 |
| `tools/verify_voxel_world.gd` | 无头验收：生成、网格、碰撞、挖掘、存档往返 |
| `tools/census_voxel_world.gd` | 方块构成普查：均匀扫描 + 废墟轮廓定向扫描 + 农田定向扫描 |

## 方块目录

地形：`STONE DIRT GRASS SAND GRAVEL CLAY WATER BEDROCK SNOW ROCK COMPACTED`
地下废墟：`RUIN_CONCRETE RUIN_REBAR RUIN_SLAG RUBBLE`
矿脉：`ORE_SCRAP ORE_ALLOY ORE_PARTS`
植被：`TRUNK LEAVES CROP_WHEAT CROP_RICE STUMP BUSH`
玩家建造：`BLOCK_FLOOR BLOCK_WALL BLOCK_WINDOW BLOCK_DOOR BLOCK_BEAM`

`COMPACTED`（29 号，压实地面）与 `RUBBLE`（碎石）必须分开：前者是建成区被踩实的街道，后者是塌到地表的废墟。
两者在视觉与统计上混用会直接导致「分不清脚下是路还是别人家塌了的房子」。

产出表 `YIELD` 的键与 `scripts/simulation` 的库存键一致（`scrap`／`alloy`／`parts`／`wood`／`wheat`／`rice`），
所以一次挖掘可以直接记入现有库存，不需要新的资源类型。

## 五个必须知道的约束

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
所以保存时要重新跑一遍生成器做差集。这是当前实现唯一一处每块多跑一次生成的成本，
后续若要优化，应在编辑路径上直接记录差异而不是保存时反推。

## 世界尺寸的现实数字

内置上海区块 `grid-v1/3014/1212`：约 **9.5 km × 11.1 km**。
1 m 体素意味着完整实心填充需要约 **10^11 个体素**，不可能全部生成。
所以体素世界只在玩家周围流式生成，`view_distance = 2`（2 个网格块 ≈ 64 m 半径）起步。
这不是性能妥协，而是体素方案的前提：**世界是无限的，只有被观察和修改的部分存在。**

### 实测方块构成（`tools/census_voxel_world.gd`）

均匀扫描（全区块，56320 列 / 32.8 万非空气体素，平均列深 5.8 m）：

| 类别 | 占比 |
|---|---|
| 地表土壤（含压实地面） | 53.3% |
| 石头 | 26.0% |
| **地下废墟体** | **17.6%** |
| 水 | 1.7% |
| 植被（含作物） | 0.93% |
| 矿脉 | 0.50% |

关键数字：**地下废墟占约六分之一的体素总量**，是这个区块最值得挖的东西——符合「文明废墟当矿挖」的设定。
植被在均匀扫描里只有 0.93%，因为它只长在林地与农田上；定向补扫（全部 30039 处建筑轮廓 + 农田格）后废墟体升到 58.3%、植被升到 2.0%、小麦升到 1.27%。
定向扫的是「有废墟的列」与「农田列」，所以那份占比描述的是「挖到废墟时废墟占多少」，不是全区块的物量占比——两者必须分开读，否则会把 17.6% 误读成废墟很少。

`COMPACTED`（压实地面，29 号）是必须单列的一个方块：建成区占这个区块 82.9% 的土地覆盖，如果压实地面复用 `RUBBLE`，
玩家就分不清脚下的街道和自己挖到的废墟，方块统计也会把两者混成一个数。

## 完成情况记录（2026-10-19）

本轮交付的代码版本、命令与结果，供后续复核：

| 项 | 内容 |
|---|---|
| 代码位置 | `scripts/world/voxel/`（5 个文件，约 870 行）；`tools/verify_voxel_world.gd`、`tools/census_voxel_world.gd` |
| 验收命令 | `--headless --script "res://tools/verify_voxel_world.gd"` |
| 验收结果 | **21 项检查，0 失败** |
| 普查结果 | 均匀扫描 56320 列／32.8 万非空气体素，平均列深 5.8 m；地下废墟 17.6%、土壤 53.3%、石头 26.0%、水 1.7%、植被 0.93%、矿脉 0.50% |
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

## 尚未完成（按依赖顺序）

1. **接入场景**：`block_session.gd` 仍 `create_terrain()` 造 Terrain3D；需要换成 `VoxelWorldNode`，并把
   `create_server_collision()` 的高度图碰撞去掉——体素地形自带碰撞。
2. **权威改造**：`FieldAuthority` 的 2 m 导航网格、`ConstructionAuthority` 的地形补丁日志都建立在高度场上。
   体素世界里「地形改造」就是挖／放方块，补丁日志可以整段删除，但导航需要改成读体素碰撞或体素射线。
3. **网络同步**：`block_session` 目前只同步 actor 位置。体素编辑需要新的 RPC（谁挖了哪个坐标、放什么方块），
   并按 netfox 的 tick 做预测与校正。**这是全量重构里最大的一块，尚未开始。**
4. **植被与采集重构**：`land_cover_vegetation.gd`（MultiMesh 贴片）与 `harvest_resources.gd`（按 tile 的确定性 RNG）
   都要改成体素方块。体素方案里树木是 `TRUNK` + `LEAVES` 方块，砍伐就是删除方块，天然可存档、可同步，
   也不再需要 `resource_id` 字符串和「附近 1 个 tile」的距离限制。
5. **废墟表现**：`ruin_field.gd`（地表碎石贴片）与 `ruin_presentation.gd`（碎片 + 标记）在体素世界里失去意义——
   废墟已经是地下实体方块。这两个文件应删除而不是改造。
6. **测试迁移**：`tests/godot/` 下 11 个引用 `GeographicTerrain`／`WorldSamples` 的测试需要区分：
   世界数据校验类（`verify_world_generation`）保留，地形渲染／废墟／植被类要重写。

## 为什么保留 `WorldSamples` 和 `GeographicTerrain`

体素生成器的输入仍然是 `WorldSamples`（OSM 高程 + 土地覆盖 + 建筑轮廓）。它是一份**只读的世界数据**，
不是地形渲染方案。保留它意味着：

- 现有的世界数据服务、校验、水体求解、建筑轮廓提取全部继续有效；
- 体素只是换了一种「把世界数据变成可见几何」的方式；
- 服务端不需要重新实现一遍地理数据处理。

`GeographicTerrain` 则是 Terrain3D 专用（它直接构造 `Terrain3DRegion`），体素路径不使用它，
切换完成后可以删除。

## 与现有验收口径的关系

体素底层通过的是**自动化无头验收**：生成出了方块、网格数非零、向下射线命中地表且高度与 OSM 高程一致、
挖掘后该体素为空气、放置被占格拒绝、存档往返后仍是放下的方块。

这**不等于美术验收，也不等于可玩**：没有图形实玩检查，没有性能实测，没有网络同步，没有服务端接入。
按仓库既有口径，这些都要单独列出，不合并成「已完成」。

## 复现命令

```powershell
# 无头验收（21 项检查）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --script "res://tools/verify_voxel_world.gd"

# 方块构成普查（约 1 分钟）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --script "res://tools/census_voxel_world.gd"
```

验收脚本会在 `user://voxel-blocks/verify/` 下留下一个存档块。重跑前若想从干净状态开始：

```powershell
Remove-Item -Recurse "$env:APPDATA\Godot\app_userdata\BlueStarChronicles\voxel-blocks"
```
