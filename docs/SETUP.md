# 《蓝星纪》技术组件与安装状态

> 引擎基线：Godot **4.7.2-stable**（官方版，Windows / Forward+ / Jolt / D3D12）
> 最后核对：2026-09

---

## 0. 当前状态（实现与目标选型分开标注）

地形已接入 [Terrain3D](TERRAIN3D_DESIGN.md) 1.0.2，上海高度场、水面和碰撞预览可运行。安装复原脚本、自检和回归入口已更新；固定上海 headless 区块已完成 Linux 导出与 Docker 联网验证，全项目导出、公网部署与容量仍待验。

| 组件 | 版本 | 落点 | 状态 |
|---|---|---|---|
| Terrain3D | 1.0.2，`v1.0.2-stable` | `addons/terrain_3d/` | Windows Forward+ / D3D12 预览与 Jolt 碰撞通过；Linux/导出待验 |
| Nakama Godot SDK | master（2026-08） | `addons/com.heroiclabs.nakama/` | ✅ 已验证 |
| Nakama 服务端栈 | Nakama 3.37.0 + Postgres 16.8 | `server/nakama/docker-compose.yml` | ✅ 运行中 |
| 游戏服务端 Docker 部署 | Godot 4.7.2 Linux x86_64 / 固定摘要基础镜像 | [手动部署](../server/docker/README.md) / [按需调度](../server/docker/SCHEDULER.md) | 固定上海镜像、准入触发容器创建、内部网络、持久准入与调度记录及 `unless-stopped` 已实现；任意区块调度与游戏存档恢复待实现 |
| Godot MCP Toolkit | 1.0.0 | `addons/godot_mcp_toolkit/` | 已启用（编辑器插件） |
| SimpleGrassTextured | 第三方 | `addons/simplegrasstextured/` | 已启用（编辑器插件） |
| netfox + netfox.internals | 1.35.3 | `addons/netfox/`、`addons/netfox.internals/` | 固定发布包复原与自检已接入；Windows 基础冒烟、静态角色闭环、真实 Nakama 准入后的上海地形联网通过；任意区块调度、Linux/导出、弱网与容量待验 |
| netfox.extras + netfox.noray | 1.35.3 | `addons/netfox.extras/`、`addons/netfox.noray/` | 已安装并启用；扩展功能与 noray 服务未验证，不代表正式采用 noray 拓扑 |
| GUT | 9.7.1 | `addons/gut/` | 已安装（手动安装，未纳入复原脚本）；角色输入 GUT headless 测试 4/4 通过 |

### 已确定的接入选型（实现与验证状态分开记录）

游戏服务端部署采用 Docker：准入服务通过主服务器调度模块按需启动区块容器是目标流程，Docker 负责进程重启，应用负责租约与游戏状态恢复。`server/nakama/docker-compose.yml` 保留原身份栈；新增 `server/docker/compose.yml` 已支持固定上海专服、准入及独立身份数据库的手动部署，见 [运行步骤](../server/docker/README.md)。固定上海已可通过 [受限调度器](../server/docker/SCHEDULER.md) 由准入请求创建/启动专服；任意区块调度与专服游戏存档恢复仍按 [Docker 部署架构](DOCKER_DEPLOYMENT.md) 后续验收。

后续区块模拟采用 **GECS + LimboAI + Godot 原生系统** 的混合架构，完整职责与验证要求见 [区块模拟与 AI 架构开发方向](SIMULATION_AI_ARCHITECTURE.md)。区块实时同步确定接入 **netfox**，分层同步、连接拓扑与验证要求见 [联网架构](NETWORK_ARCHITECTURE.md)。配套工具确定采用 GUT、Debug Draw 3D、Phantom Camera 和 GodotSteam，其中 GUT 已通过角色输入 headless 测试；netfox 的安装与原型验证见上表，下表记录其他组件的既有计划要求。本轮验证 netfox 和对应 GUT 测试，不重新认定其他插件的安装验收状态；其版本与安装情况需另行核对。

