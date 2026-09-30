# 上海真实区块联网与 Nakama 准入

> **历史原型：** 本文仅描述早期固定上海准入与联网，不支持晚加入等限制属于该验证场景。 见 [开发计划](../../DEVELOPMENT_PLAN.md)。

> 状态：Windows / Godot 4.7.2 / Jolt 下，真实 Nakama 认证 → 主服务器准入 → ENet 专服 → 上海同源地形双客户端闭环已验证。
> 本阶段是**真实身份的本机部署闭环**，不是开发假身份票据，也不是公网生产验收。固定一个区块、两个客户端、不可变地形；未接入地图 UI 的任意区块调度。

## 1. 运行

先启动 Docker Desktop，再在项目根目录运行：

```bash
docker compose -f server/nakama/docker-compose.yml up -d

# 自动验证：准入服务 + headless 专服 + 两个 headless 客户端
python tools/verify_block_network.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"

# 两个 Forward+ 可视客户端自动验证并截屏
python tools/verify_block_network.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --visual

# 手动操作两个窗口；Ctrl+C 结束本运行器启动的进程
python tools/verify_block_network.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --manual
```

`WASD` 移动、`Space` 跳跃、`F8` 注入本地位置偏差。镜头跟随本地角色。客户端会生成地形、验证碰撞、向 Nakama 认证并请求准入；两个玩家都完成验证后才开始模拟，加载期间需要等待。

- HTTP 准入默认 `127.0.0.1:8767`；ENet 默认 `127.0.0.1:17937`。可用 `--admission-port` / `--port` 修改。
- 本阶段复用已存在的 `data/shanghai_preview/` 锁定数据；不请求外部地理 API，不将在线查看网关的 `playable_admission:false` 改为 true。
- 运行器自动生成随机的专服凭据，仅写入 `.cache/` 下的服务端配置；客户端配置没有该凭据。正常退出/异常清理时删除这些临时配置，不打印会话和票据。
- 运行器每次使用不同设备 ID，在本地 Nakama 中创建测试账号；这些账号保留在本地数据库中，不会删除已有账号或资产。
- 运行器退出会清理它启动的准入和 Godot 进程，**不会停止已有 Docker/Nakama 容器**。
- `.cache/block-network/{headless,visual,manual}/` 保存日志、汇总、仅保存票据摘要的 SQLite 数据库；截图在 `.cache/block-network/peer-<id>.png`。
- 原静态墙体实验场 `tools/verify_network_arena.py` 保留，不改变项目默认主场景。

## 2. 信任链路

```text
客户端 ──设备认证──> Nakama
   │                  │
   │ bearer session   │ /v2/account 验证会话、取得真实 user.id
   ▼                  ▼
主服务器准入服务 ──签发一次性短期不透明票据 + 区块地址──> 客户端
   ▲                                                        │
   │ 服务端专用凭据兑换票据                                   │ ENet + 票据 + 版本 + ready
   │                                                        ▼
   └────────────────────── 权威区块专服 ──绑定 user.id 到 peer、创建角色
```

### 主服务器最小职责

