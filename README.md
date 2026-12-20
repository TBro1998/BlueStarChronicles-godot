# 蓝星纪 · Blue Star Chronicles

《蓝星纪》是我在闲暇时间用 AI 辅助开发的一款 3D 多人殖民生存游戏。最初我用的是 Unreal Engine 5.8（UE 5.8），做了一段时间后发现，即使有 AI 帮忙，一个人用 UE 开发的效率还是偏低，于是就换成了 Godot。

**项目目前已搁置**，我索性把源码放出来，和大家分享这次尝试。现在 GPT-6.3-Astra 出来了，如果今天再做这个项目，我估计开发效率会比当时高不少。

设计这款游戏时，我想把《方舟：生存进化》的沙盒生存、《环世界》的大世界地图、《无感染区》对真实地理信息的运用，以及《我的世界》（Minecraft）的体素建造结合起来。

你可以在真实地理地图上选择降落地点，亲自勘探废墟，也可以指挥居民建设据点，与其他殖民集团争夺资源。

公元 2177 年，人类文明崩溃已有一百年。一艘逃离星际战争的殖民母舰抵达地球。对急需重建工业的船员来说，旧城市就是矿藏。人类早已把钢铁炼好，制成了桥梁、厂房和高楼。如今，你要从长满灌木的街巷里把它们找回来。

[游戏设计](游戏设计.md) · [开发进度](docs/DEVELOPMENT_PLAN.md) · [操作指南](docs/features/CONTROLS_ENTRY.md) · [开发文档](docs/README.md)

## 从一片废墟到一座据点

- **沿旧路勘探。** 现实中的道路、建筑轮廓和河流决定了地表的样貌。沿着开裂的路面寻找残墙，向下挖掘，回收废料、零件和合金。
- **和居民分工。** 你可以用第一人称或肩后第三人称搜集物资，也可以切换到建造模式，选址放下仓台蓝图。居民会搬运材料、完成施工，再把回收物送去加工。
- **守住生产线。** 用围墙和路障封住缺口，布置炮塔与警戒设施。战斗结束后，救治伤员，修复据点。补给充足时，打开战略地图，带上物资前往下一个区块。

## 开发进度

项目已分阶段完成地图选区、居民劳动、建造加工、据点防御和跨区远征的小规模联机测试。体素地形、新视角和载具组装仍需长时间多人实测。当前多区块开发环境每个区块限 2 人，长期目标是支持单区块 40 人 PvP。

详细记录见[建造与战役](docs/features/CAMPAIGN.md)、[体素世界](docs/reference/world/VOXEL_WORLD.md)和[载具组装](docs/features/VEHICLES.md)。

## 在本地运行开发版

开发环境使用 Godot 4.7.2、Git、Bash、Python 3 和 Docker Compose。客户端通过 Nakama 登录，由 Go 服务分配区块，连接运行在 Docker 中的 Godot 专服。游戏存档使用 PostgreSQL。

### 获取源码和插件

在 Bash 中执行以下命令。Windows 可使用 Git Bash。

```bash
git clone --recurse-submodules https://github.com/TBro1998/BlueStarChronicles-godot.git
cd BlueStarChronicles-godot
bash tools/install_addons.sh
```

安装脚本会初始化 GECS 子模块并安装 Terrain3D 和 netfox。首次克隆还需手动补齐 godot_voxel 1.7、LimboAI、Nakama Godot SDK、Phantom Camera、SimpleGrassTextured 等依赖。插件目录和自动加载项见 [project.godot](project.godot)，版本与自检步骤见[组件安装说明](docs/reference/SETUP.md)。

### 准备世界并进入游戏

1. 导入目标区域的 OpenStreetMap 数据。高程与地表覆盖数据会在运行时按需下载，首次进入时请选择已导入数据覆盖的地点。参见 [OSM 导入指南](docs/reference/world/OFFLINE_OSM.md)。
2. 配置并构建本地服务，使用 `compose.yml`、`scheduled.yml` 和 `multi.yml` 启动多区块环境。参见 [Docker 部署](server/docker/README.md)和[多区块配置](docs/features/RESIDENTS.md#multiblock)。
3. 用 Godot 导入根目录的 `project.godot`，等资源导入完成后按 `F5`，从[地图选择场景](scenes/map/map_selection.tscn)进入游戏。

进入地表后，用 `WASD` 移动，按 `V` 切换视角，按 `B` 打开背包。`F1`、`F2`、`F3` 分别切换行动、建造和管理模式，`M` 打开战略地图。

## 地图与数据来源

地图与地理要素来自 [© OpenStreetMap 贡献者](https://www.openstreetmap.org/copyright)，高程来自 Copernicus DEM GLO-30，地表覆盖来自 ESA WorldCover。各数据集的用途、覆盖范围和许可见[世界数据源](docs/reference/world/SOURCES.md)。
