# 区块与居民休眠交接

> 本文合并同主题的协议、实现与验收资料。带日期的结果保留当时范围；当前阶段状态以 [开发计划](../DEVELOPMENT_PLAN.md) 为准。

## 内容导航

- [空区块休眠与唤醒](#block-sleep)
- [在线居民活动／休眠交接](#resident-sleep)

<a id="block-sleep"></a>

## 空区块休眠与唤醒

本文记录角色检查点的基础休眠协议。当前多区块模式已复用该流程；在线居民另有跨准入／领域 SQLite 的可恢复交接、休眠抽象生产与唤醒恢复，见 [居民活动／休眠交接](#resident-sleep)。不实现强制踢人排空或多主机迁移。

### 安全交接

1. Godot 在成员、活动角色、待准入连接、成员请求都为空且没有基线任务时计时。注册返回 `idle_sleep_seconds`；按需部署默认 60 秒，可在私有 admission 配置设置 10–3600 秒。本机/手动无调度器模式不自动休眠。
2. 专服将最后完整角色状态提交到 `/v1/internal/checkpoint/sleep`，与普通检查点共用凭据、generation、有效租约、版本及 revision 校验。
3. 准入服务在同一互斥边界检查活跃会话及未消费且未过期的票据。任何一项存在即拒绝休眠；正常周期快照继续，不影响正在进入的玩家。
4. 最后快照与路由 `ready=false`、租约撤销及持久化休眠意图在**同一 SQLite 事务**提交。先赢得锁的发票/兑换与休眠请求决定结果，不存在“已准入但随后仍提交空服休眠”的窗口。
5. 专服收到确认后停止模拟，等待受控停止，不用 `quit(0)` 冒充休眠。准入后台对账将休眠意图发送给内部调度器；调度器先保存 sleeping，再显式 Docker stop。
6. 准入或调度器重启会继续未完成的休眠；Docker 停止失败持续重试。提交后 HTTP 响应丢失可能使旧进程因撤销的租约退出，但持久意图仍会停止容器，不会重新授予旧 allocation 权威。
7. 状态查询不唤醒；新身份通过验证后的准入请求才 ensure。调度器先完成旧容器停止，再替换为新的 allocation。延迟到达的旧 allocation 休眠请求不能停止新容器。
8. 新进程取得新 generation、读取角色检查点并完成 ready，玩家重新兑换票据与建立基线。

休眠不会删除任何持久卷。保留已停止容器便于检查，唤醒时替换该容器以隔离旧 allocation。`unless-stopped` 继续用于活动进程崩溃恢复；显式 stop 让计划休眠不被重启策略撤销。

### 操作

升级与配置沿用 [调度操作](../../server/docker/SCHEDULER.md) 和 [恢复部署](BLOCK_RECOVERY.md)。自动休眠启用后，空闲时 `bsc-managed-shanghai` 显示 Exited 是正常状态；admission、scheduler、Nakama、Postgres 仍运行。

```bash
python -m tools.verify_sleep --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

仅在空闲开发环境运行。工具使用自己的身份，验证在线玩家超出空闲预算仍运行、未兑换票据阻止休眠、最终快照与主动停止、控制服务重启不唤醒、16 路并发唤醒与同身份位置恢复。每次输出保存到 `.cache/sleep-verification/`，失败记录也保留。

### 实测结果

`.cache/sleep-verification/20260919-181339-df293acc/summary.json`：上述 5 项真实 Docker 检查通过。最终休眠 revision 为 1018，恢复基线与 `[1609.70190429688, 7.23464393615723, 145.953170776367]` 已提交位置一致。

53 项 Python 单测（含 4 项 UDP 注入回归）与 7 项 Godot 回归通过；单测覆盖并发发票/休眠互斥、有效票据/成员阻止休眠、最终快照与路由撤销事务回滚、休眠状态跨重启保留、Docker stop 失败重试、并发唤醒及旧 allocation 延迟停止隔离。17 项真实 Nakama HTTP 回归通过。

完整 Docker 调度模式故障回归 `.cache/docker-verification/20260919-181821-e9e7badf/summary.json` 4 项通过；原本机生命周期 `.cache/network-lifecycle/local/202609-20addc7a3ee8c502/summary.json` 通过，自动休眠没有改变非调度模式的既有行为。

准入持续被新请求访问可延后休眠；当前没有公网流量控制，仍只发布宿主机回环地址。主机断电、Docker daemon 重启、多区块端口回收和领域离线结算不由本轮测试证明。

<a id="resident-sleep"></a>

## 在线居民活动／休眠交接

### 当前范围

在线居民现场执行已接入自动空服休眠。沿用单机 Go 主服务、SQLite、Godot 专服与受控 Docker 调度，不更换数据库、不增加调度层。

- 最后一名玩家离开、待准入连接与成员变更清空，且超过既有空闲预算后，专服申请交接。
- 专服冻结居民推进，等待正在执行的任务／存档请求完成，提交同一份玩家快照与居民快照。
- Go 安全撤销现场写权，接管休眠期间的抽象生产。
- 玩家返回后创建新 allocation/generation，恢复角色位置、居民位置、携带／预订、已保存任务与库存后才开放准入。

需本版 Go 与 `prepare_docker --field` 镜像，服务器启用 `field_simulation` 和 `online_residents`，且已配置调度器。
默认空闲预算沿用 60 秒，准入配置 `idle_sleep_seconds` 可设置 10–3600 秒。无调度器的手动服务器仍不自动休眠；旧非 online 的现场模式也不自动休眠。

### 两个 SQLite 文件之间的安全协议

玩家检查点／准入与领域日志分别存于两个 SQLite 文件。**不把两个 WAL 文件声称为单个原子事务。** 使用可恢复的持久交接记录：

1. 在准入互斥锁内检查世界、generation、租约、玩家 checkpoint revision，以及活跃会话和有效未兑换票据。存在会话／票据时返回 `sleep_blocked`，专服恢复正常执行。
2. 校验居民 writer、revision、快照守恒与命令 ID；非法快照在撤权之前拒绝。
3. 在准入库持久化 `field_sleep_intent`，包含最终快照、完整领域命令和原始时间戳、请求摘要、目标角色 revision；同时设置 `ready=false`、租约为零。
4. 领域库执行固定 ID 的 `field_sleep` 事件，原子保存最终交付与休眠投影。重复恢复只重放原收据，不重复入账。
5. 在准入库事务中写入最终角色快照，标记 sleeping，保存请求摘要并清除待交接记录。
6. 后台对账显式通知调度器停止旧容器。新准入再创建新分配，旧 allocation 不能恢复注册。

步骤 3 之后所有旧现场写者／心跳均被租约门控阻止。步骤 4 前崩溃时仍保留现场状态，抽象推进不运行；步骤 4 后崩溃时领域已交接且旧写者已撤权，后台可以继续推进。重启后按同一 ID 完成剩余步骤。
同一休眠请求因 HTTP 响应丢失重试可取得已提交确认，不要求已撤销的旧租约重新变为有效。

### 未交付物资与任务语义

- 最终快照中新增的已交付物资只入库一次。
- 未领取 stock 和 dropped 退回资源池。
- 已携带 cargo 与已经预订 reserved **不退回资源池**，保留在 `dormant_field.units`，与位置、生命、冷却和世界／场地布局一起保存。
- 现有居民任务、饥饿、疲劳、配方 progress 与配方 reservations 不在交接时清空。
- Go 按原 60 秒规则步长追赶。每名有携带／预订物资的居民先完成该待交付单位，不另扣资源、不在同一步再采一份；下一步才进入普通任务生产。原有需求／休息约束仍生效。
- 停止任务不丢弃手中物资；移除仍有待交付物资的居民会拒绝。
- 若在第一个抽象步之前返回，携带／预订与当前位置原样转回现场；已经抽象交付的则在仓库处以空手恢复，不能再次交付旧 cargo。
- 已耗尽资源的在线殖民地仍可唤醒，看见居民，不会因托管 budget 为零拒绝启动。
- 唤醒重新分配单批最多 12 单位废料，保留的待交付单位包含在该预算中，不额外复制物资。

这是既有抽象生产规则下的交接，并非休眠期间逐米模拟导航。活动上限仍为 3 名现场居民；全配方现场表现、性能容量、多机恢复不在本项范围。

### 验收

```powershell
python -m tools.prepare_docker --field
docker build -f .cache/docker-build/block.Dockerfile -t bsc-block:online-residents .cache/docker-build
docker build -f .cache/docker-build/admission.Dockerfile -t bsc-admission:online-residents .cache/docker-build
python -m tools.verify_resident_sleep --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

测试使用真实 Nakama（7350）、独立 Linux Go 准入／调度器、Godot release 专服、Windows 客户端。
创建临时网络、命名卷和随机端口；结束清理本次容器／网络／卷，私有配置删除，日志保留。
不改正在运行的开发栈或正式殖民地，不改时钟，不用手工停止代替业务休眠。

最终报告：`.cache/resident-sleep/20260920-172009-6d3834f7/summary.json`，5 项通过：

1. 活动玩家在线超过空闲预算仍不休眠。
2. 最后玩家退出后完成最终交接，调度器显式停止容器。
3. 准入／调度器重启保持休眠，Go 按真实经过时间推进且库存守恒。
4. 新分配恢复角色检查点和居民任务，物资不丢失、不复制。
5. 返回后停止任务保持停止，完整领域日志可重放。

Go 测试额外覆盖：携带物资立即唤醒／抽象完成后唤醒、有效票据／玩家拒绝休眠、发票与休眠并发互斥、非法快照／命令冲突不撤权、领域事件与角色快照两处 SQL 故障后数据库重开恢复、确认丢失重试、旧写者拒绝、停止后的待交付结算一次、零资源唤醒。

回归证据：
- 原双客户端在线闭环：`.cache/online-residents/20260920-172224-1a54b14c/summary.json`，5 项通过。
- 原现场崩溃恢复：`.cache/field-authority/20260920-171729-eec9e5d8/summary.json`。
- Linux 无 Python Go race/vet/build：`.cache/resident-sleep-race.log`。
- Python 106 项：`.cache/resident-sleep-python.log`。
- Godot 搬运 11 项：`.cache/resident-sleep-gut.log`。

现有长期运行开发栈现已通过独立冷备份升级流程更新，见 [正常游戏入口与升级记录](../m1-controls/COLONY_GAME_ENTRY.md)。部署时必须成对更新 Go 与现场镜像，不将旧 Go 服务与新交接专服混用。
