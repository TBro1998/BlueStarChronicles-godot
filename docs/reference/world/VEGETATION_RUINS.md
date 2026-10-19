# 区块植被与废墟

> 原 `docs/WORLD_GENERATION_RESOURCES.md`。**本页描述的是体素化之前的表现层（MultiMesh 植被 + 碎石贴片），
> 该层已于 2026-10-19 删除**：树木、作物、废墟都已经是 1 m 体素方块，见
> [体素世界](VOXEL_WORLD.md)。保留本页是为了解释旧存档里的资源 ID、以及为什么旧表现层被删除而不是改造。
> 采集操作以 [玩家操作、背包、装备与采集](../../features/EQUIPMENT.md) 为准；OSM 导入侧见 [离线 OSM](OFFLINE_OSM.md)。

## 现状态（2026-10-19 之后）

| 旧实现 | 现在 | 说明 |
|---|---|---|
| `land_cover_vegetation.gd`（MultiMesh 草／树／作物，近 25 块 + 250m 远景层） | **已删除** | 树是 `TRUNK` + `LEAVES` 方块，作物是 `CROP_WHEAT`／`CROP_RICE` 方块，由 `VoxelWorldGenerator` 写进世界，由 `VoxelMesherBlocky` 绘制 |
| `harvest_resources.gd`（按 24 m tile 的确定性 RNG 生成资源表） | 换成 `scripts/world/voxel/voxel_harvest.gd` | 资源 ID 的语法不变（`tree:tile_x:tile_z:index`），但 index 现在指向 tile 内的一根米柱，而不是某个 MultiMesh 实例 |
| `ruin_field.gd` + `ruin_presentation.gd`（地表碎石高度场、碎石网格、散布件、废料堆标记） | **已删除** | 废墟是埋在地下的实体方块（`RUIN_CONCRETE`／`RUIN_REBAR`／`RUIN_SLAG`），不再是地表贴片 |
| `ruin_resources.gd` | 改名 `scripts/world/ruin_catalog.gd`，只留 OSM → 建筑轮廓的 `catalog()` | `available()`（散落废料 = 总废料 − 废墟预留）搬到 `scripts/simulation/resource_ledger.gd::loose_scrap()` |
| SimpleGrassTextured 插件 | 仍是项目依赖，但会话路径不再实例化它 | 体素地面用方块色，草的独立绘制留在插件里，日后若要单独做草叶再用 |

**为什么删除而不是改造**：这三层都建立在「世界表面是一个高度场／一张贴片」的前提上。
在 1 m 方块世界里，树被砍掉、废墟被挖开都已经是体素编辑——存档、网格、碰撞自动跟着走。
再把 MultiMesh 贴片保留下来，就会出现「画面上的树还在、方块已经没了」这种两套状态并存的问题。

## 旧实现（历史记录）

地类不再映射为大块地表色。Terrain3D 使用统一土壤底色，`land_cover_vegetation.gd` 根据地类决定草、树木、作物候选点的出现概率。林地树木密集、草地草密集、农田作物密集，水域和陡坡不生成。植被表现通过稳定资源 ID 对接现有砍树和收割玩法；模型替换不改变权威资源生成与产出。

草使用 SimpleGrassTextured 的节点、默认纹理 `addons/simplegrasstextured/textures/grassbushcc008.png` 和风动材质，运行时直接上传 MultiMesh（插件的绘制缓冲默认只在编辑器更新）。近景植被按 24m 小块随本地角色加载，最多保留 25 块，每帧最多生成两块；树木和作物也使用 MultiMesh。近景之外至 250m 为远景层：按 96m（4×4 瓦片）分块，只放树木/小麦的简化网格，不含草、碰撞或采集入口，按原资源 RNG 回放位置，近景瓦片加载或资源已采尽时隐藏对应远景实例。草不生成在废墟碎石地面上。

### 旧废墟表现（仅客户端，已删除）

