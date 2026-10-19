# 建筑废墟交付记录

> **2026-10-19 更新：本页描述的地表碎石表现层已删除。** 废墟现在是埋在地下的 1 m 体素方块
> （`RUIN_CONCRETE`／`RUIN_REBAR`／`RUIN_SLAG`），由 `VoxelWorldGenerator` 生成、挖开即删方块；
> `ruin_field.gd` 与 `ruin_presentation.gd` 已从仓库移除。本页保留作为 Blender 废墟件与旧表现的交付记录，
> 那些模型（`scripts/art/ruin_art.gd` 引用的 GLB）现在没有运行时代码加载它们。现状态见
> [区块植被与废墟](../reference/world/VEGETATION_RUINS.md) 与 [体素世界](../reference/world/VOXEL_WORLD.md)。


OSM 建筑在区块世界中表现为**纯废墟**：不还原房屋造型，不逐栋摆放独立模型。客户端把相邻建筑的碎石合并为连片地面，再在其上散布 Blender 制作的废墟件。全部为视觉表现，无碰撞，不进入服务端判定。世界侧规则见 [区块植被与废墟](../reference/world/VEGETATION_RUINS.md)，占地数据见 [离线 OSM v8](../reference/world/OFFLINE_OSM.md#废墟占地版本osm-blocks-v8-building-footprints)。

## 资产

| 资产 | 用途 | 说明 |
|---|---|---|
| `ruin_chunks` | 通用散布 | 9 块不规则混凝土/砖块，尺寸随所属建筑堆积厚度放大 |
| `ruin_slab` | 厚堆积处 | 倾斜断裂楼板，露出钢筋 |
| `ruin_wall` | 占地边缘 | 5 段参差、倾斜的残墙碎块与抹灰碎片；建筑越高，边缘残墙越多（1～3 段） |
| `ruin_beams` | 工业 / 大型建筑 | 钢梁、锈蚀梁与管道 |
| `ruin_overgrowth` | 通用散布 | 4 团苔藓覆盖 |
| `ruin_scrap` | 挖掘点标记 | 锈色为主的废料堆，放在权威代表点上，已挖空的不显示 |

- 单件三角面上限 400，顶点色（`Col`，FLOAT_COLOR / CORNER）+ Principled 材质，米制，原点在底部接地处。
- 碎石地面由 `ruin_presentation.gd` 运行时生成，不是 Blender 资产：2m 网格、节点随机扰动、随机对角线翻折，颜色按建筑类型（街区/工业/小型/住宅）取色，薄层取泥土色。

## 文件

- 脚本：`tools/blender/build_ruins.py`（尺寸、数量、随机种子在 `SPECS`，`--overwrite` 才覆盖已有产物）、`tools/blender/check_ruins.py`（清单、面数、GLB 检查，`--contact-sheet` 输出总览）。
- 源文件：`art/blender/ruins/*.blend`；游戏资产：`assets/art/ruins/*.glb` 与 `manifest.json`；预览：`art/previews/ruins/`。
- 游戏接入：`scripts/art/ruin_art.gd`（网格缓存、顶点色材质、地面材质）、`scripts/world/ruin_field.gd`（碎石高度场）、`scripts/world/ruin_presentation.gd`（250m 流式、散布、标记、说明文字）。

## 边界

- 服务端、权威执行器、废墟 ID、代表点、`remaining` 余量、4m 挖掘距离和采集 RNG 均未改变。拼接只是客户端地面效果，不合并为一个实体。
- 旧版的 `ruin_heap_*`、`ruin_spread`、`ruin_rubble` 房屋式/独立堆产物不再使用，清单已排除；重建后应手动删除这些旧的 `.glb`/`.import`/`.blend`/`.png`。

## 复现

```powershell
& "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background --factory-startup --python-exit-code 1 --python tools/blender/build_ruins.py -- --overwrite
python tools/blender/check_ruins.py --contact-sheet
```

## 验证状态

2026-09-29 本机验证：

- Blender 5.2.1 后台构建 6 件，`check_ruins.py` 通过：共 698 三角面，GLB 合计 72,940 字节。总览图见 `art/previews/ruins/contact_sheet.png`，均为不规则碎块，无房屋造型。
- Godot 4.7.2 导入完成。GUT（非 headless，MultiMesh 变换回读需要真实渲染器）运行 `test_ruin_presentation`、`test_presentation_budget`、`test_harvesting`、`test_vegetation_art`：17/17 通过，共 1,866 断言。`verify_world_generation.gd` 输出 `WORLD_GENERATION_CHECK_OK`。
- Python `tests.test_world_data` 与 `tests.test_local_osm` 共 42 项，41 项通过。`test_pbf_extract_and_runtime_without_overpass` 仍断言要素数为 1，但 v7 起建筑代表点也作为要素保留，与本次改动无关。
- 游戏内实际观感、250m 范围下的帧耗时，以及 v8 重新导入后的真实拼接效果，尚未验收。
