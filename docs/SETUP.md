# 《蓝星纪》技术组件清单

> 适用基线：Godot **4.7.2-stable**（官方版，Windows / Forward+ / Jolt / D3D12）
> 本文所有版本与兼容性均已核对（截至 2026-09）

---

## A. 必装：Godot 插件

### A1. Voxel Tools —— 体素世界（核心中的核心）

| 项 | 值 |
|---|---|
| 获取 | <https://github.com/Zylann/godot_voxel/releases> → tag **`v1.7x`** → `GodotVoxelExtension.zip`（约 54 MB） |
| 版本 | Voxel Tools **1.7 GDExtension**，要求 Godot **4.5+** ✅ 与 4.7.2 兼容 |
| 安装 | 解压到**项目根目录**，落地为 `addons/zylann.voxel/` |
| 文档 | <https://voxel-tools.readthedocs.io/en/latest/getting_the_module/> |

直接命中本项目需求的现成能力：

- `VoxelTerrain` / `VoxelLodTerrain` —— 区块分页、流式加载、LOD、无限地形
- `VoxelTool` —— 运行时挖掘 / 建造 / 爆破，正是 PvP 战场改造所需
- 体素数据用 **8/16-bit 多通道**，可承载材质、血量、归属、湿度等领域数据
- `VoxelInstancer` —— 植被、岩石、遗迹装饰的批量实例化
- `VoxelAStarGrid3D` —— 体素世界内的**寻路**，Earth 居民 NPC / 商队 AI 直接可用（不需要额外导航插件）
- `VoxelStreamRegionFiles` / `VoxelStreamSQLite` —— **区块差异持久化**，区块子服务器重启后可恢复
- `VoxelTerrainMultiplayerSynchronizer` —— 官方提供的多人体素同步节点
- `VoxelGeneratorGraph` —— 可视化地形生成图，可把 OSM 烘焙数据接进生成管线

需要注意的两点：

1. **GDExtension 版不含 FastNoise2**（Module 版才有）。噪声一律用 Godot 内置 `FastNoiseLite` / `FastNoiseLite2D`，够用。
2. 导出时把 `addons/zylann.voxel/editor` 加进导出排除列表，否则编辑器的几十个图标会被打进包里。
3. 提供平台：Windows x86_64、Linux x86_64、macOS universal、iOS arm64、Android x86_64/arm64。**Linux x86_64 覆盖了以后的区块子服务器部署**，且官方 export template 直接可用（GDExtension 无需自编译引擎）。

> **备选：Module 版**（tag `v1.7`，`godot.windows.editor.x86_64.exe.zip`，对应 Godot 4.7.2 custom build）
> 优点：含 FastNoise2、Tracy 性能剖析构建、`double` 大世界坐标构建、测试更充分。
> 代价：必须用它的自定义编辑器 + 自定义导出模板；且**绝对不能与 GDExtension 版同时存在于一个项目**（类名冲突）。
> 建议：先用 GDExtension 起步；等到明确需要 FastNoise2 或 double 精度，或者要长期锁定引擎版本时，再整体切到 Module 版。

### A2. Nakama Godot 客户端 SDK

| 项 | 值 |
|---|---|
| 获取 | <https://github.com/heroiclabs/nakama-godot>（Godot 4 版为 master 分支） |
| 形态 | **纯 GDScript**，落地 `addons/com.heroiclabs.nakama/` |
| 仓库状态 | 仍在维护（最后推送 2026-08），但 Release 停留在 2024 的 `v3.4.0` |
| 安装 | 建议 `git submodule` 指向 master，而不是用 Asset Library 里 2023 年的 v3.3.1 |

```bash
git submodule add -b master https://github.com/heroiclabs/nakama-godot.git vendor/nakama-godot
# 然后把 vendor/nakama-godot/addons/com.heroiclabs.nakama 复制/软链到 addons/
```

在 **项目设置 → 自动加载** 中注册 `addons/com.heroiclabs.nakama/Nakama.gd` 为单例（名字 `Nakama`），否则 `Nakama.create_client()` 不可用。

因为它是 GDScript、不是原生扩展，所以**没有引擎版本兼容风险**，客户端和 headless 区块服务器可以共用同一份。

### A3. Nakama 服务端（Docker，必需组件）

不是 Godot 插件，但是整个联机骨架的运行前提：

```bash
git clone https://github.com/heroiclabs/nakama.git
cd nakama && docker compose up
```

- 端口：`7350` HTTP / `7351` gRPC / `7349` 控制台
- 数据库：CockroachDB（compose 默认）或 Postgres
- 职责边界（对齐 README 第 2 章）：
  - **走 Nakama**：账号认证、会话、匹配（matchmaker）、大厅、好友/群组、存储（势力、角色、区块注册表快照）、排行榜、通知
  - **不走 Nakama**：40 人区块内的实时 PvP 与体素同步。匹配成功后由 Nakama 下发目标区块子服务器的地址与票据，客户端用 **Godot 高层多人 API（ENet）直连区块子服务器**，服务器权威、客户端只提交输入

---

## B. 必装：工程与数据管线（非 Godot 插件）

### B1. OSM 数据管线（必须自建）

