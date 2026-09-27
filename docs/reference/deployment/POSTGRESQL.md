# PostgreSQL 唯一游戏存档

游戏尚未上线，旧 SQLite 游戏存档直接弃用：不导入、不兼容回退。Go 准入、调度、全局玩家、领域日志与区块检查点现在只接受 PostgreSQL URL。旧的文件路径配置会明确失败，不会创建空文件或回退到其他数据库。

## 部署

`server/docker/compose.yml` 增加独立的 `game-postgres` 服务，数据库与账号均为 `bsc`，数据保存在 `game-data-pg18` 卷。Nakama 继续使用自己的 PostgreSQL 服务和数据库。`tools.prepare_docker.init_private` 生成独立游戏库密码 `BSC_GAME_DATABASE_PASSWORD`，并将连接 URL 写入私有准入配置。

已有开发配置需要重新生成或显式修改 `database`，不能继续使用 `/state/*.sqlite3`。不需要保存旧游戏数据库卷。不要删除地形、模型、OSM 或预览资源来清理游戏存档。

- 准入：`postgresql://bsc:<密码>@game-postgres:5432/bsc?sslmode=disable&search_path=bsc_admission`
- 调度：同一数据库，`search_path=bsc_scheduler`
- 玩家、领域与多区块记录：服务自动派生命名空间，不再扫描磁盘数据库文件。
- `sslmode=disable` 仅用于隔离的本机 Docker 网络；远程数据库应配置证书验证。

当前仍限定一个准入进程和一个调度进程。数据库事务使用命名空间级事务锁；这不代替多实例调度所有权设计。

## 校验与运维

开发 PostgreSQL 启动和测试命令见 [Go README](../../../server/go/README.md)。必须设置 `BSC_TEST_DATABASE_URL`；测试创建隔离 schema 并清理，数据库不可用时失败，不跳过持久化检查。

```sh
python -m pip install -r tools/requirements-backend.txt
python -m tools.verify_postgres_restore
python -m tools.verify_field_authority --godot <Godot可执行文件>
```

容器诊断支持 `admission`、`players`、`domain`、`block:<block-id>`，从私有配置读取凭据。例如：

```sh
docker exec bsc-block-admission-1 /app/bsc-backend active --directory admission
docker exec bsc-block-admission-1 /app/bsc-backend inspect --database players --query 'SELECT player,digest FROM player_records'
```

数据库备份使用 `pg_dump -Fc`，恢复到空数据库使用 `pg_restore --exit-on-error`。规范化快照与事件保留 TEXT，避免 JSONB 重编码改变摘要。旧 Python→Go SQLite 迁移工具已停用。

## 本轮验证

- Go 全量测试：真实 PostgreSQL 18.6，通过。
- `go vet ./...`：通过。
- Python 全量测试：187 项通过。
- `verify_postgres_restore`：真实 dump/restore 后快照字节、摘要、回执与唯一约束通过。
- `verify_field_authority`：真实 Godot + HTTP + PostgreSQL，检查点、崩溃重启恢复、旧写者隔离及后端断联停机通过。报告：`.cache/field-authority/20260925-001130-a6659f8a/`。

本页结果证明游戏存储切换，不能单独作为玩法权威或资产交接验收证据。后续已独立完成 Godot 玩法权威迁移与正式玩家跨区块交接，Go 正式写路径不再重复结算玩法；两人／两真实区块正常图形入口及故障恢复已验收，详见[玩法迁移进度](../architecture/GODOT_GAMEPLAY_MIGRATION.md)与[正常入口与容量验收](../architecture/GODOT_GAMEPLAY_ACCEPTANCE.md)。通用资产协议的隔离测试见[协议记录](../architecture/ASSET_PROTOCOL.md)，不将正式玩家路径验收扩大为任意资产场景覆盖。2026-09-27 已完成实际开发部署配套升级，具体见下节；多实例、多主机及更大玩法负载仍未验收。

## 开发部署升级（2026-09-27）

本机开发环境已切换为当前 Godot 玩法权威版本。核对时 Docker 引擎未运行，`bsc-block` 已无服务容器，仅保留私有配置和持久卷；旧配置仍指向 SQLite，并引用旧目录及失效专服镜像。因此此次为保留数据后的配置升级与恢复启动，不描述为正在运行的旧 PostgreSQL 部署热升级。

- 代码基线：`1d9b4a934f24e421a31554f7d580d7c5546705c2`；服务镜像从当前源码通过 `prepare_docker --field` 和三文件 Compose 构建。新冒烟工具与本次文档变更单独保留在工作区。
- 准入、调度已改为同一 PostgreSQL 18.6 游戏数据库下的各自 schema；新建 `bsc-block_game-data-pg18` 卷。旧 SQLite 游戏数据不导入，原卷归档保留。
- 原 PostgreSQL 身份卷及 2 个身份记录保留；原有全部 `bsc-block` 卷、私有配置已备份，身份 dump 在独立空 PostgreSQL 中完整恢复通过。原地理缓存、OSM 与美术资源保留；额外加入两份经摘要校验的冒烟地理 payload，不覆盖旧地图。
- 配套镜像：`bsc-admission:local`（`6eb0acc1d102`）、`bsc-scheduler:local`（`f2ee2e5f2dec`）、`bsc-block:godot-4.7.2-local`（`edf3c1438c6b`）、`bsc-world-data:local`（`555b81bcfea9`）；均另标记为各仓库的 `dev-upgrade-20260927` tag。完整镜像 ID 与构建输入摘要见本地部署 manifest。
- 专服由调度器按需启动，`spec.Image` 固定到本次镜像 ID；准入人数上限仍为 2，端口池仍为 17950–17953，没有扩容。为复核既有休眠语义，本开发配置显式使用 60 秒无人休眠；开启只读性能观测。
- 客户端使用 Godot 4.7.2 与同份源码，从正常地图主场景启动；冒烟客户端使用独立 `user://` 与新测试身份，不改写原玩家身份文件。

