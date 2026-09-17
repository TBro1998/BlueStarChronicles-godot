# 《蓝星纪》技术组件与安装状态

> 引擎基线：Godot **4.7.2-stable**（官方版，Windows / Forward+ / Jolt / D3D12）
> 最后核对：2026-09

---

## 0. 当前状态（已装好，验证状态逐行标注）

| 组件 | 版本 | 落点 | 状态 |
|---|---|---|---|
| Voxel Tools（GDExtension 版） | 1.7，tag `v1.7x` | `addons/zylann.voxel/` | ✅ 已验证 |
| Nakama Godot SDK | master（2026-08） | `addons/com.heroiclabs.nakama/` | ✅ 已验证 |
| Nakama 服务端栈 | Nakama 3.37.0 + Postgres 16.8 | `server/nakama/docker-compose.yml` | ✅ 运行中 |
| Godot MCP Toolkit | 1.0.0 | `addons/godot_mcp_toolkit/` | 已启用（编辑器插件） |
| SimpleGrassTextured | 第三方 | `addons/simplegrasstextured/` | 已启用（编辑器插件） |
| GUT | 9.7.1 | `addons/gut/` | 已安装（手动安装，未纳入复原脚本；headless 执行未验证） |

### 已确定的接入选型（尚未安装验证）

后续区块模拟采用 **GECS + LimboAI + Godot 原生系统** 的混合架构，完整职责与验证要求见 [区块模拟与 AI 架构开发方向](SIMULATION_AI_ARCHITECTURE.md)。配套工具确定采用 GUT、Debug Draw 3D、Phantom Camera 和 GodotSteam，其中 GUT 已安装但尚未验证；下表为其余待接入组件，不属于上表的已安装验证范围，也不在当前安装脚本和自检覆盖范围内。

