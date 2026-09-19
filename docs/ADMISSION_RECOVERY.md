# 准入服务暂时故障后的恢复

## 策略与安全边界

此策略用于固定单区块部署的准入 HTTP 服务短暂不可达或进程重启，适用于 `BlockSession` 与 `LifecycleSession`。**不是专服进程崩溃后的世界恢复，也不是无限期离线运行。**

服务端已确定采用 [Docker 一活动区块一专服容器](DOCKER_DEPLOYMENT.md) 的部署方案（固定上海按需启动已实现，多区块调度待实现）。Docker 负责容器进程异常重启，本策略负责重启窗口内的业务连续性，二者同时保留。若重启的是区块专服进程而非准入服务，必须恢复存档并取得新 generation，不能沿用这里“专服仍存活”的透明恢复条件。

- 准入服务将部署路由（generation、世界版本、地址、ready 与绝对租约截止时间）写入原 SQLite 数据库，与票据消费及成员 epoch 一起保留。重启读取原路由，不生成新代次、不延长租约。
- 恢复必须使用同一数据库及部署配置/凭据。服务进程由运维或监督进程重启；游戏进程不会自行启动 HTTP 服务。
- 正常心跳每 5 秒一次，服务端租约 20 秒。专服从注册/心跳**请求开始**的单调时钟计算 19 秒本地截止时间，保留 1 秒安全余量，不能把响应耗时加入授权期限。
- 心跳请求超时 2 秒。连接/传输失败以及 HTTP 408、429、500、502、503、504 使用 1 / 2 / 4 秒封顶退避；同一时刻仅一个心跳请求。日志为 `ADMISSION_DEGRADED`，确认恢复后为 `ADMISSION_RECOVERED`。
- 每帧独立检查截止时间，即使 HTTP 尚未完成也会安全关闭。迟到成功响应不得恢复已过期的本地授权。401/403、代次不符、服务端租约过期和无效成功响应不重试。
- 服务端拒绝为已过期 generation 续租（`lease_expired`）。过期或数据库丢失不能透明恢复现有部署；必须显式启动新部署并重新准入。新注册仍会更换 generation，使旧部署失效。客户端不通过自动注册规避这一限制。
- 有效租约内保留现有玩家与模拟状态，仅 HTTP 恢复不会重建基线。新玩家仍需在线取得并兑换票据，没有匿名/离线准入旁路。
- 生命周期的断线处理立即撤销 peer 输入权威；幂等释放请求可退避重试。重试同时受租约和该操作自身 19 秒预算限制，成功后继续原有成员基线重建。迟到旧 epoch 的释放不能驱逐新会话。
- 一次性票据兑换**不盲目重试**；响应丢失时的兑换结果对账、客户端自动重新登录仍是后续工作。

## 验证命令

```bash
python -m unittest tests.test_admission tests.test_udp_impairment -v
python -m tools.verify_admission_live

"E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_admission_recovery.gd -gexit

python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault authority_restart
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault authority_restart_leave
python -m tools.verify_network_lifecycle --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --fault authority_stop
```

两个新增恢复案例独立运行，不改变原 12 项矩阵的历史定义：

1. `authority_restart`：单人入场后杀死 HTTP 服务，约 7 秒后使用原数据库重启；必须观察到降级/恢复、注册次数仍为一次、已有基线不变，然后完成晚加入与同身份 epoch=2 重连验证。
2. `authority_restart_leave`：双人运行时停止 HTTP 服务并结束第一名客户端，约 7 秒后重启 HTTP；验证释放恢复、剩余玩家基线与原身份 epoch=2 状态恢复。
3. `authority_stop`：不重启服务，验证 20 秒观测窗口内退出 1，仅允许租约丢失错误。

## 本次验收

- 22 项准入单测 + 4 项 UDP 单测通过。覆盖重启保留租约/epoch/消费状态、幂等释放、ready=false、过期边界及替代代次隔离。
- 4 项 Godot 策略测试、27 个断言通过：请求起始时间、在途超时关闭、单飞与调度、可重试错误分类。
- 17 项真实 Nakama HTTP 检查通过。
- 三个真实 Nakama + 上海地形 headless 进程案例通过；持续中断约 18.05 秒后安全关闭。

保留报告：

- `.cache/network-lifecycle/local-authority_restart/202609-f6d59f7d064ce2a9/summary.json`
- `.cache/network-lifecycle/local-authority_restart_leave/202609-d8f8c62072912909/summary.json`
- `.cache/network-lifecycle/local-authority_stop/202609-4167d37179614a28/summary.json`

以上是单机回环、小样本故障回归，不代表多专服/多准入实例高可用、数据库灾备、系统时钟大幅跳变、Nakama 中断、会话撤销传播或重试风暴已经验收。Godot 启动仍有既有草地插件 UID 回退警告，策略测试全部通过。
