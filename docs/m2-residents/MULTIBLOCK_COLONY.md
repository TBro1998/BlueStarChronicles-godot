# 多区块与居民生产闭环

本阶段范围由用户确认：单机有效陆地区块；居民登记、工作、库存预订、采集、配方生产、进食与疲劳；这些规则的持久事件与离线结算。不包含纯远洋/极区、多主机、战斗、社会关系、母舰和地形修改。

## 当前架构

- `server/go/internal/backend/http.go` 与 `admission.go` 按 BlockId 分离准入数据库、票据、代次、租约、角色快照和派生服务凭据；共享真实 Nakama 身份验证。
- `server/go/internal/backend/scheduler.go` 管理区块注册表和 UDP 端口池。每个区块继续使用已有 allocation/boot 检查、幂等创建和休眠协议。默认端口 17950–17953，最多四个同时活动区块；这是显式开发机资源预算，不是全球只有四个 BlockId。
- `server/world_data/deployment.py` 使用现有在线地理流水线和单一 Overpass 队列。按需读取高程、地表分类与 OSM，生成显式 `game-static` 水体；受支持覆盖、缺失数据、源配额和水体拒绝规则约束。数据准备与专服碰撞 ready 是不同阶段，准备数据不等于准入成功。
- 不再将上海 BlockId 写死在专服准备函数中。专服读取只读共享卷中的指定不可变 payload；客户端从经过身份验证的准入接口获取同一 payload，并独立校验地理数据、版本和碰撞。
- 新入口为 `/b/grid-v1/<column>/<row>/v1/...`；不同区块使用不同 HMAC 派生服务端密钥，不能拿 A 区块凭据向 B 写角色快照。
- 无法生成可用水体或安全出生点的区块明确失败；不会用上海地形冒充其他坐标，也不会将世界查看接口直接当作可玩准入。

## 居民规则与权威边界

规则在 `server/go/internal/backend/rules.json` 中（唯一可执行规则数据；Go 测试对照冻结的历史摘要验证兼容性），版本为 `colony-v1`。存档同时绑定版本与规则摘要，已有存档下修改规则会要求显式迁移，不能用新配方静默重放旧事件。本轮没有自动经济版本迁移工具。

