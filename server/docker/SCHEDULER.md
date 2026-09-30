# 固定区块按需容器调度

准入和调度运行时已迁移 Go，配置与 Docker 权限边界不变；升级工具使用 Go 本地诊断命令，不再依赖容器内 Python。源码与切换记录见 [Go 后端迁移](../../docs/reference/deployment/GO_BACKEND.md#go-backend)。

> 本页是固定上海模式；当前多区块模式的配置、凭据、端口池与升级方法见 [多区块操作](../../docs/features/RESIDENTS.md#multiblock)。多区块模式必须再叠加 `multi.yml`，不要混用本页的固定路由验证器。

当前实现单台 Docker Engine 上固定上海区块 `grid-v1/3014/1212` 的按需启动。准入请求可以自动创建/启动专服，不需要人工 `docker run`。**任意区块世界数据准备、多主机调度与完整领域存档尚未实现。** 空闲约 60 秒后完成最后快照并显式停止的流程见 [休眠协议](../../docs/features/PERSISTENCE_SLEEP.md#block-sleep)。 当前角色状态已接入 [检查点持久化与重启恢复](../../docs/features/PERSISTENCE_SLEEP.md#checkpoint)。

## 从手动部署启用

先按 [手动部署](README.md) 准备并构建当前镜像，让基础栈运行且区块没有玩家：

```bash
python -m tools.prepare_docker
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml up -d --build --wait
python -m tools.provision_scheduler

docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml -f server/docker/scheduled.yml up -d --build --wait
```

`provision_scheduler` 拒绝中断当前活跃会话，从可信的手动区块容器取得**不可变镜像 ID**、固定挂载、资源预算及 UDP 路由，生成私有 scheduler 配置和随机内部调用凭据，然后显式停止原手动区块以释放端口。不删除原容器、身份/准入数据库。它不接受客户端提供镜像、命令、挂载或 Docker API 路径；已有配置时拒绝覆盖。

启用后始终使用两个 `-f` 文件。原 `block` 服务进入 `manual` profile，不再被默认启动。真正按需的专服名称为 `bsc-managed-shanghai`，由调度器管理，**不属于 Compose 服务清单**。现有客户端配置不变；首次进入会等待世界 ready 后签发票据（客户端最多轮询 90 次）。

## 请求与状态

- `POST /v1/admissions`：先验证真实 Nakama 身份及 BlockId，再调用内部 `ensure`。冷启动/未 ready 返回现有 `world_not_ready`；仅已就绪且世界版本一致时签发票据。
- `POST /v1/blocks/status`：Nakama bearer 身份认证，正文 `{"block_id":"grid-v1/3014/1212"}`。查询不会启动容器，返回 `sleeping`、`missing`、`starting` 或 `ready`；失败返回 `block_start_failed`。
- 调度器内部 `/ensure` 与 `/status` 仅接受一个 `block_id` 字段和私有 bearer 凭据；`/sleep` 额外要求匹配的 `allocation`。三者均不接受通用 Docker 指令。未发布宿主机端口，仅准入与调度器连接 `management` 网络。

并发 ensure 通过锁、唯一容器名与 SQLite 启动记录去重。调用 Docker 前先保存 allocation，创建超时或调度重启后先检查标签和不可变镜像再对账；不同 owner/allocation 的同名容器不启动、不停止、不接管。调度器每 3 秒对账已存在的任务，不会主动创建从未请求的区块。

## 授权与故障边界

- 每次新建部署分配 allocation，由调度器写入容器环境。专服每个新进程生成 boot ID，注册时准入验证获准 allocation 和容器存在。
- 同一 allocation/boot 的注册可幂等重试；新 boot 必须等旧租约失效后才能注册新 generation，不能覆盖仍有效的实例。准入短暂重启继续保留旧会话；专服重启仍断开玩家，但重新加载已提交角色检查点后才 ready，未提交进度可能回退。
- 初次就绪超过 120 秒或容器累计重启达到 5 次，任务进入 failed，调度显式停止自己拥有的容器，不再因玩家重复请求无限重启。失败任务需运维检查后恢复，本阶段没有公开重置/删除接口。
- Docker socket 只挂载给独立 scheduler。该组件仍拥有高权限 Docker 能力，因此需要把它视为可信运维控制面；准入和游戏容器均无 socket。固定模板不是完整多租户沙箱。
- 当前仍是单区块/单准入路由和固定凭据部署。allocation 检查防止已被替换的配置注册，但不是完整多实例数据库写入 fencing，也不能阻止已掌握当前服务端凭据的恶意进程。
- 此阶段保留 Docker 的 `unless-stopped`；角色检查点持久化已接入，空区块自动停服已接入；完整领域存档和容器迁移仍待实现。

## 停止与更新

Compose 的 `stop/down` **不会停止动态创建的区块**。停服顺序：先阻止新玩家请求、停止准入与 scheduler，再显式 `docker stop bsc-managed-shanghai`，最后按需要停止身份服务。保留命名卷；不要通过删除 scheduler 状态/随意改 owner 接管已有容器。

镜像固定为配置中的内容 ID，重建同名标签不会悄悄更新现有区块。当前升级可使用 `python -m tools.upgrade_block`，仅允许空区块并保留持久卷，见 [检查点部署说明](../../docs/features/PERSISTENCE_SLEEP.md#checkpoint)。工具不迁移活跃玩家、不转换世界版本、不自动滚动升级。运行了调度模式后不要直接使用手动 `up` 命令占用相同 UDP 端口。

## 验证

```bash
go -C server/go test ./...
python -m unittest tests.test_docker_deployment tests.test_go_deployment -v
python -m tools.verify_scheduler
python -m tools.verify_docker --scheduled --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

`verify_scheduler` 检查身份/区块门控、16 个并发进入请求创建同一个容器、ready 查询及调度器重启后的对账；首次在尚无动态容器时运行可验证冷启动，后续重复运行验证复用，不宣称重复测试都是冷启动。它使用错误世界版本请求触发准备，但确保不签发票据。随后 `verify_docker --scheduled` 用真实 Windows 客户端验证身份、Linux ENet、准入恢复及空专服新进程注册。工具会故障注入，仅在没有人类玩家的开发栈运行。

结果保存在 `.cache/scheduler-verification/` 与 `.cache/docker-verification/`，保留失败记录，不以容器最终运行替代业务验证。

## 空闲休眠

按需模式默认空闲约 60 秒申请最后快照并停止专服；有效票据及活跃玩家阻止休眠。状态查询不唤醒，新的准入请求会创建新 allocation、恢复快照并重新 ready。协议与测试见 [空区块休眠](../../docs/features/PERSISTENCE_SLEEP.md#block-sleep)。因此空闲时 `bsc-managed-shanghai` 显示 Exited 是预期行为，不是故障；下面的“运行且健康”记录属于各次测试完成时的历史状态。

## 首轮调度实测

- 首次真实冷启动：`.cache/scheduler-verification/20260919-171156-34c9f662/summary.json`，3 项检查通过；16 个并发请求只创建一个专服，调度器重启后代次不变。
- 最终配置复用/对账回归：`.cache/scheduler-verification/20260919-172158-63c3a991/summary.json`，3 项检查通过。
- 完整按需模式客户端与故障测试：`.cache/docker-verification/20260919-172013-90a4b1ec/summary.json`，4 项通过；包括真实 Windows 双客户端到 Linux 容器、准入自动重启与持久化、新专服进程在旧租约结束后注册并接纳新玩家。
- 37 项 Python 单测（9 项调度、24 项准入、4 项部署契约）、5 项 Godot 回归和 17 项真实 Nakama HTTP 检查通过。
- 最终运行方式为按需模式；手动 `bsc-block-block-1` 保持停止，`bsc-managed-shanghai` 运行且健康，调度器无宿主机发布端口。原 Nakama/Postgres 栈未修改。
