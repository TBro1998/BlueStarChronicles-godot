# 在线世界数据服务：运行与验证

这是第一阶段可运行实现：**在线生成输入 → 不可变快照 → Godot 采样 → Voxel Tools 体素块**。它是主服务器/区块子服务器使用的内部服务，不是面向玩家的公开 HTTP API，也不是离线地图构建工具。

## 已实现

- `grid-v1` 固定 0.05° 网格、半开边界、日界线归一化和覆盖校验，不查询行政边界。
- 单进程、单工作线程统一取数，同区块并发合并，最多 32 个排队/运行任务；进程锁避免同一数据目录启动两个服务。
- 公共 Overpass：每个区块初始拆为 36 个小 bbox，先物化 bbox 内的候选集合，再在集合内一次匹配所需标签，仅输出节点、way 与 multipolygon 面关系。避免逐标签组合查询在历史数据上耗时；不输出生成器不使用的 route/site 大关系。首次响应锁定历史查询时间，后续查询使用相同时间；校验完整几何、版本冲突和响应 `remark`。查询声明 60 秒、64 MiB，HTTP socket 超时 75 秒，每轮重试预算 180 秒（同步 urllib 的 socket timeout 不等于严格总墙钟时间上限）。
- 上游返回超时、内存不足 remark 或响应超大时丢弃部分输出，将 bbox 四分，最多 2 层且最多 144 个叶查询；子任务及完成进度持久化。网络重试仍计入预算，超过细分上限明确失败。
- 429 / 临时故障有界退避、持久化冷却与每日预算。默认 1,000 次/100 MB；单次响应上限 8 MB。未知接收量的网络失败保留保守流量预留，因此连续故障可能比正常使用更早耗尽预算。
- 成功的栅格和 OSM 子查询写入 SQLite 暂存；明确重试或重启后再次提交区块时，从已完成步骤续取，不覆盖已锁定快照。
- Mapzen z=12 在线 PNG 解码、解码后双线性采样、跨瓦片采样、257 × 257 高度节点数组。
- WorldCover 2021 v200 在线 COG 解码、600 × 600 原始分类数组；严格 HTTP 206、Content-Range、ETag 检查。每文件最多 512 次 Range 请求、32 MB，拒绝整文件读取；0 和未知分类视为错误。
- OSM 几何裁剪、米制足迹面积与道路长度、暂定钢铁初值。仅点位的建筑合法保留，但不推算面积或钢铁；未闭合建筑轮廓仍拒绝。钢铁单位为游戏单位，系数仍待平衡；工业项当前使用面积而非设施密度。
- SQLite 原子提交 SHA-256 快照，资源余量单独保存。读取时验证快照哈希；资源扣减函数具有原子余额检查，不向 HTTP 客户端开放任意扣减接口。
- Godot 内部 HTTP 客户端、验证后的采样对象，以及无网络/磁盘访问的 `VoxelGeneratorScript`。SDF 用于固体地形，分类保存在 `CHANNEL_DATA5`；显式应用已解决水体后，河床进入地形采样、液体 SDF 保存于 `CHANNEL_DATA6`，并提供独立水面生成器。尚未映射到正式渲染材质或植被实例，水体接入与限制见 [水体求解](WATER_SOLVER.md)。

## 启动

从项目根目录执行，推荐 Python 3.11+ 的虚拟环境：

```bash
python -m venv .venv
# Windows Git Bash：
source .venv/Scripts/activate
# Linux：source .venv/bin/activate
python -m pip install -r server/world_data/requirements.txt

# 在环境中设置自己的内部服务令牌与真实联系信息，勿提交至 Git。
export BSC_WORLD_TOKEN='<至少24字符的内部随机令牌>'
export BSC_WORLD_USER_AGENT='BlueStarChronicles/0.1 (https://your-project.example/contact)'
python -m server.world_data --host 127.0.0.1 --port 8765
```

令牌应使用密码学随机值，例如通过 `python -c "import secrets; print(secrets.token_urlsafe(32))"` 生成。示例中的联系地址必须换成自己的真实地址。

出站网络通过 `BSC_WORLD_PROXY_MODE` 显式选择：

- `system`（默认）：保留 Python 的环境变量/系统代理发现行为。
- `direct`：使用 `ProxyHandler({})` 直接访问上游，不读取系统代理；**仍启用 TLS 证书与主机名校验**。

本机排查发现 Windows 注册表配置了代理（即使 shell 中未设置 `HTTPS_PROXY`，Python 仍会使用它）。同一 Overpass 请求经系统代理出现 TLS EOF，直连返回 200；因此本机运行服务或在线验证时使用：

```bash
export BSC_WORLD_PROXY_MODE=direct
```

