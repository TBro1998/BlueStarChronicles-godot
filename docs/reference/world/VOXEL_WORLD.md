# 体素世界（1 米方块）

**当前结论：体素世界已接入正式会话的渲染、碰撞与权威导航（第 1、2 项），采集、植被与挖掘都已改走体素，编辑已过网络同步（第 3、4、5 项）。只剩测试迁移（第 6 项）。**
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
| 1 | 地形由 Terrain3D 改为 godot_voxel，一个体素方块 1 m | **已完成（含接入）** | `block_session.gd::_build_voxel_world()` 两端建 `VoxelWorldNode`；`create_server_collision()` 已从会话路径移除，`_build_view()` 不再上传 Terrain3D | 预览场景 `shanghai_preview.gd` 仍走 Terrain3D |
| 2 | 类似《方舟》+《MC》+《环世界》的体素世界 | **部分**：MC 式 1 m 可挖方块、体素存档与编辑同步已成；环世界式区块分区沿用现有 OSM 大区块＋区域内流式；方舟式的生物／驯养／生存数值未做 | 分区：现有 `grid-v1` 区块身份与调度不变，区内 `VoxelLodTerrain` 流式（`view_distance = 2`）；体素：`voxel_block_catalog.gd` 29 种方块 | 无生物、无生存数值、无跨区块体素连续；LOD 锁死 1 级，远距离未验 |
| 3 | 建筑物废墟改为地下可采集方块 | **已完成**：挖掘按方块记账 | `_index_ruins()` 把 30039 处 OSM 轮廓变成埋在地下的废墟体（混凝土／钢筋／矿渣），顶部留 1 m 土层；`_ruin_at()` 按轮廓旋转矩形判定；`voxel_mine.gd` 把镐子挥击变成米格目标；`industry_authority.gd` 的 `voxel` 分支按 `VoxelBlockCatalog.YIELD` 结算并写 `resources.dug` 台账；Go 侧 `voxel.go` 用同一张表复核 | 一栋楼的 `resources.ruins` 余额不再随挖掘下降（它只作为散落废料预留存在）；按建筑统计废墟余量需要另立口径 |
| 4 | 树木、水稻、小麦按体素设定重构刷新 | **已完成（生成＋采集＋表现）** | `_place_tree()` 树干＋树冠是真实方块（8 m 全局格保证跨块一致）；`_place_ground_cover()` 作物／灌木长在地表上一格；`voxel_harvest.gd` 按 id 找到那根米柱，砍／收就是删方块 | 无草的独立绘制（方块地面只有色块，没有草叶）；树木没有倒伏动画，砍完直接留 1 m 树桩 |
| 5 | 体素编辑同步到对端 | **已完成（编辑层）** | `voxel_sync.gd`：绝对值编辑日志、序号、可靠广播、入会话全量补发；`lifecycle_session.gd` 的 `voxel_edits`／`request_voxel_catch_up`／`_flush_voxel_catch_up` | 无预测与回滚：客户端先等确认再落方块，手感比本地即时生效慢一个往返 |

**一句话概括追溯结果**：五项需求的**世界生成、接入、采集、表现、记账与同步**都已按体素实现。
真正还缺的只剩第 6 项（测试迁移）：`tests/godot` 里仍有依赖 `GeographicTerrain` 渲染路径的用例，
以及预览场景 `shanghai_preview.gd` 仍走 Terrain3D。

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
| `scripts/world/voxel/voxel_world_generator.gd` | `VoxelGeneratorScript`：OSM → 体素（地形／地下废墟／矿脉／植被） |
| `scripts/world/voxel/voxel_world_node.gd` | `VoxelLodTerrain` 子类：mesher、材质、边界、射线拾取、挖／放 |
| `scripts/world/voxel/voxel_world_stream.gd` | `VoxelStreamScript`：按数据块保存「与生成器的差异」 |
| `scripts/world/voxel/voxel_surface.gd` | 米级读取层：柱顶高度缓存、跨流式边界回退 OSM、可站方块表。导航、警戒与采集都问它 |
| `scripts/world/voxel/voxel_harvest.gd` | 采集层：按 `tree/crop` id 找到那根米柱、判定是否还站着、伐倒时删方块并留树桩。`reconcile()` 按计数器补删，两端都跑 |
| `scripts/world/voxel/voxel_mine.gd` | 挖掘层：镐子挥击的主射线命中哪个米格、邻域能一起破哪些、`x:y:z` 语法、车辆采集臂找最近废墟体 |
| `scripts/network/voxel_sync.gd` | 编辑日志：记录去重、序号、`PackedInt32Array` 编码、全量补发（含压缩基线） |
| `tools/verify_voxel_world.gd` | 无头验收：生成、网格、碰撞、挖掘、存档往返（21 项） |
| `tools/verify_voxel_terrain.gd` | 无头验收：体素表面、体素导航、挖／平／还原（33 项） |
| `tools/verify_voxel_sync.gd` | 无头验收：编辑日志、编码往返、挥击取块、reducer 结算（45 项） |
| `tools/census_voxel_world.gd` | 方块构成普查：均匀扫描 + 废墟轮廓定向扫描 + 农田定向扫描 |
| `scripts/world/ruin_catalog.gd` | 由 OSM 建筑轮廓生成 `WorldSamples.ruins`（原 `ruin_resources.gd`，只留数据、不留表现） |
| `scripts/simulation/resource_ledger.gd` | 散落废料 = 总废料 − 废墟预留。reducer、执行器、权威共用一处定义 |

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

