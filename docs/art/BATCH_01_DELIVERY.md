# 首批美术资产交付与验收

范围对应 [Blender 清单第 7 节](ASSET_CHECKLIST.md#7-第一批开工清单)。攻击／防御批次（2026-10-18）新增的路障、掩体、警戒设施目前是程序化占位几何，**不属于本批 Blender 交付**，见 [清单第 5 节](ASSET_CHECKLIST.md#5-防御工事和母舰相关资产)。本批采用低面数、分段装甲、青灰工业结构与琥珀警示色，角色以服装、头盔和背包区分。全部由项目内 Python/bpy 脚本生成，无外部模型、字体或贴图依赖。

## 交付内容

| 类别 | 资产 ID | 数量 |
|---|---|---:|
| 角色 | `commander`, `resident_worker`, `resident_technician`, `resident_medic` | 4 |
| 敌机 | `enemy_melee`, `enemy_wreck` | 2 |
| 枪械、工具 | `rifle`, `cutter`, `hammer`, `repair_tool` | 4 |
| 建筑、施工 | `scrap_store`, `processing_station`, `delivery_point`, `foundation`, `construction_frame`, `construction_props` | 6 |
| 资源、物流 | `scrap_small/medium/large`, `alloy`, `crate_raw/finished/general`, `pallet`, `rack` | 9 |
| 环境 | `rock_small/medium/large`, `bush_a/b`, `grass_sparse/dense/dry` | 8 |

共 **33 个独立模型、33 个 .blend 源文件、33 个 .glb 文件、35 段骨骼动作**。全套静态网格合计 22,768 三角面，GLB 合计 2,433,452 字节，约 2.32 MiB。每项独立 GLB 只有一个合并网格，多材质槽共用统一配色；无纹理贴图需求。

- 源文件：[art/blender/batch_01](../../art/blender/batch_01/)，含灯光、相机，可直接重渲染；`art/.gdignore` 防止 Godot 再次导入源文件。
- 游戏文件：[assets/art/batch_01](../../assets/art/batch_01/)。
- 参数与统计：[manifest.json](../../assets/art/batch_01/manifest.json)，包含骨骼、动画、挂点、尺寸、三角面数、碰撞代理尺寸与输出路径。
- 本地生成预览（PNG 不纳入 Git；首次查看前运行文末生成命令）：以下图片链接指向本机产物。统计 JSON 随交付保留。
- 全套预览：[contact_sheet.png](../../art/previews/batch_01/contact_sheet.png)。
- Godot 生产防御组合：[godot_loop.png](../../art/previews/batch_01/godot_loop.png)。
- Godot 目录：[godot_catalogue.png](../../art/previews/batch_01/godot_catalogue.png)。
- 近景 / 远景：[godot_close.png](../../art/previews/batch_01/godot_close.png)、[godot_far.png](../../art/previews/batch_01/godot_far.png)。
- 动作中间姿态：[godot_poses.png](../../art/previews/batch_01/godot_poses.png)。

## 骨骼、动作和坐标

使用米制。建筑原点在地面，人物原点在脚底；Blender +Y 朝前、Z 朝上，对应 Godot -Z 朝前、Y 朝上。居民三套外观与指挥官使用同一套 19 骨结构，采用刚性分段权重，适合工业防护服的低面数风格。

- 指挥官：`idle`, `walk`, `aim`, `shoot`, `hit`, `death`。
- 每套居民：`idle`, `walk`, `carry_walk`, `pickup`, `putdown`, `process`, `build`, `evade`。
- 敌机：`idle`, `move`, `attack`, `hit`, `destroy`。
- 人物骨骼挂点：`weapon_socket`, `cargo_socket`, `back_socket`。枪械独立节点：`GripSocket`, `MuzzleSocket`；工具：`GripSocket`, `ToolTip`。设备与交付点节点详见 manifest。
- 循环由 Godot 表现脚本根据 manifest 设置；一次性动作以正向动作片段交付。动作是原地动画，不驱动游戏移动。

## 游戏接入

`batch_01.gd` 缓存场景和静态网格，`batch_actor.gd` 只播放表现动作。

- 正常联机入口的指挥官胶囊替换为带枪模型；移动、死亡与本地开枪姿态接入现有表现层。
- 居民按稳定 ID 选择三套外观；空手、搬运、加工、避险以及货物状态变化驱动动作。远于 36m 保留原简化胶囊，停止远景骨骼更新，标签与货物沿用原距离预算。
- 采集点使用废料堆，交付点使用卸货平台；仓台在施工和完工时切换框架与完整网格，附带外部加工工位和施工道具。
- 敌机使用装甲与钳爪模型；确认受击、对玩家造成伤害和击毁时播放动作，随后显示残骸。
- 本地自然装饰使用草、灌木和岩石，沿用公共土地类别、水域过滤、128 件上限与 56m 可见预算。不会按真实街区生成建筑实体。
- 场景不新增权威碰撞、资源计算、攻击判定或网络字段。仓台阻挡体随 2026-10-17 的 2×2m 单格改为 **2×2×2m**（旋转不再改变占地），模型同时按 X 轴 0.5 收窄到约 1.96×1.9m，代理盒为 1.94×1.94×2m；外部加工工位为装饰，不单独阻挡导航。
- manifest 内碰撞代理可由 `Art.proxy()` 显式创建，独立验收场景使用它检查尺寸；GLB 本身不夹带自动碰撞。
- Windows 客户端、隔离客户端和 Linux 服务端 staging 已包含所需 art 脚本、GLB 与 JSON。Blender 源文件和预览不进入客户端资源。

独立验收场景：[scenes/preview/art_batch_01.tscn](../../scenes/preview/art_batch_01.tscn)。Q/E 旋转，滚轮缩放，Tab 切换组合场景/33件目录，空格切换动作。与正常入口一致使用 55° 俯视角，并对 16m、44m 距离另行截图。

## 已执行验收

- Blender 5.2.1 后台批量生成成功，静态全套预览与瞄准姿态检查通过；曾发现抬臂后枪口上翘，已修正枪械静止朝向与手臂旋转基准。
- GLB 结构检查：33/33 通过；输出自包含、无外部 buffer；模型、骨骼和动作名称与 manifest 相符。
- Godot 4.7.2 导入检查：每项宽高深与 Blender 米制数据一致，人物脚底与身高正确，挂点存在，骨骼与全部动画轨道可解析，动作实际改变骨骼姿态。
- Godot 目录、组合场景、近远旋转截图与 35 段中间姿态已检查；居民外观、仓台屋顶标识、敌机剪影和三种货箱颜色可区分。
- 全量 GUT：**101/101 测试通过，3,795 项断言**。涵盖新增 art 检查及现有建筑碰撞、居民只读权限、表现预算、相机、生产、防御等回归。
- 打包 Python 回归：**10/10 通过**，覆盖 Windows staging、Docker staging 约束与隔离客户端资源目录。
- 本机 Forward+ 组合场景：约 60 FPS，帧耗时 P95 16.819ms，341 draw calls；64 个完整居民同时播放动作：约 60 FPS、P95 16.84ms、1,494 draw calls。统计来自 [godot_performance.json](../../art/previews/batch_01/godot_performance.json) 与 [godot_stress.json](../../art/previews/batch_01/godot_stress.json)。游戏 viewport 1152×768，截图窗口 1440×960；测量受当前垂直同步限制，不代表最大容量。

验收边界：本轮为首批资产交付、离线 Godot 视觉/性能检查和已有逻辑回归；没有重新启动完整双客户端联网闭环，也未重新发布 Windows/Linux 安装包。动作已全部交付，实际游戏只接入已有状态能可靠驱动的片段；居民施工、指挥官持续瞄准等仍可由后续玩法状态调用。远景使用现有简化代理和 Godot 导入 LOD，未另做每件资产的手工 LOD 网格。本批为统一原型美术，后续角色精修与大规模同屏材质合批仍有空间。

导入日志中出现现有 Steam/扩展插件在后台 editor 进程中的动态库占用及插件退出警告；独立游戏渲染与最终全量测试没有脚本错误。未关闭用户已打开的编辑器或 Blender。

## 复现命令

使用本机 Blender 路径；其他机器应替换为其安装路径。脚本强制后台运行以保护交互场景，默认拒绝覆盖既有输出。

```powershell
& "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background --factory-startup --python tools/blender/build_batch_01.py -- --all --overwrite
# 单项重建、预览分辨率及输出根目录均可配置。
& "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe" --background --python tools/blender/build_batch_01.py -- --asset scrap_store --overwrite --resolution 768
python tools/blender/check_batch_01.py --contact-sheet
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --editor --path . --import
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --path . scenes/preview/art_batch_01.tscn -- --art-capture
& "E:\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe" --headless --path . --script addons/gut/gut_cmdln.gd -gdir=res://tests/godot -gexit
python -m unittest tests.test_windows_deployment tests.test_docker_deployment tests.test_normal_entry_sandbox
```

`--overwrite` 仅重建指定的批次交付物；应先保留对这些源文件做过的手工修改。颜色在 `PALETTE`、批次数量在 `ASSETS`、尺寸和构件数量在具名建模函数内集中定义；随机碎料和植被使用固定种子。拼图脚本的可选 `--contact-sheet` 需要 Pillow，GLB 结构检查仅使用标准库。
