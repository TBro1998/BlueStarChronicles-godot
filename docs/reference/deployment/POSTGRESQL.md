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

这些结果证明游戏存储切换，不代表玩法权威已迁至 Godot，也不代表多实例或通用资产转移已验收。Go 领域结算仍按既有协议执行。

## 范围

本次替换的是 Go 游戏后端的权威存档与服务状态。**地理数据服务与离线 OSM 索引明确保留 SQLite**：它们主要管理地图输入、派生缓存和请求预算，当前没有迁入 PostgreSQL 的必要。地理缓存与离线源数据不属于本次弃用的旧游戏存档，不删除、不迁移。
