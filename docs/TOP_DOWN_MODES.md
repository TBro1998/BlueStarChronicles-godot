# M1 俯视操控与三模式

> 后续更新：实现已提交 `61ea8fc`；正常地图／菜单双客户端实操、Linux 休眠及 Python 基线已补齐，见 [跟进验收](M1_NORMAL_ENTRY_ACCEPTANCE.md)。下文保留首轮当时结果和未完成项，不改写历史证据。

## 本轮范围（实施前固定）

基线版本：`94dcd40`，在现有工作区上增量开发，不覆盖用户的主设计及开发计划修改。

正常入口为 `map_selection → colony_lobby → lifecycle_session`。`LifecycleSession` 复用 `BlockActor/ArenaActor` 权威物理、`ArenaInput` 输入所有权以及现有成员屏障；`BlockSession` 提供地形和旧实验镜头。独立 `field_player.gd` 是非经济实验角色，`preview_observer.gd` 是只读预览步行／飞行相机，二者不接入正常入口，也不以其测试代替本阶段验收。

本轮只修改客户端表现与输入路由，不新增 RPC 字段、存档领域、碰撞或导航版本，不改变居民上限和任何网络超时。三模式共用本地玩家；不接管居民、不暂停世界。管理模式复用已有居民只读投影及已存在的任务按钮，不另建库存；这不代表 M2 全部验收完成。建造只显示不持久化的规划预览，无资源预订、扣除、施工或成功收据。

## 验收案例

1. 自动化：相机相对四向移动；远端输入不被本地路由改写；切换／UI／失焦清零且须释放旧键后重新按下；缩放、俯角及平移边界；退出模式恢复角色跟随。
2. 自动化物理夹具：射线命中坡地、墙体和不同高度目标；墙体阻挡地面规划；无碰撞命中不退回水平面；预览不修改权威世界。
3. 隔离回归：既有角色输入、校正、成员重连、居民连续生产及资源守恒测试，失败原样保留。
4. 图形验证：占位建筑和母舰体块遮挡、旋转缩放、三模式连续切换及 UI 点击。隔离夹具截图不作为正常入口验收。
5. 正常地图／殖民地入口双客户端操作记录：真实地形移动、各自独立镜头、离开／返回、生产继续。此项会推进存档，执行前明确影响；未运行不得勾为通过。

## 实现与操作

**状态：M1 源码实现及隔离验收已完成，正常入口实操和阶段验收尚未完成。** R0 历史偶发断连仍未关闭。没有升级原开发栈、改写已有身份或推进已有殖民地存档。

- 正常客户端的 `LifecycleSession` 创建 `scripts/player/top_down_controller.gd`，并禁用继承的鼠标捕获及第一人称镜头写入。旧角色联网实验、独立居民实验和只读预览保持原控制方式。本轮没有接入 Phantom Camera Host；原生控制器为唯一镜头写者，Phantom Camera 的后续整合不得再叠加第二个写者。
- `ArenaInput.manual_source` 是不经网络同步的本地输入回调，只在输入节点属于本客户端时消费。网络仍只传原有 direction、jump、command_tick，角色状态、预测、校正和重连协议未改。
- `play_mode_state.gd` 使用事件式键状态；模式切换、界面点击、指针进入面板、失焦、成员屏障及重新绑定角色时清理输入。已按住的键要松开再按，避免 UI 操作后自动恢复移动。中键旋转不捕获光标。
- `world_picker.gd` 返回真实物理射线命中，包含位置、法线、碰撞体；无命中保持空结果，不回退到 y=0。当前地形与玩家碰撞可查询；居民现有表现没有选择碰撞，居民定位仍走列表，不宣称已实现世界点击选择居民。
- 建造预览是无碰撞的 4×3×2m 体块。实体遮挡、坡度和本地距离给出文字原因；青色只表示可显示几何预览，不表示已通过权限、完整足迹或资源校验。施工提交禁用，左键不攻击、不放置、不结算。
- 管理页只在管理模式显示；消费原来的库存、区块余量、任务和批次投影，保留既有任务按钮和服务器权限检查。列表观察不接管居民，定位也受玩家周边镜头预算限制。M2 的完整混合操作验收仍待进行。

