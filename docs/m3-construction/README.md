# M3 最小权威建造：契约与验收

> **当前状态：M3 已完成。** 下文保留实施前契约和实际验收，原“待执行”标题为历史计划；历史 R0 阻塞已按用户决定解除。 见 [开发计划](../DEVELOPMENT_PLAN.md)。

## 开发前锁定范围

- 类型：废料仓台 `scrap_store`，4×2m、90°旋转；成本 4 废料。首版仅作为已建设施，不增加容量、不开放配方。
- 占地：沿现场 2m 网格中心对齐，限制在现场 33×33 网格内；全占地干燥、坡度 ≤20°，不得覆盖采集点、交付点、角色、居民或现有建筑；不得切断居民到采集／交付点的路径。Go 检查网格边界、占地冲突、库存与权限，专服验证真实地形、实体与路径。
- 状态：获批时原子扣除 4 废料并建立 `constructing` 记录；自动施工设备每 2 秒推进一次，共 5 次。每次推进独立幂等且持久化。未完成取消退还全部 4 废料一次，留下 `cancelled` 墓碑；完成为 `completed`，首版不允许拆除成品。
- 幂等：每次用户操作携带稳定 command_id，Godot 从准入成员取得 actor/peer/epoch，Go 再核验活动成员及 owner。建筑版本 CAS 与现有事件日志事务防止重复扣料／退款。Go 唯一结算，现场不维护第二份库存。
- 碰撞：施工围挡与成品使用同一 4×2m 实体占地。新增／取消使 collision_revision 增加，使用现有停表、清空旧角色预测、重建基线屏障，将完整建筑快照在恢复前安装到每个客户端。完成只改外观，不改变碰撞。居民网格按占地加身体裕量禁行，并清空既有路径。
- 持久化：领域状态新增可选 `construction`（schema=1）；旧存档缺失按空建筑解释，无破坏性迁移。施工记录保存位置、旋转、进度和状态，命令收据沿用 SQL 事务。进程退出最多丢失尚未提交的计时，不丢扣料或已确认施工。休眠时保留建筑、暂停施工；唤醒按已确认进度继续，Go 抽象居民不推进施工。
- 正式居民上限仍为 3，R0 保持未关闭。只在隔离数据中测试，不升级或停服真实部署。

## 验收目标（待执行）

1. 正常入口回收 → 规划 → 自动设备施工 → 完成；两个客户端看到相同建筑与库存。
2. 所有者／旁观、材料不足、坡度／水体／占地／角色冲突、堵路、重复请求、过期版本。
3. 取消一次退款；完成不可取消；施工停止／进程恢复／离开返回／休眠唤醒保留账目和建筑。
4. 碰撞版本屏障、居民避障、角色无嵌入和旧预测复用；已有生产守恒与管理测试回归。
5. 图形操作与截图单独记录，自动化测试不能替代可读性与手感验收。

## 实现与实际结果（2026-09-23）

M3 首版闭环完成。基线提交 `802c8c6151cd8ab2eedef1d7e44050fa80d11a68`，本次源码摘要、构建镜像 ID 和证据路径见 本机 `docs/evidence/construction-m3/source-manifest.json`（未纳入版本控制）。没有提交或升级真实部署；所有现场数据均来自一次性 `bsc-normal-*` 安装。

### 实现入口

- `server/go/internal/backend/construction.go`：规划、取消、施工推进的纯状态转换，库存／占地／版本校验。`checkpoint.go` 对玩家操作再次检查活动准入成员和所有者；`Journal` 原事件事务保存状态与幂等收据。
- `scripts/simulation/field_authority.gd`：真实地形、水域、角色、居民及运输通路检查；自动设备施工推进；建造网格恢复与旧路径失效。没有另建居民库存。
- `scripts/simulation/construction_site.gd`：两端共享围挡／成品碰撞尺寸，设备旋转施工提示、进度文字及已完成标识。
- `scripts/network/lifecycle_session.gd`：建造 RPC 与准入身份绑定；复用成员变更屏障冻结网络时钟、退休旧预测实体，再可靠下发包含碰撞版本的建筑快照。旁观与失效会话不能写。玩家返回的旧保存位置若已被建筑占据，基线安装前移到最近安全网格点。
- `scripts/player/top_down_controller.gd`：正常入口建造模式，网格预览、R 旋转、左键提交、右键／Esc 取消预览；施工列表取消退料。错误原因使用中文，施工项目优先显示，提示区预留高度以减少按钮位移。
- `tools/prepare_docker.py`：共享碰撞脚本加入基础专服白名单，现场执行脚本仍按现有 field 选项导出。

### 自动化验证

| 项目 | 实际结果 | 证据 |
|---|---|---|
| Godot GUT 全量 | 77/77，通过；含 6 项建造测试 | `gut-release.log` |
| Python 全量 | 152/152，通过；含建筑费用、退款、活动／休眠守恒 | `python-final.log` |
| Go 非缓存全量 | 通过；含建造 HTTP 权限、8 并发重复规划、冲突、退款、进度、重开 DB 收据、旧 writer 拒绝与恢复 | `go-final.log` |
| Linux Go race | 通过，`go test -race -count=1 ./...` | `go-linux-race.log` |
| Linux headless 镜像 | 编译／导出通过，隔离现场实际运行 | `build-go-final.log`、`build-block-final.log`、`build-block-release.log` |
| 事件重放 | 实际休眠后及进程恢复后均与状态一致 | `asleep-replay.json`、`final-replay.json` |