`ruin_field.gd` 为每栋建筑按占地（v8 `ruin_footprint`，缺失时按类型默认尺寸）和高度生成碎石高度场：占地内为平台，向外扩展 `spread = clamp(1.5 + 0.35·高度 + 0.05·短边, 2, 12)` 米后平滑归零，高度越高堆积越厚、铺得越远。相邻建筑的扩展区叠加合并，街道缝隙被碎石填满，形成连片的城市废墟；远处孤立建筑之间保持裸地。高度场按 64m 分块、2m 网格采样，块边界共享节点，噪声使用区块级坐标，接缝一致。水域不铺碎石。

`ruin_presentation.gd` 以本地角色为中心在 250m 内逐帧流式生成：不规则翻折的碎石地面网格、Blender 散布件（碎块、楼板、残墙、钢梁、苔藓）以及挖掘点上的废料堆标记（最多 512 个，已挖空的不显示），40m 内最近 8 处显示说明文字。所有表现均无碰撞，不改变权威：服务端仍只按代表点、4m 挖掘距离和 `resources.ruins` 余量判定，拼接只是地面显示效果。服务端只下发 100m 内废墟余量，客户端缓存已知余量，更远的废墟按初始余量显示。模型见 [废墟交付记录](../../art/RUINS_DELIVERY.md)。

树木与农田现使用 Blender 生成的阔叶树、针叶树、枯树和小麦，替换原球体/圆柱占位，附带远景简化网格和砍伐树桩。玉米资产已交付但未放入统一产出小麦的资源池。模型、脚本、预览和验收范围见 [植被交付记录](../../art/VEGETATION_DELIVERY.md)。

## 废墟与采集（接口未变的部分）

- OSM 建筑 way 在导入时保留所属区块的代表坐标及稳定 ID，生成可挖掘废墟。旧快照内已有的建筑点和 Polygon 轮廓也可使用。
- 在线场景中靠近废墟 4m 内装备镐子用鼠标左键挥击，每次增加**人物随身背包** 1 废料，见 [玩家操作与采集](../../features/EQUIPMENT.md#攻击与采集)。服务端仍验证角色、距离、遮挡、水域与一秒冷却，废墟和区块余量各扣 1。
- 每座建筑初始最多 2 废料；旧存档首次初始化时以现有区块剩余量为上限，不增加资源总量。初始化在权威执行器中完成，地图预览不产生存档收益。
- `resources.ruins` 按建筑 ID 保存剩余量，纳入已有事务、命令回执和重放。客户端仅接收附近废墟余量。
- 居民固定采集点仍处理道路、工业区等未分配给废墟的散落废料（`resource_ledger.gd::loose_scrap`）；废墟预留量不会被固定采集或离线采集扣除。
- 只有建筑数量、没有建筑坐标的旧地理快照无法还原位置，需要重新导入 OSM 并重新发布区块数据。
- **体素世界里同一栋建筑的产量来自挖掘方块**：一座建筑的轮廓在地下变成 `depth = clamp(2 + 0.4·高度, 2, 12)` 米深的废墟体，
  每种方块按 `VoxelBlockCatalog.YIELD` 结算废料／加工材料／零件的产出。旧的「每点 2 废料」上限仍然约束
  `resources.ruins` 这一份账，两者并存见 [体素世界](VOXEL_WORLD.md#采集改走体素)。

## 验证

- `python -m unittest tests.test_world_data tests.test_world_view tests.test_local_osm tests.test_osm_resume -q`
- Godot：`--headless --path <隔离项目> --script tests/godot/verify_world_generation.gd`（脚本可达、废墟目录、reducer 播种／挖掘、体素柱顶与 OSM 高程一致）。
- GUT：`test_harvesting.gd`（计数、冷却、权限、体素树／作物 ID 的解析与伐倒）、`test_equipment.gd`（挥击在体素上取到多个作物柱）、`test_presentation_budget.gd`（距离预算）。
- Go：按照 `server/go/README.md` 配置独立 PostgreSQL 与 Godot worker，运行 `go test ./...`。`TestRuinSnapshotPersistenceAndReplay` 验证事务、重复请求、重放与非法回增。
- 视觉预览：`--path <隔离项目> --script tools/preview_world_generation.gd --resolution 1280x800`，输出 `world-generation-preview.png`；
  现在画的是真实方块（森林／草地／农田／裸地四条带），不再是 MultiMesh 贴片。
