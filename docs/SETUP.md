# 《蓝星纪》技术组件与安装状态

> 引擎基线：Godot **4.7.2-stable**（官方版，Windows / Forward+ / Jolt / D3D12）
> 最后核对：2026-09

---

## 0. 当前状态（已装好并验证通过）

| 组件 | 版本 | 落点 | 状态 |
|---|---|---|---|
| Voxel Tools（GDExtension 版） | 1.7，tag `v1.7x` | `addons/zylann.voxel/` | ✅ 已验证 |
| Nakama Godot SDK | master（2026-08） | `addons/com.heroiclabs.nakama/` | ✅ 已验证 |
| Nakama 服务端栈 | Nakama 3.37.0 + Postgres 16.8 | `server/nakama/docker-compose.yml` | ✅ 运行中 |
| Godot MCP Toolkit | 1.0.0 | `addons/godot_mcp_toolkit/` | 已启用（编辑器插件） |
| SimpleGrassTextured | 第三方 | `addons/simplegrasstextured/` | 已启用（编辑器插件） |

### 复现与自检

`/addons/` 已在 `.gitignore` 中排除，插件不进版本库，靠脚本复原：

```bash
bash tools/install_addons.sh            # 只装缺失的
bash tools/install_addons.sh --force    # 全部重装
# 网络受限时可指定镜像：
BSC_GH_PROXY=https://gh-proxy.com bash tools/install_addons.sh --force
```

三条自检命令（都应通过）：

```bash
docker compose -f server/nakama/docker-compose.yml up -d
godot --headless --path . --script res://tools/verify_setup.gd
godot --headless --path . --script res://tools/verify_nakama_live.gd
```

- `verify_setup.gd` —— 引擎设置 + 11 个体素类注册 + Nakama SDK 可加载 + autoload 注册
- `verify_nakama_live.gd` —— 真实跑通：设备认证 → WebSocket → Storage 写入/回读

---

## 1. Voxel Tools（Voxel Tools GDExtension 1.7）

| 项 | 值 |
|---|---|
| 获取 | tag `v1.7x` 的 `GodotVoxelExtension.zip`（约 54 MB，解压后 128 MB） |
| 兼容 | 要求 Godot 4.5+；`voxel.gdextension` 里 `compatibility_minimum = "4.4.1"` ✅ |
| 安装 | **解压到项目根**，落地为 `addons/zylann.voxel/`（条目已含 `addons/` 前缀，不要再剥一层目录） |
| 文档 | <https://voxel-tools.readthedocs.io/en/latest/getting_the_module/> |

直接命中本项目需求的现成能力：

- `VoxelTerrain` / `VoxelLodTerrain` —— 区块分页、流式加载、LOD、无限地形
- `VoxelTool` —— 运行时挖掘 / 建造 / 爆破，正是 PvP 战场改造所需
- 体素数据用 **8/16-bit 多通道**，可承载材质、血量、归属、湿度等领域数据
- `VoxelInstancer` —— 植被、岩石、遗迹装饰的批量实例化
- `VoxelAStarGrid3D` —— 体素世界内的**寻路**，地球居民 NPC / 商队 AI 直接可用（不需要额外导航插件）
- `VoxelStreamRegionFiles` / `VoxelStreamSQLite` —— **区块差异持久化**，区块子服务器重启后可恢复
- `VoxelTerrainMultiplayerSynchronizer` —— 官方提供的多人体素同步节点
- `VoxelGeneratorGraph` —— 可视化地形生成图，可把 OSM 烘焙数据接进生成管线

注意事项：

1. **GDExtension 版不含 FastNoise2**（Module 版才有）。噪声一律用 Godot 内置 `FastNoiseLite` / 体素自带的 `ZN_FastNoiseLite`。
2. 导出时把 `addons/zylann.voxel/editor` 加进导出排除列表，否则编辑器图标会被打进包里。
3. 提供平台：Windows x86_64、Linux x86_64、macOS universal、iOS arm64、Android x86_64/arm64。**Linux x86_64 覆盖以后的区块子服务器部署**，且官方 export template 直接可用（GDExtension 无需自编译引擎）。

> **备选：Module 版**（tag `v1.7`，`godot.windows.editor.x86_64.exe.zip`，对应 Godot 4.7.2 custom build）
> 优点：含 FastNoise2、Tracy 性能剖析构建、`double` 大世界坐标构建、测试更充分。
> 代价：必须用它的自定义编辑器 + 自定义导出模板；且**绝对不能与 GDExtension 版同时存在于一个项目**（类名冲突）。
> 建议：先用 GDExtension 起步；等到明确需要 FastNoise2 或 double 精度，或要长期锁定引擎版本时，再整体切到 Module 版。

---

## 2. Nakama

### 2.1 Godot 客户端 SDK

| 项 | 值 |
|---|---|
| 来源 | <https://github.com/heroiclabs/nakama-godot> master 分支（仓库仍在维护，最后推送 2026-08） |
| 形态 | **纯 GDScript**，落地 `addons/com.heroiclabs.nakama/` |
| 关键文件 | `Nakama.gd`、`client/NakamaClient.gd`、`socket/NakamaSocket.gd`、`utils/NakamaMultiplayerPeer.gd`、`utils/NakamaMultiplayerBridge.gd` |
| autoload | 已在 `project.godot` 注册：`Nakama="*res://addons/com.heroiclabs.nakama/Nakama.gd"` |

