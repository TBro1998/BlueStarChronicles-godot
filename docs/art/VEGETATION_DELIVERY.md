# 农田作物与树木交付

> **2026-10-19 更新：本页描述的 MultiMesh 植被表现层已删除。** 树木与作物现在是 1 m 体素方块
> （`TRUNK`／`LEAVES`／`CROP_WHEAT`／`CROP_RICE`／`STUMP`），地面由方块色表示，不再实例化草叶；
> `land_cover_vegetation.gd` 与 `tools/preview_vegetation.gd` 已从仓库移除。本页保留作为 Blender 资产交付记录——
> `scripts/art/vegetation_art.gd` 仍在，但当前没有运行时代码加载它。现状态见
> [区块植被与废墟](../reference/world/VEGETATION_RUINS.md) 与 [体素世界](../reference/world/VOXEL_WORLD.md)。


本批为脚本生成的低多边形自然资产，与项目现有俯视角原型风格一致。通过独立 Blender 5.2 后台进程制作，未访问或清空用户交互场景。

## 资产

| 模型 | GLB ID | 三角面数 | 当前用途 |
|---|---|---:|---|
| 成熟小麦丛（5 根茎、麦穗、叶片） | `wheat` | 460 | 地类 40 农田，替换细圆柱占位 |
| 远景小麦（保留 5 根茎、简化麦穗） | `wheat_lod` | 120 | 农田远景 |
| 玉米（叶片、果穗、雄穗） | `maize` | 200 | 资产交付及目录预览，尚未加入农田资源池 |
| 阔叶树 | `oak` | 872 | 树木瓦片主体，约 60% 瓦片 |
| 针叶树 | `pine` | 138 | 约 30% 树木瓦片 |
| 枯树 | `dead_tree` | 316 | 约 10% 树木瓦片 |
| 阔叶树 / 针叶树 / 枯树简化版 | `oak_lod` / `pine_lod` / `dead_tree_lod` | 320 / 58 / 208 | 树木远景 |
| 砍伐树桩 | `stump` | 192 | 砍伐完成后显示，有切面及根部 |

共 **10 个 .blend、10 个 .glb**，模型合计 **2,884 三角面**，GLB 合计 **286,612 字节**。合计包含互斥的高低细节版本，不是场景同屏三角面数。

- 源文件：`art/blender/vegetation/`，各自附带预览相机与灯光。
- 游戏资产：`assets/art/vegetation/`。
- 参数、尺寸、分件与统计：`assets/art/vegetation/manifest.json`。
- 参数化制作：`tools/blender/build_vegetation.py`。
- 结构检查及预览拼图：`tools/blender/check_vegetation.py`。
- Godot 目录、世界预览和压力测试：`tools/preview_vegetation.gd`。

统一米制、根部地面原点，Blender Z-up 转 Godot Y-up。小麦约 1.1m，玉米约 2m，阔叶树约 6.5m、针叶树约 7.5m；精确包围盒以 manifest 为准。几何顶点色，无外部贴图依赖；每个分件一个材质表面。树干和树冠分件共用地面原点；非透明双面叶片避免 alpha 排序。

## 游戏接入与边界

`scripts/art/vegetation_art.gd` 缓存 GLB 分件网格，显式启用顶点色材质调制（本机 Godot 导入保留 COLOR_0，但默认材质未打开调制），由 `land_cover_vegetation.gd` 共用 MultiMesh 渲染。