Godot 定向测试使用真实物理碰撞验证角色扫掠被施工体挡住、取消后能通行；验证地形祖先识别、水域／人物占地拒绝、堵路拒绝、拒绝后网格复原、已存路径失效、完成不替换碰撞、不可通过不可靠状态包增删碰撞。固定样本水坡测试与原居民守恒继续通过。

复现入口：

```powershell
& 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64_console.exe' --headless --path . -s addons/gut/gut_cmdln.gd -gdir=res://tests/godot -gexit
python -m unittest discover -s tests
cd server/go
go test -count=1 ./...
```

Linux race 使用带 gcc 的隔离 `golang:1.27.1-bookworm` 构建阶段镜像。本机 Windows 尝试因未安装 gcc 无法编译，记录保留为 `go-race.log`，不将该次尝试表述为通过。

### 正常入口与恢复验收

使用 `tools.normal_entry_sandbox` 的全新空数据库、独立身份、地理缓存及 Linux 专服，两个 Windows 客户端从地图点击 `grid-v1/6029/2424` → 认领 → 登记 3 名居民 → 进入现场 → 管理分配回收。没有预置库存或通过 RPC 测试钩子放建筑。世界数据使用既有已校验上海缓存，不声称重新下载地理数据。

- 实际收集至少 4 废料后放置，观察橙色施工体、自动设备和 0/5–5/5 进度，完成后成为绿色仓台。截图：`final-plan.png`、`normal-ui-clearance/owner-completed.png`。
- 两客户端看到同一建筑，旁观界面只读：`normal-ui-clearance/observer-completed.png`、`observer-built.png`。服务端旁观拒绝由真实 HTTP 准入测试覆盖。
- `tools.verify_construction_ui` 通过 OS 输入完成取消、连续点击、再规划及完成。`normal-ui-clearance/summary.json`：取消仅退 4、规划与取消仅改变两次碰撞版本、重复点击只产生一栋新建筑、完成不改碰撞版本。
- 每次数据库采样均核查 **资源池 + 可用库存 + 在途／预订 + 未领取批次 + 有效建筑成本 = 187526**；取消墓碑不计成本，已完成建筑仍计成本。不能继续使用“不含建筑成本”的 M2 现场守恒公式。
- 所有者离开、旁观者继续观察，再返回后建筑保持：`return-menu.png`、`return-build.png`。两人均离开后 Linux 正常休眠，`before-sleep.json` 与 `asleep.json` 的建筑记录相等；唤醒 `awake.json` 保持建筑且守恒，见 `awake-buildings.png`。
- 在一栋旋转 90° 的建筑仍为 `constructing` 时 **docker kill 隔离专服**，保存 `interrupted-state.json`；显式启动原测试容器后，原任务完成、collision_revision 不增加、无再次扣料，见 `recovered-state.json`、`recovered-buildings.png`。客户端被断开并通过正常菜单重新进入，未伪装无缝恢复。
- 部分施工的休眠暂停、DB 关闭／重开、相同收据重放、旧 writer fence 与新 writer 续建另由 Go 测试覆盖。正常入口休眠实例为已完成建筑；不将它误称为施工中休眠操作录像。

汇总：本机 `docs/evidence/construction-m3/recovery-summary.json`（未纳入版本控制）。最终隔离运行位于 `.cache/normal-entry-sandbox/20260923-194848-078c1bd2/`，冷备保留在该目录；测试容器、网络、数据卷已按原沙箱工具清理，不触碰真实存档。稳定复验脚本：

```powershell
python -m tools.verify_construction_ui --runtime <隔离沙箱/runtime.json> --output <新证据目录> --plan <屏幕x> <屏幕y>
```

脚本使用 read-only SQL 观察，不写入业务状态；布局按 Windows 125% 缩放的 922×614 实际客户区验证。地形、视角或分辨率不同需选择新的空地坐标。

### 保留的失败与边界

1. 首轮地形子碰撞节点被误拒绝，`plan-result.png`；修复为检查地形祖先，增加定向测试。
2. 第二轮 Godot JSON 版本浮点回传使 Go CAS 拒绝、专服 fail closed，`fixed-server-tail.log` 与早期沙箱日志；显式转整数后新增回归。该失败有确定根因，不能用来宣布历史 R0 关闭。
3. GUI 脚本两次按固定 y 坐标错过取消按钮，`normal-ui/`、`normal-ui-fixed/`；随后依据截图识别真实按钮后通过。`normal-ui-detected/` 保留占地边缘命中已有建筑的拒绝记录；最终源码将此原因明确为占地冲突。
4. 测试夹具曾错误启动真实会话、使用错误角色子类，分别保留 `gut-construction.log`、`gut-physics.log`，已修复后全量通过。
5. R0 仍未关闭。现有每次部署最多 32 次基线屏障的限制继续有效；接近上限会拒绝新建造操作，需结束／重开部署，不承诺连续无限建造。建筑记录含取消墓碑上限 128；不提高 3 居民或 2 客户端验收规模。
6. 碰撞围挡从获批起即实体生效，居民绕行；没有复杂拆毁、离线施工、仓库容量或生产配方。施工由自动设备完成，未把居民劳动改为建造。
7. 仍是占位资产，地形当前现场表现、居民标签重叠及相机透明处理沿用 M1 限制；没有宣称完整美术或所有分辨率可读性验收。正常入口证据对应 `m3-acceptance` 镜像；后续仅补占地错误分类／保守重复占地预检的 `m3-release` 镜像已导出并经 GUT 验证，不冒充再次执行整轮正常入口。
