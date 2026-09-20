# 空区块休眠与唤醒

本文记录角色检查点的基础休眠协议。当前多区块模式已复用该流程；在线居民另有跨准入／领域 SQLite 的可恢复交接、休眠抽象生产与唤醒恢复，见 [居民活动／休眠交接](RESIDENT_SLEEP.md)。不实现强制踢人排空或多主机迁移。

## 安全交接

1. Godot 在成员、活动角色、待准入连接、成员请求都为空且没有基线任务时计时。注册返回 `idle_sleep_seconds`；按需部署默认 60 秒，可在私有 admission 配置设置 10–3600 秒。本机/手动无调度器模式不自动休眠。
2. 专服将最后完整角色状态提交到 `/v1/internal/checkpoint/sleep`，与普通检查点共用凭据、generation、有效租约、版本及 revision 校验。
3. 准入服务在同一互斥边界检查活跃会话及未消费且未过期的票据。任何一项存在即拒绝休眠；正常周期快照继续，不影响正在进入的玩家。
4. 最后快照与路由 `ready=false`、租约撤销及持久化休眠意图在**同一 SQLite 事务**提交。先赢得锁的发票/兑换与休眠请求决定结果，不存在“已准入但随后仍提交空服休眠”的窗口。
5. 专服收到确认后停止模拟，等待受控停止，不用 `quit(0)` 冒充休眠。准入后台对账将休眠意图发送给内部调度器；调度器先保存 sleeping，再显式 Docker stop。
6. 准入或调度器重启会继续未完成的休眠；Docker 停止失败持续重试。提交后 HTTP 响应丢失可能使旧进程因撤销的租约退出，但持久意图仍会停止容器，不会重新授予旧 allocation 权威。
7. 状态查询不唤醒；新身份通过验证后的准入请求才 ensure。调度器先完成旧容器停止，再替换为新的 allocation。延迟到达的旧 allocation 休眠请求不能停止新容器。
8. 新进程取得新 generation、读取角色检查点并完成 ready，玩家重新兑换票据与建立基线。

休眠不会删除任何持久卷。保留已停止容器便于检查，唤醒时替换该容器以隔离旧 allocation。`unless-stopped` 继续用于活动进程崩溃恢复；显式 stop 让计划休眠不被重启策略撤销。

## 操作

升级与配置沿用 [调度操作](../server/docker/SCHEDULER.md) 和 [恢复部署](BLOCK_RECOVERY.md)。自动休眠启用后，空闲时 `bsc-managed-shanghai` 显示 Exited 是正常状态；admission、scheduler、Nakama、Postgres 仍运行。

```bash
python -m tools.verify_sleep --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

仅在空闲开发环境运行。工具使用自己的身份，验证在线玩家超出空闲预算仍运行、未兑换票据阻止休眠、最终快照与主动停止、控制服务重启不唤醒、16 路并发唤醒与同身份位置恢复。每次输出保存到 `.cache/sleep-verification/`，失败记录也保留。

## 实测结果

`.cache/sleep-verification/20260919-181339-df293acc/summary.json`：上述 5 项真实 Docker 检查通过。最终休眠 revision 为 1018，恢复基线与 `[1609.70190429688, 7.23464393615723, 145.953170776367]` 已提交位置一致。

53 项 Python 单测（含 4 项 UDP 注入回归）与 7 项 Godot 回归通过；单测覆盖并发发票/休眠互斥、有效票据/成员阻止休眠、最终快照与路由撤销事务回滚、休眠状态跨重启保留、Docker stop 失败重试、并发唤醒及旧 allocation 延迟停止隔离。17 项真实 Nakama HTTP 回归通过。

完整 Docker 调度模式故障回归 `.cache/docker-verification/20260919-181821-e9e7badf/summary.json` 4 项通过；原本机生命周期 `.cache/network-lifecycle/local/202609-20addc7a3ee8c502/summary.json` 通过，自动休眠没有改变非调度模式的既有行为。

准入持续被新请求访问可延后休眠；当前没有公网流量控制，仍只发布宿主机回环地址。主机断电、Docker daemon 重启、多区块端口回收和领域离线结算不由本轮测试证明。
