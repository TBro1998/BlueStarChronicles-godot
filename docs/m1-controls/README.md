# M1 俯视操控与三模式：实现及验收

> **当前状态：M1 已完成。** 正常入口跟进验收位于前半部分，首轮实现与失败记录位于后半部分。后续 M2–M5 也已收口；历史段落中的阶段待办不再代表当前计划。 见 [开发计划](../DEVELOPMENT_PLAN.md)。

> 本文合并同主题的协议、实现与验收资料。带日期的结果保留当时范围；当前阶段状态以 [开发计划](../DEVELOPMENT_PLAN.md) 为准。

<a id="entry-polish"></a>

## 现有入口与操控体验完善（2026-09-24）

> **本项实现及图形验收已完成；当前合并工作区回归受阻。** 验收后的并行美术代码加入 `art/batch_01` 的专服预加载依赖，最终 Python 复测 **182/183**。用户明确选择保留并行改动并记录阻塞，由美术任务补齐，不在本项覆盖它们。下表 **183/183** 是此前入口版本的真实结果，不代表当前合并工作区通过；最终失败见 `.cache/entry-polish/python-delivery.log`。

### 实施前固定范围

基线 `b03c32c`；范围限定为现有客户端入口、镜头和信息呈现。验收规模为 **2 玩家／3 名居民**，不调整服务端容量、权威碰撞、协议、存档或网络超时。

- 菜单身份：使用原 device 身份重新认证；每次请求最多恢复一次，刷新失败可手动重试。过期／身份服务暂不可用不得丢弃未确认命令或更换 command_id；覆盖准备、下载、读取、写入及身份切换。
- 图形矩阵：正常地图→殖民地→现场入口，Forward+ 和 Compatibility，960×640、1152×768、1600×900 窗口；三模式、管理滚动、退出返回、窗口缩放和失焦。记录实际 viewport、OS 截图尺寸及渲染器。
- 镜头：保持 20–150m 缩放、24m 平移，检查相机周围和近裁剪面的静态碰撞净空；使用高于原 128m 查询起点的山坡／屋顶夹具回归。只修改镜头，不改玩家坐标。两种渲染器均须可辨识被遮挡的本地角色。
- 可读性：管理及建造面板在最小支持窗口内可滚动访问全部按钮，长居民 ID 不撑破面板；保持明确的权限、过期、请求中与失败文字。
- 自动化覆盖恢复成功、连续拒绝、认证故障、同一待确认命令重试、镜头边缘净空与材质恢复。真实地形正常入口和极端碰撞夹具分别报告，不将夹具当作正常入口证据。

执行使用全新隔离沙箱，仅推进该沙箱身份和存档；结束时备份并清理本轮容器。结果在本文和 M2 原总结补充，失败保留，未运行的验收不标通过。

### 实现结果

- `colony_lobby.gd` 的区块准备／下载／读取／写入共用身份恢复：服务端拒绝后使用保存的 device 重新认证，每个请求最多恢复并重发一次。连续拒绝或身份服务中断退回可重试状态，不创建新本机身份，不删除待确认命令，不改 `command_id`。无效 HTTP 回执同样保留待确认操作；读取失败清除旧权限视图。忙碌期间不能切换身份，切换后重新准备数据。
- 相机在中心及周围 1m 的九个采样点查询静态碰撞，垂直查询预算改为相机 `far=1200m`；相机只向上修正，采样点保持 2m 净空。平移焦点也使用该查询预算。极高净空时放大仅本地可见的定位标记，避免角色变成不可辨认的小点；不修改角色、居民、碰撞和导航。
- 标记为 `camera_occluder` 的网格使用独立复制的 BaseMaterial3D 表面材质，alpha 乘以 0.2，支持 Forward+ 和 Compatibility；只在首次遮挡时分配，遮挡结束／退出时恢复原 override 和表面材质，不修改共享资源。自定义 ShaderMaterial 保持原样，仍有本地定位标记兜底。
- 建造面板增加可滚动内容并保留底部生命／反馈空间；管理面板随 viewport 高度调整，长 ID 不撑宽选择器，详情换行。世界标签只显示管理模式当前选中的居民短称，完整 ID 留在列表／详情。行动工具提示更新为已有单发射击。
- `BSC_PERFORMANCE_PROBE=1` 下附加只读布局、渲染器与恢复结果证据，不记录 token/device，不提供游戏写入钩子。测试沙箱支持 `--token-ttl` 和逐客户端 `--renderers`，默认 TTL 仍为 7200 秒；不修改真实栈配置。