| 组件 | 计划用途 | 接入前要求 |
|---|---|---|
| [GECS](https://github.com/csprance/gecs) | 居民、任务、库存、生产和单位状态的权威模拟 | 核验许可证、锁定版本、验证引擎兼容性及数百居民负载 |
| [LimboAI](https://github.com/limbonaut/limboai) | 居民与作战单位的个体决策和行为流程 | 核验许可证与分发形态、锁定版本、验证 Windows 开发及 Linux headless 导出 |
| Debug Draw 3D | 路径、感知范围、任务目标与战斗范围的可视化调试 | 验证开发环境绘制、绘制预算及关闭后的开销；专服不依赖绘制 |
| Phantom Camera | 第三人称、殖民地管理、母舰观察镜头的跟随与切换 | 验证镜头切换、目标失效、遮挡处理及客户端导出 |
| GodotSteam | Steam 身份、好友、成就等平台功能 | 核验 SDK 与插件版本、许可证和分发要求，验证身份接入、平台不可用处理及导出 |

接入后再更新安装与复原脚本、自检和本页版本记录。不要将规划状态视为插件已安装或性能已达标，也不要在验证前假定官方导出模板即可覆盖所选分发形态。

### 确定接入插件的开发约束

以下为后续开发要求，尚未实施或验收。所有新增插件接入时记录官方来源、固定版本、许可证、安装目录、启用方式及目标平台支持，并更新安装复原脚本与自检；不依赖浮动分支复现构建。

#### GUT：自动化测试

- 已手动安装到 `addons/gut`（`plugin.cfg` 版本 9.7.1）。来源、许可证与固定版本尚未补记，且该目录不在 `/addons/` 的复原流程内；补齐后再纳入安装与复原脚本。
- 作为 Godot 侧唯一测试框架，不再并行引入其他测试框架；现有 Python 世界数据服务继续使用 pytest。
- 单元测试覆盖任务互斥、库存预订、生产与需求结算；集成测试覆盖 LimboAI 行为打断、目标失效、实体与节点绑定，以及存档恢复和休眠切换。
- 通过项目自己的时钟、导航、查询和命令接口隔离依赖。不要假定框架能直接替换所有 LimboAI 或 Voxel 原生对象；原生扩展交互使用真实场景验证。
- 本地和 CI 均需跑通 headless 测试，验证故意失败的测试产生非零退出码，并保留测试报告；等待异步行为需设超时，避免依赖不可控的真实等待。
- 数百居民负载、40 人同步与跨进程故障恢复仍使用专用 headless 验证程序，测试框架不替代容量测试。面向玩家的发行包排除测试套件及仅测试使用的工具，并验证排除后正常启动。

#### Debug Draw 3D：可视化调试

- 用于显示居民路径、感知和攻击范围、任务目标、预订关系及空间查询结果；它不提供寻路或 AI 决策。
- 通过可关闭的调试适配层读取投影，按类别、实体和距离过滤，限制每帧绘制数量，避免调试开销干扰性能判断。
- headless 模拟不依赖绘制与相机；调试入口在服务器或关闭状态下安全跳过。专服诊断使用日志、指标或显式启用的受控调试数据。
- 发行默认关闭调试绘制；客户端只能显示已获授权的状态，不因调试功能暴露 AOI 外敌方数据。

#### Phantom Camera：客户端镜头

- 用于第三人称跟随、殖民地管理视角及母舰观察视角的镜头组织与过渡；具体操作方式由后续玩法实现确定。
- 项目镜头控制层统一管理模式与目标，避免多个控制器同时写入活动相机。镜头读取实体投影，不回写权威位置或改变模拟结果。
- 验证目标销毁、跨区块切换、UI 输入占用和不同视角切换；体素地形遮挡与碰撞处理需单独验证，不能假定插件自动解决。
- 客户端使用镜头插件；headless 区块服务器不得依赖相机节点、镜头插件初始化或渲染资源。

#### GodotSteam：平台适配

- 通过独立平台适配层提供 Steam 身份、好友、成就等能力，业务规则不直接散布 Steam API 调用。
- Steam 身份凭据由后端验证后绑定到 Nakama 账号及项目内部玩家 ID，不信任客户端自报的 Steam ID。资产、区块归属和战斗结果仍由既定服务器权威管理。
- 不因接入 GodotSteam 自动切换到 Steam P2P 或大厅承载战斗；联网拓扑继续沿用 Nakama、主服务器和区块子服务器方案。
- 验证 Steam 客户端未运行、初始化失败和平台接口不可用时的明确提示与受控失败；本地测试可使用平台替身，不等同于开放绕过认证的正式登录入口。
- Steam 客户端初始化仅发生在需要的平台构建中；普通 Linux headless 区块服务器与 CI 规则测试不依赖 Steam 客户端登录。若后续需要 Steam 专服接口，另行设计和验证。
- App ID、回调处理、原生库及导出模板按所选分发形态验证。平台密钥与发布凭据不进入客户端或版本库；成就以服务器确认的业务进度为依据，Steam 成就状态不作为权威资产账本。

GUT 已安装，后续接入顺序优先为 Debug Draw 3D，再随镜头与平台功能开发接入 Phantom Camera、GodotSteam。三项均为确定选型，顺序仅用于安排实现依赖。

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
- `VoxelGeneratorGraph` / 自定义生成器 —— 消费在线 API 数据经运行时转换后的高度、材质与水体采样；具体接入方式需原型验证，生成器回调不直接发起网络请求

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

## 3. 在线世界数据管线（第一阶段已实现）

**世界地理数据完全通过在线 API 按需获取，服务器在运行时解析并生成体素世界。不做离线烘焙、不构建地图资产包、不批量下载全球 PBF/DEM，也不预生成战略地图瓦片。** 已实现内部数据服务、运行时栅格/OSM 适配、断点续取、不可变快照与 Godot 体素采样模块；启动和实测结果见 [运行指南](WORLD_DATA_RUNTIME.md)。新增受约束的内陆水体求解与独立生成修订，详见 [水体求解](WATER_SOLVER.md)；完整河网/海岸求解、地图 UI、Nakama 路由和正式区块进程仍待接入，本节同时描述目标流程。

体验参考《无感染区》（Infection Free Zone）的真实地点选图：选定现实位置，在线加载该区域，再转为可玩的世界。本方案不对该游戏内部的接口、缓存或生成实现作推断；建筑与道路仍按 README 的规则只贡献资源，不生成实体。

### 3.1 在线数据源与职责

| 数据 | 在线入口 | 运行时用途 |
|---|---|---|
| OSM 矢量要素 | 公共 Overpass API（JSON；全局队列、预算与有界重试） | 按固定网格范围取得地表、水系、建筑、道路、设施与 POI，不请求行政边界 |
| 地形高程 | Mapzen / Tilezen Terrain Tiles（AWS，Terrarium PNG） | 在线按 XYZ 瓦片读取米制高程，生成体素地形骨架 |
| 地表覆盖与基础水体掩码 | ESA WorldCover 2021 v200（AWS COG，HTTP Range API） | 运行时读取原始分类，补足 OSM 缺失区域；海岸细化需几何校验 |
| 战略地图底图 | OpenStreetMap Standard 公共 XYZ 瓦片 API | 客户端按当前视口直连，无需 API key；用于显示与点击选区，不提供地点搜索 |

**具体选型、URL、许可、加载预算及探测结果见 [世界数据源选型](WORLD_DATA_SOURCES.md)。** 首版来源已确定，内部服务与 Godot 采样入口已实现，尚未接入正式玩家流程。战略地图使用 OSM 公共瓦片，遵守署名、缓存与当前视口加载政策。公共 Overpass 定为当前游戏矢量后端，新区块首次取数、同区块任务合并、已生成区块复用快照；不以采购托管端点为前置条件。公共服务无 SLA，低请求量是待监测验证的预期，不是可用性保证。

OSM 不是高程数据源；Overpass 返回的海岸线也不保证是可直接填充的闭合海域。WorldCover 的水体分类不是完整的海洋/湖泊分类，NoData 不能当作海洋。首版只开放有效数据覆盖内的地面区块，极区、纯远洋与无法校验的区域不开放生成。

上海完整区块现已完成在线高程、地表分类与 42 个 OSM 子查询，规范化得到 21,481 个要素，并通过 Godot 内部 HTTP 读取及重启后快照/资源余量恢复验收。公共 Overpass 的历史查询已改为空间候选集优先；首次取数仍耗时较长，不构成生产容量保证。高程适合作为几十米尺度地形骨架，分类适合作为材质与生态基底；水体还需湖面水位、河道拟合、海陆判定及跨区块一致性规则，当前上海原始快照仍阻止直接生成；显式应用用户确认的 [游戏化静态水体修订](GAME_STATIC_WATER.md) 后已通过地形/液体生成采样，玩家准入仍未实现。实测和边界见 [运行指南](WORLD_DATA_RUNTIME.md#验证) 与数据源文档。取消 Geofabrik/PBF 裁剪和本地 DEM 批处理入口；在线 COG 解码是服务端运行时处理，不是离线地图构建。

### 3.2 运行时加载流程

```text
玩家在在线地图上选位置
  → 主服务器解析/登记 BlockId，合并同一区块的并发加载请求
  → 服务端数据适配层按包围盒、精度与数据层请求在线 API
  → 校验完整性与坐标，规范化数据并锁定 DataRevision
  → 区块子服务器在运行时生成地形、水体、材质、植被与资源初值
  → 恢复体素差异、资源余量及其他权威状态
  → 标记区块 ready，下发接入票据与世界版本
```

- 服务端统一管理世界生成数据的地址、凭据、限流、超时、请求去重与缓存。客户端不直接请求权威地理数据；战略底图由客户端直连 `https://tile.openstreetmap.org/{z}/{x}/{y}.png`，按当前视口加载并遵循 HTTP 缓存头，不能解析缓存期限时至少缓存 7 天。不预下载地图包，不接入地点搜索。
- 请求按固定网格和数据层拆成小包围盒，设置单次面积、元素数、响应大小、采样分辨率与并发上限。不查询行政边界，区块使用 `grid-v1` 的固定 0.05° 经纬网格，边界与 BlockId 由坐标直接计算；网格与查询细分是两套尺度。
- OSM 需要完整几何与关系成员；重叠查询按要素类型与 ID 去重，跨边界要素裁剪到区块范围，面积和长度在适当的米制投影中计算。缺失成员、截断响应、无效几何或高程缺失不能当作零值。
- 网络请求异步执行，解析与栅格采样分批处理；体素工作线程只读取准备好的不可变采样数据，不在生成回调或每帧中发 HTTP 请求。
- 高度、材质、水体掩码和植被点集均在运行时生成于内存，不要求 `meta.json`、高度 PNG、PMTiles 等预制地图文件。资源初值由服务器计算，客户端接收服务器认可的世界数据与体素同步结果。
- 加载状态至少区分 `fetching`、`generating`、`ready`、`failed`。新玩家只有在目标区块就绪后才能进入或完成跨区交接；失败时保留原区块权威状态，允许重试或重新选区。

### 3.3 地理数据到玩法的转换

蓝星是 **2177 年的地球**（2077 年灾变 + 100 年）。完整映射见 README 第 2.2.1 节：

```text
产地表：在线高程、海岸线 / 湖泊 / 大河、植被与地表覆盖
换材质：residential/commercial/industrial/farmland → 荒芜地表 + 次生植被
算资源：building 足迹面积 + highway 里程 × 等级权重 + 重工业设施密度
不取数：行政边界；区块按固定经纬网格计算
可选 POI：historic / tourism=attraction
```

建筑、道路和现代设施不生成实体或碰撞；完整在线数据通过校验后，首次初始化区块时计算有限的废墟钢铁储量，系数待平衡。当前实现 `steel-v1-provisional` 使用 `0.02 × 建筑面积 + 0.1 × 加权道路长度 + 0.01 × 工业用地面积`，单位为游戏单位；工业用地面积是第一阶段设施密度项的替代，模型版本写入快照，不作为真实吨位。

```text
steel_total = w1 · building_footprint_area_m2
            + w2 · highway_length_m × class_weight
            + w3 · industrial_facility_density
```

`steel_remaining` 在首次创建时等于 `steel_total`，之后只从权威存档恢复并按采集结算扣减，不能在重新请求 API 或重启区块时重置。城市遗址通过地表材质与次生植被表达；海平面保持数据对应的今日海岸线，不做淹没偏移。

### 3.4 数据修订、缓存与恢复

在线数据会变化，仅靠 BlockId、种子和代码版本无法复现世界。首次成功加载时建立 `DataRevision`，记录每层供应商、查询范围、源版本或获取时间、坐标系、精度、规范化格式版本及内容哈希，并持久化生成所依赖的规范化数据快照。各接口不保证同一时刻的历史视图，修订必须包含所有实际采用的数据层。

- 确定性输入为 `BlockId + DataRevision + seed + generator_version`；坐标转换、要素排序和随机采样规则也要固定。
- 短期请求缓存用于减少重复在线访问，可按供应商规则过期；已登记区块的生成输入快照属于权威恢复数据，不按普通缓存 TTL 淘汰。它在首次在线请求时产生，不是上线前烘焙或随客户端分发的地图包。
- 重启时用锁定快照恢复基础世界，再叠加体素差异、资源余量与居民/建筑等存档。已运行区块不因上游更新而自动重新生成；更换修订须有明确的存档迁移方案。
- 若快照丢失，只能在线重新取得并验证同一修订；不能拿最新响应冒充旧版本。无法恢复时阻止该区块进入并报错。
- 不提供离线选图或离线创建新区块模式；已就绪区块可在上游临时故障时继续权威模拟。账号、路由与存档仍依赖在线游戏服务。

### 3.5 API 故障与验证要求

- 公共 Overpass 的所有区块请求通过全局队列，初始单端点并发 1；每轮最多 4 次尝试、总预算 180 秒，临时错误按 5～60 秒带抖动退避。429 优先遵守 `Retry-After`，超过本轮预算则延后任务；错误查询和 401/403 不自动重试。请求、重试与字节数均计入预算，连续故障触发冷却，不由每个玩家独立重试。
- 必需数据层缺失或校验失败时，区块保持未就绪，不用空地图或随机地形冒充真实世界。可选 POI 失败可省略，但必须记录到修订中，不能事后悄悄改变已有世界。
- 备用服务只能用于尚未锁定修订的新区块；已锁定区块必须验证数据哈希一致。切换服务不能改写既有资源和地形。
- 上线前验证：城市/荒野/海岸区块加载、跨查询边界的去重与裁剪、429/超时/缺失数据、并发去重，以及重启后世界一致且已采资源不恢复。另测首次加载延迟、内存、流量及供应商配额。

### 3.6 版本库与安装边界

世界数据不进入 Git 或 Git LFS，也不新增 `tools/osm_pipeline/` 等离线地图构建步骤。服务端运行时数据快照、请求缓存和玩家存档保存在部署数据目录中，按权威恢复需求备份。客户端导出与服务器部署均不以拉取或生成任何地理区块为前置条件。

Git LFS 继续用于母舰、可复用模型、贴图、音频和原生库等大资产；首次克隆后执行 `git lfs install`。`/addons/` 与 `/.cache/` 已排除。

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
3. **别在体素生成回调中请求 API**：按需异步拉取有界区域，校验并准备内存采样后再生成；区块未就绪不接入玩家，重新加载不能重置资源余量或替换锁定的数据修订。