本阶段最初新增的最小主服务器准入服务现已迁移至 `server/go/`（当前扩展范围见 [Go 后端记录](../../reference/deployment/GO_BACKEND.md#go-backend)）；本页历史阶段仅实现注册、租约、准入和票据兑换，没有冒充完整主服务器的资产账本、调度器或跨区块系统。

| API | 调用者 | 行为 |
|---|---|---|
| `POST /v1/admissions` | 客户端 Nakama bearer session | 在线请求 Nakama `/v2/account` 验证身份；要求已注册的区块/世界版本一致；签发票据 |
| `POST /v1/internal/register` | 持有专服凭据的区块进程 | 登记部署的世界版本与地址，生成新 generation；重新注册使旧票据失去会话绑定 |
| `POST /v1/internal/heartbeat` | 专服 | 每 5 秒续租；租约 20 秒，不 ready/过期时停止签发与兑换，已过期租约不能续租 |
| `POST /v1/internal/redeem` | 专服 | 原子检查并消耗票据，返回真实 player_id 和 peer 绑定 |

票据是 32 字节随机数编码的**不透明 bearer capability**，不是客户端可解析/修改的签名 JWT。服务只存 SHA-256 摘要，绑定玩家、世界描述、部署 generation、45 秒有效期和消费状态。SQLite 事务及唯一约束阻止重复兑换、同一身份占用两个 peer、peer 复用及超过容量。

Nakama 认证失败或不可用时拒绝签发，不回退匿名身份。客户端传入的 `player_id` 不作为权威身份。只有服务端凭据可以兑换，Nakama 客户端会话不能调用内部接口。

准入服务短暂故障现在支持原租约内有界重试与同数据库重启恢复：保留 generation、票据及成员 epoch，现有专服不自动重新注册；超时仍关闭。具体策略及独立验收见 [准入恢复](../../features/PERSISTENCE_SLEEP.md#admission-recovery)。

### Godot 门控

`scenes/network/block_session.tscn` 在以下条件满足前不创建角色、不启动网络模拟：
1. 本地锁定源数据通过 SHA-256 校验并生成地形；
2. 服务端和客户端碰撞均安装完毕，出生区多点真实物理 raycast 成功；
3. 客户端与服务端的完整世界描述及 generation 一致；
4. 专服向准入服务成功兑换一次性票据，并取得真实身份；
5. 两个已准入客户端完成实体准备与时钟同步屏障。

首版固定双人屏障，不意味着正式游戏必须等两人才能开服。同步可见性额外限制为已准入 roster；不向仅连接了 ENet 的未准入 peer 发送角色状态。12 秒未完成兑换的连接被拒绝。非法连接退出不停止已准入玩家的会话；已准入玩家掉线则要求重启本次部署。

## 3. 世界与碰撞版本

固定区块：`grid-v1/3014/1212`，上海经纬度范围 `[121.45, 31.2, 121.5, 31.25]`。

版本描述包含：
- `protocol`: `block-net-v1`
- `block_id`
- `snapshot`: 实际地理快照 SHA-256
- `water`: 实际静态水体解 SHA-256
- `heightfield`: `GeographicTerrain.revision`，含生成器、网格与实际 float32 高度数组摘要
- `collision`: 高度场修订 + 碰撞配方版本 + Jolt 的摘要
- `engine`: 实际 Godot 版本字符串

当前高度场修订：`a18118170484bc04ad89507386811507c9f20a62697183c766d6ed3fc2fb2937`。

双方复用 `BlockWorldData.prepare` 与 `GeographicTerrain.create_server_collision()`，因此相同采样、三角形方向和 patch 重叠方式生成相同 CPU 碰撞。客户端额外显示 Terrain3D，但关闭其碰撞，避免两套碰撞体重叠。headless 专服不创建相机、Terrain3D 渲染节点或水面网格。

出生点从真实数据中确定性选择干燥缓坡。角色超出高度场边界会被阻止，不回退虚拟平板地面。当前地形不可变；修改网格/碰撞配方必须更新版本，动态变更的生效 tick 和历史重置协议尚未实现。

## 4. 已验证内容与回归

```bash
go -C server/go test ./...
python -m tools.verify_admission_live

# Godot ENet 拒绝路径；分别运行
python tools/verify_block_network.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault version
python tools/verify_block_network.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault not_ready
python tools/verify_block_network.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault ticket
```

| 测试 | 覆盖/结果 |
|---|---|
| 14 项准入单元测试 | 身份不可伪造、专服凭据、版本/区块、租约、过期/伪造票据、并发一次性兑换、重复身份、容量、重启代次等，全部通过；单测使用身份替身 |
| 17 项 HTTP 链路检查 | **真实 Nakama** 验证身份，检查错误身份/内部凭据、签发、ready/version、一次性消费、重放、过期、伪造和租约；使用合成世界描述及受控准入时钟，不混同于真实地形测试 |
| headless 三进程正向 | 两个不同 Nakama 账号，实际上海高度场、碰撞、移动、跳跃、远端插值及 +20 米误差校正通过 |
| Forward+ 双可视客户端 | 正向链路通过；实际截图检查两个角色与真实地形可见 |
| ENet 版本不一致 | 拒绝原因 `world_or_generation_mismatch`，`actors=0 running=false` |
| ENet 声明碰撞未就绪 | 拒绝原因 `collision_not_ready`，`actors=0 running=false` |
| ENet 伪造票据 | 拒绝原因 `ticket_invalid_or_expired`，`actors=0 running=false` |

正向门槛：本地与远端都移动 >5 米、跳跃中心相对初始高度上升 >0.6 米、插值 >10 帧、权威状态持续推进；稳定后客户端/服务端位置差 ≤0.2 米，三进程均退出 0 且无错误日志。拒绝测试的专服由运行器在观察到拒绝证据后主动终止，不将这个退出码误报成正常完成。

## 5. 手动部署配置

`server/go/config/admission.example.json` 是主服务配置结构；空 `server_secret` **不能启动**。先创建数据库父目录，并为每次本机部署生成至少 32 字符的随机专服凭据，存于仓库外或 `.cache/`，不要使用示例/固定口令：

```bash
python -m tools.go_backend admission --config <私有主服务配置路径>
```

专服 Godot 配置示例结构（与主服务使用相同随机凭据）：

```json
{"role":"server","port":17937,"admission_url":"http://127.0.0.1:8767","server_secret":"<私有随机凭据>","auto":false}
```

每个客户端的配置不包含专服凭据，设备 ID 应各不相同：

```json
{"role":"client","admission_url":"http://127.0.0.1:8767","device_id":"<独立设备ID>","auto":false}
```

运行 `godot --headless --path . res://scenes/network/block_session.tscn -- <专服配置路径>`；客户端不加 `--headless`，传入各自配置。普通试玩推荐使用前面的运行器，它会自动生成并清理配置。

## 6. 明确未完成的事项

- **非公网部署**：HTTP 和 ENet 都仅允许本机回环；HTTP/ENet 未加应用层加密。上线前需要 TLS、专服凭据轮换、网络隔离、速率限制、审计与恶意包防护。真实身份验证不等于已完成公网安全加固。
- 使用本地 Nakama 设备认证和现有开发栈配置；Steam/外部账号、封禁策略、已入场会话的持续撤销尚未接入。
- 准入服务是单个部署的最小实现，不管理全球资产或多个区块的调度/所有权。
- 地图 UI 与 `8766` 查看网关仍为原有预览链路，不会自动跳入联网部署；任意区块在线生成、下载、分发和准入尚未打通。
- 票据兑换成功但后续连接失败时，不自动释放占位；首版通过新 generation 重启恢复。晚加入、重连、重新基线、跨区块交接未实现。
- AOI、动态地形历史、角色相互碰撞、载具、建造/经济、弱网、Linux 导出及 40 人容量未验收。
- 既有 SimpleGrassTextured shader UID 回退警告仍在，未改第三方插件。

下一阶段的晚加入/重连已以独立 `lifecycle_session.tscn` 入口实现：单人启动、稳定 UUID、连接 epoch、断线占位释放和权威基线恢复见 [生命周期恢复](../../features/NETWORK_RELIABILITY.md)。本页固定双人入口保持回归用途；新入口采用成员变化时短暂停住区块的基线屏障，不是无停顿热加入。弱网矩阵已完成，见 [网络故障验证](../../features/NETWORK_RELIABILITY.md#network-testing)；当前 Docker、恢复与调度能力从 [文档导航](../../README.md) 查阅。
