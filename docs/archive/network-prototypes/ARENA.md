# 本机双客户端角色联网实验场

> **历史原型：** 本文仅描述早期独立角色实验，不是当前正常游戏入口的功能清单。 见 [开发计划](../../DEVELOPMENT_PLAN.md)。

> 状态：Windows / Godot 4.7.2-stable / Jolt，三进程 headless 与一个 headless 服务端 + 两个 Forward+ 可视客户端自动验证通过。
> 范围：静态地板/墙体、角色移动跳跃、限定角色预测校正、远端状态插值、输入数值与时序校验。不是正式区块入场、反作弊或容量验收。

## 启动

已有项目插件与导入缓存时，在项目根目录执行（替换 Godot 路径）：

```bash
# 自动验证：1 个专服 + 2 个 headless 客户端，约 16 秒
python tools/verify_network_arena.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"

# 自动验证并打开两个客户端窗口；按项目配置使用 Forward+
python tools/verify_network_arena.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --visual

# 手动试玩：打开两个窗口，点击目标窗口后操作；终端 Ctrl+C 关闭全部进程
python tools/verify_network_arena.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --manual
```

- `WASD`：世界坐标水平移动；`Space`：跳跃（持续按住不会重复起跳）；`F8`：注入本地 +20 米位置偏差，观察权威校正。
- 青色/橙色表示两个角色，`YOU` / `REMOTE` 标注本地与远端。
- 默认 UDP `17936`，可用 `--port` 更换。仅绑定/连接 `127.0.0.1`，固定两客户端；两个客户端都就绪后才开始模拟。
- 任一进程断开需重启整组，不提供晚加入、重连或补位。
- 自动化仅测试地板内部路线；手动走出有限地板会下落，没有正式角色死亡/重生逻辑。
- 不修改项目默认主场景，不需要启动 Nakama，也不请求 noray 或 Steam 登录。

## 数据所有权与执行阶段

入口：`scenes/network/network_arena.tscn`。

| 文件 | 职责 |
|---|---|
| `scripts/network/network_arena.gd` | 本机连接、双客户端就绪屏障、网络时钟启动、测试世界与自动断言 |
| `scripts/network/arena_input.gd` | 客户端所有的输入节点；`before_tick` 采集方向、跳跃、命令 tick |
| `scripts/network/arena_actor.gd` | 服务端所有的碰撞体；`_rollback_tick` 验证输入与积分；输出远端投影 |
| `tools/verify_network_arena.py` | 启动/清理三进程、全局超时、日志及通过标记检查 |

1. `CharacterBody3D` 状态始终归服务器 peer 1，只有 `Input` 节点归相应客户端。客户端只发送输入，不提交位置结果。
2. 本地角色通过 `RollbackSynchronizer` 预测与权威校正；权威历史只发给输入拥有者，不向其他客户端广播输入。
3. 远端角色由 `StateSynchronizer` 接收服务端 `remote_position/remote_tick` 投影，不加入本地回滚模拟；与本地预测通道使用不同属性和可见性。
4. `TickInterpolator` 只写独立 `Visual`，不改碰撞体位置；服务端不创建相机、角色网格或插值节点。
5. 仅在回滚回调积分。使用 `move_and_collide(velocity * delta)`，避免 `move_and_slide` 隐式帧步长不匹配；用向下 `test_move` 重新查询地面，避免重演依赖旧 `is_on_floor` 缓存。
6. 角色只与静态层碰撞，互不碰撞。玩家间碰撞、动态刚体、载具、地形修改历史均不在验证范围内。

## 输入校验边界

- 方向必须有限且长度不超 1（留浮点容差）；拒绝 NaN/Infinity 和超幅向量。
- 命令 tick 不得比当前模拟 tick 超前超过 2 ticks、滞后超过 12 ticks，且不得倒退于已接受 tick。
- 已接受 tick 与跳跃保持状态均纳入回滚状态，不用全局单调计数器误拒绝历史重演。
- 无效/过旧输入作为中性水平输入处理，重力与静态碰撞继续执行；每 tick 使用固定速度积分。
- 这不是完整安全协议：**尚未实现包级速率限制、恶意序列化负载防护、正式身份认证或攻击性流量测试**。不要将本实验入口暴露公网。
- 服务端拒绝原因是去重诊断，不是业务事件。建造、伤害、经济事务的副作用幂等仍需另行实现。

## 自动验收内容

自动输入依次：静止 → 向墙移动并跳跃 → 贴墙 → 后退 → 注入四类无效输入 → 本地位置偏差 +20 米 → 等待稳定并比较服务端位置。

门槛包括：
- 两客户端均观察到自己与对方水平移动、跳起、落地和墙体阻挡。
- 角色中心墙前最大 X 在 `[2.0, 2.41]`；跳跃最大 Y > 1.8；最低 Y ≥ 0.85。
- 服务端每个角色均记录超幅、非有限、未来 tick、过期 tick 四类拒绝；无效输入阶段位移 ≤ 0.02 米。
- 每客户端本地回滚回调 > 100 次；本地和远端均有 > 10 帧实际表现插值。
- 注入偏差后，最终客户端与服务器位置差 ≤ 0.15 米，且权威状态持续推进。
- 三进程退出码为 0，无 `ERROR:`/`ARENA_FAIL`，全部出现 `ARENA_PASS`；否则运行器返回非零。

最新验证：headless 连续两次回归通过，可视双客户端通过；墙前 X 约 2.39963、跳跃中心最高 Y 约 2.01197、最终校正误差接近浮点精度。每角色四类非法输入共记录 60 个拒绝键。数值为本机实验结果，不是生产性能预算。

日志/报告：
- `.cache/network-arena/`：headless 三进程日志及 `summary.json`。
- `.cache/network-arena-visual/`：可视运行日志、汇总与 `peer-<id>.png` 截图。
- `.cache/network-arena-manual/`：手动试玩日志。

配套回归：

```bash
python -m unittest tests.test_netfox_installer -v
python tools/install_netfox.py --check
godot --headless --path . --script res://tools/verify_setup.gd
godot --headless --path . --script addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_arena_input.gd -gexit
python tools/verify_netfox.py --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

已通过安装器 5 项 Python 测试、GUT 4 项/13 断言、自检和原始 netfox 冒烟。启动仍有既有 SimpleGrassTextured shader UID 回退警告；未修改第三方插件。

## 下一阶段

后续已完成固定上海部署的同源真实地形接入、世界/碰撞版本门控，以及真实 Nakama 身份的一次性票据准入，见 [真实区块联网](BLOCK_NETWORK.md)。本实验场仍保持无后端、静态地板的独立回归用途。晚加入、重连、弱网和固定上海 Linux 专服已另行验收，入口见 [文档导航](../../README.md)；全项目导出、动态碰撞、AOI 和 40 人容量保持未验收。