首版是**主服务权威的抽象生产闭环**。活动和休眠区块都由同一个主服务规则执行器推进（现已从 Python 等价迁移 Go，见 [迁移记录](../reference/deployment/GO_BACKEND.md#go-backend)），Godot 只管理现有角色现场物理，不会同时结算经济。这样在线/离线不会出现两个执行方重复加库存。未来 GECS / LimboAI 的居民可视行动与导航适配尚未实现；本阶段不宣称已实现现场搬运、动画、寻路或完整居民 AI。

| 规则 | 首版行为 |
|---|---|
| 时间 | 真实经过时间，每 60 秒一个整数结算步；居民按稳定 ID 排序，顺序属于规则版本 |
| 首次认领 | 首位通过身份验证的认领者成为殖民地所有者，一次性领取 100 食物；重复命令不会重复领取 |
| 居民 | 最多 500 个稳定 ID；登记、分配工作、撤销工作和移出均为权威命令，不是客户端任意改状态 |
| 钢铁采集 | 从锁定地理快照 `steel_total` 向下取整初始化 scrap 余量，每个工作步采集 1 单位；耗尽后停工 |
| 谷物采集 | 每个 WorldCover 40 耕地格点初始化 10 单位有限谷物，是明确的游戏资源近似，不代表实测产量；不自动再生 |
| 零件 | 预订 2 scrap，连续累计 2 个工作步产出 1 parts |
| 食物 | 预订 2 grain，1 个工作步产出 3 food |
| 饥饿 | 每步 +5，达到 60 且有食物时消费 1 食物并减 60；达到 100 停工，不引入离线死亡 |
| 疲劳 | 工作步 +5，达到 80 休息，每步 -10，恢复到 20 后继续；停工不会自动完成生产 |
| 预订 | 开工时从可用库存移入居民预订；完工只消费一次，取消或移出时退回一次；休息/饥饿保留预订和进度 |

同一规则函数用于单步与批量推进，测试比较状态完全一致；不是“人口乘效率”的无约束离线奖励。默认数值是首版可配置玩法参数，不代表平衡性已经验收。资源余量和初始补给只进入一次 genesis/claim 事件，重新获取地图、重启或唤醒都不重置。

## 事件与离线追赶

领域数据库为准入卷中的 `/state/blocks/domain.sqlite3`，独立于角色位置快照。

- 每个区块从 genesis 事件开始，已接受命令及时间推进事件带连续序号、幂等命令 ID、前链摘要、结果状态摘要和本事件摘要。
- 事件追加与完整领域投影在同一 SQLite 事务提交，`WAL` + `synchronous=FULL`；成功响应只在提交后返回。
- 相同命令 ID/内容返回首次结果；同 ID 不同内容拒绝，所有权验证先于重放，非所有者不能借幂等键操作。
- 可从 genesis 全量重放，逐步验证事件链和结果摘要，再与当前投影比对。控制服务启动时校验现有日志，损坏时拒绝继续推进。`Journal.rebuild(block)` 可在维护窗口从完整且校验通过的日志重建损坏/丢失的领域投影；不会跳过坏事件或自动修复事件链。
- 实时后台约每 3 秒检查区块时间游标；休眠时也推进。服务停机后从持久游标追赶，每批最多 240 分钟，不直接丢弃剩余时间；连续批次完成余量。
- 修改居民工作等命令前先追赶已发生的时间；尚有积压时返回 `catchup_pending`，防止把新工作倒算到离线期间。专服注册也等待追赶完成。
- 时钟回拨不反向结算；长时间前跳可能造成大量合法追赶，本轮未验证极端时钟故障和长年规模日志。
- 没有自动截断事件或重置资源的接口，也未实现日志压缩、灾备恢复、跨区块居民迁移和跨殖民地交易。

这里的“完整”限于本页已实现的居民生产领域：登记、所有权、工作、库存消费、预订、资源余量、需求和生产进度都能重放。角色连续位置仍使用检查点，尚未实现的游戏领域不存在可声称已保存的事件。

## 部署与使用

已运行固定区块按需模式时，空服升级：

```bash
python -m tools.prepare_docker
# 先构建现有服务与新版区块镜像
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml -f server/docker/scheduled.yml --profile manual build
python -m tools.provision_multiblock
# 创建世界数据镜像
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml -f server/docker/scheduled.yml -f server/docker/multi.yml build world-data
python -m tools.enable_multiblock
```

`enable_multiblock` 拒绝活跃会话，停止控制面后再次检查，复制原上海准入数据库到对应区块路径；原文件与配置保留。原上海已锁定的真实地理 payload 作为运行时缓存复用并校验原摘要，不更换原世界版本。其他区块仍按需在线获取，不依赖为每块制作镜像。

启用后维护命令必须带三个 Compose 文件；旧固定区块专用验证器不适用于新路由，不能遗漏 `multi.yml` 启动旧控制面。游戏镜像仍锁定不可变内容 ID。重建镜像后可执行 `python -m tools.upgrade_multiblock`：先拒绝任何区块的活跃玩家，停止控制面后再次检查，只替换本项目 `bsc-world-*` 容器，保留所有数据卷并更新批准的镜像 ID。它不做活跃玩家迁移或滚动发布。

```bash
python -m tools.connect_block --block grid-v1/6029/2424 --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
python -m tools.colony --block grid-v1/6029/2424 --id claim-home --command '{"type":"claim"}'
python -m tools.colony --block grid-v1/6029/2424 --id add-worker --command '{"type":"register","resident":"worker"}'
python -m tools.colony --block grid-v1/6029/2424 --id work-worker --command '{"type":"assign","resident":"worker","work":"gather_scrap"}'
python -m tools.colony --block grid-v1/6029/2424
```

两工具共用 `.cache/multiblock/identity.private.json`，不在输出中打印 bearer token。Windows PowerShell 对 JSON 参数的引号规则可能不同，上述示例按 Git Bash。重试写命令必须使用同一 `--id`；改变命令内容须使用新 ID。

## 验证入口与证据

```bash
python -m unittest discover -s tests -v
python -m tools.verify_multiblock --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
python -m tools.verify_colony
```

验证器只应用于空闲开发环境。`verify_multiblock` 会启动两个不同真实区块的 Windows 客户端，比较容器、端口与代次，并验证跨区块凭据拒绝；可以用 `--blocks <A> <B>` 选择两块。`verify_colony` 会使用当前开发身份新增测试居民并保留其领域事件，等待真实分钟推进，并暂停/重启准入服务；不是只读探针，不用于生产环境。

- 双区块真实联网：`.cache/multiblock-verification/20260919-192651-488b1aa1/summary.json` 与最终复验 `.cache/multiblock-verification/20260919-194725-7df24609/summary.json` 各 4 项通过。实际区块为 `grid-v1/6029/2424` 与 `grid-v1/6024/2426`，分别使用 UDP 17951、17950，不同容器与 generation；A 的服务凭据不能续租 B。
- 最终双客户端退出后，两块专服均按空闲预算自动休眠，世界数据、准入、调度与身份服务保持健康。最终对两个区块的持久事件全链重放均成功。
- 世界数据水体阶段发现复杂几何被反复缓冲的性能问题，改为每水体复用一次缓冲结果；水体回归通过，两个样例与修改前输出字节一致，不降低水体/几何验收标准。
- 148 项 Python 全套测试、7 项 Godot 回归与 17 项真实 Nakama HTTP 检查通过。原本机生命周期 `.cache/network-lifecycle/local/202609-8e7cd9feb71908cd/summary.json` 通过。
- 居民实际休眠结算、重复命令、控制服务中断后的追赶和全链重放：`.cache/colony-verification/20260919-185823-375cbd3c/summary.json`，4 项通过。
- 候选 `grid-v1/6030/2424` 的真实在线数据被拒绝：OSM 关系 `19603843` 缺少外环，`18988836` 内环位于外环之外。保留 staged 输入，不放宽几何校验，不将该区块算作可玩通过。
- 维护期间的两次双区块验证因控制服务连接中断失败，报告分别保留在 `.cache/multiblock-verification/20260919-190435-1af80113/` 与 `.cache/multiblock-verification/20260919-192004-a5d2ce75/`；后续成功不能覆盖这些证据。

公开开发入口仍为宿主机回环：Nakama 7352、准入 8769；世界数据与 Docker 管理接口不发布宿主机端口。新地理请求受外部供应商可用性与配额限制，首次准备可能较慢。当前未实现公网 TLS、访问频率限制与恶意资源耗尽防护，不可直接公开部署。