这不会修改操作系统代理，也不会遇到网络错误时偷偷切换连接方式。部署环境按实际网络条件选择；代理地址和凭据不写入日志。

默认数据库：`.cache/world-data/world.sqlite3`。部署时用 `--data-dir` 指向独立持久卷并备份；它是运行时存档，不随客户端导出。**所有区块子服务器共享同一个数据服务实例与存储目录**，不能各自启动一份来倍增公共接口负载。

HTTP 默认仅监听 loopback，所有路由都要求 `Authorization: Bearer ...`。若部署在独立机器，放在可信私网及 TLS 反向代理之后；不要把内部令牌打进玩家客户端。当前没有实现 Nakama 会话到创建区块权限的映射，因此服务不可直接暴露给玩家。

## 内部接口

| 请求 | 行为 |
|---|---|
| `GET /health` | 检查服务进程；不宣称上游可达 |
| `POST /v1/blocks`，JSON：`{"longitude":121.4737,"latitude":31.2304}` | 计算网格、提交或复用任务，返回 202 与 BlockId |
| `GET /v1/blocks/grid-v1/{column}/{row}` | 返回 `missing / queued / fetching / deferred / failed / data_ready` |
| `GET /v1/blocks/grid-v1/{column}/{row}/snapshot` | 返回 revision、snapshot 与当前 steel_remaining；未锁定返回 404 |
| `GET /v1/water/{revision}` | 读取显式水体生成修订及诊断；不隐式求解、不修改源快照 |

`fetching` 状态还返回 `phase`（terrain / landcover / osm / normalizing）及 `completed / total`，Godot 验证入口仅在进度改变时打印。轮询只访问内部服务，不产生新的上游地理查询。

`data_ready` **只表示生成输入已锁定**，不等于玩家可以进入。所有快照当前 `playable=false`；正式入场仍需要区块进程生成、恢复权威存档并发放票据。

失败任务不会在后台无限重试。外层需要等待 `retry_at` 后明确重新提交；服务端还会检查持久化端点冷却和每日预算。中途进程重启后任务状态可能显示 `missing`，但暂存步骤仍存在，再提交即可续取。

## Godot 接入

内部客户端：`scripts/world/world_data_client.gd`，通过环境读取 `BSC_WORLD_TOKEN` 与可选 `BSC_WORLD_URL`（默认 `http://127.0.0.1:8765`）。不注册为玩家端 autoload。

加载过程：创建客户端 → `request_block()` → 轮询 `block_status()` → `snapshot()` → `WorldSamples.configure()` → `GeographicVoxelGenerator.configure()` → 交给区块 `VoxelLodTerrain`。

当前可用的入口是 headless 验证脚本：

```bash
# 仅检查内部服务，不调用外部地理 API：
godot --headless --path . --script res://tools/verify_world_data_live.gd

# 显式提交真实区块获取；可能触发36个或更多（含重试）Overpass请求：
godot --headless --path . --script res://tools/verify_world_data_live.gd -- --longitude 121.4737 --latitude 31.2304
```

Godot 本地 X 向东、Z 向南、Y 为米制高程，采用区块中心纬度的局部等距圆柱近似。数据源修订仍使用 EPSG:4326，资源面积用服务端局部米制投影计算。接入真实 terrain 节点时必须设置区块边界；边缘采样钳制仅为 mesher 邻域服务，不能无限扩展整个世界。生成器实例及其采样对象在工作线程使用期间不得重新配置。

## 验证

不访问公共 API 的测试：

```bash
python -m unittest discover -s tests -v
godot --headless --path . --script res://tools/verify_world_data.gd
python tools/verify_world_bridge.py --godot /path/to/godot
```

第三条启动临时本地 HTTP 服务，让真实 Godot 读取测试快照：无水体问题时生成 16 × 16 × 16 体素块并逐值验证 SDF 与分类；有未解决水体时确认生成器返回 `ERR_UNAVAILABLE`。测试夹具不会作为真实世界发布或在取数失败时使用。

显式在线探测（高程、分类读取完整区块，OSM 仅约 110 m 小窗口，不创建完整区块快照）：

```bash
python -m server.world_data.probe --longitude 121.4737 --latitude 31.2304
```

完整真实区块验证（启动本地内部服务，Godot 提交/轮询/读取真实快照，再验证恢复不请求上游）：

```bash
python tools/verify_world_online.py --godot /path/to/godot --longitude 121.4737 --latitude 31.2304
```