**结论：Godot 官方 Asset Library 里没有任何可用的 OSM 插件**（检索 `osm`/`gis` 均为空或无关）。要求“公开全球 OSM 作为大地图”，正确做法是**离线烘焙 + 运行时只读**，不要在 Godot 里解析 XML。

数据源：

- 矢量：Geofabrik 分洲 / 分国 `.osm.pbf` 裁剪；或 Overpass API 按区块拉取
- 高程：Copernicus DEM GLO-30（全球 30 m，推荐）或 SRTM 1/3 arc-second
- 边界：OSM `boundary=administrative` 关系（按 `admin_level` 取国家/省/市/县/乡），用作区块切分依据

离线工具（Python，放在 `tools/osm_pipeline/`，不进 Godot 项目）：

| 工具 | 用途 |
|---|---|
| `osmium-tool` / `pyosmium` | PBF 裁剪、按区块切分、导出 |
| `GDAL` / `OGR` | 坐标转换、栅格化 |
| `shapely` / `geopandas` | 建筑轮廓、土地利用、道路几何处理 |
| `rasterio` / `numpy` | 高度图、材质图生成 |

每个 `BlockId` 产出一份预烘焙资产，运行时 Godot 只读：

```
BlockId 元数据 (JSON)      经纬包围盒、OSM 关系 ID、种子、版本号
heightmap (16-bit PNG)     DEM 高程 → 体素地形
landuse / material (PNG)   OSM landuse/natural → 地表材质与生物群系
water (PNG / mask)         waterway / natural=water → 水体
roads (GeoJSON / 样条)     highway → 游戏内道路网络与样条
buildings (GeoJSON)        building 轮廓 → 建筑占地与体积
```

全局世界地图 UI 另需一层瓦片（PMTiles / 预生成 PNG 瓦片 / 矢量瓦片），用于战略层选区块。

> 这张表就是 README 第 2.2 节“区块记录”字段的实现落地。

### B2. Git LFS

当前 `.gitattributes` 只有 EOL 规则，**没有 LFS**。烘焙高度图、瓦片、体素存档、GLB 都是大二进制，必须现在就配：

```bash
git lfs install
git lfs track "*.png" "*.tif" "*.pbf" "*.glb" "*.pmtiles" "*.db" "*.vox"
```

---

## C. 推荐（按需再加，别一开始就全上）

| 组件 | 版本 | 什么时候需要 |
|---|---|---|
| **LimboAI** <br>`limbonaut/limboai` | v1.8.1（Asset Library，Godot 4.6+） | 地球居民 NPC、守卫、巡逻队、商队的行为树 / 状态机。一旦区块内 NPC 超过几十个就该上 |
| **netfox** <br>`foxssake/netfox` | v1.35.3 | 客户端预测与回滚。若先用“服务器权威 + 插值”够用，可以晚点上 |
| **godot-sqlite** <br>`2shady4u/godot-sqlite` | v4.9 | 自建玩家/势力账本时才需要。**区块体素持久化已被 `VoxelStreamSQLite` 覆盖，不要重复装** |
| **Tracy profiler** | 随 Voxel Tools Module 版（tracy 构建） | 体素性能剖析。用 GDExtension 版时暂时没有 |
| **GDScript Protobuf** <br>Asset Library `lx_lixi` | v2.0.0 | 只有当 Nakama 运行时（Go/Lua/TS）与 Godot 之间需要强 schema 消息时才用。否则 JSON + `PackedByteArray` 足够 |

---

## D. 已经具备，无需安装

| 能力 | 状态 |
|---|---|
| Jolt Physics | ✅ `project.godot` 已启用（Godot 4.4+ 内置） |
| ENet / 高层多人 API / `MultiplayerSynchronizer` | ✅ 引擎内置 |
| 3D 导航（`NavigationServer3D` + `VoxelAStarGrid3D`） | ✅ 内置 + 体素扩展自带 |
| headless 专用服务器 | ✅ 官方 export template 即可；GDExtension 版无需自定义模板 |
| Godot MCP Toolkit | ✅ `addons/godot_mcp_toolkit/` 已在项目里（需在 项目设置 → 插件 中勾选启用） |

---

## E. 安装顺序建议

1. `git lfs install` + 补全 `.gitattributes`（先做，避免历史里塞进大文件）
2. 解压 Voxel Tools GDExtension 到项目根 → 重开 Godot → 项目设置 → 插件 中确认已识别，新建 `VoxelTerrain` 测试节点
3. 加 Nakama Godot SDK 到 `addons/`，注册 autoload
4. `docker compose up` 起 Nakama，用默认 `defaultkey` 连通一次认证，确认 7350 可用
5. 搭 `tools/osm_pipeline/`，先只烘一个极小区域（例如一个县级市），跑通 DEM → 高度图 → `VoxelGeneratorHeightmap` 的最小闭环
6. 最后再按需加 LimboAI / netfox

---

## F. 三个容易踩的坑

1. **Module 版与 GDExtension 版不能共存**：同一个项目里同时存在会类名冲突。切换时必须换回官方引擎（或纯 module 引擎）并清理 `addons/zylann.voxel/`。
2. **Nakama SDK 不要用 Asset Library 的版本**：那里是 2023 年的 3.3.1，与仓库 master 已差三年。
3. **别把 OSM 解析放进运行时**：全球 PBF 是几十 GB 级，必须在离线管线里按区块切好再给 Godot；运行时只读烘焙产物。
