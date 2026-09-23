# M1 正常入口与 Linux 验收跟进

> 接续提交 `61ea8fc`（M1 实现）；本页结果来自该提交加本轮工具链锁定、隔离调度配置和验收工具改动。原始 [首轮记录](TOP_DOWN_MODES.md) 与失败证据保留，不用本次通过覆盖历史失败。**R0 偶发断连根因仍未关闭。**

## 范围与结果

本轮将 M1 从“只有隔离生命周期场景证据”推进到**真实主场景、地图选区和殖民地菜单路径的双客户端短时验收通过**。仍是开发机、小规模、占位表现验收，不是 R0 收口、M5 30–60 分钟完整建造／生产／防御验收、公网测试或性能容量认证。

正常入口验证使用全新隔离安装：独立 Nakama/PostgreSQL、Go 数据库、调度器、世界数据卷和 Linux 专服；两个客户端保持原 `map_selection.tscn` 主场景及正常准入逻辑，只有项目名不同以隔离 `user://` 身份和缓存。地理数据从仓库中 SHA-256 校验过的真实上海缓存恢复，经真实世界数据 HTTP、Go 准备与下载接口进入。**没有预置所有者、居民或库存，没有使用 `resident_probe`，所有认领、登记、任务和离开／返回均通过实际菜单输入完成。** 这不是重新在线下载全球地理数据的验收，也没有推进原开发栈存档。

最终正常入口运行：`.cache/normal-entry-sandbox/20260923-172022-af20d532/`，操作检查 `.cache/m1-followup/normal-operations-clean/summary.json`，原始运行日志 `.cache/m1-followup/normal-sandbox-4.log`。提交用精简证据见 [acceptance.json](performance/top-down-m1-followup/acceptance.json) 与 [源码摘要](performance/top-down-m1-followup/source-manifest.json)，[最终日志扫描](performance/top-down-m1-followup/log-scan.json) 未检出脚本／运行错误。

截图：[正常地图选区](performance/top-down-m1-followup/normal-map-selection.png)、[菜单登记居民](performance/top-down-m1-followup/normal-colony-registration.png)、[所有者管理页](performance/top-down-m1-followup/final-owner-management.png)、[同检查点旁观页](performance/top-down-m1-followup/final-observer-management.png)、[建造预览](performance/top-down-m1-followup/mode-50.png)、[旋转后移动](performance/top-down-m1-followup/rotated-move.png)。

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

## 修复与可复现工具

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

## 自动化和 Linux 结果

- Python 全量 **149/149**：`.cache/m1-followup/python-final.log`，包含恢复的 Go 镜像锁定测试、部署依赖及新增沙箱安全测试。
- Go `go test ./...`：`.cache/m1-followup/go-test.log`，新增多安装隔离测试通过。固定 Go 1.27.1 Linux 镜像中 `go test -race -count=1 ./...` 与 `go vet ./...` 也通过，见 [归档日志](performance/top-down-m1-followup/go-race-vet.log)。
- Linux 专服从 M1 源码重新导入／导出成功，构建步骤检查无 `SCRIPT ERROR` / `ERROR`；`.cache/m1-followup/block-build.log`。对应镜像 `sha256:fa0835466bdd960683dff6bd69f775c37def4cdb1485f208aea374af2d64cf4c`。
- Linux Docker 居民休眠／唤醒 **5 项通过**：`.cache/resident-sleep/20260923-141259-f853cef8/summary.json`。覆盖有人不休眠、最后角色／居民交接、控制面重启、真实时间休眠生产守恒、重新分配容器、角色位置恢复、停止任务和事件重放。
- Godot 首版已通过 GUT **65/65** 及原移动／校正回归。本轮只修正空居民提示占用第四行而碰到工具栏的问题，维持三行 HUD 预算；最终 GUT 重跑记录 `.cache/m1-followup/gut-final.log`。

## 保留的失败和限制

- 第一轮准备时上一身份容器端口释放尚未完成，沙箱拒绝绑定；保留 `.cache/m1-followup/normal-sandbox-1.log`，没有强停未知进程。
- 早期使用 `_console.exe` 启动器 PID，实际 GUI 是子进程，无法定位窗口。已自动选择相邻 GUI exe；当时窗口空置超时，不计为正常入口完成。
- `.cache/normal-entry-sandbox/20260923-170421-13143532/` 已取得功能检查，但两个实例共享较长项目名的 shader 缓存，启动产生目录创建错误；完整保留。最终用两个独立短项目名重跑，客户端日志未检出 `ERROR:`。未单独证明每个目录错误来自长路径还是并发创建，因此不把推测表述为引擎根因。
- 测试沙箱最初未设置 Nakama token TTL，菜单停留后产生 `identity_rejected`；返回菜单重新认证后可继续。工具现使用与开发身份服务一致的 7200 秒。未延长 ENet、成员屏障、现场写租约或测试故障恢复期限；**正常客户端长期菜单 token 过期后的自动恢复仍待单独完善**。
- Linux race 首次运行在复制整份宿主模块缓存阶段被主动取消，尚未开始测试，记录 `.cache/m1-followup/go-race-interrupted.json`；重试只复制 `go list -m all` 对应的依赖下载缓存，以 `GOPROXY=off`、`GOSUMDB=off` 执行并通过。此处是测试环境缓存准备优化，不调整运行协议。
- Windows 前台激活失败记录不抹去；未实际发到游戏的键盘输入不计为通过。
- 实操发现小窗口下无居民提示行会碰到工具栏；已限制到原三行 HUD 预算，属于显示文本修正。Compatibility 渲染器透明度差异、极端地形净空和长期镜头手感继续作为已知限制。
- R0 根因仍未关闭；没有新增正式居民容量，没有解锁同步优化。下一功能任务是 M2 管理模式闭环整合与验收，不直接开始正式施工。