本地证据目录：`.cache/deployment-upgrade/20260927-104738/`。其中 `backup-manifest.json`、`deployment-manifest.json`、`build-manifest.json` 保存备份与构建标识；`private-before/`、`private-after/` 和数据库 dump 含私有数据，不提交版本库。`RECOVERY.md` 保存本次恢复步骤。

恢复原则：先停止本项目写者，再将备份恢复到空库，配套切换准入／调度的全部 schema URL 和对应镜像；领域日志、携带资产与交接记录不能混用不同时点。身份恢复另行选择配套备份。配置采用文件挂载时应重建容器，不能只重启。不得执行 `down -v` 或用新镜像重新启用旧 SQLite 配置。升级前没有可运行的旧控制面，不能把“改回旧配置”当作可用回滚；故障时应停写并使用兼容 PostgreSQL 的已验收镜像与备份恢复。

实际开发部署冒烟使用 `tools.verify_development_upgrade_ui`，必须显式传入 `--development-upgrade`、本次 runtime 和新输出目录；工具校验 Compose 归属、备份记录及空游戏库，故障操作限定本项目容器。其正常 UI 操作会创建测试身份与游戏资产；不对已有真实殖民地执行。`--resume-production` 仅用于本次已归档正常入口 setup 的分段复验，`--resume-recovery` 在已归档的加工／去程／休眠证据上重复故障注入并完成返程，原失败记录保留。原独立沙箱验证器的限制未放宽。

### 冒烟与恢复结果

本次是**两玩家／两真实区块的分段冒烟通过**，不是一次从头到尾无失败的长测，也不增加容量或玩法范围：

- 正常地图菜单建立星舰、登记居民、进入各自区块，居民实际采集、仓台施工、2 废料 → 1 加工材料及停止后交付通过。
- 玩家正常装载 4 废料，进入另一玩家所在区块形成双人现场；源区无人后休眠，返程正常唤醒。返程随身仍为 4 废料，源仓库存量一致，采集／加工／休眠／唤醒守恒检查通过。
- 准入中断约 5 秒后专服确认降级与恢复；目标专服被杀后新代次注册，两客户端通过菜单刷新／重试重连。第二次故障注入及恢复通过，两个携带资产均为 consumed 且内容清空，源／目标日志重放一致。
- 修复准入容器临时目录后重新创建容器，两个现场客户端继续运行；通过正常菜单退出并等两区休眠后关闭本次测试客户端。6 个基础服务保持健康运行，原用户编辑器未关闭。
- 最终导出 `game-after.dump` 与 `identity-after.dump`；游戏 dump 在独立 PostgreSQL 18.6 空库恢复 **26 张表**，角色、殖民地、事件、handoff 与 3 张资产表共 **7 张核心表**的规范化逻辑行摘要与原库一致。升级前身份 dump 也已独立恢复并核对原有 2 个身份记录。
- 原有 **5 份地理 payload 摘要不变**；新增 2 份已验证地理 payload。目标部署／输入相关测试 **15/15** 通过，未宣称重新运行全部历史业务测试。

分段证据：`smoke/` 保存正常入口／采集／施工及首轮失败；`smoke-resume/` 保存加工、去程、源区休眠及首次故障恢复超时；`smoke-recovery/summary.json` 保存第二次故障注入、双人重连、返程、守恒与重放通过结果。`cleanup/` 保存准入重建后客户端仍运行及最终正常离场／休眠证据；`game-restore-check.json`、`restore-check.json`、`geographic-preservation.json` 保存恢复与数据保留验证。

本次发现并处理：

1. Windows 窗口规范化后发生延迟 DPI 尺寸变化，首轮点击仍使用旧尺寸，导致加工等待超时。开发部署冒烟工具改为每次发送输入前读取实际客户区并缩放坐标，新增 3 项输入回归；首轮失败保留。
2. 专服重启后客户端首次菜单区块请求出现 `http_transport_failed`，原自动化仅等待“进入”按钮而超时。使用现有“刷新／重试”交互恢复；工具补充菜单重试，并排除故障前的过期布局记录。本次未宣称消除此瞬态请求失败。
3. 实际 Compose 准入容器启用只读根文件系统，而 Godot worker 缺少可写用户目录，启动出现目录／日志创建错误。为 `/home/gameplay` 增加受限、非持久的 tmpfs（UID/GID 10001、16 MiB），重新创建准入容器后规则执行、休眠及双客户端状态继续通过，新的准入日志无该错误。旧错误日志保留为 `admission-before-tmpfs-fix.log`。

## 范围

本次替换的是 Go 游戏后端的权威存档与服务状态。**地理数据服务与离线 OSM 索引明确保留 SQLite**：它们主要管理地图输入、派生缓存和请求预算，当前没有迁入 PostgreSQL 的必要。地理缓存与离线源数据不属于本次弃用的旧游戏存档，不删除、不迁移。
