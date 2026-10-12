# 俯视操控、地图选择与正常入口（M1）

> **状态：已完成。** 操作键位与镜头参数以“操作与镜头（现行）”一节为准；其后带日期的验收记录保留当时的范围与失败。装备、背包、据点核心等现行玩法见 [装备、背包与采集](EQUIPMENT.md) 与 [星舰、据点与远征](CAMPAIGN.md)。

## 操作与镜头（现行）

正常入口 `map_selection → lifecycle_session`。`scripts/player/top_down_controller.gd` 是唯一的镜头写入者（未接入 Phantom Camera）；网络上只传原有 direction、jump、command_tick，预测与校正协议不变。

**地图区块没有登记机制。** 区块不设归属，也不存在需要先完成的“登记”手续：角色到达区块即可进入。跨区块不是走到边界触发，而是在现场按 **M** 打开战略地图、选择目的地区块并二次确认后交接前往。

| 操作 | 按键 |
|---|---|
| 行动／建造／管理 | F1 / F2 / F3，或模式按钮（数字键用于装备快捷栏） |
| 背包／装备 | B；0–9 切换装备，见 [装备](EQUIPMENT.md) |
| 移动、跳跃 | WASD（相对镜头方向）、Space |
| 跨区块出发 | 现场 **M** 打开战略地图，选目标区块后按确认出发 |
| 旋转、缩放 | Q/E 每次 15°，或按住中键横向拖动；滚轮 |
| 建造／管理镜头平移 | 方向键；Home 清除偏移并停止观察居民 |
| 预览旋转、取消 | R 每次 90°；右键或 Esc 回到行动 |

