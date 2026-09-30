# Go 后端：运行、迁移与部署验收

> 本文合并同主题的协议、实现与验收资料。带日期的结果保留当时范围；当前阶段状态以 [开发计划](../../DEVELOPMENT_PLAN.md) 为准。

> **当前运行差异：** 本文下方的 Python→Go、SQLite 文件复制与回退步骤是历史记录，不再用于当前版本。游戏库已统一 PostgreSQL，旧开发存档弃用；当前配置与恢复操作见 [PostgreSQL](POSTGRESQL.md)。建筑／加工／医疗／防御已转到 Godot 现场执行器，剩余工作见 [玩法迁移进度](../architecture/GODOT_GAMEPLAY_MIGRATION.md)。

## 内容导航

- [Go 后端实现与迁移记录](#go-backend)
- [当前版本部署收尾验收（2026-09-20）](#deployment-20260920)

<a id="go-backend"></a>

## Go 后端实现与迁移记录

> 状态：**现有准入、区块调度和主服务领域逻辑已迁移到 Go，开发机多区块 Docker 栈已切换。** 世界数据服务和运维脚本保留 Python。这里的“迁移完成”指已有功能等价迁移，不代表完整资产系统、跨专服迁移、40 人容量或公网部署已实现。

### 1. 职责与实现

| 层 | 实现 | 范围 |
|---|---|---|
| 准入 | Go | Nakama 身份验证、票据签发/兑换、会话代次、容量限制、注册/续租、路由与 ready 门控 |
| 检查点与现场权威 | Go | 角色检查点、休眠原子提交、field-v1 执行权、版本校验、物资守恒及恢复 |
| 区块调度 | Go | 单区块/多区块 Docker 按需启动、状态对账、端口分配、休眠停止与故障恢复 |
| 现有全局领域 | Go | 殖民地归属、居民与生产规则、库存、离线追赶、SQLite 命令日志、重放及修复 |
| 后续全局权威业务 | Go | 继续按明确的数据模型和所有权逐项扩展，不把计划中的全局资产、势力和跨专服交接标为完成 |
| 世界数据 | Python | 地理数据获取与规范化、世界快照、任务队列、水体与河流处理 |
| 运维与验证 | Python | 构建、配置准备、独立 Go 进程编排、Docker 操作、协议与故障验证 |
| 活动区块模拟 | Godot | 物理、导航、战斗、GECS 规则与 LimboAI 执行 |
| 平台服务 | Nakama | 身份和既定的平台后端能力 |

Go 不接管 Godot 现场模拟。活动/休眠切换继续使用唯一执行权与状态交接，禁止两个运行时同时结算库存或生产。

### 2. 源码与工具链

模块为 `server/go/`，入口 `cmd/bsc-backend`，业务在 `internal/backend/`：

- `admission.go`、`checkpoint.go`、`http.go`：准入、单/多区块 HTTP 路由、世界数据代理和现场权威接口。
- `scheduler.go`：Docker API、持久化调度状态、端口注册表和休眠协调。
- `rules.go`、`journal.go`、`rules.json`：抽象领域规则、field-v1、事件日志与重放。
- `common.go`：SQLite、JSON 规范化、哈希、鉴权与 HTTP 边界。
- `run.go`、`ops.go`：服务生命周期、只读诊断和停写后的数据库复制。

最低语言版本 Go 1.25；当前 Docker 构建与新运行的容量基准锁定 `golang:1.27.1-bookworm@sha256:69a7b9788769bec032d238959b61854e9ae87f57be9029ec04e9885fabf99195`。2026-09-23 补齐既有 1.27.1 标签的不可变摘要，同时更新仍要求 1.25.8 的测试契约；摘要来自实际已拉取镜像的 RepoDigests，不以删除锁定断言解决测试失败。历史基准的工具链版本不追溯改写。SQLite 驱动为 `modernc.org/sqlite v1.36.3`，版本与依赖校验存于 `go.mod` / `go.sum`。服务用标准库 `net/http`，运行镜像为固定摘要 Debian + 静态 Go 二进制，**不安装 Python**。准入继续以 UID 10001 运行，只有调度容器挂载 Docker socket。

Python 准入、调度和领域服务的旧实现与旧 CLI 已删除；迁移前版本保存在 Git 提交 `c817907`。生产实现和规则数据只维护 Go 一份。旧实现生成的 SQL 快照、212 条规则向量、后续写入结果及来源校验值保存在 `server/go/internal/backend/testdata/legacy-python/`，Go 测试无需 Python 即可验证兼容性。现场验证用 Go 的 `seed-field-fixture` 在独立新数据库中构造数据，拒绝覆盖既有存档。

### 3. 启动、测试与诊断

仓库根目录：

```sh
python -m tools.go_backend build
python -m tools.go_backend admission --config path/to/admission.json
python -m tools.go_backend scheduler --config path/to/scheduler.json
python -m unittest discover -s tests -v
```

Go 模块目录：

```sh
cd server/go
go test ./...
go test -race ./...
go vet ./...
```

Go 兼容测试读取固定的旧 Python SQL/JSON 夹具并在临时目录恢复数据库，不需要 Python，也不访问正式存档。`-race` 需要可用的 C 编译器（Windows 未配置时可在 Linux Go 构建容器运行）。生产构建使用 `CGO_ENABLED=0`，运行时无需 C 编译器。

可设置 `BSC_BACKEND_BINARY` 让 Python 工具使用指定的已构建二进制。故障验证直接启动二进制，避免只终止包装进程而遗留服务。

二进制提供以下本地运维命令，不开放额外 HTTP 管理入口：

```sh
bsc-backend health http://127.0.0.1:8767/health
bsc-backend inspect --database /state/admission.sqlite3 --query 'SELECT payload FROM deployment'
bsc-backend active --directory /state/blocks
bsc-backend replay --database /state/blocks/domain.sqlite3 --block grid-v1/3014/1212
# 仅停写之后使用；目标存在时拒绝覆盖
bsc-backend copy-database --source /state/admission.sqlite3 --target /state/blocks/new.sqlite3
```

`inspect`、`active` 和 `replay` 使用只读数据库连接；不要将输出中的身份、状态或部署信息发布到公共日志。

### 4. 兼容性与部署切换

- 保留原 HTTP 路径、Bearer 鉴权、配置、世界修订、票据、generation、session epoch、检查点与 field-v1 协议；Godot 网络脚本无需改协议。
- 保留 SQLite 表结构及持久卷，不把语言迁移与更换数据库绑定。票据仅保存哈希，重启不延长原租约。
- JSON 规范化兼容 Python 排序、ASCII 转义和整数/浮点表示；已验证中文标识、浮点现场快照、规则摘要和事件链。新规则改动需版本化并提供显式升级方案；旧格式夹具保持冻结，不能为通过测试而用 Go 重新生成预期结果。
- 切换前停写、备份完整 SQLite/WAL 目录、验证历史事件，再启动 Go。禁止新旧权威同时写入同一状态。
- 回退镜像不等于自动恢复数据；本次格式兼容且有双向重放测试。后续不兼容变更必须单独设计数据库回退及切换后写入的处理。

既有多区块开发栈的迁移命令（要求所有区块停止，无活动玩家）：

```sh
python -m tools.prepare_docker
# Windows PowerShell 下也可将下面命令各写为一行
docker build -f .cache/docker-build/admission.Dockerfile -t bsc-admission:go-migration .cache/docker-build
docker build -f .cache/docker-build/scheduler.Dockerfile -t bsc-scheduler:go-migration .cache/docker-build
python -m tools.migrate_go_backend --apply
```

迁移器保存旧镜像标签和 `.cache/go-migration/<run>/` 下的两个服务状态目录、日志重放摘要；只替换 admission/scheduler，不覆盖配置、Nakama、世界数据、区块镜像或卷。失败时恢复旧服务镜像；无需重复 `--init`。新建部署继续使用 [Docker 操作](../../../server/docker/README.md) 和 [按需调度](../../../server/docker/SCHEDULER.md)。

### 5. 本次验证与范围

- 迁移提交时 Windows Go 的 19 个顶层测试、219 个子用例通过；Linux `go test -race ./...` 和 `go vet ./...` 通过。后端包语句覆盖率约 69.6%，不把它视为全部分支已覆盖。清理后新增了部署限制和 Go 现场夹具生成测试。
- 迁移提交时的 Python 全套 169 项测试通过，包含世界数据、历史服务基线和新增 Go 部署契约。旧服务清理后已删除仅测试旧实现的测试，现有准入/调度/领域行为由 Go 测试验证；Python 继续测试世界数据和运维工具。`.github/workflows/go-backend.yml` 已同步，不再引用删除的测试模块；远端 CI 尚未运行。
- Python 旧规则生成 200 余条成功/拒绝向量，与 Go 输出逐条比较；旧准入票据与角色检查点读取、Python → Go → Python 领域日志双向重放通过。
- 并发兑换只消费一次、重连 epoch、容量与版本门控、检查点 SQL 故障回滚、入场/休眠互斥、现场执行权与守恒、调度创建去重/超时对账/失败重试/端口隔离均有 Go 测试。
- 真实 Nakama：17 项 Go HTTP 准入检查通过，使用真实服务时钟验证过期。
- 真实 Godot 现场权威：Go HTTP、现场结算、杀进程、数据库重开、检查点恢复、HTTP 中断后停止通过。
- 真实 Windows 客户端 → Linux Go 服务 → Godot 区块：双区块地址/端口/凭据隔离通过；Go 准入故障重启、晚加入和同身份重连通过。
- 现有多区块栈已停写备份、通过两个旧区块事件链校验后切换；居民休眠生产、Go 服务暂停/重启追赶、命令幂等和全日志重放通过。另在无活动玩家时分别杀死准入、调度容器的 Go 应用进程，两个服务均由 Docker 自动重启并恢复健康。

本机报告位置：

| 验证 | 路径 |
|---|---|
| 切换与备份 | `.cache/go-migration/20260920-102128-dcc4f003/summary.json` |
| 最终镜像更新与备份 | `.cache/go-migration/20260920-103751-58c0d78d/summary.json` |
| Go 应用崩溃后的容器自动恢复 | `.cache/go-migration-runtime-restart.json` |
| Go 单测 / Linux 竞态 | `.cache/go-migration-tests.jsonl` / `.cache/go-migration-linux-tests.log` |
| Python 全套回归 | `.cache/go-migration-python-tests.log` |
| 真实身份准入 | `.cache/block-network/admission-live.json` |
| 现场权威恢复 | `.cache/field-authority/20260920-101745-3fd44ed6/summary.json` |
| 多区块容器 | `.cache/multiblock-verification/20260920-102146-c29f2cd6/summary.json` |
| 居民生产与重放 | `.cache/colony-verification/20260920-102218-510ef850/summary.json` |
| 准入重启与重连 | `.cache/network-lifecycle/local-authority_restart/202609-6562f85c60057460/summary.json` |

历史 Python 测试数量不继承为 Go 验收结果。40 人容量、全部弱网故障组合、多主机、公网 TLS 和完整未来领域业务仍需独立验收。

### 6. 旧 Python 服务清理

迁移实现先提交为 `c817907`，随后删除旧准入、调度、领域实现及仅测试旧实现的 Python 测试；世界数据和运维工具保留。配置示例迁至 `server/go/config/admission.example.json`，启动统一使用 `tools.go_backend` 或 Go 二进制，旧 Python 服务 CLI 不再保留。

- 清理后 Go：24 个顶层测试、224 个子用例通过。新增部署监听限制、新数据库夹具保护、现场 HTTP 鉴权/租约/幂等用例；212 条旧规则向量仍保留。
- 在临时 Linux 构建容器中移除 Python 可执行文件后，`go test -race ./...`、`go vet ./...` 和无 CGO 构建通过，证明 Go 测试不再依赖旧 Python 运行时。
- Python 剩余 100 项世界数据/工具测试通过；从 169 减少是删除旧服务测试并迁移必要验证所致，不是跳过失败测试。新增导入扫描，防止重新依赖已删除模块。
- Go 数据生成 → 真实 Godot 现场结算 → 准入进程重启恢复 → HTTP 中断停机验证通过，报告在 `.cache/field-authority/20260920-105609-6d935469/summary.json`。
- 清理后准入/调度 Docker 镜像均构建通过；构建上下文不再包含旧 Python 权威模块或冻结测试夹具。此次清理验证未替换正在运行的服务容器。

回归记录为 `.cache/go-cleanup-tests.jsonl`、`.cache/go-cleanup-linux-tests.log`、`.cache/go-cleanup-python-tests.log`；旧格式夹具的来源及校验值见 `server/go/internal/backend/testdata/legacy-python/README.md` 与 `manifest.json`。

<a id="deployment-20260920"></a>

## 当前版本部署收尾验收（2026-09-20）

### 已部署版本

业务镜像构建输入提交：`b01b76e0b28eb5f4ec9a244d9127bc7b6161f075`。

执行 `tools.prepare_docker`，构建 `bsc-admission:go-migration` 与
`bsc-scheduler:go-migration`，经 `tools.migrate_go_backend --apply` 停写、备份、
校验历史日志后替换准入和调度服务。未删除卷，未替换身份和世界数据服务。

### 本机结果

| 验收 | 结果 | 证据 |
|---|---|---|
| Go 镜像部署、无 Python 运行时、历史日志校验 | 通过 | `.cache/go-migration/20260920-110615-897cf42d/summary.json` |
| 真实 Nakama 准入 | 17 项通过 | `.cache/block-network/admission-live.json` |
| 双区块客户端、端口/代次隔离、跨块凭据拒绝 | 4 项通过 | `.cache/multiblock-verification/20260920-110656-1367e0a2/summary.json` |
| Godot 现场结算、杀进程、数据库重开恢复及 HTTP 中断停机 | 通过 | `.cache/field-authority/20260920-110723-c23121cf/summary.json` |
| 多区块栈休眠唤醒 | 5 项通过 | `.cache/sleep-verification/20260920-110936-965a7c36/summary.json` |
| 诊断与部署工具单测 | 12 项通过 | `.cache/final-deployment-tool-tests.log` |
| 固定 Linux Go 镜像移除 Python 后 race / vet / 无 CGO 构建 | 通过 | `.cache/final-no-python-go.log` |
| 已部署准入/调度 Go 应用 SIGKILL 后 Docker 自动恢复 | 两服务通过 | `.cache/final-deployed-go-crash.json` |

休眠脚本现在使用当前多区块路由、动态容器和对应 SQLite 文件；启动前检查所有
区块的活动会话，不切回旧单区块部署。运行方式：

```sh
python -m tools.verify_sleep --godot /path/to/godot --block grid-v1/3014/1212
```

验证范围为在线玩家与有效票据阻止休眠、最终快照并显式停容器、控制服务重启不唤醒、
16 个并发唤醒请求产生一个新分配、同身份恢复已提交位置。
**不代表在线居民可视化和完整居民活动/休眠交接已经完成。**

### 远端 CI

原提交的 [运行 35485641316](https://github.com/TBro1998/BlueStarChronicles/actions/runs/35485641316)
中 Go 测试/race/vet/构建步骤成功，但 Python 部署契约因干净检出缺少 Nakama SDK 失败。
原 workflow 未显式排除 Python，不能将其作为无 Python 环境证明。

修复将无 Python Go 验收隔离到固定摘要的 Linux 构建容器，并在另一个 job
安装固定提交的 Nakama SDK 与已校验摘要的 netfox 发行包后运行部署工具测试。
CI 的 Nakama 依赖安装不覆盖本机 SDK，也不改变已部署的业务镜像。
修复提交 `b3b2d0c` 已推送到 `fix/final-deployment-ci`，
[远端运行 35496341202](https://github.com/TBro1998/BlueStarChronicles/actions/runs/35496341202)
的 `go-without-python` 和 `deployment-tools` 两个 job 均成功。
远端证据归档于 `.cache/final-remote-ci.json` 与 `.cache/final-remote-ci-jobs.json`。
第一阶段验收完成；第二阶段在线居民闭环、第三阶段居民活动/休眠交接和容量测试仍待实现及独立验收。