- ≠ 用 Asset Library 里的 `Nakama Godot 4 client v3.3.1`：那是 2023 年的版本，落后 master 三年。
- 因为是 GDScript 而非原生扩展，**没有引擎版本兼容风险**，客户端与 headless 区块服务器共用同一份。
- `NakamaMultiplayerPeer` / `NakamaMultiplayerBridge` 可以把 Godot 高层多人 API 直接架在 Nakama 上 —— 但本项目**不用**它跑区块内战斗（见 2.2 的职责边界），它只适合小房间与大厅。

### 2.2 服务端

```bash
docker compose -f server/nakama/docker-compose.yml up -d    # 起
docker compose -f server/nakama/docker-compose.yml logs -f nakama
docker compose -f server/nakama/docker-compose.yml down      # 停
```

| 端口 | 用途 |
|---|---|
| 7350 | HTTP + WebSocket，Godot 客户端连这里 |
| 7351 | 控制台 UI：<http://127.0.0.1:7351>（默认 `admin` / `password`） |
| 7349 | gRPC API |
| 7348 | 控制台 gRPC（未对外暴露） |

配置：`server/nakama/data/local.yml` 挂到容器 `/nakama/local.yml`（Nakama 从工作目录读它）；运行时模块目录 `server/nakama/data/modules/` 挂到 `/nakama/data/modules`，以后放匹配与区块调度逻辑。

**职责边界**（对齐 README 第 2 章）：

- **走 Nakama**：账号认证、会话、匹配、大厅、好友/群组、存储（势力、角色、区块注册表快照）、排行榜、通知
- **不走 Nakama**：40 人区块内的实时 PvP 与体素同步。匹配成功后由 Nakama 下发目标区块子服务器的地址与票据，客户端用 **Godot 高层多人 API（ENet）直连区块子服务器**，服务器权威、客户端只提交输入

**踩过的坑**：写 Storage 做版本控制时，`version` 传 `""` 表示不做校验；传 `"*"` 会被 Nakama 3.37 判定 `Storage write rejected - version check failed`。

---

## 3. 还没做：OSM 数据管线（必须自建）

**结论：Godot 官方 Asset Library 里没有任何可用的 OSM 插件**（检索 `osm`/`gis` 均为空或无关）。要“公开全球 OSM 作为大地图”，正确做法是**离线烘焙 + 运行时只读**，不要在 Godot 里解析 XML。

数据源：

- 矢量：Geofabrik 分洲 / 分国 `.osm.pbf` 裁剪；或 Overpass API 按区块拉取
- 高程：Copernicus DEM GLO-30（全球 30 m，推荐）或 SRTM 1/3 arc-second
- 边界：OSM `boundary=administrative` 关系（按 `admin_level` 取国家/省/市/县/乡），用作区块切分依据

离线工具（Python，放 `tools/osm_pipeline/`，不进 Godot 项目）：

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

### 大文件走 Git LFS

`.gitattributes` 已配好 LFS 规则（地形、DEM、PBF、瓦片、GeoJSON、GLB、贴图、音频、原生库、`.vox`/`.sqlite` 存档）。新机器上第一次克隆后跑一次：

```bash
git lfs install
```

`/addons/` 与 `/.cache/` 已排除，插件不占版本库空间。

---

## 4. 推荐（按需再加，别一开始就全上）

| 组件 | 版本 | 什么时候需要 |
|---|---|---|
| **LimboAI** <br>`limbonaut/limboai` | v1.8.1（Asset Library，Godot 4.6+） | 地球居民 NPC、守卫、巡逻队、商队的行为树 / 状态机。区块内 NPC 超过几十个就该上 |
| **netfox** <br>`foxssake/netfox` | v1.35.3 | 客户端预测与回滚。若先用“服务器权威 + 插值”够用，可以晚点上 |
| **godot-sqlite** <br>`2shady4u/godot-sqlite` | v4.9 | 自建玩家/势力账本时才需要。**区块体素持久化已被 `VoxelStreamSQLite` 覆盖，不要重复装** |
| **Tracy profiler** | 随 Voxel Tools Module 版（tracy 构建） | 体素性能剖析。用 GDExtension 版时暂时没有 |
| **GDScript Protobuf** <br>Asset Library `lx_lixi` | v2.0.0 | 只有当 Nakama 运行时（Go/Lua/TS）与 Godot 之间需要强 schema 消息时才用。否则 JSON + `PackedByteArray` 足够 |

---

## 5. 已经具备，无需安装

| 能力 | 状态 |
|---|---|
| Jolt Physics | ✅ `project.godot` 已启用（Godot 4.4+ 内置） |
| ENet / 高层多人 API / `MultiplayerSynchronizer` | ✅ 引擎内置 |
| 3D 导航（`NavigationServer3D` + `VoxelAStarGrid3D`） | ✅ 内置 + 体素扩展自带 |
| headless 专用服务器 | ✅ 官方 export template 即可；GDExtension 版无需自定义模板 |
| Forward+ 渲染器（体素 GPU compute 特性所需） | ✅ 已配置 |

---

## 6. 三个容易踩的坑

1. **Module 版与 GDExtension 版不能共存**：同一项目里同时存在会类名冲突。切换时必须换回官方引擎（或纯 module 引擎）并清理 `addons/zylann.voxel/`。
2. **Nakama SDK 不要用 Asset Library 的版本**：那里是 2023 年的 3.3.1。
3. **别把 OSM 解析放进运行时**：全球 PBF 是几十 GB 级，必须在离线管线里按区块切好再给 Godot；运行时只读烘焙产物。
