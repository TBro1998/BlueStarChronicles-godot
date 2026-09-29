# 区块植被与废墟

> 原 `docs/WORLD_GENERATION_RESOURCES.md`。采集操作以 [玩家操作、背包、装备与采集](../../features/EQUIPMENT.md) 为准；OSM 导入侧见 [离线 OSM](OFFLINE_OSM.md)。

地类不再映射为大块地表色。Terrain3D 使用统一土壤底色，`land_cover_vegetation.gd` 根据地类决定草、树木、作物候选点的出现概率。林地树木密集、草地草密集、农田作物密集，水域和陡坡不生成。植被表现通过稳定资源 ID 对接现有砍树和收割玩法；模型替换不改变权威资源生成与产出。

草使用 SimpleGrassTextured 的节点、默认纹理 `addons/simplegrasstextured/textures/grassbushcc008.png` 和风动材质，运行时直接上传 MultiMesh（插件的绘制缓冲默认只在编辑器更新）。植被按 24m 小块随镜头加载，最多保留 25 块，每帧最多生成两块；树木和作物也使用 MultiMesh。建筑废墟周围 3m 避让植被。

树木与农田现使用 Blender 生成的阔叶树、针叶树、枯树和小麦，替换原球体/圆柱占位，附带远景简化网格和砍伐树桩。玉米资产已交付但未放入统一产出小麦的资源池。模型、脚本、预览和验收范围见 [植被交付记录](../../art/VEGETATION_DELIVERY.md)。

## 废墟与采集

- OSM 建筑 way 在导入时保留所属区块的代表坐标及稳定 ID，生成可挖掘废墟。旧快照内已有的建筑点和 Polygon 轮廓也可使用。
- ~~正式在线场景中，行动模式靠近废墟 4m 内按 **F** 挖掘；每次增加自有基地库存 1 废料。~~ 此为首版记录；后续装备版已移除 F/G/H 最近目标采集，改为装备镐子用鼠标左键挥击，产物进入**人物随身背包**，见 [玩家操作与采集](../../features/EQUIPMENT.md#攻击与采集)。旧 `dig` 事务保留供历史回放。服务端仍验证角色、距离、遮挡、水域与一秒冷却，废墟和区块余量各扣 1。
- 每座建筑初始最多 2 废料；旧存档首次初始化时以现有区块剩余量为上限，不增加资源总量。初始化在权威执行器中完成，地图预览不产生存档收益。
- `resources.ruins` 按建筑 ID 保存剩余量，纳入已有事务、命令回执和重放。挖空后保留缩小残骸。客户端仅接收附近废墟余量。
- 居民固定采集点仍处理道路、工业区等未分配给废墟的散落废料；废墟预留量不会被固定采集或离线采集扣除。
- 只有建筑数量、没有建筑坐标的旧地理快照无法还原位置，需要重新导入 OSM 并重新发布区块数据。现有锁定快照不会被自动覆盖。

## 验证

- `python -m unittest tests.test_world_data tests.test_world_view tests.test_local_osm tests.test_osm_resume -q`
- Godot：`--headless --path <隔离项目> --script tests/godot/verify_world_generation.gd`
- Go：按照 `server/go/README.md` 配置独立 PostgreSQL 与 Godot worker，运行 `go test ./...`。`TestRuinSnapshotPersistenceAndReplay` 验证事务、重复请求、重放与非法回增。
- 视觉预览：`--path <隔离项目> --script tools/preview_world_generation.gd --resolution 1280x800`，输出 `world-generation-preview.png`。

本次验证使用独立工程副本及临时数据库，没有更新正在运行的服务或覆盖线上区块存档。