### 验收结果与产物

版本：`b03c32c` 加本轮工作区改动，未自动提交。Windows Godot **4.7.2**、RTX 5080、125% DPI；Forward+ 使用 D3D12，Compatibility 使用 OpenGL 3.3。正常入口仍是地图选区 `grid-v1/6029/2424` → 殖民地 → 权威现场，**2 玩家／3 居民**。仅恢复已有 SHA-256 校验地理缓存，没有预置身份、库存或居民。

本机证据根目录 `.cache/entry-polish/`，不入库；汇总见该目录 `acceptance.json`。`source-manifest.json` 是收尾时工作区 SHA-256 快照，明确标记并行美术修改过的重叠文件；它不是之前图形验收版本的完整源码锁定，不用其哈希替代此前测试版本。正常入口最终沙箱 `.cache/normal-entry-sandbox/20260924-144804-c4dda529/` 已完成身份／领域／调度冷备份并清理，仅推进隔离测试存档。

| 验证 | 结果 | 本机证据（相对证据根目录） |
|---|---|---|
| GUT 全量 | **98/98**；新增菜单恢复 6 项、极端净空 1 项、标签选择 1 项；原遮挡测试增强为材质恢复与复用断言 | `gut-reviewed.log` |
| Python 全量 | 本项版本 **183/183**；新增等待正确模式样本及只重试明确未发键的前台拒绝。**最终合并版 182/183**，见上方阻塞说明 | `python-reviewed.log`（通过）、`python-delivery.log`（并行美术依赖失败） |
| Go 全量非缓存 | `go test -count=1 ./...` 通过；宿主 Go 1.27.0，未重建 Linux 专服／后端镜像 | `go-reviewed.log` |
| 正常入口身份过期 | 隔离 Nakama TTL=15 秒，菜单停留超过 TTL 后认领、登记、读取与进入成功；日志记录拒绝后恢复 | `matrix-retest/checks.json` 前四项、`controls/summary.json` 的恢复记录 |
| 身份服务中断 | 仅停止本轮 Nakama，登记无未认证写入；重启后刷新同一待确认登记，重复刷新仍只有 1 居民，再正常登记到 3 | `matrix-retest/identity-outage-pending.png`、`matrix-retest/checks.json` |
| 两渲染器窗口矩阵 | **2×3×3** 模式路由及面板边界检查全部通过；客户区 **960×640、1152×768、1600×900**；管理页滚动到底可见防御按钮 | `matrix-final-pass/*-metrics.json`、`*-management-bottom.png`；其汇总尾部滚轮失败不算该轮完整通过，见下文 |
| 操控与返回 | **14/14**：两端滚轮 16–44m、旁观只读、定位不移动角色、真实 W 移动只作用本地、OS 失焦／返回不续走、再次过期后返回保留身份且 epoch 递增、日志无运行错误 | `controls/summary.json`、`focus-*.png`；此轮显式复用前述正常入场与窗口矩阵，不冒称重新跑过它们 |
| 管理完整操作回归 | 三居民列表选择、重复分配、携物暂停后交付、恢复采集、所有者离开且旁观端继续生产、返回；通过 | `management-first/summary.json`；首轮沙箱 `20260924-142504-fe5cde22` |
| 图形夹具 | Forward+／Compatibility 各 **12 项**通过；300m 高崖边缘净空、角色不传送、恢复轨道、定位标记大小和遮挡淡化已审图 | `fixture-forward-reviewed.log`、`fixture-compatibility-reviewed.log`；截图在 `.cache/m1/fixture-1790232539748/`、`fixture-1790232545072/` |

