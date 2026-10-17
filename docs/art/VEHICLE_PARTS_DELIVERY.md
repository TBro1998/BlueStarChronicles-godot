# 载具部件与载具工厂交付

本批是可自由组合载具（[VEHICLES.md](../features/VEHICLES.md)）使用的 18 种部件和载具工厂建筑：V1 交付 16 种部件，V3 新增悬浮垫、旋翼，并给全部资产补上连接面标记、挂点和碰撞代理。全部由独立的 Blender 5.2 后台进程生成，没有访问或清空用户的交互场景。

## 资产

| 部件 | GLB ID | 占格 | 三角面数 |
|---|---|---|---:|
| 结构块 | `frame` | 1 | 540 |
| 结构梁 | `beam` | 1×1×3 | 376 |
| 底盘板 | `deck` | 2×1×2 | 448 |
| 斜面装甲 | `slope` | 1 | 108 |
| 装甲块 | `armor` | 1 | 548 |
| 控制核心 | `core` | 1 | 384 |
| 小型发动机 | `engine` | 1×1×2 | 544 |
| 电池组 | `battery` | 1 | 400 |
| 轮子 | `wheel` | 1×2×2 | 584 |
| 转向轮 | `wheel_steer` | 1×2×2 | 936 |
| 履带段 | `track` | 1×1×4 | 1,112 |
| 机械腿 | `leg` | 1×3×1 | 492 |
| 悬浮垫 | `hover` | 2×1×2 | 964 |
| 旋翼 | `rotor` | 1（底面连接，桨盘在格内） | 622 |
| 货箱 | `cargo` | 2×2×2 | 432 |
| 采集臂 | `harvester` | 1×1×2（向前伸出） | 600 |
| 机枪塔 | `turret` | 1 | 392 |
| 座舱 | `cockpit` | 1×1×2 | 212 |
| 载具工厂 | `vehicle_factory` | 建筑 2×2m 单格，高 3.36m（2026-10-17 由 4×2m 收窄） | 1,824 |

共 **19 个 GLB，合计 927,296 字节**，模型合计 **11,518 三角面**。三角面预算：普通部件 1,200 以内，载具工厂 4,000 以内。整车三角面数取决于蓝图：内置模板在 5,000–8,000 之间。

- 源文件：`art/blender/vehicle/vehicle_parts.blend`，每个资产一个 collection。
- 游戏资产：`assets/art/vehicle/`。
- 占格、包围盒、三角面数、调色板、连接面、挂点和碰撞代理：`assets/art/vehicle/manifest.json`（每个资产的 `connections`、`mounts`、`collision_proxy`）。
- 参数化制作：`tools/blender/build_vehicle_parts.py`。
- 预览：`art/previews/vehicle/`。每个资产一张图，外加 `contact_sheet.png` 总览，以及 `assembly_check.png`／`assembly_check_rear.png` 地面拼装对位检查、`assembly_air.png`／`assembly_air_below.png` 悬浮垫与旋翼拼装检查（后者从下方看悬浮垫底面）。

## 规格

- 单位为米，网格 0.5m，坐标与 Godot 一致：+X 右、+Y 上、-Z 前。部件原点位于局部格 (0,0,0) 的中心，与规则内核 `vehicle_parts.gd` 一致，导出时不带额外变换。
- 部件外形不超出其占格。轮子和履带的触地面位于最低格底面附近（轮子离地约 1.5cm），整车由规则内核的原点落地。
- 载具工厂原点在地面中心，占地 2×2m 单格，与建筑碰撞盒一致；2026-10-17 建造粒度改为 2×2m 后，在建模脚本末尾按 X 轴 0.5 压缩，门侧、出坡与桁架比例保持不变。出厂门（卷帘门和警示条纹坡道）朝 +Z，屋顶为青色，俯视角下容易辨认。
- 所有资产共用一个材质，颜色全部来自顶点色，没有外部贴图。调色板写在 manifest 中，与 `vehicle_builder.gd` 的类别配色保持一致。
- **标记（V3）：** 每个资产带三类 Empty/代理，均随 GLB 导出：
  - `CONN_<ID>__<序号>_<方向>`：位于每个外连接面中心，方向为 `px/nx/py/ny/pz/nz`，与 `vehicle_parts.gd` 的连接面一一对应。
  - `MOUNT_<ID>__<名称>`：挂点或转轴，如轮子 `axle`、转向轮 `axle`/`steer`、履带 `sprocket`/`idler`、机械腿 `hip`/`foot`、悬浮垫 `thrust`、旋翼 `spin`、发动机 `exhaust`、核心 `crystal`、货箱 `cargo`、采集臂 `pivot`/`head`、机枪塔 `yaw`/`muzzle`、座舱 `seat`、载具工厂 `exit`。
  - `COL_<ID>_proxy`：贴合占格的盒形碰撞代理，不参与渲染。
- **不包含：** LOD 和动画。运行时目前不使用碰撞代理（载具仍没有物理碰撞），轮子、履带和旋翼也不转动。

## 复现

```powershell
& "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background --factory-startup `
  --python tools/blender/build_vehicle_parts.py -- --overwrite
```

- 输出已存在时，脚本不带 `--overwrite` 会拒绝运行。
- `--asset <ID>` 可重复，只重建指定资产。
- `--skip-render` 跳过预览渲染。
- `--resolution` 设置预览边长，默认 640。
- `--output-root` 改写输出根目录。

全量运行约 21 秒。重建后需要在 Godot 中重新导入：`--headless --path . --import`。

## 游戏接入

- `scripts/art/vehicle_art.gd` 按 ID 懒加载 GLB 并缓存网格，同时开启 `vertex_color_use_as_albedo`：本机导入保留了 COLOR_0，但默认材质不启用顶点色调制。资源缺失时返回空。
- `vehicle_builder.gd` 为每个部件挂一个 `Art` 子节点，按部件朝向旋转；找不到模型时退回每格占位方块。纯规则测试调用 `build(blueprint, false)`，不依赖美术资源。
- `construction_site.gd` 在载具工厂完工后显示工厂模型，施工中仍显示通用施工框架。它通过 `load()` 懒加载，所以只打包规则脚本的专服导出不需要这些 GLB。
- 验收：`test_builder_uses_blender_art_on_the_ground` 检查每个部件都加载了模型，且整车最低点落在地面（误差 3cm 以内）。V3 增加 `test_every_part_ships_art_with_connection_markers_matching_the_rules`（每个部件的 `CONN_` 标记与规则连接面一致）、`test_collision_proxies_hug_the_cells_and_are_never_drawn` 和 `test_the_art_manifest_lists_hover_and_rotor`。在 Godot 中截图检查了三个模板、载具工厂和设计器预览，比例与配色正常。尚未做双客户端实玩下的性能测量。悬浮垫和旋翼只检查了 Blender 预览，还没有在游戏内截图验收。