| 组件 | 计划用途 | 接入前要求 |
|---|---|---|
| [GECS](https://github.com/csprance/gecs) | 居民、任务、库存、生产和单位状态的权威模拟 | 核验许可证、锁定版本、验证引擎兼容性及数百居民负载 |
| [LimboAI](https://github.com/limbonaut/limboai) | 居民与作战单位的个体决策和行为流程 | 核验许可证与分发形态、锁定版本、验证 Windows 开发及 Linux headless 导出 |
| Debug Draw 3D | 路径、感知范围、任务目标与战斗范围的可视化调试 | 验证开发环境绘制、绘制预算及关闭后的开销；专服不依赖绘制 |
| Phantom Camera | 第三人称、殖民地管理、母舰观察镜头的跟随与切换 | 验证镜头切换、目标失效、遮挡处理及客户端导出 |
| GodotSteam | Steam 身份、好友、成就等平台功能 | 核验 SDK 与插件版本、许可证和分发要求，验证身份接入、平台不可用处理及导出 |

接入后再更新安装与复原脚本、自检和本页版本记录。不要将规划状态视为插件已安装或性能已达标，也不要在验证前假定官方导出模板即可覆盖所选分发形态。

### 确定接入插件的开发约束

以下为开发与验收要求；netfox 已完成本页明确列出的基础验证，其余要求不代表已实施或验收。所有新增插件接入时记录官方来源、固定版本、许可证、安装目录、启用方式及目标平台支持，并更新安装复原脚本与自检；不依赖浮动分支复现构建。

#### netfox：区块实时同步

- 已安装并启用 1.35.3，核心及 `netfox.internals` 通过 Windows 本机基础验证和静态场景角色闭环；许可证为 MIT。官方来源为 <https://github.com/foxssake/netfox>，`tools/install_netfox.py` 固定官方发布包及 GitHub 发布元数据提供的 SHA-256，并已验证空目录复原。`netfox.noray` 和 `netfox.extras` 也纳入复原，但 noray 不纳入专服拓扑，extras 功能仍按需验证。
- 在 Godot 高层多人 API / ENet 直连区块专服的拓扑上使用，不替代 Nakama、主服务器或项目领域协议，也不默认通过 Nakama 消息通道转发。
- 优先用于直接操控角色/机甲的预测、服务器校正和运动插值；居民 AI 仅服务端运行，生产、库存、建造事务与完整地形不纳入全量回滚。
- 项目实现 AOI、输入校验、可靠命令幂等、实体生命周期及重连基线；地形/建筑碰撞修改须协调环境版本、生效边界与预测历史，不能用新碰撞静默重演旧环境输入。
- 首先完成独立最小联网场景，再接入正式玩法；核验引擎/Jolt 与插件组合、Windows 客户端和 Linux headless 导出。两客户端闭环通过后，进行弱网、居民混合负载及 10/20/40 客户端分档测试。
- 完整职责、状态所有权与验收标准见 [联网架构](NETWORK_ARCHITECTURE.md)。每项验证独立记录，独立角色闭环通过不代表正式区块玩法接入完成；全项目干净克隆、可变碰撞、弱网、Linux 导出与容量仍待验收。

#### GUT：自动化测试

- 已手动安装到 `addons/gut`（`plugin.cfg` 版本 9.7.1）。来源、许可证与固定版本尚未补记，且该目录不在 `/addons/` 的复原流程内；补齐后再纳入安装与复原脚本。
- 作为 Godot 侧唯一测试框架，不再并行引入其他测试框架；现有 Python 世界数据服务继续使用 pytest。
- 单元测试覆盖任务互斥、库存预订、生产与需求结算；集成测试覆盖 LimboAI 行为打断、目标失效、实体与节点绑定，以及存档恢复和休眠切换。
- 通过项目自己的时钟、导航、查询和命令接口隔离依赖。不要假定框架能直接替换所有 LimboAI 或 Terrain3D 原生对象；原生扩展交互使用真实场景验证。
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
- 验证目标销毁、跨区块切换、UI 输入占用和不同视角切换；Terrain3D 地形遮挡与碰撞处理需单独验证，不能假定插件自动解决。
- 客户端使用镜头插件；headless 区块服务器不得依赖相机节点、镜头插件初始化或渲染资源。

#### GodotSteam：平台适配

- 通过独立平台适配层提供 Steam 身份、好友、成就等能力，业务规则不直接散布 Steam API 调用。
- Steam 身份凭据由后端验证后绑定到 Nakama 账号及项目内部玩家 ID，不信任客户端自报的 Steam ID。资产、区块归属和战斗结果仍由既定服务器权威管理。
- 不因接入 GodotSteam 自动切换到 Steam P2P 或大厅承载战斗；联网拓扑继续沿用 Nakama、主服务器和区块子服务器方案。
- 验证 Steam 客户端未运行、初始化失败和平台接口不可用时的明确提示与受控失败；本地测试可使用平台替身，不等同于开放绕过认证的正式登录入口。
- Steam 客户端初始化仅发生在需要的平台构建中；普通 Linux headless 区块服务器与 CI 规则测试不依赖 Steam 客户端登录。若后续需要 Steam 专服接口，另行设计和验证。
- App ID、回调处理、原生库及导出模板按所选分发形态验证。平台密钥与发布凭据不进入客户端或版本库；成就以服务器确认的业务进度为依据，Steam 成就状态不作为权威资产账本。

GUT 已安装，调试工具优先接入 Debug Draw 3D；netfox 在正式实时控制器开发前完成独立联网原型，随后随镜头与平台功能开发接入 Phantom Camera、GodotSteam。上述插件均为确定选型，顺序仅用于安排实现依赖，不要求先完成全套居民模拟再验证 netfox。

### netfox：本机基础验证

新增独立场景 `tools/verify_netfox.tscn`、脚本 `tools/verify_netfox.gd` 与多进程入口：

```bash
python tools/verify_netfox.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
# 可用 --port 指定空闲本机 UDP 端口，默认 17935
```

本轮在 Windows / Godot 4.7.2-stable 上两次通过一个 headless 服务端 + 两个 headless 客户端测试：核心 autoload、ENet 直连、30 Hz 时钟握手、StateSynchronizer 计数同步、无输入 RollbackSynchronizer 回调及人为 +1000 标量偏差恢复。三进程均返回 0；非法角色参数返回 1。日志与汇总保存在 `.cache/netfox-verification/`，Python 入口检查超时、退出码、错误日志和通过标记，任一失败返回非零。

该基础冒烟本身不覆盖玩家输入、物理和可视化插值；这些由新增的 [双客户端角色实验场](NETWORK_ARENA.md) 独立验证。`tools/verify_setup.gd` 现已覆盖 netfox 版本、autoload 配置及关键脚本加载；`tools/install_addons.sh` 已调用 netfox 复原脚本。启动仍有 SimpleGrassTextured 旧 shader UID 回退警告。认证、AOI、地形变更、弱网、容量和 Linux 导出仍未验收。

### netfox：双客户端角色闭环

```bash
python tools/verify_network_arena.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --visual
# 手动 WASD / Space / F8，Ctrl+C 结束全部进程：将 --visual 换成 --manual
```

一个 headless 服务端与两个客户端已验证移动、跳跃、静态碰撞、本地预测校正、远端插值及四类非法输入拒绝。固定两客户端、仅本机回环，不依赖 Nakama、不支持正式准入或晚加入。完整使用说明、指标和范围见 [角色实验场](NETWORK_ARENA.md)。

### 真实区块与身份准入

```bash
docker compose -f server/nakama/docker-compose.yml up -d
python tools/verify_block_network.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --visual
# 手动试玩换成 --manual；拒绝路径分别用 --fault version / not_ready / ticket
python -m tools.verify_admission_live
python -m unittest tests.test_admission -v
```

新增主服务器最小准入服务，真实 Nakama 会话验证、短期票据原子兑换、世界/碰撞版本与 ready 门控已接入上海部署。HTTP `8767`、ENet `17937` 均仅回环。正向 headless/可视三进程和三类拒绝路径通过；14 项准入单测、17 项真实身份 HTTP 检查通过。与原 `8766` 地理查看网关严格分离，完整边界与操作见 [真实区块联网](BLOCK_NETWORK.md)。

### 晚加入与同身份重连

```bash
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --visual
```

独立生命周期入口允许单人先开始，随后晚加入和同一 Nakama 身份重连。连接 epoch 与稳定实体 UUID 分离，成员变化时暂停区块并安装完整权威基线；headless/可视流程均通过，准入单测扩为 18 项。详细运行方式与限制见 [联网生命周期](NETWORK_LIFECYCLE.md)。

### 生命周期弱网测试

```bash
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --profile lossy
# --profile mild --fault disconnect_baseline 或 --fault hold_baseline_ack
```

新增本机 UDP 代理端口 `17939`，专服实际端口 `17938`，HTTP 准入 `8768`。轻度/较重两档与两条基线故障路径已验证，运行参数和限制见 [弱网验证](NETWORK_WEAKNET.md)。

### 多种子与阶段故障矩阵

```bash
python -m tools.verify_network_matrix --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

默认两档弱网各 3 个 seed，另含四阶段断线、确认超时和准入 HTTP 停止，共 12 项。每次保留独立日志和报告，恢复与预期关闭分开汇总，见 [故障矩阵](NETWORK_FAULT_MATRIX.md)。

### 复现与自检

复原子模块插件并补装 Terrain3D、netfox：

```bash
bash tools/install_addons.sh
godot --headless --path . --script res://tools/verify_setup.gd
godot --headless --path . --script res://tools/verify_world_data.gd
# 需要图形显示与渲染设备；不可使用 --headless
godot --path . --script res://tools/verify_terrain_render.gd
```

Terrain3D 脚本固定发布包与 SHA-256：`a071850250ec5e596aa54da61c01d75768774eb379ee997584d426a45f4884a2`。已有 1.0.2 时跳过下载；`--force` 校验发布包后覆盖 Terrain3D/netfox 文件，不重置子模块。

仅复原/离线核验 netfox 可运行 `python tools/install_netfox.py` / `python tools/install_netfox.py --check`。默认保留不同于发布包的本地源码并失败，备份后才使用 `--force`；核验需要 `.cache/addons/` 中已下载的发布包，不联网。安装器验证全部包后写入，包含许可证，忽略编辑器生成的 `.import` 文件。支持 `BSC_CACHE_DIR` 和可选 `BSC_GH_PROXY`。

| 官方 `v1.35.3` 发布资产 | SHA-256 |
|---|---|
| `netfox.v1.35.3.zip`（含 internals） | `aba89f4e43031cadd643483904dd0844ea89368f72815cad343d02a21f795fb7` |
| `netfox.extras.v1.35.3.zip` | `4179ac82d607ec907db5cac710ad837ae08a08440e15a509b570bb50be75f71e` |
| `netfox.noray.v1.35.3.zip` | `bc116730febcc1f00075f93edb5c238f8bb9fbab5b4f54c3841ab8f0e248da66` |

自检覆盖引擎、Terrain3D 类、版本、Nakama SDK/autoload，以及 netfox 四个插件版本、五个 autoload 配置和关键脚本加载。数据检查覆盖高度格网、水面、确定性重建和 headless 碰撞；渲染检查比较实际客户端/服务器碰撞并测试 region 卸载/重载。当前验证平台为 Windows，Linux 与正式导出仍需独立验收。

Nakama 服务可独立启动与验证：

```bash
docker compose -f server/nakama/docker-compose.yml up -d
godot --headless --path . --script res://tools/verify_nakama_live.gd
```

`verify_nakama_live.gd` 验证设备认证、WebSocket、Storage 写入与回读，不代表地形后端已接入。

---

## 1. Terrain3D（目标地形方案）

| 项 | 接入要求 |
|---|---|
| 官方来源 | <https://github.com/TokisanGames/Terrain3D> |
| 官方文档 | <https://terrain3d.readthedocs.io/en/stable/> |
| 版本与安装 | `v1.0.2-stable`，MIT，`addons/terrain_3d/`；原生类由 GDExtension 自动注册，运行时预览不要求启用编辑器笔刷插件 |
| 平台 | 验证项目 Godot 基线、Windows Forward+ / D3D12、Linux headless 和实际导出模板 |
| 数据输入 | 在线快照 → 高度场与材质映射 → Terrain3D region；无离线地图烘焙前置步骤 |

Terrain3D 负责高度场、LOD、地表材质和客户端地面碰撞。region 是插件数据分片，不等于 `grid-v1` 游戏区块，也不等于服务器进程；项目负责有界加载、释放和预算，不能把 LOD 等同于无限流式加载。

- 水面、建筑、桥梁和破坏残骸使用独立网格/实体；玩家地形改造限制为单高度场可表达的操作。
- 资源、血量、所有权与湿度等领域数据放在游戏模拟层，Terrain3D 材质数据只用于表现。
- 导航使用 Godot `NavigationServer3D`，项目负责运行时导航更新；多人同步和地形差异持久化由区块服务实现，Terrain3D 不替代这些系统。
- 服务端优先以同一权威高度格网构造 Godot 原生高度场碰撞；无渲染服务器不得依赖客户端相机或材质初始化。具体实现与误差验收见 [地形设计](TERRAIN3D_DESIGN.md)。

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

配置：`server/nakama/data/local.yml` 挂到容器 `/nakama/local.yml`（Nakama 从工作目录读它）；运行时模块目录 `server/nakama/data/modules/` 挂到 `/nakama/data/modules`，用于后端运行时扩展。区块容器生命周期由主服务器调度模块经受控容器管理接口负责，Nakama 不直接持有 Docker 管理权限，见 [Docker 部署架构](DOCKER_DEPLOYMENT.md)。

**职责边界**（对齐 README 第 2 章）：

- **走 Nakama**：账号认证、会话、匹配、大厅、好友/群组、存储（势力、角色、区块注册表快照）、排行榜、通知
- **不走 Nakama**：40 人区块内的实时 PvP 与地形/实体同步。目标流程是主服务器控制准入，Nakama 可下发目标区块地址与短期票据，客户端用 **Godot 高层多人 API（ENet）直连区块子服务器**。netfox 负责实时预测、权威校正与插值；业务命令、地形/实体差异由项目协议处理。服务器校验输入与操作意图，不接受客户端自报的权威结果。此为确定架构，固定上海部署已实现真实 Nakama 身份准入及角色联网；全局调度、任意区块接入与完整正式业务仍待实现，详见 [真实区块联网](BLOCK_NETWORK.md) 与 [联网架构](NETWORK_ARCHITECTURE.md)。

**踩过的坑**：写 Storage 做版本控制时，`version` 传 `""` 表示不做校验；传 `"*"` 会被 Nakama 3.37 判定 `Storage write rejected - version check failed`。

---

## 3. 在线世界数据管线（第一阶段已实现）

**世界地理数据完全通过在线 API 按需获取，服务器在运行时解析并生成高度场地形。不做离线烘焙、不构建地图资产包、不批量下载全球 PBF/DEM，也不预生成战略地图瓦片。** 已实现内部数据服务、运行时栅格/OSM 适配、断点续取、不可变快照与 Godot 地理采样模块；Terrain3D 预览已接入，启动方式与验证要求见 [运行指南](WORLD_DATA_RUNTIME.md)。新增受约束的内陆水体求解与独立生成修订，详见 [水体求解](WATER_SOLVER.md)；完整河网/海岸求解、Nakama 路由和正式区块进程仍待接入；地图 UI 已有首版，详见 [地图选取](MAP_SELECTION.md)；本节同时描述目标流程。

体验参考《无感染区》（Infection Free Zone）的真实地点选图：选定现实位置，在线加载该区域，再转为可玩的世界。本方案不对该游戏内部的接口、缓存或生成实现作推断；建筑与道路仍按 README 的规则只贡献资源，不生成实体。

### 3.1 在线数据源与职责

| 数据 | 在线入口 | 运行时用途 |
|---|---|---|
| OSM 矢量要素 | 公共 Overpass API（JSON；全局队列、预算与有界重试） | 按固定网格范围取得地表、水系、建筑、道路、设施与 POI，不请求行政边界 |
| 地形高程 | Mapzen / Tilezen Terrain Tiles（AWS，Terrarium PNG） | 在线按 XYZ 瓦片读取米制高程，生成 Terrain3D 高度场骨架 |
| 地表覆盖与基础水体掩码 | ESA WorldCover 2021 v200（AWS COG，HTTP Range API） | 运行时读取原始分类，补足 OSM 缺失区域；海岸细化需几何校验 |
| 战略地图底图 | OpenStreetMap Standard 公共 XYZ 瓦片 API | 客户端按当前视口直连，无需 API key；用于显示与点击选区，不提供地点搜索 |

**具体选型、URL、许可、加载预算及探测结果见 [世界数据源选型](WORLD_DATA_SOURCES.md)。** 首版来源已确定，内部服务与 Godot 采样入口已实现，尚未接入正式玩家流程。战略地图使用 OSM 公共瓦片，遵守署名、缓存与当前视口加载政策。公共 Overpass 定为当前游戏矢量后端，新区块首次取数、同区块任务合并、已生成区块复用快照；不以采购托管端点为前置条件。公共服务无 SLA，低请求量是待监测验证的预期，不是可用性保证。

OSM 不是高程数据源；Overpass 返回的海岸线也不保证是可直接填充的闭合海域。WorldCover 的水体分类不是完整的海洋/湖泊分类，NoData 不能当作海洋。首版只开放有效数据覆盖内的地面区块，极区、纯远洋与无法校验的区域不开放生成。

上海完整区块已取得在线高程、地表分类与 OSM 数据，规范化得到 21,481 个要素；锁定源快照可复用，首次取数延迟仍受公共服务影响。高程适合作为几十米尺度地形骨架，分类适合作为材质与生态基底。水体需要独立的水位、河床与跨区块一致性规则；上海使用显式 [游戏化静态水体修订](GAME_STATIC_WATER.md) 提供输入，Terrain3D 地形与独立水面预览已接入，玩家准入待完成。数据边界见 [运行指南](WORLD_DATA_RUNTIME.md#验证)。在线 COG 解码是服务端运行时处理，不设置本地 DEM 批处理或离线地图构建入口。

### 3.2 运行时加载流程

```text
玩家在在线地图上选位置
  → 主服务器解析/登记 BlockId，合并同一区块的并发加载请求
  → 服务端数据适配层按包围盒、精度与数据层请求在线 API
  → 校验完整性与坐标，规范化数据并锁定 DataRevision
  → 区块子服务器在运行时生成地形、水体、材质、植被与资源初值
  → 恢复高度场差异、建造实体、资源余量及其他权威状态
  → 标记区块 ready，下发接入票据与世界版本
```

- 服务端统一管理世界生成数据的地址、凭据、限流、超时、请求去重与缓存。客户端不直接请求权威地理数据；战略底图由客户端直连 `https://tile.openstreetmap.org/{z}/{x}/{y}.png`，按当前视口加载并遵循 HTTP 缓存头，不能解析缓存期限时至少缓存 7 天。不预下载地图包，不接入地点搜索。
- 请求按固定网格和数据层拆成小包围盒，设置单次面积、元素数、响应大小、采样分辨率与并发上限。不查询行政边界，区块使用 `grid-v1` 的固定 0.05° 经纬网格，边界与 BlockId 由坐标直接计算；网格与查询细分是两套尺度。
- OSM 需要完整几何与关系成员；重叠查询按要素类型与 ID 去重，跨边界要素裁剪到区块范围，面积和长度在适当的米制投影中计算。缺失成员、截断响应、无效几何或高程缺失不能当作零值。
- 网络请求异步执行，解析与栅格采样分批处理；地形数据工作线程只读取准备好的不可变采样数据，不在生成回调或每帧中发 HTTP 请求。
- 高度、材质、水体掩码和植被点集均在运行时生成于内存，不要求 `meta.json`、高度 PNG、PMTiles 等预制地图文件。资源初值由服务器计算，客户端接收服务器认可的世界数据与地形/实体同步结果。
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
- 重启时用锁定快照恢复基础世界，再叠加高度场差异、资源余量与居民/建筑等存档。已运行区块不因上游更新而自动重新生成；更换修订须有明确的存档迁移方案。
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
| **godot-sqlite** <br>`2shady4u/godot-sqlite` | v4.9 | 仅在需要 Godot 进程本地数据库时评估；Terrain3D 不提供项目的权威差异账本，现有 Python 数据服务的 SQLite 仍用于源快照与资源 |
| **GDScript Protobuf** <br>Asset Library `lx_lixi` | v2.0.0 | 只有当 Nakama 运行时（Go/Lua/TS）与 Godot 之间需要强 schema 消息时才用。否则 JSON + `PackedByteArray` 足够 |

---

## 5. 已经具备，无需安装

| 能力 | 状态 |
|---|---|
| Jolt Physics | ✅ `project.godot` 已启用（Godot 4.4+ 内置） |
| ENet / 高层多人 API / `MultiplayerSynchronizer` | ✅ 引擎内置 |
| 3D 导航（`NavigationServer3D`） | 引擎内置；地形/建筑的运行时导航更新待实现 |
| headless 专用服务器 | 引擎具备；Terrain3D 方案的无渲染碰撞、原生库和导出组合待验证 |
| Forward+ 渲染器 | 已配置；Terrain3D 材质及平台兼容性待验证 |

---

## 6. 三个容易踩的坑

1. **选型不等于接入完成**：Terrain3D 插件、预览、自检及测试均须完成适配，并验证干净安装。
2. **Terrain3D 是高度场**：任意洞穴、悬空和多层结构用独立实体表达；多人同步、存档与导航更新需项目实现。
3. **别在地形生成回调中请求 API**：按需异步拉取有界区域，校验并准备内存采样后再生成；区块未就绪不接入玩家，重新加载不能重置资源余量或替换锁定的数据修订。
