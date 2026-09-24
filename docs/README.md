# 文档导航

文档按安装、架构、运行与验证分工。当前实现以具体范围和对应报告为准；历史测试数字不代表当前测试总数，也不把设计目标当作已经交付。

## 从哪里开始

| 目的 | 文档 |
|---|---|
| 下一步开发顺序、阶段依赖、范围与验收门槛 | [开发计划](DEVELOPMENT_PLAN.md) |
| M5 正常入口长测、表现预算、当前容量与 R0 扩容门槛 | [M5 完整闭环验收](M5_ACCEPTANCE.md) |
| M4 连续加工、权威射击、据点防御与恢复验收 | [生产与防御](PRODUCTION_DEFENSE.md) |
| M2 居民管理、任务反馈、正常入口 3 居民／双客户端及休眠验收 | [居民管理闭环](RESIDENT_MANAGEMENT.md) |
| M3 权威建造、自动设备施工、扣料退款、碰撞与恢复验收 | [最小权威建造闭环](CONSTRUCTION.md) |
| M1 正常地图／菜单双客户端、Linux 休眠与隔离验证工具 | [M1 跟进验收](M1_NORMAL_ENTRY_ACCEPTANCE.md) |
| M1 俯视操控、三模式按键、隔离验证与未完成验收 | [俯视操控与三模式](TOP_DOWN_MODES.md) |
| 正常游戏入口、连续批次、已部署开发栈及手动操作步骤 | [殖民地游戏入口](COLONY_GAME_ENTRY.md) |
| Go 后端源码、运行、旧存档兼容与迁移验收 | [Go 后端实现与迁移记录](GO_BACKEND_ROADMAP.md) |
| 多区块准备、端口调度与居民离线生产 | [多区块与居民闭环](MULTIBLOCK_COLONY.md) |
| 在线居民显示、任务操作与双客户端一致性 | [在线居民生产闭环](ONLINE_RESIDENTS.md) |
| 居民活动／休眠交接与 Go 抽象推进 | [居民休眠协议](RESIDENT_SLEEP.md) |
| 居民数、区块数、玩家数容量测量及部署决策 | [容量与性能验证](CAPACITY_PERFORMANCE.md) |
| 安装组件、复原插件和自检 | [SETUP](SETUP.md) |
| 启动固定上海 Docker 栈 | [部署操作](../server/docker/README.md)、[按需调度操作](../server/docker/SCHEDULER.md) |
| 了解当前服务边界、端口与容器职责 | [Docker 架构](DOCKER_DEPLOYMENT.md) |
| 空闲区块主动停止与再准入唤醒 | [休眠协议](BLOCK_SLEEP.md) |
| 处理准入中断、专服崩溃和角色状态恢复 | [区块恢复](BLOCK_RECOVERY.md) |
| 理解多人状态所有权和预测 | [联网架构](NETWORK_ARCHITECTURE.md) |
| 测试晚加入、重连和弱网 | [生命周期](NETWORK_LIFECYCLE.md)、[故障测试](NETWORK_TESTING.md) |

固定上海单机按需容器、双人准入、角色检查点与休眠/恢复是已验收基础；后续多区块和居民生产的实现与实测范围统一见 [多区块与居民闭环](MULTIBLOCK_COLONY.md)。多主机、完整游戏领域、40 人容量及公网部署仍需独立实现和验收。

## 世界、地形与玩法设计

| 文档 | 维护内容 |
|---|---|
| [主游戏设计](../README.md) | 世界观与核心循环；俯视角 3D、单角色直接操控、居民自动劳动及建造/管理模式的目标设定 |
| [世界数据源](WORLD_DATA_SOURCES.md) | 外部数据选型、接口、许可、覆盖和精度限制 |
| [世界数据运行](WORLD_DATA_RUNTIME.md) | 服务启动、内部 API、数据版本和实际验收 |
| [Terrain3D 设计](TERRAIN3D_DESIGN.md) | 高度场、碰撞、地形修改与同步边界 |
| [严格水体求解](WATER_SOLVER.md) | 严格模式算法、拒绝条件与 Terrain3D 桥接 |
| [游戏静态水体](GAME_STATIC_WATER.md) | 显式近似模式和上海水面假设；与严格水体验收区分 |
| [上海预览](SHANGHAI_PREVIEW.md) | 可视预览操作、观察点和视觉验收 |
| [地图选取](MAP_SELECTION.md) | UI 与区块选择边界 |
| [离线 OSM](OFFLINE_OSM.md) | 独立离线下载器，非在线区块启动的必需前置 |
| [模拟与 AI 架构](SIMULATION_AI_ARCHITECTURE.md) | GECS / LimboAI 分工、未来领域模拟与持久化要求 |

## 保留的早期联网实验

[角色实验场](NETWORK_ARENA.md) 与 [固定区块联网](BLOCK_NETWORK.md) 是可独立运行的前置验证，保留各自限制。正式后续流程使用 [生命周期入口](NETWORK_LIFECYCLE.md)，不能把早期“不支持晚加入”等局部限制解释为当前全部系统的状态。

本次将弱网与多种子故障矩阵合并为 `NETWORK_TESTING.md`，准入有界恢复与角色快照合并为 `BLOCK_RECOVERY.md`；旧文件已移除，仓库内引用同步更新。部署执行命令主要保留在 `server/docker/`，设计文档不再重复维护整套操作步骤。