- 原有草仍为 **SimpleGrassTextured**：`addons/simplegrasstextured/textures/grassbushcc008.png`，沿用插件网格及风动材质。本批没有替换草贴图，也没有用 Blender 草丛替换它。
- 农田接入小麦；玉米先交付，不混入现有统一产出 `wheat` 的玩法。未增加玉米库存、作物生长阶段、播种或新经济规则。
- 每块 24m 瓦片使用一个树种，独立稳定哈希选种；树木共享旋转和缩放，树干与树冠对齐。**不额外消耗资源生成 RNG**，既有资源 ID、地面位置、数量和服务端采收判定不变。
- 沿用 5×5、最多 25 块近景瓦片、每帧新建最多两块、水域/陡坡避让；草不生成在废墟碎石地面上。
- 近景之外至 250m 的远景层只使用 `*_lod` 与 `wheat_lod`，按 96m 分块、每帧最多一块，回放原资源 RNG 的前 128 个候选点，不消耗额外随机数；无草、无碰撞、不可采集。近景瓦片加载后对应远景实例隐藏，已采尽的资源在远景中同样隐藏。
- 树木 LOD 标称距离 56m，小麦 36m，按镜头与瓦片中心的水平距离选择，带 ±4m 滞回；Godot 导入自身的网格 LOD 仍保留。整个瓦片切换，可能有可见跳变，不是连续形变。
- 小麦采收后隐藏；树木完成第三次砍伐后隐藏树干/树冠，显示独立树桩。重载瓦片与 LOD 切换不恢复已采资源。
- 树木和作物当前为静态模型，未新加风摆或倒树动画。没有新增物理碰撞/导航阻挡，继续使用既有权威采集距离与射线规则。不得把模型轮廓误认为已配置实体树干碰撞。
- 修改的是客户端表现与测试，未重启服务、发布安装包或更改线上存档。

## 预览

PNG 为本地生成文件，按项目规则不纳入 Git：

- [Blender 拼图](../../art/previews/vegetation/contact_sheet.png)
- [Godot 资产目录](../../art/previews/vegetation/godot_catalogue.png)
- [Godot 林地与农田](../../art/previews/vegetation/godot_world.png)
- [Godot 近景](../../art/previews/vegetation/godot_close.png)
- [25 瓦片农田压力场景](../../art/previews/vegetation/godot_stress.png)
- [性能 JSON](../../art/previews/vegetation/godot_performance.json)

已检查 Blender 六种主体外观、Godot 目录与近景：树木剪影、树桩切面、麦穗、玉米叶片可辨识，材质颜色正确，分件与地面高度对齐。远景小麦保留五根茎和成丛占地，简化穗粒而不降低成丛密度；这是原型级资产，不代表写实植被最终美术验收。

## 验证

- GLB：10/10 结构检查通过，自包含 buffer、顶点色存在、单表面分件、三角面统计与源文件一致。
- 新增 Godot 资产/LOD/资源位置/树桩与采收测试：**4/4，1,150 断言**。
- 原采集回归：6/6 通过。
- 全量 GUT（真实 Forward+ 渲染器）：**122 通过、1 项仅适用于 headless 的测试跳过，4,962 断言**；另以 headless 运行该测试文件 **3/3 通过**，补齐 guard 检查。
- 原世界生成检查：`WORLD_GENERATION_CHECK_OK`。
- 更新了过时的植被预算测试：原测试要求 128 个独立 Mesh 节点，而既有 `Budget.vegetation()` 已返回延迟加载的 MultiMesh 瓦片系统。新测试检查每帧两块、25 块上限、移动剔除、水域过滤及无新增碰撞。
- MultiMesh 变换读回必须使用真实渲染器：本机 `--headless` 的 Dummy 渲染器读回单位变换，不能用于验证隐藏状态。新增相关测试在 headless 模式明确标记 pending，不假报视觉通过。
- 本机 Forward+，1440×960，25 块全农田、24,347 丛小麦、16 块使用远景网格：帧时间中位数约 **16.7ms**、P95 约 **16.8ms**，约 60 FPS，115 draw calls。开启树木/作物阴影并保留插件草，受垂直同步限制，不代表其他硬件或在线场景性能。Godot primitive monitor 不等同于乘实例数后的实际几何预算，未据此宣称总面数。
- 导入阶段仍有现有插件退出时 RID/resource 清理警告，SimpleGrassTextured 仍有旧 shader UID 回退路径警告；独立游戏预览没有脚本错误。本批不修改第三方插件。

## 复现

以下为本机安装路径；其他机器替换 Blender/Godot 可执行路径。

```powershell
# 默认拒绝覆盖；仅在确认不需要保留手工编辑后传 --overwrite。
& "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background --factory-startup --python-exit-code 1 --python tools/blender/build_vegetation.py -- --overwrite
# 可选 --asset wheat（可多次传入）、--seed、--wheat-stems、--resolution、--output-root。
python tools/blender/check_vegetation.py --contact-sheet
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --editor --path . --import
# 以下需真实渲染器，不能使用 --headless。
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --path . --script tools/preview_vegetation.gd
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --path . --script addons/gut/gut_cmdln.gd -gdir=res://tests/godot -gexit
```
