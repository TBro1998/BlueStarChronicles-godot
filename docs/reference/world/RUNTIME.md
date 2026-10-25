# 世界数据服务：运行与验证

当前服务运行时使用离线 OSM 区块文件；高程和 WorldCover 仍在线。导入步骤见 [OSM 离线区块数据](OFFLINE_OSM.md)。下述 Overpass 查询与预算机制仅属于保留的历史工具路径，正式服务入口不使用。

目标链路：**在线生成输入 → 不可变快照 → Godot 地理采样 → 1 m 体素地形 + 独立水面**。内部数据服务、快照、采样、体素地形与会话接入已实现；正式网络同步与玩家准入仍待实现，详见 [体素世界](VOXEL_WORLD.md) 与 [地形方案](TERRAIN3D.md)（后者是已取代的 Terrain3D 设计，仍用于预览场景）。服务仅供主服务器/区块子服务器使用，不是面向玩家的公开 HTTP API。

## 已实现

- `grid-v1` 固定 0.1° 网格、半开边界、日界线归一化和覆盖校验，不查询行政边界。
- 单进程、单工作线程统一取数，同区块并发合并，最多 32 个排队/运行任务；进程锁避免同一数据目录启动两个服务。
- 公共 Overpass 初始拆为 36 个小 bbox，先物化空间候选集，再匹配所需标签并返回完整几何。首次响应锁定历史查询时间，后续请求保持一致；校验响应 remark、缺失成员和版本冲突。
- 查询声明 60 秒、64 MiB，HTTP socket 超时 75 秒，每轮重试预算 180 秒。网络 socket 超时不等于严格的总墙钟时间上限。
- 超时、内存不足或超大响应触发有界四分，最多 2 层、144 个叶查询；任务进度持久化，失败不提交部分快照。
- 429/临时故障有界退避，默认每日预算 1,000 次/100 MB；单次响应上限 8 MB。未知接收量保留流量预留。
- 栅格与 OSM 成功子查询写入 SQLite 暂存，可在重试或重启后续取，不覆盖锁定快照。
- Copernicus GLO-30 整幅 GeoTIFF 下载并缓存在 `tiles/`（部署中为独立卷 `world-tiles` 挂到 `/state/tiles`），从本地文件读取窗口、跨产品双线性采样，输出 257 × 257 高度节点；唯一高程入口，无其他来源回退。已有快照不重写，未完成任务会重新获取旧高程。
- WorldCover 2021 v200 在线 COG 解码，输出 600 × 600 原始分类数组；检查 HTTP 206、Content-Range、ETag，每文件最多 512 次 Range 请求、32 MB，拒绝整文件读取、NoData 和未知分类。
- OSM 几何裁剪、米制足迹面积与道路长度、暂定钢铁初值。点位建筑不推算面积，工业项暂用面积代替设施密度，系数待平衡。
- SQLite 原子提交 SHA-256 快照，资源余量单独保存；读取校验哈希，资源扣减有原子余额检查，不开放任意扣减 HTTP 接口。
- Godot 内部 HTTP 客户端、原始高度/分类采样、修整后的河床/湖底及独立水体修订读取。水体支持范围见 [水体求解](WATER.md#strict-water)。

## 启动

从项目根目录执行，推荐 Python 3.11+ 虚拟环境：

```bash
python -m venv .venv
# Windows Git Bash；Linux 使用 source .venv/bin/activate
source .venv/Scripts/activate
python -m pip install -r server/world_data/requirements.txt
python -m pip install -r tools/requirements-osm.txt
```

复制并编辑服务配置文件（不要提交真实令牌）：

```bash
mkdir -p .cache/world-data
cp server/world_data/config.example.json .cache/world-data/config.json
```

将 `.cache/world-data/config.json` 中的 `token` 替换为至少 24 个字符的随机令牌，将 `user_agent` 中的联系地址替换为真实信息，然后启动：

```bash
python -m server.world_data --config .cache/world-data/config.json --host 127.0.0.1 --port 8765
```

配置文件字段：`token`（至少 24 个字符）、`user_agent`、`proxy_mode`（`system` 或 `direct`）和 `osm_directory`（默认 `server/data/osm`）。运行时 OSM 只读取离线文件，不再使用 `overpass_endpoint`。先按 [OSM 离线区块数据](OFFLINE_OSM.md) 导入 PBF。配置默认路径为 `.cache/world-data/config.json`，可用 `--config` 指定。

默认数据库为 `.cache/world-data/world.sqlite3`。部署用 `--data-dir` 指向独立持久卷并备份，所有区块进程共享一个数据服务实例和预算。运行时存档不随客户端导出。

此宿主机入口仅运行内部 API，不再启动非生产世界预览网关。正式游戏经 `127.0.0.1:8769` 准入服务调用 Docker 内部 `world-data:8766`，不直连宿主机 8766。

HTTP 默认只监听 loopback，所有路由要求 `Authorization: Bearer ...`。独立部署使用可信私网及 TLS 反向代理。Nakama 会话到创建区块权限的映射尚未实现，因此不能直接向玩家开放内部服务。

## 内部接口

| 请求 | 行为 |
|---|---|
| `GET /health` | 检查服务进程，不表示上游可达 |
| `POST /v1/blocks`，JSON：`{"longitude":121.4737,"latitude":31.2304}` | 计算网格、提交或复用任务，返回 202 与 BlockId |
| `GET /v1/blocks/grid-v1/{column}/{row}` | 返回 `missing / queued / fetching / deferred / failed / data_ready` |
| `GET /v1/blocks/grid-v1/{column}/{row}/snapshot` | 返回 revision、snapshot 与 steel_remaining；未锁定返回 404 |
| `GET /v1/water/{revision}` | 读取指定水体修订与诊断，不隐式求解或修改源快照 |

`fetching` 返回 `phase`（terrain / landcover / osm / normalizing）和 `completed / total`，轮询内部状态不产生新的上游地理请求。

`data_ready` 仅表示输入已锁定。快照当前 `playable=false`；正式入场须等待区块生成、权威状态恢复、碰撞/导航就绪及票据发放。

失败任务不会无限后台重试。调用方等待 `retry_at` 后明确重新提交，服务继续检查端点冷却及每日预算。重启后任务可能显示 `missing`，成功暂存仍可续取。

## Godot 接入

内部客户端为 `scripts/world/world_data_client.gd`，读取 `BSC_WORLD_TOKEN` 与可选 `BSC_WORLD_URL`（默认 `http://127.0.0.1:8765`），不注册为玩家端 autoload。

接入流程（前四步已有实现；第 5 步权威差异与准入待实现）：

1. 创建内部客户端，`request_block()` 后轮询 `block_status()`。
2. `snapshot()` 取得锁定快照，用 `WorldSamples.configure()` 校验；有水体时显式加载并校验指定水体修订。
3. 以 `ground_at()` 生成固定间距高度格网，以分类生成材质控制数据；`height_at()` 保留为原始高程查询。
4. 客户端创建 `VoxelWorldNode`（渲染 + 体素碰撞）和独立水面；服务器用同一生成器与同一份体素存档做权威，
   不再另建高度图碰撞。体素数据只在 `VoxelViewer` 半径内存在，两端各自维护自己的观察者。
5. 恢复 `TerrainRevision`、地形补丁、建造实体和资源余量，更新碰撞/导航后才允许玩家进入。

世界 payload 另带只用于显示的 `surroundings`：区块高程网格向外延伸 2 km 的真实高程与地表分类，不属于锁定快照、
不参与碰撞和准入，生成失败时为 `null`。客户端用它画区块外的远景，见 [体素世界 · 远景地形](VOXEL_WORLD.md#远景地形与区块外圈2026-10-25)。

本地 X 向东、Z 向南、Y 为米制高程，采用区块中心纬度的局部等距圆柱近似；源数据修订使用 EPSG:4326。高度和分类使用各自固定的重采样规则，边缘补齐不得扩大渲染、碰撞和准入边界。工作线程只读准备好的采样数据，不能重新配置共享采样对象或在地形回调中请求网络。

## 验证

不访问公共 API 的 Python 回归入口：

```bash
python -m unittest discover -s tests -v
```

显式在线数据探测（高程和分类读取完整区块，OSM 约 110 m 小窗口，不创建完整区块快照）：

```bash
python -m server.world_data.probe --longitude 121.4737 --latitude 31.2304
```

上海区块为 `grid-v1/3014/1212`。当前锁定数据（源 revision `618cc8539bd72c3154b0184b9f236b87ce4d3f14bdf6550fda354ba9f0580309`，48,670 个规范化要素，钢铁初值 305,464.629 游戏单位）对应改为 0.1° 之后的区块，快照为 66,049 个高度样本、360,000 个分类样本；此前 `787b8f4a…` / 21,481 个要素的 0.05° 旧区块数据已失效，不再作为回归输入。固定水体输入与预览验收范围见 [上海 Terrain3D 预览](SHANGHAI_PREVIEW.md)。这些数据不证明 Terrain3D 接入完成。

Godot 验证入口已接入：

```bash
godot --headless --path . --script res://tools/verify_world_data.gd
python tools/verify_world_bridge.py --godot /path/to/godot
# 有图形设备时运行，比较实际 Terrain3D 与原生高度场碰撞
godot --path . --script res://tools/verify_terrain_render.gd
```

CPU/Jolt 检查覆盖源采样、region 接缝、负高程、填充空洞、确定性重建、湿区裁剪及岛屿。HTTP 联调使用本地夹具覆盖六条路径，不访问公共地理 API。在线完整区块验收工具的生成结果标识为 `heightfield_sample_generated`；数据阻塞仍为 `data_ready_generation_blocked`，均不等于游戏准入。地形修改日志与实体恢复尚未实现。

## 当前限制与后续接入

- 水体分严格模式与显式 [游戏化静态模式](WATER.md#game-static-water)。上海严格模式仍被阻止；静态模式已解得 82 个水体、导出 76 个水域检查分组，不代表真实水文或游戏准入完成。
- [地图选取 UI](../../features/CONTROLS_ENTRY.md#map-selection) 是正式主场景，经殖民地菜单进入联网区块；非生产地形预览入口已移除。
- Nakama 区块登记/权限与票据、ENet、地形/实体同步和权威差异恢复尚待接入。
- 嵌套 multipolygon、无效几何和缺失成员明确失败；复杂跨区块水体与海陆拓扑仍需完善。
- 尚无跨区块共享请求缓存和任务历史清理；不同区块可能重复读取同一瓦片，上线优化需按测量决定。
- 正式部署需固定平台和依赖锁文件；安装与部署不以预先获取任何地理区块为前置条件。