| 操作 | 按键 |
|---|---|
| 行动／建造预览／管理 | 1 / 2 / 3，或模式按钮 |
| 行动移动、跳跃 | WASD（相机相对）、Space |
| 旋转、缩放 | Q/E 每次 15°，或按中键横向拖动；滚轮 |
| 建造／管理镜头平移 | 方向键；Home 清除偏移并停止观察居民 |
| 预览旋转、取消 | R 每次 90°；右键或 Esc 回到行动 |

### 首版原型参数

| 参数 | 值与理由 |
|---|---|
| 俯角 | 默认 −55°，保留地形高差与建筑侧面；不允许鼠标改成平视。邻近高地／屋顶净空修正只抬高镜头 |
| 透视 FOV | 50°，减少近端体块夸张畸变 |
| 观察距离 | 默认 28m，范围 16–44m；不缩成近身第三人称，也不扩成战略地图 |
| 平移 | 相对本地玩家水平半径 24m，12m/s；返回行动归零，不写角色坐标 |
| 净空 | 从真实静态碰撞取得高度，保持至少 2m；near 0.2m，far 1200m 是渲染／查询预算，不授予情报 |
| 预览坡度 | 中心命中法线不超过 20°；尚不是完整建筑基底验证 |
| 遮挡 | 带 `camera_occluder` 标签的静态体，镜头至本地玩家射线上最多检查 8 个碰撞体，实例透明度 0.8，离开射线即恢复；本地玩家另有透视定位标记。地形不隐藏，远端角色无新增透视标记 |

参数已在占位建筑和母舰体块图形夹具中固定为首版原型值，仍需正常入口手感确认。本轮截图为 Windows Godot 4.7.2、D3D12 Forward+、RTX 5080、1152×768。Compatibility 试跑的实例透明度没有产生同等视觉效果，只有定位标记可见；**不声明 Compatibility 遮挡表现通过**。不同 DPI、小窗口、极端地形和长时间手感尚未验收。

## 本轮验收记录（2026-09-23）

基线 `94dcd40` 加本轮未提交改动；代码摘要见 [source-manifest.json](performance/top-down-m1/source-manifest.json)。没有自动创建 Git 提交。精简结果和明确失败保留在 [acceptance.json](performance/top-down-m1/acceptance.json)。

| 验证 | 结果／证据 |
|---|---|
| 全量 Godot GUT | **65/65**，其中新增 M1 **10/10**；`.cache/m1/gut-final.log` |
| 图形夹具 | **8 项通过**，实际 viewport 按键和鼠标点击，失焦通知注入；不是 OS 断网／切窗测试。`.cache/m1/fixture-final.log`、`.cache/m1/fixture-1790135362849/` |
| 原静态角色联网实验 | 服务端和双客户端通过，包含非法输入与 +20m 校正；`.cache/m1/arena.log` |
| 原真实地形联网 | 服务端和双客户端通过，包含 +20m 校正；`.cache/m1/block-network-2.log`，实际独立目录见日志首行 |
| 生命周期 | 单人→晚加入→强制退出→同身份 epoch 2 恢复通过；`.cache/network-lifecycle/local/202609-6fb0837e12d2ef81/` |
| 俯视双图形客户端短回归 | **6 项通过**；`.cache/online-residents/20260923-111620-91d8ea0f/summary.json` |
| 俯视双图形客户端跨批次耗尽 | **7 项通过**，13 废料 = 12+1，库存最终 13、旁观写拒绝、离开／返回、零资源状态和事件重放；`.cache/online-residents/20260923-113751-0fbc3e06/summary.json` |
| 现场权威崩溃恢复 | 通过；`.cache/field-authority/20260923-112807-e843a32f/` |
| Go | `go test ./...` 通过；`.cache/m1/go-test.log`，未重新执行 race |
| Python 定向回归 | **14/14**（含专服 allowlist / preload 依赖检查），`.cache/m1/python-targeted.log` |
| Python 全量 | **146/147，1 failure**；`.cache/m1/python-all-final.log`，不能声明全量通过 |