默认保留数据在 `.cache/world-online-validation/`；成功步骤可续取，已经完成的区块只读取锁定快照。完整验收工具默认让 Godot 等待 3,600 秒，可用 `--wait-seconds` 设置 1～7,200 秒；这只是客户端等待期限，不提高上游预算。客户端超时不取消服务端任务，工具退出清理时仍会等待工作线程结束。该命令可能产生 36 次或更多 Overpass 请求，不放进默认自动测试。含未解决水体的区块验证到数据加载与生成器明确拒绝生成，不冒充已经生成可玩世界。报告用 `acceptance=data_ready_generation_blocked` 或 `voxel_sample_generated` 区分两种结果，`restart_verified=true` 表示新建 Store/Pipeline 后恢复的快照和余量一致且未请求上游；两种验收结果都不代表游戏准入已实现。

本次验证结果：

- 30 项 Python 测试通过：网格边界、历史查询、空间候选集优先、旧暂存与细分上限处续取、共享边闭合外环与分段环解析、自交/缺口拒绝、几何去重、NoData/Range、退避、冷却、持久化预算、断点续取、快照不覆盖、余额不重置、鉴权、进程锁、显式代理模式，以及验收失败/超时报告、等待期限和恢复结果。
- Godot 采样与真实 VoxelBuffer 测试 11 项通过；HTTP → Godot → 体素逐值校验，以及水体输入拒绝生成两条联调路径通过。
- 上海区块高程：4 张瓦片，66,049 个样本，本次约 9.2 秒。
- 上海区块分类：360,000 个样本，9 次 Range，589,824 字节，本次约 16.1 秒。
- 公共 Overpass 的 TLS EOF 已定位为本机系统代理路径问题；直连模式的小窗口查询返回 51 个有效要素，完成几何与资源统计。
- 上海完整区块 `grid-v1/6029/2424` 已通过真实数据验收：42 个成功 OSM 子查询（沿用此前两次细分形成的任务）、21,481 个规范化要素、66,049 个高程样本、360,000 个分类样本，钢铁初值为 187,526.011 游戏单位。快照于 `2026-09-17T04:16:32Z` 提交，revision 为 `787b8f4a17d0a2bdce274d590e260aefd8a546e7fc1d9b376c4f264c8c60f5b5`。
- 修复了两个实际阻塞：历史标签组合查询在约 200 m 窗口仍超时，改为空间候选集优先后成功；关系 `12967274` 的两个已闭合建筑外环共享边，旧拼环算法误报缺口，现先独立校验闭合环再合并，真正自交与不闭合环仍拒绝。未重置暂存、历史时间、限流或每日预算。
- 此次续取超过旧客户端的 30 分钟等待上限：旧客户端在 37/42 时退出，后台继续完成 42/42。修复关系解析后，Godot 经内部 HTTP 提交并读取完整快照的验收耗时 7.00 秒；随后另起服务进程复验耗时 3.01 秒，快照与资源余量不变，Overpass 请求/字节账本未增加。后两个耗时分别为已取齐数据的规范化提交和快照复用，**不是首次在线取数延迟**。
- 最终报告 `.cache/world-online-validation/report.json`：`state=data_ready`、`godot_exit_code=0`、`restart_verified=true`、`snapshot_reused=true`、`acceptance=data_ready_generation_blocked`。另保留 `report-snapshot-commit.json` 和 `report-initial-wait-timeout.json`。上海包含未解决水体，真实 Godot 已确认生成器返回 `ERR_UNAVAILABLE`，`playable=false`；通过的是完整数据获取、读取与恢复链路，不是可玩水体世界验收。

## 当前限制与后续接入

- **水体求解已有受约束的内陆第一版，完整水系尚未完成。** 支持闭合湖泊、独立河段、共享参数和独立水体生成修订；海岸/潮汐、复杂河网、未知水体类型及未解释的永久水体仍明确阻止。上海整块水体验收仍未通过，详见 [水体求解](WATER_SOLVER.md)。旧快照不改写，需显式应用同一 base revision 且 `ready=true` 的水体结果才能解除旧占位阻塞。
- 尚未建立战略地图场景、公共瓦片缓存与点击选区 UI；也没有自动设置项目主场景。
- 尚未接入 Nakama 区块登记/权限与票据、ENet、多人体素同步及体素差异恢复；当前提供服务与生成器接入模块及测试入口。
- OSM 关系成员缺失、嵌套 multipolygon、无效几何会明确失败；不会猜测补闭合。超时/内存不足/超大响应已有有界细分；嵌套关系解析和跨区块共享水体求解仍待实现。
- 暂存成功子查询可恢复，尚无跨区块共享请求缓存或任务历史清理。不同区块仍可能读取同一瓦片；上线负载优化需测量后实施。
- 依赖版本使用兼容范围；正式部署还应固定平台与依赖锁文件。服务部署不依赖获取任何地理数据。