客户区大小是 OS 实测截图尺寸，**不是**逻辑 viewport 大小；当前 `canvas_items` 会缩放画布。每项 metrics 保存实际 viewport，未用截图像素冒充逻辑坐标。正常图中没有 300m 高崖，极端几何证据明确来自独立物理／图形夹具，不伪称正常地理数据存在该地形。

### 失败、复测及边界

所有失败原样保留，结果以对应子检查和后续复测共同组成，不修改失败汇总为成功：

1. 高崖夹具首轮在相机转向完成前布置了碰撞体；等待镜头稳定后复测通过。另一次 Compatibility 严格 `>=302.0` 浮点断言失败，改用与物理单测一致的 0.01m 容差并输出实际高度；最终两端均记录 302.0m。见 `fixture-*-initial` 对应原日志 `fixture-forward.log`／`fixture-compatibility.log` 及 `fixture-*-final.log`，最终证据是 `fixture-*-reviewed.log`。
2. 首次完整矩阵中的 Compatibility 窗口被最大化，固定地图坐标选错区块，未进入殖民地。标题栏激活兜底增加系统双击间隔保护，避免连续激活被当成最大化双击；新空沙箱重新从地图验证。失败保留在 `matrix-final/`。
3. `matrix-retest/` 已通过身份场景，但检查切换模式时读到上一秒的只读指标；截图实际已进入管理。采样器改为等待新时间戳且匹配目标模式，单测覆盖。
4. `matrix-reviewed/`、`matrix-complete/` 遭 Windows 前台激活拒绝，没有发键，不能当通过。验收器仅对明确“未发键”的前台拒绝有限重试，未知失败不重放经济点击。
5. `matrix-final-pass/` 已完成全部窗口矩阵，但单个高 delta 的滚轮消息未被引擎展开成 60 个事件，距离仅变化 4m，断言失败。改为重复独立滚轮事件；`controls/` 两端 16–44m、失焦及返回全部通过。不通过修改游戏缩放规则迎合验证器。
6. 既有草插件 UID 回退警告仍存在，无 `SCRIPT ERROR`／`ERROR:`；不归因于本轮新代码。保留占位地形／体块，不声明最终美术完成。采集点／仓库等世界标签在重合位置仍可能靠近，经济信息以管理列表和详情为准。
7. 最后收尾时，另一项美术工作修改了 `arena_actor.gd`、`online_residents.gd`、`industry_presentation.gd`、`construction_site.gd`、`presentation_budget.gd`，加入 `scripts/art/batch_01.gd`。`test_server_preloads_do_not_require_excluded_client_ui` 因该依赖未列入精简专服清单失败；本轮未删除测试、未回滚或更改这些美术改动。用户明确选择保留并记录阻塞，交并行美术任务处理。最终 GUT 仍为 **98/98**（`gut-delivery.log`），但不能把当前合并版称为全绿，也没有重新给新美术版本做本轮完整图形验收。
8. 本轮覆盖上述 Windows 窗口与渲染器，不扩大为 Linux 图形、任意 DPI／超宽屏、超过 1200m 查询预算的地形、连续地形碰撞保证或多小时主观手感验收。九点采样是有界离散净空检测，不能证明任意细小悬挑的连续碰撞安全；地形不隐藏，高崖抬镜头会扩大可见范围，但不扩大授权实体／建造／射击距离。

### 复现命令

```powershell
python -m tools.normal_entry_sandbox --godot 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe' --seconds 3600 --block-image bsc-block:capacity-compressed --backend-image bsc-admission:capacity-current --performance-probe --token-ttl 15 --renderers forward_plus gl_compatibility
python -m tools.verify_entry_polish_ui --runtime <新沙箱/runtime.json> --output <新的验收目录>
# 中断续验必须保留原失败证据：--entered 复用已入场状态；--controls-only 还复用单独归档的窗口矩阵。
# 验收后向该沙箱 control.txt 写入 finish，触发冷备份和本轮资源清理。
```