## 完成情况记录一：体素底层（2026-10-19）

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

## 接入会话（本轮完成）

`BlockSession._attach_world()` 不再造 Terrain3D，而是两端建同一个 `VoxelWorldNode`：

| 环节 | 现在做的事 | 为什么不能沿用旧的 |
|---|---|---|
| 地形节点 | `_build_voxel_world()`：`VoxelWorldGenerator` + `VoxelWorldStream`（存档根 `user://voxel-blocks/<block_id>`）+ `VoxelWorldNode`，加入 `planning_ground` 组 | 旧的 `create_server_collision()` 是 4 m 高度图，和 1 m 方块不是同一个表面；两套碰撞并存时角色会掉进没被更新的那一套 |
| 出生点判定 | `_await_spawn_ready()`：三个探针列必须既在流式半径内、又读到真实柱顶，最多 240 个物理帧 | 旧的「等 4 帧再打射线」在 1 m 体素下等于没等：未加载的区域读出来就是空气，看起来和洞一样 |
| 流式中心 | `solid.follow(view_focus())`，**只在客户端**；服务端由 `FieldAuthority` 把 viewer 放到场地中心 | `VoxelViewer` 半径外所有读取都是空，服务端没有相机，跟着一个不存在的焦点走会让权威在未加载的柱子上做规划 |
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
6. **测试迁移**：`tests/godot/` 下引用 `GeographicTerrain`／`WorldSamples` 的测试要区分：
   世界数据校验类（`verify_world_generation`）保留；地形渲染类要重写。
   已新增 `test_voxel_navigation.gd`（5 项）、`test_voxel_sync.gd`（7 项），并在 `test_defense_terrain.gd`
   增加了体素预检用例；旧的 4 m 高度图用例继续有效，因为那条路径还在（测试与本地实验室）。
   **这一项仍未完成**：预览场景与渲染类用例还没有迁到体素。

## 为什么保留 `WorldSamples` 和 `GeographicTerrain`

体素生成器的输入仍然是 `WorldSamples`（OSM 高程 + 土地覆盖 + 建筑轮廓）。它是一份**只读的世界数据**，
不是地形渲染方案。保留它意味着：

- 现有的世界数据服务、校验、水体求解、建筑轮廓提取全部继续有效；
- 体素只是换了一种「把世界数据变成可见几何」的方式；
- 服务端不需要重新实现一遍地理数据处理。

`GeographicTerrain` 则是 Terrain3D 专用（它直接构造 `Terrain3DRegion`），体素路径不使用它。
接入之后它在会话里只剩三件事：`WorldSamples` 的冻结副本、水体解算、`contains()` 的区块边界判定；
`shanghai_preview.gd`／`preview_inspection.gd` 与本地实验室仍然需要它，所以本轮没有删除，
等第 6 项（测试迁移）一起处理。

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

# GUT 全量（39 脚本 / 305 项）
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gdir=res://tests/godot -gexit

# Go：按方块记账的守恒校验（14 项，不需要数据库）
cd server/go; go test ./internal/backend/ -run "TestMine|TestPlace" -count=1
```

验收脚本会在 `user://voxel-blocks/verify/` 与 `user://voxel-blocks/verify-sync/` 下留下存档块。重跑前若想从干净状态开始：

```powershell
Remove-Item -Recurse "$env:APPDATA\Godot\app_userdata\BlueStarChronicles\voxel-blocks"
```
