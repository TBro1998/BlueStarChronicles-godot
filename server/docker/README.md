# 固定上海区块 Docker 部署

> Linux x86_64 / Godot 4.7.2 正式服务端导出；一个区块容器、一个准入容器及独立 Nakama/Postgres。
>
> 准入与调度现已使用 Go，构建工具链由 Docker 提供；世界数据与部署工具保留 Python。本机直接启动 Go 服务需 Go 1.25+。旧存档兼容、迁移操作和实测范围见 [Go 后端迁移记录](../../docs/reference/deployment/GO_BACKEND.md#go-backend)。
> 本页保留单区块手动与固定调度的操作说明，HTTP/UDP 只发布到宿主机 `127.0.0.1`。角色 [检查点恢复](../../docs/features/PERSISTENCE_SLEEP.md#checkpoint) 已接入；后续单机多区块与抽象居民生产见 [当前多区块模式](../../docs/features/RESIDENTS.md#multiblock)。
> 本开发环境现使用三文件多区块模式：`compose.yml` + `scheduled.yml` + `multi.yml`。不要直接启动手动 block 服务或省略新覆盖文件切回旧控制面。
> 2026-09-27 已按当前源码恢复启动开发部署，游戏存档改用 PostgreSQL；本机原来仅保留旧配置与持久卷，没有运行中的旧服务。升级、备份、镜像及冒烟结果统一见 [开发部署升级记录](../../docs/reference/deployment/POSTGRESQL.md#开发部署升级2026-09-27)。

## 当前多区块开发部署

从仓库根目录执行以下命令，保留全部命名卷：

```bash
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml -f server/docker/scheduled.yml -f server/docker/multi.yml up -d --no-build --wait --wait-timeout 120
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml -f server/docker/scheduled.yml -f server/docker/multi.yml ps
```

正常客户端使用 Godot 4.7.2 启动当前项目主场景，即地图／殖民地入口；下文直接运行 `lifecycle_session.tscn` 的命令属于历史固定区块验证路径。新专服由调度器按需启动，游戏入口仍为本机回环地址，人数上限保持 2，不启用手动 `block` profile。

重新构建需使用 `python -m tools.prepare_docker --field`，再以三份 Compose 文件构建 `admission scheduler world-data block`。切换前备份数据库和私有配置，并将 `scheduler-multi.json` 的 `spec.Image` 更新为本次专服镜像 ID；仅重打镜像 tag 不会更新调度器已固定的镜像。应先停写、处理原动态专服，再重建控制面，不能在已有玩家时直接执行构建后的替换。

### 大区块准备与下载

准入容器保持 **256 MiB** 上限。准备阶段只读取世界服务的 `/v1/worlds/<BlockId>/summary`（初始废料与粮食数等少量元数据）；`/v1/worlds/data` 经身份校验后按原始字节流转发，不在 Go 中将整包地形、建筑与水体 JSON 解码成 map 再编码。控制响应最多 64 KiB，完整世界仍最多 64 MiB，最多两个并发下载；取消会释放上游连接和下载槽位，短响应由客户端 HTTP 传输层判为失败。

旧实现即使查询“准备完成”，也会下载完整世界并展开对象。`3194/1254` 的 60,166,321 字节包可在 256 MiB 限制下复现 OOM（退出 137）；客户端只显示 `http_transport_failed` 并持续重试，容器自动重启后又可能显示 healthy。因此健康状态不能代替真实准备／下载验收，应同时检查重启次数与 OOM 证据。

包含此接口升级时，按前文要求备份、确认无活跃玩家并构建后，**先更新 `world-data`、再更新 `admission`**，使新准入服务始终能访问摘要接口。保留全部命名卷，不需要清空已生成世界或重建专服镜像。

本次证据在 `.cache/http-transport-verification/`：Go 全量与 Python 134 项回归通过；两个约 60/62 MB 的真实区块并发下载哈希与已发布文件一致；取消后重试成功；实际 Godot `BlockHTTP` 准备约 3.0 秒、下载及解析约 9.0 秒。准入 cgroup 峰值约 24.6 MiB，自动重启与 OOM kill 均为 0。此验收覆盖准备／下载链路，不宣称完整玩家入场或更大负载已通过。

`tools/verify_world_http.gd` 使用 `BSC_HTTP_VERIFY_TOKEN` 中的短期测试会话（不记录令牌），参数为区块 ID 和预期水体修订；请指定独立 `--log-file`，避免覆盖正在运行的客户端日志。

客户端大包下载另有帧率限制问题：默认非线程 `HTTPRequest` 依赖主循环读取，在低帧率下会导致上游写入超时或客户端 20 秒超时，即使容器健康、没有 OOM 也会报 `http_transport_failed`。完整世界下载现单独启用 `use_threads`，仍保留 64 MiB 上限与 20 秒超时；菜单只对瞬态下载错误最多尝试三次（间隔 1、2 秒），失败显示传输码与已接收大小，不重试无效 JSON、体积超限或持续身份失败。世界服务也避免在写入超时后向已开始的响应追加 500。

低帧率回归证据在 `.cache/http-debug/`：原客户端以 `--max-fps 10` 下载 `3193/1254`（56,108,698 字节）失败；线程修复后同条件下载与解析约 4.1 秒，`--max-fps 1` 下载 `3194/1254`（60,166,321 字节）约 5.4 秒通过。Godot 20 项、Python 12 项相关回归通过，期间两容器的重启计数仍为 0。此轮仅验证下载与解析，不代表完整入场验收；当时未替换服务容器，Python 写入超时处理随后随下述栅格恢复修复一起部署。客户端需重新运行项目以加载脚本修改。

### 外部栅格读取超时与准备恢复

`区块准备失败：The read operation timed out` 与客户端下载超时不同：世界服务读取 Copernicus/WorldCover 的 HTTPS Range 时可能超过 20 秒。旧实现无分段重试，且准备层把获取任务的临时失败缓存为永久 `failed`，刷新也不能恢复。

- 每段瞬态网络读取／HTTP 408、429、500、502、503、504 最多尝试三次，短退避为 1、2 秒；尊重 `Retry-After`，长冷却返回 `deferred`，不长时间占用工作线程。失败尝试计入 512 次请求和单对象字节预算；未知部分读取保留预算，不放宽完整性、ETag 或 TLS 校验。
- GDAL 即使包装或吞掉 Python opener 的异常，也会在关闭远程栅格时重新报告原失败，不能把错误像素当作成功数据发布。
- 准备状态保留 `deferred`、阶段与 `retry_at`，冷却结束后恢复串行任务；已完成的高程／地表覆盖阶段沿用 staging，不重复获取。永久数据错误仍失败，不做无条件重试。客户端显示自动重试倒计时，并保留原有的有界轮询。

2026-09-30 经授权只重建并替换了 `world-data`（镜像 `0b8ad5a36ab2`），未重启准入、调度、身份或游戏数据库。证据与一致性备份在 `.cache/raster-recovery/`：部署前停世界服务备份 SQLite 并通过 `quick_check`，保留旧镜像回滚 tag；运行代码摘要匹配源码，原有 5 份已发布区块摘要不变。

目标 `3169/1249` 真实准备约 695 秒（高程约 613 秒，其后完成地表覆盖和水体），最终 `ready`；19,425,135 字节下载摘要与发布文件一致，Godot 在 10 FPS 下复用准备约 1.3 秒、下载与解析约 1.4 秒通过。154 项 Python、22 项 Godot 相关回归通过，无 OOM／自动重启。本次验收不包含完整玩家入场；上游持续不可达时仍可能延迟准备，不以伪造数据或跳过校验绕过。

以下单文件命令保留为历史固定区块操作说明，不用于当前开发部署。

## 构建并启动

前提：Docker Engine 的 Linux 容器环境（Windows 可用 Docker Desktop）、Docker Compose v2、Python 3.11+，以及仓库已安装的 netfox 1.35.3、Nakama SDK 和 Terrain3D Linux x86_64 库。上海快照需完整，不应是 Git LFS 指针。

从仓库根目录运行：

```bash
# 首次准备：下载并校验 Godot Linux 工具，生成白名单构建目录及私有配置。
python -m tools.prepare_docker --init

docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml up -d --build --wait --wait-timeout 150

docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml ps
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml logs -f block admission
```

后续源码更新执行 `python -m tools.prepare_docker`（不带 `--init`），再运行同一条 `up -d --build --wait`。准备工具只重建 `.cache/docker-build/`，不覆盖私有凭据或数据库；重复 `--init` 会拒绝覆盖现有部署配置。

- Godot 编辑器 ZIP 与 Linux release 导出模板使用 SHA-256 锁定。模板下载通过 HTTP Range 只读取 Linux 成员（约 28 MB 压缩），校验解压后的固定 SHA-256；不下载整套约 1.2 GB 模板。网络若不支持 Range，工具明确失败，不接受未校验产物。
- 构建采用两个阶段：Linux 编辑器导入 → 专用服务器 release 导出 → Debian 运行镜像。运行镜像没有编辑器或构建工具；基础镜像按摘要锁定。
- `.cache/docker-build/build-manifest.json` 记录构建输入摘要。构建上下文只含白名单代码、必要插件和上海数据，不包含 `.git`、整个 `.cache` 或私有配置。
- 服务端专用 `project.godot` 不加载 MCP、Steam、草地、相机、ECS、调试和编辑器插件，仅包含现阶段的网络/身份与地理碰撞依赖。Terrain3D Linux 原生库保留以满足脚本类型与资源依赖；headless 实际碰撞使用同源 CPU 高度场。
- 私有文件在 `.cache/docker-private/`，已被 Git 忽略。准入和区块共享本次随机凭据，两个客户端不包含服务器凭据。Postgres 密码也为本次独立生成；Nakama 客户端 key 仍为本地开发默认值，不适用于公网。

## 服务与地址

Compose 项目名为 `bsc-block`，与原 `server/nakama/docker-compose.yml` 的部署隔离。

| 服务 | 容器内部 | 宿主机入口 | 数据 |
|---|---|---|---|
| `block` | UDP `17937` | `127.0.0.1:17940/udp` | 锁定上海数据随镜像；角色检查点存入准入持久卷 |
| `admission` | HTTP `8767` | `127.0.0.1:8769` | 独立游戏 PostgreSQL，详见 [当前存储配置](../../docs/reference/deployment/POSTGRESQL.md) |
| `game-postgres` | PostgreSQL `5432` | 不发布 | `game-data-pg18` 卷，与 Nakama 数据库分离 |
| `nakama` | HTTP `7350` | `127.0.0.1:7352` | 通过独立 Postgres 持久化身份 |
| `postgres` | TCP `5432` | 不发布 | `identity-data-pg18` 卷 |

准入通过 `http://nakama:7350` 验证身份；区块通过 `http://admission:8767` 注册及续租；给客户端签发的路由为宿主机 `127.0.0.1:17940`。容器 DNS 名不作为玩家路由。

新模式必须显式声明 `deployment: docker-private`。Godot 只在专用服务器导出且角色为 server 时接受固定内部准入地址和 `0.0.0.0` 监听；普通本机入口继续保持回环限制。Go 准入的私有部署模式同样检查固定内部身份地址和回环玩家路由。本阶段不开放任意 HTTP 地址或公网游戏入口。

## 启动客户端

保留原 Windows 客户端项目，从两个终端分别运行：

```bash
"E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --path . res://scenes/network/lifecycle_session.tscn -- .cache/docker-private/client1.json
"E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --path . res://scenes/network/lifecycle_session.tscn -- .cache/docker-private/client2.json
```

配置默认 `auto:false`，可以手动移动；首人独立启动，第二人晚加入，最多两名玩家。运行客户端需与服务器一致的引擎和世界/碰撞修订。路径请替换为本机实际 Godot 位置。

## 自动重启、健康检查与停服

四个服务均配置 `restart: unless-stopped`。准入和区块使用 `init:true`，应用进程由 tini 管理信号/子进程回收。两者以 UID 10001 非 root 运行、移除 capabilities、禁止提权、根文件系统只读；区块临时用户目录使用 tmpfs。所有服务有资源预算和日志轮转，未挂载 Docker socket。

- `admission` 健康检查验证 HTTP 存活；`block` 健康检查读取应用成功注册/续租写入的时间戳，最多允许 19 秒陈旧，不以 PID 存活当作授权健康。
- `HEALTHCHECK` 不会自动触发 Docker 重启；进程退出才进入重启策略。运行时卡死和连续失败隔离需后续调度/监督实现。
- 准入进程自动重启或容器重建后读取同一数据库，在有效租约内保留 generation/会话；[有界恢复机制](../../docs/features/PERSISTENCE_SLEEP.md#checkpoint)继续生效。
- 区块进程自动重启后加载上海不可变数据，以未 ready 状态注册新代次，读取持久角色检查点后才开放准入。客户端重新连接到保存的位置；可能回退未提交进度。建筑/经济等尚未实现的领域状态不在此次存档范围，具体见 [区块持久化](../../docs/features/PERSISTENCE_SLEEP.md#checkpoint)。
- 固定部署只允许一个区块容器。不要 `--scale block=2`；固定端口、单路由/共享凭据尚不支持多区块与防抢占调度。

停止/再次启动（保留数据）：

```bash
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml stop
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml up -d --wait
```

`stop` 是显式停服，不会被 `unless-stopped` 立即拉起。`down` 删除容器和网络，默认保留命名卷；不要为常规停服使用 `down -v`，后者会删除身份和准入数据。私有配置及持久卷应一起备份；删除配置后重新生成凭据会与保留数据库的密码不匹配。

### 重建整个后端

`tools/rebuild_backend.py` 把上述停服、重建与重钉镜像的步骤串成一次可重复的操作。默认保留全部命名卷，只在加 `--with-data` 时删除卷：

```bash
python -m tools.rebuild_backend                    # 重建，保留存档数据
python -m tools.rebuild_backend --with-data        # 重建并清空存档数据
python -m tools.rebuild_backend --dry-run          # 只打印计划，不做任何改动
```

- 两个 `--with-*` 标志之外，脚本还会删除调度器动态创建的 `bsc-world-*` 容器。Compose 不认识它们，`down -v` 会漏掉，残留容器会占住 `world-payloads` 卷导致删除失败。
- 重建后必须更新 `scheduler-multi.json` 的 `spec.Image`：调度器固定的是镜像内容摘要而不是 tag。脚本自动完成这一步，手改 tag 无效。
- `--with-data` 会先确认没有活跃玩家，并把两个 PostgreSQL 库 dump 到日志目录；`world.sqlite3` 与已发布区块包无法 dump，会随卷一起丢失，下次准备区块需重新拉取外部栅格。
- `--with-config` 必须与 `--with-data` 同时使用。凭据与数据库是成对的：库还在时重新生成密码会得到一个无法通过认证的部署。该标志会归档旧凭据，再执行完整引导链（`prepare_docker --init` → 手动 block 模板 → `provision_scheduler` → `provision_multiblock`），因为多区块配置是链式依赖：`admission-multi.json.world_token` 必须等于 `world.json.token`，`admission.json.scheduler.token` 必须等于 `scheduler-multi.json` 的 token，而 `scheduler-multi.json.spec` 需要从运行中的区块容器抓取。
- 日志与备份写入 `.cache/docker-rebuild/<时间-随机ID>/`，含 `summary.json`、私有配置副本、重建前的容器/卷/镜像清单。
- 部署契约见 `tests/test_rebuild_backend.py`：默认路径不碰任何卷、`--with-data` 覆盖全部四个卷、`--dry-run` 不写文件系统。

## 验证

```bash
go -C server/go test ./...
python -m unittest tests.test_docker_deployment tests.test_go_deployment -v
python -m tools.verify_docker --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

验证器要求本栈已运行且没有人类玩家，主动注入本项目准入/区块应用进程崩溃及准入暂停，并重建本栈准入容器。它不修改原 Nakama 栈、不删除持久卷；结束后清理自己的客户端并保留新栈运行。

报告归档在 `.cache/docker-verification/<时间-随机ID>/`，每次保留独立客户端/服务日志与 `summary.json`，失败不覆盖。覆盖真实 Nakama、Windows→Linux ENet、双人状态证明、Docker 自动重启、原准入代次/会话保留、空专服新代次和准入卷跨容器重建。架构全貌及后续调度/游戏持久化验收见 [Docker 部署架构](../../docs/reference/deployment/DOCKER.md)。

## 本轮验收记录

- 完整通过报告：`.cache/docker-verification/20260919-165647-ed1e1e66/summary.json`，4 项集成检查通过，服务端状态证明最大位置误差约 `4.77×10⁻⁷` 米（仅本次样本）。
- 验证器从容器内终止 tini 管理的应用进程，观察 `RestartCount` 增加，证明是 Docker 自动重启；没有用 `docker restart` 替代故障恢复测试。
- 准入中断额外使用 `docker pause/unpause` 验证心跳降级/恢复；重建准入容器验证命名卷持久化。
- 30 项 Python 单测（部署契约、准入、UDP）通过，5 项 Godot 策略/成员退出测试通过，17 项真实 Nakama HTTP 回归通过。
- 原本 Windows 回环生命周期仍通过，报告 `.cache/network-lifecycle/local/202609-d28b1d6496752543/summary.json`。
- 首轮故障验证曾暴露两名玩家近同时退出时的基线屏障竞态：第一次异步释放期间第二个 peer 已断开，后续仍尝试等待其确认。已在创建下一轮屏障前补齐并处理断线队列，容器验证中的双客户端同时退出及本机回归通过。此前失败报告保留在同一归档目录，不以自动重启掩盖业务错误。
- 当前 `bsc-block` 四服务保持运行且健康，原 `bsc-nakama` / `bsc-postgres` 未改动。测试未验证公网、Linux 图形客户端、整项目导出、40 人、多区块调度、OOM/宿主机故障或游戏存档恢复。

