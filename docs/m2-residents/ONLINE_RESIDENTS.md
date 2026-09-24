# 在线居民生产闭环

> 更新：正常地图入口、无居民／未认领行为、连续批次与现有开发栈升级已接入，见 [殖民地游戏入口](../m1-controls/COLONY_GAME_ENTRY.md)。下方独立验证脚本不是正常游戏的必需步骤。

## 已实现

玩家进入真实 Nakama 准入的区块后，接收 Godot 专服的居民状态：

**看见待命居民 → 选择居民 → 分配采集废料 → 前往采集／携带／交付 → Go 确认库存 → 同身份重连后继续。**

- 右侧“居民 · 现场生产”面板显示已入库废料、已确认交付、检查点、任务与携带数。
- 青色居民、琥珀色携带箱、采集点和仓库标记均由服务端状态驱动；“观察居民”可切换镜头。
- 所有者可分配／停止采集；同区块其他已准入玩家可观察，不能改动任务。
- 停止采集不丢弃物资：取消尚未领取的预订，已经携带的先送到仓库。
- 同步中断、成员重建或等待确认时禁用任务按钮；错误就地显示。

## 权威边界

| 层 | 职责 |
|---|---|
| 客户端 | 发送居民 ID、任务意图、请求 ID 和任务版本；显示／插值专服位置，不推进生产、不计算入库 |
| Godot 专服 | 从已准入 peer/epoch 提取玩家身份，串行执行任务请求、GECS/LimboAI 移动与搬运；暂停推进后持久化检查点 |
| Go 主服务 | 校验部署、世界、现场 writer 租约、活动会话与所有权；SQLite 事务保存任务／交付，校验物资守恒 |

- 状态流携带部署代次、玩家 epoch、单调序号和已提交检查点；旧会话／旧帧不安装。
- 每 200ms 发送现场表现，约每 2 秒提交检查点。界面库存与交付计数只来自 **Go 已确认状态**，不是现场预测值。
- 新增内部 `POST /v1/internal/field/task`；不向普通玩家开放服务器凭据。
- 任务使用独立 `task_revision` CAS；请求 ID 重试同内容只产生一条事件，换内容复用 ID 会拒绝。
- HTTP 模糊失败时停止推进；不让未知任务确认结果继续驱动居民。
- 旧 field-v1 存档可以显式开启在线任务控制，不替换其居民、托管物资或快照；冻结旧规则夹具仍通过。

## 直接启动双客户端体验

现有本机插件与 Godot 4.7.2、Nakama 服务可用时：

```powershell
python -m tools.verify_online_residents --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --manual
```

启动独立 Go 主服务、Godot 专服和两个图形客户端。首个客户端是所有者，第二个是旁观者。
程序只在 `.cache/online-residents/<run>/` 创建新测试存档，不修改正式殖民地；Ctrl-C 清理本次进程和私有配置。
不加 `--manual` 则执行自动化闭环；加 `--visual` 同时打开图形窗口并保存截图。

### Linux Go + Godot 专服容器

```powershell
python -m tools.prepare_docker --field
docker build -f .cache/docker-build/block.Dockerfile -t bsc-block:online-residents .cache/docker-build
docker build -f .cache/docker-build/admission.Dockerfile -t bsc-admission:online-residents .cache/docker-build
python -m tools.verify_online_residents --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --docker --visual
# 将 --visual 换为 --manual 可进行交互体验。
```

容器模式使用临时独立网络、随机本机端口、独立存档，退出即清理容器和网络；需要已有 `127.0.0.1:7350` Nakama。
非容器模式使用 `7352`。不会替换现有 `bsc-block` 开发栈。
验证中对活动 Linux SQLite 的诊断在 Go 容器内执行，不在 Windows 上跨平台读取正在写入的 WAL。

### 已有殖民地显式启用

先通过现有殖民地入口 claim、register 居民，再以包含现场模块的专服运行：

```json
{"field_simulation": true, "online_residents": true, "persistent_state": true}
```

保留原服务器配置中的端口、准入地址、凭据和世界数据。动态 Docker 专服可通过受控容器规格环境变量
`BSC_ONLINE_RESIDENTS=1` 开启，必须使用 `--field` 构建的镜像及配套 Go 后端。新版对未认领／暂无可用居民区块保持等待，允许角色进入和休眠，不再因开启该开关直接启动失败。普通客户端无需开启服务端开关。

## 验证结果与边界

- Windows headless 真联机通过：`.cache/online-residents/20260920-153603-9c6f4a1c/summary.json`。
- Windows 图形客户端通过：`.cache/online-residents/20260920-153741-4a0b2073/summary.json`。
- Linux Go + Godot release 专服、Windows 双图形客户端通过：`.cache/online-residents/20260920-160247-1286532e/summary.json`。
  图形验收经过实际按钮 signal → 意图 → 服务端确认路径，并保存 `client-0.png`、`client-1.png`。
- 验收包括所有者分配、旁观者拒绝、现场移动携带、双客户端同检查点库存一致、同身份重连与停止、事件日志重放。
- Go HTTP 回归覆盖无活动会话、非所有者、错误凭据、8 个并发重复命令、内容冲突、旧任务版本、重复交付、旧 epoch 和旧存档升级。
- Godot 搬运测试 11 项通过，包含待命不领取、取消预订、停止后交付且不再领取、资源互斥与守恒。
- Linux 无 Python Go race/vet/build 通过；Python 全套 105 项通过；原现场崩溃恢复验证仍通过（`.cache/field-authority/20260920-155851-f88a00f3/summary.json`）。

**现场执行器仍最多 3 名居民、每次补充最多 12 单位废料。** 新版在批次耗尽后通过 Go 原子幂等补充下一批有限物资，区块真正耗尽才停止，不伪造无限资源。
只覆盖废料采集，不宣称完成所有生产配方、动画美术、500 居民容量或公网部署。

**活动／休眠交接已接入在线模式。** 配置调度器时，空服会冻结现场、持久交接给 Go，休眠抽象推进，唤醒恢复居民与玩家状态；详见 [居民活动／休眠](../r0-reliability/SLEEP_HANDOFF.md#resident-sleep)。未配置调度器或未开启 online 的旧现场模式不自动休眠。现有开发栈已由专用冷备份升级流程成对更新镜像，详情见 [升级记录](../m1-controls/COLONY_GAME_ENTRY.md)。
