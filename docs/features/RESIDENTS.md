# 居民：多区块生产、现场权威与管理界面（M2）

> 居民的获得方式现为 [星舰生成居民](#spawn)（2026-10-13）；下文 M2 验收中的“登记”是当时的入口。
>
> **状态：已完成。** 验收规模为正常入口 **2 客户端／3 名现场居民**，只覆盖 `gather_scrap`／`idle` 任务。多区块路由、事件日志、托管、检查点与接口契约仍有效；存储已改为 PostgreSQL（[PostgreSQL 存档](../reference/deployment/POSTGRESQL.md)），规则执行已迁到私有 Godot worker，Go 不再重复结算（[玩法迁移](../reference/architecture/GODOT_GAMEPLAY_MIGRATION.md)）。M7 取消了区块认领，改为玩家资产（[星舰与据点](CAMPAIGN.md)）。

<a id="multiblock"></a>

## 多区块与抽象生产

- 准入按 BlockId 分离数据库、票据、代次、租约、角色快照和派生服务凭据，共享 Nakama 身份验证。入口 `/b/grid-v1/<column>/<row>/v1/...`；每个区块使用不同的 HMAC 派生密钥，A 区块的凭据不能写 B 区块。
- 调度器管理区块注册表和 UDP 端口池，默认 17950–17953，最多同时 4 个活动区块（开发机资源预算，不代表全球只有 4 个区块）。
- `server/world_data/deployment.py` 按需读取高程、地表分类和 OSM，生成 `game-static` 水体。数据准备与专服碰撞 ready 是两个阶段。无法生成可用水体或安全出生点的区块明确失败，不用上海地形冒充。专服读取只读共享卷中的不可变 payload；客户端经准入获取同一份 payload 并独立校验。

**事件日志与离线追赶：**

- 每个区块从 genesis 事件开始。事件带连续序号、幂等命令 ID、前链摘要、结果摘要和本事件摘要，与完整领域投影在同一事务中提交。相同命令 ID 和相同内容返回首次结果；同 ID 不同内容拒绝。所有权验证先于幂等重放。
- 可从 genesis 全量重放并逐步校验。启动时日志损坏则拒绝推进；`Journal.rebuild(block)` 可在维护窗口从完整日志重建投影，不跳过坏事件。没有日志截断或资源重置接口。
- 后台约每 3 秒检查时间游标，休眠期间也会推进。停机后分批追赶，每批最多 240 分钟。修改工作等命令前必须先追赶，有积压时返回 `catchup_pending`；时钟回拨时不反向结算。

**`colony-v1` 规则（历史，只作为事件重放语义保留）：** 规则绑定版本和摘要，修改需显式迁移；每 60 秒一个整数步，居民按稳定 ID 排序。

| 规则 | 行为 |
|---|---|
| 首次认领 | 所有者一次性获得 100 食物 |
| 居民 | 最多 500 个稳定 ID；登记、分配、撤销、移出都是权威命令 |
| 采集 | scrap 余量按地理快照 `steel_total` 初始化，每个工作步采 1；每个耕地格点有 10 单位有限谷物 |
| 配方 | 2 scrap → 1 parts（2 步）；2 grain → 3 food（1 步） |
| 饥饿／疲劳 | 饥饿每步 +5，到 60 且有食物时吃 1 份减 60，到 100 停工；疲劳每个工作步 +5，到 80 休息，每步 −10，降到 20 恢复 |
| 预订 | 开工时移入预订；完工只消费一次，取消时退回一次 |

**部署与验证（当时）：** 启用顺序 `prepare_docker` → 构建 → `provision_multiblock` → 构建 world-data → `enable_multiblock`（拒绝活跃会话，复制原上海数据库，保留原文件）。之后维护必须带 `compose.yml`、`scheduled.yml`、`multi.yml` 三个 Compose 文件；`upgrade_multiblock` 只替换 `bsc-world-*` 容器，保留所有卷。双区块真实联网 `verify_multiblock` 4 项通过（`3014/1212`、`3009/1214`，端口、容器和 generation 不同，跨区块凭据被拒绝），两块都自动休眠，全链重放成功；`verify_colony` 4 项（休眠结算、重复命令、控制服务中断后的追赶）。

- 保留失败：维护期间两次双区块验证因控制服务中断失败，报告保留；候选区块 `3015/1212` 的 OSM 关系几何无效（`19603843` 缺外环、`18988836` 内环在外环外），未放宽校验。水体缓冲的性能问题已修复，修复前后输出字节一致。
- 限制：开发入口只绑定回环（Nakama 7352、准入 8769）；没有公网 TLS、频率限制和资源耗尽防护，不可直接公开部署。

<a id="simulation"></a>

## 原型算法（被现场专服复用）

独立场景 `scenes/simulation/field_simulation.tscn` 使用第三人称 Phantom Camera 和本地实验库存，是历史原型：不接入在线经济，也不代表正式俯视玩法；地图中的“居民实验”入口已删除。

- GECS Component 保存居民身份、位置、区块归属、生命、阵营、物资、预订和路径；GECS System 在唯一的物理步入口驱动规则。LimboAI LimboHSM 有 Work／Fight／Dead 三种状态，手动更新；回调只调用领域方法，不另外持有库存账。
- AStarGrid2D 四方向绕障寻路；不可达时等待，不瞬移，也不远程交货。
- 资源预订互斥；遇敌时释放未领取的预订，已携带的货物保留；死亡时携带物资计入 dropped，防止重复记账。
- 同进程内两个相邻逻辑区块原子更新成员索引，实体不销毁重建；目标区块未就绪时在边界等待。非权威模式不推进规则。
- **真实地形局部导航：** `FieldTerrainNavigation` 使用真实 `WorldSamples` 水体／覆盖分类与 CPU 高度场，建立 33×33、2m 间距的四方向网格（中心跨度 64m），排除水域和湿地、岸边 1m 内、坡度超过 30° 的区域以及高度场边界外；以 0.5m 间隔检查走廊，选择与资源点连通的仓库。居民速度 4m/s。`FieldTerrainSite` 在物理步内用真实地形射线检查生成点和每次落点，碰撞缺失时等待。这是局部静态网格，不是 NavigationAgent3D；单位之间可以相互穿过，没有群体避障。

```powershell
& <Godot.exe> --headless --path . -s addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_field_simulation.gd,res://tests/godot/test_field_terrain.gd -gexit
```

7 项规则测试：绕障守恒、多人抢料、目标区块未就绪、状态机身份保持、战斗中断恢复、死亡结算、不可达与非权威保护。6 项地形测试，含内置上海真实样本。

<a id="authority"></a>

## 现场权威契约

- 已拥有的殖民地中，最多 3 名已分配 `gather_scrap` 的居民进入现场执行，保留原居民 ID。主服务从 `resources.scrap` 划出最多 12 单位托管物资，领取、携带、交付和预订全部计入守恒校验。
- 专服约每 2 秒暂停推进，提交完整检查点：局部地图配置、地形版本、居民位置／生命／携带／预订／冷却，以及资源、交付和掉落的累计值。主服务在同一事务中保存事件、现场状态和新增交付库存，确认后专服才继续。恢复时重建导航路径和 LimboAI 状态，不序列化原生插件对象。
- 现场写入者租约 15 秒；Godot 以请求开始时间保守计算期限，最多使用 12 秒，重放旧响应不会刷新租约。API 先校验专服凭据、部署代次、部署租约和完整世界标识。
- 现场模式期间暂停该殖民地的抽象生产和普通经济命令；租约过期也不会自动恢复抽象生产，必须恢复现场或显式退回，防止双方同时记账。
- 专服先恢复玩家与现场检查点，然后才声明就绪；世界版本变化时拒绝启动。主服务只验证守恒、版本、幂等和写入资格，不重新模拟移动或战斗。

私有接口（`/b/<block_id>` 前缀，专服 Bearer 凭据）：

| 路径 | 行为 |
|---|---|
| `/v1/internal/field/load` | 读取已确认的殖民地与现场状态 |
| `/v1/internal/field/acquire` | 新建现场托管，或由当前部署恢复检查点 |
| `/v1/internal/field/save` | revision CAS 保存，并原子结算新增交付 |
| `/v1/internal/field/task` | 校验活动玩家与所有权，按 task_revision CAS 保存任务 |
| `/v1/internal/field/release` | 当前写入者提交最终检查点，退回抽象执行 |
| `/v1/internal/field/fallback` | 现场租约过期后，从最后确认的检查点退回 |

- 所有写请求带唯一 `command_id`；响应丢失时只能以相同 ID 和相同内容重试。HTTP 重试期间不推进模拟，三次失败即停止专服；崩溃只丢弃未确认的移动。
- 退回时，未交付的托管物资（携带、预订、掉落）归还 `resources.scrap`；抽象时钟移到退回时间，不补算现场期间的产出。
- 运维：`python -m tools.field_authority --config <server.private.json> --generation <代次> --world <world-identity.json> load|release|fallback`。执行 release 前先停止现场写入进程；部署租约也已过期时需先启动合法部署。
- 验证 `python -m tools.verify_field_authority --godot <Godot.exe>`：临时殖民地上以真实 HTTP、真实 Godot 和上海地形执行搬运交付 → 强杀 Godot → 重开存储 → 新部署恢复同一检查点 → 再次保存 → 关闭 HTTP 后检查限时停止。报告在 `.cache/field-authority/<run>/`，此后各阶段均复测。

<a id="online"></a>

## 在线居民

正常入口菜单与连续批次见 [殖民地入口](CONTROLS_ENTRY.md#colony-entry)，活动／休眠交接见 [居民休眠](PERSISTENCE_SLEEP.md#resident-sleep)。

**流程：** 看见待命居民 → 选择 → 分配采集废料 → 前往采集、携带、交付 → Go 确认库存 → 同身份重连后继续。停止采集时取消尚未领取的预订，已携带的物资先送到仓库。

| 层 | 职责 |
|---|---|
| 客户端 | 发送居民 ID、任务意图、请求 ID 和任务版本；只显示和插值，不推进生产 |
| Godot 专服 | 从已准入的 peer／epoch 取得身份，串行执行任务，运行 GECS／LimboAI 移动与搬运，暂停推进后提交检查点 |
| Go 主服务 | 校验部署、世界、现场 writer 租约、活动会话与所有权；在事务中保存任务与交付，并校验守恒 |

- 状态流携带部署代次、玩家 epoch、单调序号和已提交检查点，旧会话或旧帧的状态不安装。现场表现每 200ms 发送一次，约每 2 秒提交一次检查点；界面显示的库存只来自 **Go 已确认的状态**。
- `field/task` 使用独立的 `task_revision` CAS：同一请求 ID 重试同内容只产生一条事件，同 ID 换内容则拒绝。HTTP 结果模糊时停止推进。
- 启用：隔离体验 `python -m tools.verify_online_residents --godot <Godot.exe> [--manual|--visual] [--docker]`，只在 `.cache/online-residents/<run>/` 创建测试存档（`--docker` 需先 `prepare_docker --field` 并构建 `block`／`admission` 镜像）。已有殖民地设专服配置 `{"field_simulation": true, "online_residents": true, "persistent_state": true}`；动态 Docker 专服通过 `BSC_ONLINE_RESIDENTS=1` 开启，必须配合 `--field` 镜像和对应的 Go 后端。
- **首轮验收（2026-09-20）：** Windows headless、Windows 图形、Linux Go＋Godot release 专服配双图形客户端均通过：所有者分配、旁观者被拒、现场携带、同检查点库存一致、同身份重连、事件重放。Go HTTP 覆盖非所有者、8 路并发重复命令、内容冲突、旧任务版本、旧 epoch；Godot 搬运测试 11 项，Python 105 项。不覆盖全部生产配方、500 居民容量和公网部署。

<a id="management"></a>

## 管理模式界面（M2 收口）

- `scripts/network/online_residents.gd` 显示居民列表、工作状态、携带、已确认库存／交付、区块余量和本批余量。选择按居民 ID 保存，快照重排不会选错对象；定位只影响本地镜头，受 24m 平移半径限制。
- 权限和连接状态与操作结果分开显示：所有者可写；旁观者只读；请求中；成功后等待任务版本；状态过期；断线。保留 3 秒视图新鲜度和 10 秒请求确认等待。
- 发送防重：成功回执先到时，要等对应任务版本的权威快照到达才解锁按钮。超时显示“结果未知”，不自动重发。切换模式不清空请求。任务仍经原可靠 ENet RPC 发送，最终由专服 `FieldAuthority` 与 Go 的所有者、epoch、任务版本和命令幂等检查裁决。
- 批次说明由权威视图字段派生（可领取／交付中／等待补充／恢复后补充／耗尽），不是另一套状态机。
- 2026-09-24 跟进：面板随 viewport 高度滚动，长 ID 自动换行；世界标签只显示选中居民的短称。验收并入 [入口完善](CONTROLS_ENTRY.md#entry-polish)。

**验收（2026-09-23）：** 基线 `82f0233`。GUT 71/71（新增管理 6 项、40 断言）；Python 149/149，另有跨休眠守恒 2/2；Go 非缓存全量通过。

| 范围 | 结果 |
|---|---|
| 隔离原生专服＋双客户端 | 6 项：分配、旁观 RPC 被 `owner_required` 拒绝、同检查点库存一致、离开重连、日志重放 |
| 13 废料有限资源 | 7 项：跨批次耗尽、零余量后重连、库存 13 |
| 正常入口 3 居民／双客户端 | 第二轮 11 项全部通过（修正返回检查后）；返回时须观察到 `owner_epoch` 增长 |
| 双人离开 → Linux 休眠 → 唤醒 | 任务保持，新 generation 启动；库存 75→102，全局总量始终 187526；休眠前后重放一致 |

```powershell
python -m tools.normal_entry_sandbox --godot <Godot.exe> --seconds 1800
python -m tools.verify_resident_management_ui --runtime <沙箱/runtime.json> --output <新目录>
python -m tools.verify_online_residents --godot <Godot.exe> --top-down --network-trace [--exhaustion] --exit-mode leave
```

UI 工具坐标针对沙箱默认 1152×768 窗口、125% 缩放（客户区 922×614）。证据在 `.cache/m2/` 与本地 `docs/evidence/resident-management-m2/`（不入库）。

保留失败与限制：休眠辅助脚本首次错误地要求新 generation 下 epoch 继续增长，并假定库存等于交付计数，判为失败，已改为用“区块余量＋累计库存＋现场托管”核对守恒，原失败报告保留；首次 UI 自动化误点了只读预览，该轮标为未通过。面板“已确认交付”只计本次现场执行期，休眠后重新累计；“已入库废料”跨执行期累计，两者不要求相等。3 名居民聚在一起时世界标签会重叠，以管理列表为准；不能直接操控居民。

<a id="spawn"></a>

## 星舰生成居民（2026-10-13）

殖民地菜单删除后（[据点核心](CAMPAIGN.md#outpost-core)），玩家没有任何获得居民的入口；本节恢复人口来源：**由玩家主星舰消耗库存生成居民**，居民可选雄性或雌性，作为劳动力参与采集。

**操作：** F3 管理模式 → 右侧居民面板「星舰生成居民」：选择「雄性 ♂ / 雌性 ♀」→「生成居民」。新居民出现在星舰旁、待命；选中后用原有「分配采集废料」开始劳动，也可作为仓台加工工人或载具驾驶员（沿用既有流程）。列表、详情与世界标签显示性别符号。

| 规则 | 行为 |
|---|---|
| 生成地点 | 只能由本区块**自己的活动主星舰**生成；据点不能生成。管理界面远程操作，不要求角色靠近星舰 |
| 消耗 | 每名 **20 食物 + 2 废料**，从该星舰的库存扣除（星舰部署时发放 100 食物、12 废料）；不足时整次拒绝 |
| 性别 | `male`／`female`，记录在 `residents[id].sex`，生成后不可更改；当前只影响显示，不影响劳动效率 |
| 容量 | 与 `field_acquire` 相同，**每区块现场最多 3 名居民**（所有玩家合计，含已死亡单位）；满员拒绝，不生成闲置名册 |
| 落脚点 | 专服在星舰标记周围 1–3 圈内选取未被占用、可行走且能通往采集点的格子；星舰标记不可达时按 `base_position` 的规则改以交付仓库为中心；找不到则拒绝 |
| 劳动 | 新居民 `work = null`（待命），不会自动领取物资；分配后与原有居民同一套采集、搬运、交付与守恒规则 |

**权威与一致性：**

- 客户端经已有 `industry_command` RPC 发送 `spawn_resident`（性别放在 `target` 参数），进入行业队列；不新增 RPC。专服选定格子后，居民 ID 由请求 ID 派生（`r` + 前 12 位十六进制），同一命令重试复用同一 ID。
- `field_industry_spawn_resident`（`industry_authority.gd`）在同一次转换中：扣星舰库存、写 `residents[id]`（owner、sex、待命）、把 ID 追加到 `field.residents`，并在 `field.snapshot.units` 中加入满血、无携带、无预订的单位；`industry.resident_spawn_spent` 按材料累计。提交成功后执行器才把单位放入正在运行的 `FieldSimulation` 并设为待命；收到重放回执时不重复放置。此后检查点自然包含新单位，名册与单位数一致。
- 行业快照通常不允许改变 `residents` 和 `field`。仅当意图为 `spawn_resident` 时，Go 放开这两个键，并由 `validateResidentSpawnSnapshot` 逐项钉死：资源与建筑不变；只有该玩家星舰库存减少恰好一份费用，其他资产不变；名册只多出一条字段完全确定的居民；`field` 只追加该 ID 与对应单位，租约、批次、交付等字段不变；账目增量等于费用；行业修订号 +1。
- 区块守恒：`scrap_total` 计入 `resident_spawn_spent` 的废料当量。

**验证：** `tests/godot/test_resident_spawn.gd` 6 项（规则、10 种拒绝且不改状态、容量 3、执行器落点避让与无路拒绝、提交后入模拟且重放不重复、面板按钮与性别显示）；Go `resident_spawn_test.go` 含 18 种伪造拒绝、连续两次生成与满员，以及真实 Godot 规则进程＋HTTP＋PostgreSQL 的生成、伪造拒绝、幂等重放、随后检查点保存与全链重放；`tests/test_industry.py` 新增账目守恒用例。

限制：居民没有独立的人物模型，仍按 ID 散列使用三种通用居民模型，性别只在界面体现；没有生育、年龄、饥饿消耗或离开机制；采集仍只有废料一种（木材、作物仍由玩家亲手采集或载具采集臂完成）；每区块 3 名的上限沿用已验收的容量预算，提高前需重新做容量测试。**未重建 Docker 镜像或部署，未做双客户端联网实玩。** 上线需同时更新客户端、`block` 与 `admission` 镜像（新增 `resident_rules.gd` 已加入专服打包清单）。
