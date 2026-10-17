# 防御工事资产交付（路障／掩体／警戒设施）

> 状态：**完成首批 Blender 成品建模、游戏接入、隔离图形验收与 Linux 服务端镜像重建；未切换正在运行的服务容器。**
> 对应 [Blender 清单第 5 节](ASSET_CHECKLIST.md#5-防御工事和母舰相关资产) 的 P1 三项。攻击／防御批次（2026-10-18）接入的规则与建造流程不变，本批只替换客户端外观。

## 交付内容

| 资产 ID | 游戏用途 | 尺寸（米，X×Y×Z） | 三角面 | 表现要点 |
|---|---|---|---:|---|
| `barricade` | 低矮路障 | 1.76 × 0.62 × 0.93 | 1,720 | 混凝土基座、双端柱、三层琥珀／象牙警示横梁、红色反光片 |
| `bunker` | 满高预制掩体 | 1.90 × 1.92 × 2.00 | 1,348 | 前脸射击孔凹槽与托梁、四角立柱、后门与配电箱、**空的**顶部环形枪座、锈迹补丁 |
| `sentry` | 警戒设施（只给射程加成） | 1.20 × 1.20 × 2.62 | 1,220 | 底板与地脚螺栓、桅杆＋三层撑杆与笼架、控制箱、灯头与三枚**自发光**镜片、天线、顶部警示灯 |

共 **3 个独立模型、3 个 .blend 源文件、3 个 GLB、6 张预览（正／背两面）**，合计 4,288 三角面。无骨骼、无动画、无贴图依赖；GLB 合计约 0.4 MiB。

- 源文件：[art/blender/defense](../../art/blender/defense/)，只保留一套摄影棚灯光／相机，可直接重渲染。
- 游戏文件：[assets/art/defense](../../assets/art/defense/)。
- 参数与统计：[manifest.json](../../assets/art/defense/manifest.json)，含尺寸、挂点、碰撞代理、自发光分件、预览路径。
- 预览（PNG 为本地产物，不纳入 Git）：`art/previews/defense/<id>.png`（背面／屋顶视角）与 `<id>_front.png`（正面视角）。

## 尺寸与坐标契约

沿用 [清单第 2 节](ASSET_CHECKLIST.md#2-殖民地建筑和生产设施) 的单层平地口径：**米制、原点在地面基准、每项各占一个 2×2m 地面格，不拼接**。

- 三件资产都是"地面烘焙"：网格最低点固定在 y=0，导出后 Godot 侧不需要再抬高；建筑体原点在地面上方 1m，所以统一下移 1.0m 即落地。
- 路障 0.93m 高，低于授权的 **1.0m 碰撞盒**：站立角色肩部射线从上方通过（挡人挡车不挡子弹），与 [CAMPAIGN 防御说明](../features/CAMPAIGN.md) 的规则一致。碰撞盒本身仍由 `construction_site.gd` 生成，未改动。
- 掩体 2.00m 高，顶部与 2×2×2m 碰撞盒上表面齐平；顶部环形枪座是空座，**不产生第二件武器**。
- 警戒设施 2.62m 高、底座 1.20×1.20m，落在格子中央；只作为同业主炮塔 +6m 射程（上限 +12m）的支撑结构。
- 没有新增权威碰撞、资源计算、攻击判定或网络字段。GLB 内不含碰撞体，manifest 的代理盒仅供验收场景显式创建。

## 游戏接入

- `scripts/art/defense.gd`：防御批次目录，缓存场景与静态网格，`prop()` 落图、`socket()` 读 manifest 挂点并换算到 Godot 基。
- `scripts/simulation/construction_site.gd`：
  - `DEFENSE_ART` 记录三件的授权尺寸，`_defense_mesh()` 在尺寸漂移超过 6cm 时 `push_warning`，不静默缩放。
  - 路障和掩体在完工时挂成品网格；施工中和取消时仍用共用 `construction_frame`。`BunkerSlit` 由“射击孔条”改为承载成品的容器节点（施工时隐藏），警戒设施由 `SentryMast/Art` 承载。
  - 炮塔底座、炮管、围墙等既有分支未改动；`muzzle_point()` 等表现逻辑继续按原节点读取。
- 服务端白名单：`tools/prepare_docker.py` 增加 `art/defense` 脚本与 `assets/art/defense` 目录；同时补齐 10 月 16–17 日改动后缺失的 13 个脚本（`player/view_mode`、`player/top_down_controller`、`map/map_selection`、`map/osm_map`、`map/expedition_navigation`、`world/land_cover_vegetation`、`world/ruin_field`、`world/ruin_presentation`、`art/ruin_art`、`art/vegetation_art`、`player/backpack_hud`、`player/play_mode_state`、`player/world_picker`、`player/armor_slots`、`player/backpack_cell`）。旧白名单会让 Linux 导出在 `lifecycle_session.gd` 预加载 `view_mode.gd` 时直接编译失败。

## 验收

**规则与资产测试（headless GUT）**

```bash
"E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --headless --path . \
  -s addons/gut/gut_cmdln.gd \
  -gtest=res://tests/godot/test_art_defense.gd,res://tests/godot/test_defense_terrain.gd,res://tests/godot/test_construction.gd,res://tests/godot/test_art_batch_01.gd -gexit
```

26 项全部通过（1,328 断言）。新增 `test_art_defense.gd` 检查：三件资产各自单网格导入、Blender→Godot 尺寸换算、地面原点、无自带碰撞、挂点可读、路障低于 1m、掩体填满 2m、警戒设施灯片经 GLB 导出仍为自发光。`test_defense_terrain.gd` 改为断言成品网格与碰撞盒位置，并覆盖施工阶段隐藏成品。

**隔离图形验收**

```bash
"E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --path . \
  res://tools/verify_defense_art.tscn --rendering-method gl_compatibility \
  -- --capture <绝对目录>
```

输出 7 张截图（三件成品、三件施工中、布局俯视）与 `report.json`。该夹具只说明画面能渲染、三段世界高度断言成立，**不是美术通过标准**；实际观感需人工复核截图。

**人工复核结论（2026-10-17）**

- 路障：三层横梁的琥珀／象牙斜纹在 3m 视线距离清晰，低于准星线；基座与端柱轮廓能读出"永久路障"而不是箱子。
- 掩体：正面射击孔槽＋托梁可辨，四角立柱把体块拆开，后门／配电箱给背面层次；顶部空枪座在俯视下不会误读成炮塔。
- 警戒设施：桅杆笼架与灯头在黑夜里靠三枚自发光镜片定位；底座与撑杆能在俯视局布中与炮塔、围墙区分。
- 已知取舍：警戒设施灯片在 Filmic 色调下偏奶白而非深琥珀，属于发光强度 3.0 的正常高光；若要更暖需在资产侧降低发光强度并加深基色，本批未改。

## Docker 镜像

`python -m tools.prepare_docker --field` 后按三份 Compose 文件构建：

| 镜像 | 构建前 | 构建后 | 说明 |
|---|---|---|---|
| `bsc-block:godot-4.7.2-local` | `ca5f153aa951` | 见 `after-images.txt` | 含新 art 脚本／GLB 与补齐的白名单脚本 |
| `bsc-admission:local` | `166ba2545605` | `53df6839eb0b` | 同源码重建 |
| `bsc-scheduler:local` | `8830d804268c` | `f18a6044921e` | 同源码重建 |
| `bsc-world-data:local` | `97627b004052` | `97627b004052` | 源码未变，构建命中缓存，镜像 ID 不变 |

构建前的四个镜像已按时间戳另打 `bsc-rollback-*:<stamp>` 标签，可回滚。

**已部署（2026-10-17 14:30 UTC+8）**：按 prepare → backup → switch → verify-state 完成替换，专服固定镜像更新为 `sha256:4568ed5c6a84…`，六个服务全部 healthy，21 张表里 19 张 digest 完全一致，唯一变化是切换期间一条空闲经济 tick。记录与回滚标签见 `.cache/deployment-upgrade/defense-20261017-143000/RESULT.md`（本地，未入库）。

**未验证**：完整玩家入场与联网回归未跑（需要真实客户端，且会主动制造容器故障）。

## 重新生成

```bash
# 全部重建（已有输出需 --overwrite）
"C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" --background --factory-startup \
  --python tools/blender/build_defense.py -- --all --overwrite
# 单件重建
... --python tools/blender/build_defense.py -- --asset bunker --overwrite
# 两面预览
... --python tools/blender/preview_defense.py -- --asset bunker
```

脚本只覆盖自己命名的输出，重复运行不会叠加对象；`--background` 保证不碰用户正在编辑的场景。