## 内容导航

- [M1 正常入口与 Linux 验收跟进](#normal-entry-acceptance)
- [M1 俯视操控与三模式](#initial-implementation)

<a id="normal-entry-acceptance"></a>

## M1 正常入口与 Linux 验收跟进

> 接续提交 `61ea8fc`（M1 实现）；本页结果来自该提交加本轮工具链锁定、隔离调度配置和验收工具改动。原始 [首轮记录](#initial-implementation) 与失败证据保留，不用本次通过覆盖历史失败。**R0 偶发断连根因仍未关闭。**

### 范围与结果

本轮将 M1 从“只有隔离生命周期场景证据”推进到**真实主场景、地图选区和殖民地菜单路径的双客户端短时验收通过**。仍是开发机、小规模、占位表现验收，不是 R0 收口、M5 30–60 分钟完整建造／生产／防御验收、公网测试或性能容量认证。

正常入口验证使用全新隔离安装：独立 Nakama/PostgreSQL、Go 数据库、调度器、世界数据卷和 Linux 专服；两个客户端保持原 `map_selection.tscn` 主场景及正常准入逻辑，只有项目名不同以隔离 `user://` 身份和缓存。地理数据从仓库中 SHA-256 校验过的真实上海缓存恢复，经真实世界数据 HTTP、Go 准备与下载接口进入。**没有预置所有者、居民或库存，没有使用 `resident_probe`，所有认领、登记、任务和离开／返回均通过实际菜单输入完成。** 这不是重新在线下载全球地理数据的验收，也没有推进原开发栈存档。

最终正常入口运行：`.cache/normal-entry-sandbox/20260923-172022-af20d532/`，操作检查 `.cache/m1-followup/normal-operations-clean/summary.json`，原始运行日志 `.cache/m1-followup/normal-sandbox-4.log`。提交用精简证据见 [acceptance.json](../evidence/top-down-m1-followup/acceptance.json) 与 [源码摘要](../evidence/top-down-m1-followup/source-manifest.json)，[最终日志扫描](../evidence/top-down-m1-followup/log-scan.json) 未检出脚本／运行错误。

截图：[正常地图选区](../evidence/top-down-m1-followup/normal-map-selection.png)、[菜单登记居民](../evidence/top-down-m1-followup/normal-colony-registration.png)、[所有者管理页](../evidence/top-down-m1-followup/final-owner-management.png)、[同检查点旁观页](../evidence/top-down-m1-followup/final-observer-management.png)、[建造预览](../evidence/top-down-m1-followup/mode-50.png)、[旋转后移动](../evidence/top-down-m1-followup/rotated-move.png)。

已验证 14 项：

- 从地图点击 `grid-v1/6029/2424` → 殖民地 → 认领 → 登记 1 名居民 → 两客户端进入，使用不同认证身份。
- WASD 在权威真实地形上移动，只改变所有者对应角色，旁观角色位置保持稳定。
- 建造、管理模式抑制角色移动；连续 3 轮三模式切换不中断生产。
- Q 六次旋转 90°，随后 W 从沿 Z 轴移动变为沿 X 轴移动；极端滚轮输入受距离限制，镜头调整不写角色位置。
- 管理模式停止携物居民：先完成交付，再停止领取；恢复按钮恢复原有服务器任务。
- 所有者点击离开后，旁观者保持在线，库存继续增加；所有者从菜单重新进入，身份 epoch 正常递增。
- 按住真实 W 时激活另一个客户端窗口，原角色停止；释放后返回原窗口不恢复旧移动。
- 双客户端截图在相同存档检查点 **#108** 都显示 **废料库存 5、确认交付 5、本批待领取 6**；所有者停止按钮可用、旁观者写按钮禁用。数据库库存等于权威交付。服务端拒绝旁观写入另有首轮隔离 ENet 回归证据，本轮没有用禁用按钮冒充服务端检查。

- 双客户端都从正常菜单离开后，调度器停止专服；冷备份中已转为 `dormant_field`。库存废料 8、区块资源 187517、休眠携物／预订 1，总量仍为 **187526**，事件重放通过。见该轮 `normal-sleep.json` 和 `.cache/m1-followup/normal-replay.json`。

图形截图实际客户区为 **921×614**（Windows DPI 缩放后的 OS 捕获尺寸），D3D12 Forward+、Godot 4.7.2、RTX 5080。原占位建筑与母舰遮挡截图仍见首轮记录。截图是自动操作的实际画面，不冒称用户亲自验收。正常地形当前缺少细节、标签较小；这是现有占位表现，不宣称美术或所有窗口尺寸已验收。

### 修复与可复现工具

1. 两个 Go Dockerfile 和新容量基准统一到实际已拉取的 `golang:1.27.1-bookworm@sha256:69a7b9788769bec032d238959b61854e9ae87f57be9029ec04e9885fabf99195`。保留完整 digest 断言，更新旧 1.25.8 测试契约，没有删除测试。历史容量数据不改工具链版本。
2. `MultiScheduler` 支持 `container_prefix` 与 `world_payload_volume`。默认仍是 `bsc-world-` 与 `bsc-block_world-payloads`，不迁移存档或重命名现有部署；独立测试安装显式配置不同前缀与卷。生成规格移除重复 `/worlds` 挂载，再追加唯一只读卷。新增同一区块双安装测试，检查容器、卷、所有权互不干扰。
3. `tools/normal_entry_sandbox.py` 创建上述真实空安装；正常端口占用时拒绝启动，不停止其他安装。输出 `runtime.json` 供 UI 工具准确定位进程，`control.txt` 写入 `finish` 后归档测试数据库并仅清理本轮容器、网络和卷。运行完成标志只表示环境结束，**不自动代表 UI 验收通过**。
4. `tools/native_game_input.py` 增加真实光标定位、滚轮、持键时长及可选 OS 输入；正确传递扫描码，确认目标进程前台（含原生弹窗）。Windows 拒绝激活时使用该客户端标题栏激活；仍失败则拒绝发键，避免误操作其他应用。
5. `tools/verify_resident_sleep.py` 可指定专服和后端镜像，无须覆盖原镜像标签。

```powershell
# 先用 tools.prepare_docker 生成本轮 field=true 的独立构建目录并构建三种镜像。
python -m tools.normal_entry_sandbox --godot 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe' --seconds 1800
# 按输出 runtime.json 的 PID 操作；选区与所有经济命令仍走正常界面。
python -m tools.native_game_input --pid <PID> --move 500 460 --key 87 --hold-seconds 1 --screenshot <截图路径>
python -m tools.verify_resident_sleep --godot 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64_console.exe' --block-image bsc-block:m1-acceptance --backend-image bsc-admission:m1-acceptance
```

本轮镜像只有独立测试标签，未执行真实栈停服、升级、迁移或部署。沙箱 `.cache` 内测试身份、数据库、服务日志仍按私有数据保存，不提交原始凭据。

### 自动化和 Linux 结果

- Python 全量 **149/149**：`.cache/m1-followup/python-final.log`，包含恢复的 Go 镜像锁定测试、部署依赖及新增沙箱安全测试。
- Go `go test ./...`：`.cache/m1-followup/go-test.log`，新增多安装隔离测试通过。固定 Go 1.27.1 Linux 镜像中 `go test -race -count=1 ./...` 与 `go vet ./...` 也通过，见 [归档日志](../evidence/top-down-m1-followup/go-race-vet.log)。
- Linux 专服从 M1 源码重新导入／导出成功，构建步骤检查无 `SCRIPT ERROR` / `ERROR`；`.cache/m1-followup/block-build.log`。对应镜像 `sha256:fa0835466bdd960683dff6bd69f775c37def4cdb1485f208aea374af2d64cf4c`。
- Linux Docker 居民休眠／唤醒 **5 项通过**：`.cache/resident-sleep/20260923-141259-f853cef8/summary.json`。覆盖有人不休眠、最后角色／居民交接、控制面重启、真实时间休眠生产守恒、重新分配容器、角色位置恢复、停止任务和事件重放。
- Godot 首版已通过 GUT **65/65** 及原移动／校正回归。本轮只修正空居民提示占用第四行而碰到工具栏的问题，维持三行 HUD 预算；最终 GUT 重跑记录 `.cache/m1-followup/gut-final.log`。

### 保留的失败和限制

- 第一轮准备时上一身份容器端口释放尚未完成，沙箱拒绝绑定；保留 `.cache/m1-followup/normal-sandbox-1.log`，没有强停未知进程。
- 早期使用 `_console.exe` 启动器 PID，实际 GUI 是子进程，无法定位窗口。已自动选择相邻 GUI exe；当时窗口空置超时，不计为正常入口完成。
- `.cache/normal-entry-sandbox/20260923-170421-13143532/` 已取得功能检查，但两个实例共享较长项目名的 shader 缓存，启动产生目录创建错误；完整保留。最终用两个独立短项目名重跑，客户端日志未检出 `ERROR:`。未单独证明每个目录错误来自长路径还是并发创建，因此不把推测表述为引擎根因。
- 测试沙箱最初未设置 Nakama token TTL，菜单停留后产生 `identity_rejected`；返回菜单重新认证后可继续。工具现使用与开发身份服务一致的 7200 秒。未延长 ENet、成员屏障、现场写租约或测试故障恢复期限；**正常客户端长期菜单 token 过期后的自动恢复仍待单独完善**。
- Linux race 首次运行在复制整份宿主模块缓存阶段被主动取消，尚未开始测试，记录 `.cache/m1-followup/go-race-interrupted.json`；重试只复制 `go list -m all` 对应的依赖下载缓存，以 `GOPROXY=off`、`GOSUMDB=off` 执行并通过。此处是测试环境缓存准备优化，不调整运行协议。
- Windows 前台激活失败记录不抹去；未实际发到游戏的键盘输入不计为通过。
- 实操发现小窗口下无居民提示行会碰到工具栏；已限制到原三行 HUD 预算，属于显示文本修正。Compatibility 渲染器透明度差异、极端地形净空和长期镜头手感继续作为已知限制。
- R0 根因仍未关闭；没有新增正式居民容量，没有解锁同步优化。下一功能任务是 M2 管理模式闭环整合与验收，不直接开始正式施工。

<a id="initial-implementation"></a>

## M1 俯视操控与三模式

> 后续更新：实现已提交 `61ea8fc`；正常地图／菜单双客户端实操、Linux 休眠及 Python 基线已补齐，见 [跟进验收](#normal-entry-acceptance)。下文保留首轮当时结果和未完成项，不改写历史证据。

### 本轮范围（实施前固定）

基线版本：`94dcd40`，在现有工作区上增量开发，不覆盖用户的主设计及开发计划修改。

正常入口为 `map_selection → colony_lobby → lifecycle_session`。`LifecycleSession` 复用 `BlockActor/ArenaActor` 权威物理、`ArenaInput` 输入所有权以及现有成员屏障；`BlockSession` 提供地形和旧实验镜头。独立 `field_player.gd` 是非经济实验角色，`preview_observer.gd` 是只读预览步行／飞行相机，二者不接入正常入口，也不以其测试代替本阶段验收。

本轮只修改客户端表现与输入路由，不新增 RPC 字段、存档领域、碰撞或导航版本，不改变居民上限和任何网络超时。三模式共用本地玩家；不接管居民、不暂停世界。管理模式复用已有居民只读投影及已存在的任务按钮，不另建库存；这不代表 M2 全部验收完成。建造只显示不持久化的规划预览，无资源预订、扣除、施工或成功收据。

### 验收案例

1. 自动化：相机相对四向移动；远端输入不被本地路由改写；切换／UI／失焦清零且须释放旧键后重新按下；缩放、俯角及平移边界；退出模式恢复角色跟随。
2. 自动化物理夹具：射线命中坡地、墙体和不同高度目标；墙体阻挡地面规划；无碰撞命中不退回水平面；预览不修改权威世界。
3. 隔离回归：既有角色输入、校正、成员重连、居民连续生产及资源守恒测试，失败原样保留。
4. 图形验证：占位建筑和母舰体块遮挡、旋转缩放、三模式连续切换及 UI 点击。隔离夹具截图不作为正常入口验收。
5. 正常地图／殖民地入口双客户端操作记录：真实地形移动、各自独立镜头、离开／返回、生产继续。此项会推进存档，执行前明确影响；未运行不得勾为通过。

### 实现与操作

**状态：M1 源码实现及隔离验收已完成，正常入口实操和阶段验收尚未完成。** R0 历史偶发断连仍未关闭。没有升级原开发栈、改写已有身份或推进已有殖民地存档。

- 正常客户端的 `LifecycleSession` 创建 `scripts/player/top_down_controller.gd`，并禁用继承的鼠标捕获及第一人称镜头写入。旧角色联网实验、独立居民实验和只读预览保持原控制方式。本轮没有接入 Phantom Camera Host；原生控制器为唯一镜头写者，Phantom Camera 的后续整合不得再叠加第二个写者。
- `ArenaInput.manual_source` 是不经网络同步的本地输入回调，只在输入节点属于本客户端时消费。网络仍只传原有 direction、jump、command_tick，角色状态、预测、校正和重连协议未改。
- `play_mode_state.gd` 使用事件式键状态；模式切换、界面点击、指针进入面板、失焦、成员屏障及重新绑定角色时清理输入。已按住的键要松开再按，避免 UI 操作后自动恢复移动。中键旋转不捕获光标。
- `world_picker.gd` 返回真实物理射线命中，包含位置、法线、碰撞体；无命中保持空结果，不回退到 y=0。当前地形与玩家碰撞可查询；居民现有表现没有选择碰撞，居民定位仍走列表，不宣称已实现世界点击选择居民。
- 建造预览是无碰撞的 4×3×2m 体块。实体遮挡、坡度和本地距离给出文字原因；青色只表示可显示几何预览，不表示已通过权限、完整足迹或资源校验。施工提交禁用，左键不攻击、不放置、不结算。
- 管理页只在管理模式显示；消费原来的库存、区块余量、任务和批次投影，保留既有任务按钮和服务器权限检查。列表观察不接管居民，定位也受玩家周边镜头预算限制。M2 的完整混合操作验收仍待进行。

| 操作 | 按键 |
|---|---|
| 行动／建造预览／管理 | F1 / F2 / F3，或模式按钮（数字键现用于装备快捷栏） |
| 背包／装备 | B 打开背包；0–9 切换装备；详见 [玩家装备](../PLAYER_EQUIPMENT.md) |
| 行动移动、跳跃 | WASD（相机相对）、Space |
| 旋转、缩放 | Q/E 每次 15°，或按中键横向拖动；滚轮 |
| 建造／管理镜头平移 | 方向键；Home 清除偏移并停止观察居民 |
| 预览旋转、取消 | R 每次 90°；右键或 Esc 回到行动 |

#### 首版原型参数

| 参数 | 值与理由 |
|---|---|
| 俯角 | 默认 −55°，保留地形高差与建筑侧面；不允许鼠标改成平视。邻近高地／屋顶净空修正只抬高镜头 |
| 透视 FOV | 50°，减少近端体块夸张畸变 |
| 观察距离 | 默认 28m，范围 20–150m；不缩成近身第三人称，也不扩成战略地图 |
| 平移 | 相对本地玩家水平半径 24m，12m/s；返回行动归零，不写角色坐标 |
| 净空 | 从真实静态碰撞取得高度，保持至少 2m；near 0.2m，far 1200m 是渲染／查询预算，不授予情报 |
| 预览坡度 | 中心命中法线不超过 20°；尚不是完整建筑基底验证 |
| 遮挡 | 带 `camera_occluder` 标签的静态体，镜头至本地玩家射线上最多检查 8 个碰撞体，实例透明度 0.8，离开射线即恢复；本地玩家另有透视定位标记。地形不隐藏，远端角色无新增透视标记 |

参数已在占位建筑和母舰体块图形夹具中固定为首版原型值，仍需正常入口手感确认。本轮截图为 Windows Godot 4.7.2、D3D12 Forward+、RTX 5080、1152×768。Compatibility 试跑的实例透明度没有产生同等视觉效果，只有定位标记可见；**不声明 Compatibility 遮挡表现通过**。不同 DPI、小窗口、极端地形和长时间手感尚未验收。

### 本轮验收记录（2026-09-23）

基线 `94dcd40` 加本轮未提交改动；代码摘要见 [source-manifest.json](../evidence/top-down-m1/source-manifest.json)。没有自动创建 Git 提交。精简结果和明确失败保留在 [acceptance.json](../evidence/top-down-m1/acceptance.json)。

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

- [占位母舰遮挡／角色可见](../evidence/top-down-m1/fixture-action-occlusion.png)
- [明确不结算的建造预览](../evidence/top-down-m1/fixture-build-preview.png)
- [只读管理投影](../evidence/top-down-m1/fixture-management.png)

#### 失败、修正和保留边界

1. 首轮 GUT 54/55，旧 `test_field_player.gd` 把角色自身躯干误认为第一人称镜头前方。保留 `.cache/m1/gut-initial.log`；修正为自身躯干不在视锥、镜头前方 5m 在视锥，未改独立实验角色行为。
2. 原真实地形验证器首轮在准入预检退出：空请求体返回 `block_mismatch`，不是预期的 `world_not_ready`。保留 `.cache/m1/block-network.log`；已补正确 block_id，并改成每次独立归档和失败 summary，后续实际校正回归通过。这不是历史偶发断连根因。
3. 首轮耗尽测试被外层工具的 240 秒预算中断，当时库存 7/13，无脚本错误；不是耗尽通过。保留 `.cache/online-residents/20260923-113004-24f1e47f/harness-interrupted.json` 及日志，第二轮使用原验证器 700 秒预算执行完成，未改 ENet／屏障／租约超时。
4. 交付审查发现本轮最初的客户端控制器 `preload` 会要求精简专服包包含未列入 allowlist 的 UI 脚本。新增静态依赖测试先复现失败（`.cache/m1/server-preload-before-fix.log`），再改为仅在图形客户端分支 `load`，最终依赖检查通过。没有把 UI 加入专服运行流程；该静态检查不代替 Linux 实际导出验收。
5. Python 原有 `test_runtime_images_are_go_only_and_pinned` 要求 Go 1.25.8 digest，当前两个 Dockerfile 使用 1.27.1 且未锁 digest。部署文件和该测试本轮未改；需单独核对镜像升级与不可变锁定策略，不能简单删断言冒称通过。
6. 原开发服务未运行；本轮临时身份容器、专服及 Go 数据库均隔离。测试完成后已清理本轮临时容器和网络，保留脱敏报告、测试数据库及日志，不改真实身份文件。原开发栈未启动、未升级。日志目录中不要公开任何残留私有配置或 token。
7. **尚缺：从真实正常地图／殖民地菜单进入后的双客户端操作记录；生产期间持续切换三模式；OS 失焦体验；Linux 休眠回归；不同窗口和真实地形遮挡手感。** 当前机器缺少对应 Godot/Go 休眠测试镜像，本轮没有为此部署或扩容。既有历史休眠通过记录不冒充本轮复测。

因此本阶段只交付实现和上述隔离证据，**不勾选完整 M1 验收，不宣布 R0、M2–M5 完成，也不宣称正式战斗或权威建造可用**。

### 可重复入口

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