隔离图形证据（不是正常菜单入场截图）：

- [占位母舰遮挡／角色可见](performance/top-down-m1/fixture-action-occlusion.png)
- [明确不结算的建造预览](performance/top-down-m1/fixture-build-preview.png)
- [只读管理投影](performance/top-down-m1/fixture-management.png)

### 失败、修正和保留边界

1. 首轮 GUT 54/55，旧 `test_field_player.gd` 把角色自身躯干误认为第一人称镜头前方。保留 `.cache/m1/gut-initial.log`；修正为自身躯干不在视锥、镜头前方 5m 在视锥，未改独立实验角色行为。
2. 原真实地形验证器首轮在准入预检退出：空请求体返回 `block_mismatch`，不是预期的 `world_not_ready`。保留 `.cache/m1/block-network.log`；已补正确 block_id，并改成每次独立归档和失败 summary，后续实际校正回归通过。这不是历史偶发断连根因。
3. 首轮耗尽测试被外层工具的 240 秒预算中断，当时库存 7/13，无脚本错误；不是耗尽通过。保留 `.cache/online-residents/20260923-113004-24f1e47f/harness-interrupted.json` 及日志，第二轮使用原验证器 700 秒预算执行完成，未改 ENet／屏障／租约超时。
4. 交付审查发现本轮最初的客户端控制器 `preload` 会要求精简专服包包含未列入 allowlist 的 UI 脚本。新增静态依赖测试先复现失败（`.cache/m1/server-preload-before-fix.log`），再改为仅在图形客户端分支 `load`，最终依赖检查通过。没有把 UI 加入专服运行流程；该静态检查不代替 Linux 实际导出验收。
5. Python 原有 `test_runtime_images_are_go_only_and_pinned` 要求 Go 1.25.8 digest，当前两个 Dockerfile 使用 1.27.1 且未锁 digest。部署文件和该测试本轮未改；需单独核对镜像升级与不可变锁定策略，不能简单删断言冒称通过。
6. 原开发服务未运行；本轮临时身份容器、专服及 Go 数据库均隔离。测试完成后已清理本轮临时容器和网络，保留脱敏报告、测试数据库及日志，不改真实身份文件。原开发栈未启动、未升级。日志目录中不要公开任何残留私有配置或 token。
7. **尚缺：从真实正常地图／殖民地菜单进入后的双客户端操作记录；生产期间持续切换三模式；OS 失焦体验；Linux 休眠回归；不同窗口和真实地形遮挡手感。** 当前机器缺少对应 Godot/Go 休眠测试镜像，本轮没有为此部署或扩容。既有历史休眠通过记录不冒充本轮复测。

因此本阶段只交付实现和上述隔离证据，**不勾选完整 M1 验收，不宣布 R0、M2–M5 完成，也不宣称正式战斗或权威建造可用**。

## 可重复入口

```powershell
# 无后端：占位图形夹具；去掉 -- --capture 可交互操作
& 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe' --path . res://tools/verify_top_down.tscn -- --capture
# Headless 自动化，不读真实身份／存档
& 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64_console.exe' --headless --path . -s addons/gut/gut_cmdln.gd -gdir=res://tests/godot -gexit
# 需已准备的隔离身份服务；使用独立殖民地数据库，不是正常菜单验收
python -m tools.verify_online_residents --godot 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64_console.exe' --visual --top-down --network-trace --exit-mode leave
# 完整耗尽可耗时约 7–12 分钟；不要用 240 秒外层预算中断
python -m tools.verify_online_residents --godot 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64_console.exe' --visual --top-down --network-trace --exhaustion --exit-mode leave
```

正常入口按 [殖民地入口](COLONY_GAME_ENTRY.md) 运行主场景即可使用新镜头，不需要调试开关。正式存档实操前仍应确认服务版本、身份槽位、区块及备份边界。