| 参数 | 值 |
|---|---|
| 俯角／FOV | 默认 −55°，鼠标不能改成平视；FOV 50° |
| 观察距离 | 默认 28m，范围 20–100m，装备侦察头部后上限 200m（[部位组装](EQUIPMENT.md#assembly)） |
| 平移 | 以本地玩家为中心、水平半径 24m，12m/s；返回行动归零，不写角色坐标 |
| 净空 | 镜头中心及周围 1m 共九点查询静态碰撞，保持 ≥2m，只向上修正；near 0.2m、far 1200m（兼作查询预算） |
| 遮挡 | `camera_occluder` 网格复制独立材质，alpha ×0.2，遮挡结束恢复，两渲染器通用；另有仅本地可见的定位标记兜底 |
| 预览坡度 | 中心命中点法线 ≤20° |

输入保护：切换模式、点击 UI、指针进入面板、失焦、成员屏障或重新绑定角色时清空输入，已按住的键需松开后重新按下。`world_picker.gd` 返回真实物理射线命中，无命中不回退到 y=0。

<a id="map-selection"></a>

## 地图选择

唯一正式入口 `res://scenes/map/map_selection.tscn`（F5 启动）。

- 首次启动检测到已认证角色所在的有效区块时，自动恢复该选区并进入；否则手动选择。
- 左键拖动，单击选定 `0.1° × 0.1°` 区块；滚轮或按钮缩放 Z3–Z17（滚轮保持鼠标锚点）；定位按钮回当前选区或上海初始视角；获得焦点后方向键平移、加减缩放、Enter／Space 选视口中心；Z11 起显示网格；宽度小于 820 像素时详情栏移到下方。
- `MapCoordinates` 实现 Web Mercator 与 `grid-v1` 换算，编号遵循 `server/world_data/grid.py` 的原点与半开区间；覆盖纬度 `[-60°, 82.7°]`，范围外禁用确认。“范围内”不代表数据已取得或准入通过。
- 底图 Esri World Imagery 卫星影像（`https://server.arcgisonline.com/arcgis/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}`，源瓦片只请求 Z0–Z8，Z9–Z10 裁切放大 Z8 父瓦片），数据署名 Esri、Maxar、Earthstar Geographics 与 GIS User Community，保留可点击署名与来源链接。影像只作背景，不改变 OSM 世界生成与区块编号。只加载当前视口，交互稳定 180ms 后更新，最多 2 个并发请求，超时 15 秒，失败需手动重试，有旧缓存时降级显示；未就绪的瓦片先用相邻层级拉伸垫底，超过 200ms 仍未到位时在该格叠加雷达扫描占位并标注“勘察中”。缓存 `user://imagery_tiles/`，默认 30 天或遵循 max-age。须遵循 Esri 与影像提供方条款，公开可访问不等于无限制商用许可。
- 确认即入场：`BlockEntry` 自动完成身份验证、`/v1/worlds/prepare` 轮询与 `/v1/worlds/data` 下载（带界的重试），随后直接切到 `lifecycle_session`。**没有殖民地菜单中转，也没有登记步骤。**
- 确认按钮同时服务两种模式：入口模式写入选区并准备区块；`MODE_TRAVEL`（现场 M 键叠加层）只把选择交回现场会话，由它负责离开与交接，当前所在区块不可选。
- 现场按 M 打开的是同一个地图场景的叠加实例，现场会话在交接完成前一直保留权威状态；目标准备失败或启动超时时留在当前区块，可再按 M 重试。
- 选区写入 `user://map-selection.json`（`playable_admission=false` 仅表示选区本身不是入场许可）。身份验证、区块准备与准入统一访问 `127.0.0.1:8769`，准入再访问 Docker 内部 `world-data:8766`；目标区块输入按 [离线 OSM](../reference/world/OFFLINE_OSM.md) 准备。
- 已删除只读地形预览、菜单建立据点及废料装卸；据点改为现场建造 [据点核心](CAMPAIGN.md#outpost-core)。

<a id="block-entry"></a>

## 区块进入与跨区出发（2026-10-12）

**目标：** 删除地图区块的“登记”设定，到达即可进入；跨区块改为在 M 键地图界面里选目的地区块后前往。

- **进入无门槛：** 区块不设认领、登记或归属。地图选区块并确认后，客户端只做地理取数（身份验证、`prepare` 轮询、`data` 下载），完成即进现场。原殖民地菜单的“请先返回角色所在区块，再从现场选择目的地”硬闸门已删除。
- **共享取数模块：** `scripts/world/block_entry.gd` 统一地图入口与 M 键跨区的验证、轮询、下载与重试策略，两条路径不会各自漂移；测试与验收可注入 `poster`／`authenticator`／`waiter` 钩子。
- **跨区流程：** 离开现场（本地离开）回到 `map_selection`；在场时按 **M** 叠开地图，选定目标并**二次确认**后才 `request_departure` 交接。目的地数据或专服未就绪时不离开当前区块，失败只提示并可重试。
- **主星舰自动部署：** 到达区块时若该玩家没有活动主星舰，`campaign_arrive`／`_auto_deploy` 自动在该区块部署一艘（沿用 12 废料、100 食物供给规则）。“一玩家一艘活动主星舰”不变：已有星舰的玩家跨区不会多得，死亡或倒地状态不会被到达自动复活。
- **居民登记移除：** 殖民地菜单的“登记一名居民”按钮与玩家 `register` 命令入口已删除（HTTP 与 Journal 都返回 `command_forbidden`）。旧 reducer 分支仅为冻结历史回放和受信任夹具保留。**居民的新获取途径尚未实现**，见下方遗留限制。
- 退役并删除：`scripts/world/travel_dialog.gd`（手输经纬度的目的地对话框）、`scenes/world/colony_lobby.tscn`（菜单场景）。

**验证：** Go 非缓存全量通过；Godot 与 Go 的 gameplay parity 向量 993 例两侧完全一致；GUT 255 项 251 通过（2 项 `test_harvesting` 失败在本改动前即存在，已用 `git stash` 复现确认）、Python 273/273。新增用例覆盖：地图叠加层拒绝当前区块并需二次确认（`test_travel_dialog.gd`）、任意区块可进入（`test_colony_entry.gd`）、到达只部署一艘星舰（`TestArrivalDeploysShipOnlyOnce`）。

**遗留限制：**

- 居民暂无获取途径，M5 压测／`fleet_workload`／`verify_campaign_ui` 等依赖居民生产的 UI 验收脚本在新玩法系统落地前跑不通。
- `tools/` 下的 9 个 Windows UI 验收脚本仍按旧菜单链路调用（`lobby_click('enter'/'register'/'claim')`）；`verify_m5_ui.py` 已切到 `map_click('confirm')`，其余待新居民系统定稿后一并迁移。这些脚本必须在独立 Linux Docker 沙箱运行，本轮未验证。
- 未覆盖：多主机调度、公网、容量、AOI 与最终美术。

验证 `Godot --headless --path . --script addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_map_selection.gd -gexit`（8/8，55 断言）：编号、边界、经度环绕、投影往返、缩放锚点、瓦片层级与缓存目录；无界面运行成功解码并缓存 10 张 JPEG 瓦片。视觉效果仍需编辑器运行场景确认。

<a id="entry-polish"></a>

## 入口与操控体验完善（2026-09-24）

基线 `b03c32c`，只改客户端入口、镜头和信息呈现，规模 **2 玩家／3 居民**。

- **身份恢复：** 准备、下载、读取、写入被拒绝时，用保存的 device 身份重新认证，每请求最多重发一次；身份服务中断时退回可重试状态，不新建身份、不删除待确认命令、不更换 `command_id`。
- **镜头：** 九点净空、1200m 查询预算、遮挡材质复制与恢复。
- **面板：** 建造与管理面板可滚动，长居民 ID 不撑宽；世界标签只显示管理模式下选中居民的短称。

验收（Windows 125% DPI，Forward+ D3D12 与 Compatibility OpenGL 3.3，`grid-v1/3014/1212`；证据 `.cache/entry-polish/`）：GUT 98/98、本项版本 Python 183/183、Go 通过；身份过期（TTL=15s）后认领／登记／读取／进入成功；身份服务中断时刷新同一待确认登记，仍只有 1 名居民；2 渲染器 × 960×640／1152×768／1600×900 × 3 模式矩阵通过；操控与返回 14/14（缩放、旁观只读、定位不移动角色、只移动本地角色、失焦不续走、再次过期后返回）；图形夹具两渲染器各 12 项（含 300m 高崖，夹具证据，不来自正常地图）。服务端、协议、存档与超时均未改动。

保留失败：高崖夹具在镜头稳定前布置碰撞、浮点断言过严；矩阵首轮窗口被最大化选错区块、采样器读旧指标、Windows 拒绝前台激活、高 delta 滚轮事件未展开——均已改进工具，原失败保留。**并行美术接入后合并版 Python 为 182/183**（`art/batch_01` 专服预加载依赖未入清单），用户选择保留美术改动，后由美术任务补齐，M6 合并版 184/184。不覆盖 Linux 图形、任意 DPI、超出 1200m 查询预算的地形、任意细小悬挑、长时间主观手感。

```powershell
python -m tools.normal_entry_sandbox --godot <Godot.exe> --seconds 3600 --performance-probe --token-ttl 15 --renderers forward_plus gl_compatibility
python -m tools.verify_entry_polish_ui --runtime <沙箱/runtime.json> --output <新目录>
```

<a id="normal-entry-acceptance"></a>

## 正常入口与 Linux 验收跟进（2026-09-23）

接续 `61ea8fc`。`tools.normal_entry_sandbox` 新建隔离安装（独立 Nakama/PostgreSQL、Go 库、调度器、世界卷、Linux 专服），只恢复 SHA-256 校验过的上海地理缓存；认领、登记、任务、离开返回全部经真实菜单。

14 项通过：地图 → 殖民地 → 认领 → 登记 → 双客户端进入；WASD 只移动所有者角色；建造／管理模式抑制移动，连续 3 轮切换不中断生产；Q 旋转后移动方向正确；携物停止先交付；所有者离开时旁观者看到库存增长，返回 epoch 递增；失焦停止移动；双端在检查点 **#108** 显示库存 5、交付 5。离开后休眠，总量 **187526** 守恒，重放通过。精简证据 [acceptance.json](../evidence/top-down-m1-followup/acceptance.json)，截图在 `docs/evidence/top-down-m1-followup/`。

工具：Go Dockerfile 统一为 `golang:1.27.1-bookworm@sha256:69a7b978…`；`MultiScheduler` 支持 `container_prefix`、`world_payload_volume`；`tools/normal_entry_sandbox.py`（端口占用拒绝启动，`control.txt` 写 `finish` 后冷备清理）；`tools/native_game_input.py`（PID 定向 OS 输入）。自动化：Python 149/149，Go test／race／vet，Linux 导出与居民休眠 5/5 通过。

保留失败：端口未释放时拒绝启动；按 `_console.exe` PID 找不到窗口；共享 shader 缓存导致目录错误（改短项目名后消失，根因未证明）；未设 token TTL 导致 `identity_rejected`（后在入口完善中解决）；前台激活被拒的按键不计为通过。

<a id="initial-implementation"></a>

## 首轮实现（2026-09-23）

基线 `94dcd40`，只改客户端表现与输入路由，不新增 RPC 字段、存档领域、碰撞或导航版本；建造当时只有不持久化的 4×3×2m 预览。GUT 65/65、图形夹具 8 项、原联网回归、生命周期、俯视双客户端短回归 6 项与跨批次耗尽 7 项、现场崩溃恢复均通过；**Python 146/147**（Go 镜像 digest 断言，跟进轮修正）。隔离截图 `docs/evidence/top-down-m1/`。保留失败：旧第三人称测试误判镜头前方；准入预检空请求返回 `block_mismatch`；耗尽测试被外层 240 秒预算中断；控制器 `preload` 要求专服包含 UI 脚本（改为只在图形分支 `load`）。当时 Compatibility 遮挡未通过，后改为复制材质解决。

```powershell
& <Godot.exe> --path . res://tools/verify_top_down.tscn -- --capture
python -m tools.verify_online_residents --godot <Godot_console.exe> --visual --top-down --network-trace [--exhaustion] --exit-mode leave
```

<a id="colony-entry"></a>

## 正常殖民地入口与连续批次（2026-09-20／21，历史）

> 按当时菜单版本记录。M7 已取消区块认领，改为部署星舰与玩家资产；菜单据点和装卸已移除。

当时流程：地图选区 → 殖民地菜单（Nakama 验证后准备并下载真实区块数据）→ 选择身份槽位（`user://colony-player-N.json`）→ 认领／登记居民 → 进入现场 → 分配采集 → 最后一人离开触发休眠 → 同身份重进；网络故障时返回菜单并显示错误。公共领域允许已验证的旁观者读取，写入由 Go 检查所有权（`can_claim`／`can_manage` 只是 UI 提示）。认领与登记的请求 ID 与内容先写入本机待确认记录，失败以相同 ID 重试；现场任务使用独立 `task_revision` CAS；专服在无可进入居民时保持等待，每 2 秒检查能否激活。

**连续批次 `field/refill`（现行契约）：**

1. 旧批次没有待领取、携带和预订，且有存活居民在采集时，专服冻结模拟，带当前 writer、generation、revision 和最终快照请求补充；
2. Go 校验守恒、计数单调、写租约与 CAS，在**同一事件事务**中结算未确认交付、扣下一批有限区块资源、增加累计预算与现场 stock；
3. 同请求 ID 重试只返回原收据，专服收到确认才安装新 stock；
4. 区块资源不足 12 时按剩余分配，零余量不伪造补给（居民仍可被观察和停止）；累计 delivered／budget 不按批次清零，遗留的 dropped 继续占用托管容量。

**定向优化：** 敌人查询按阵营建索引（只消除全友军无效扫描，混合阵营最坏情况仍可能接近平方）；居民广播视图只构造一次；检查点初始相位错开；Go 日志复用规范化投影字节。居民步 p95（无地形／地形，前→后）：64 名 0.742→0.190／1.588→1.079ms，128 名 2.587→0.385／4.516→2.024ms，256 名 9.899→0.791／13.103→4.107ms。Journal 保存 2.193→2.003ms，138568→113464 B/op。居民 payload 因新增批次字段由约 4.0 增至 4.55 KB/s/人，不算性能改善。测量归档 `docs/evidence/colony-entry/`。

**开发栈升级：** `python -m tools.upgrade_colony_entry --apply` 拒绝运行中的动态区块和活动玩家，冷复制 `/state` 并 integrity_check，`pg_dumpall` 备份身份库，更新镜像并开启 `BSC_ONLINE_RESIDENTS=1`。**开始写入 `field_refill` 事件后不能只退回旧 Go 镜像**，只能向前修复或在所有写者停止后整套恢复冷备、配置与镜像。备份目录 `.cache/colony-entry-upgrade/` 含私有凭据，不可提交。首次备份因 PostgreSQL 默认用户错误中止，工具自动恢复控制面，修正后完成，其间没有跳过身份备份。

**验收：** 正常入口 UI（未认领区块 → 认领并登记两名居民 → 旁观者按钮禁用 → 持续生产越过首批，区块余量 53164→53152 → 休眠 `BLOCK_SLEEP_COMMITTED 455` → 同身份 epoch 2 重进，双端库存 40）；隔离回归 Go／GUT 45／Python 118、双客户端 headless 与图形各 5 项、休眠 5 项。可靠性跟进新增 `NETWORK_TRACE`（单调时钟、屏障阶段、ACK、租约剩余）与 ENet RTT／丢包采样（合并为 `network-timeline.jsonl`），退出矩阵 **10/10**、屏障矩阵 **7/7**、30 分钟隔离生产 7 项（287 点守恒，13 组携物暂停／恢复）、真耗尽 7 项、Go refill 前后 `os.Exit` 恢复测试通过。后续补证见 [R0 验收跟进](NETWORK_RELIABILITY.md#acceptance-20260921)。保留失败：图形回归 `20260921-092209-e3c13157` 出现旁观者断连（即 R0 保留的历史故障）；首版 ENet 采样误读中继玩家 peer；当时 Python 全量 127 项有 1 failure 和 1 error（并行 OSM 修改，未在本轮覆盖）。不覆盖长时弱网、公网、大规模混合阵营、AOI 或包级 ENet 分类。
