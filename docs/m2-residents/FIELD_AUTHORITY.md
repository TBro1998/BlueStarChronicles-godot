# 现场权威与持久化（field-v1）

主服务端的现场执行权、守恒校验和事件日志现已迁移 Go；`verify_field_authority` 使用 Go 在独立新数据库中构造夹具，再启动独立 Go 准入进程并验证重启恢复；不依赖已删除的 Python 领域实现。协议与存档兼容范围见 [Go 后端迁移](../reference/deployment/GO_BACKEND.md#go-backend)。

本阶段把 GECS/LimboAI 搬运执行接入 `LifecycleSession` 权威专服与主服务 SQLite 事件日志。默认关闭；在线居民显示和任务操作现已接入，见 [在线居民生产闭环](ONLINE_RESIDENTS.md)。地图界面的“居民实验”仍是独立本地实验，不会连接或修改在线经济。

## 当前范围

- 已拥有殖民地中，最多三个已分配 `gather_scrap` 的居民进入现场执行，保持原居民 ID。
- 主服务从 `resources.scrap` 划出最多 12 单位托管物资；现场领取、携带、交付和预订全部计入守恒校验。
- 每约 2 秒专服暂停现场推进，提交完整检查点。主服务在同一 SQLite 事务中保存事件、现场状态和新增交付库存；确认后专服继续。
- 检查点包含局部地图配置/地形版本、居民位置/生命/携带/预订/冷却，以及资源、交付、掉落累计值。恢复后重建导航路径和 LimboAI 状态，不序列化原生插件对象。
- 主服务为现场写入者授予 15 秒租约。Godot 用请求开始时间和服务返回的剩余有效期计算保守单调时钟期限，最多使用 12 秒；重放旧响应不会刷新租约。
- API 先校验专服凭据、当前部署代次、部署租约和完整世界标识。即使旧请求曾成功，旧部署也不能绕过代次检查重放。
- 现场模式期间整个殖民地的抽象生产、需求结算和普通经济命令暂停。租约过期不会自动开启抽象生产：必须恢复现场或明确退回主服务，防止两边同时记账。
- 专服需要先恢复玩家检查点与现场检查点，之后才向准入服务声明就绪。

现场执行目前是可信专服搬运闭环；主服务验证物资守恒、版本、幂等和写入资格，不重新模拟移动距离或战斗。在线版没有袭击者入口。显式开启 `online_residents` 后，待命居民也可进入现场，通过专服权威状态流显示，并由所有者在线分配／停止采集；客户端仅插值表现，不运行居民 AI 或结算。

## 启用

使用具备 domain journal 的多区块准入服务。通过现有殖民地命令先 claim、register，并为居民 assign `gather_scrap`。在 `scenes/network/lifecycle_session.tscn` 的私有服务器 JSON 配置中增加：

```json
{
  "role": "server",
  "port": 17938,
  "admission_url": "http://127.0.0.1:8768/b/grid-v1/6029/2424",
  "server_secret": "<该区块专服凭据>",
  "persistent_state": true,
  "field_simulation": true,
  "auto": false
}
```

世界准备与部署参数沿用现有区块流程。不要把私有配置交给客户端或提交到版本库。原单区块服务没有 domain journal，不能直接启用；集成验证器会创建独立的带 journal 测试服务。可用 `prepare_docker --field` 构建 Linux 现场专服，动态部署入口为 `BSC_ONLINE_RESIDENTS=1`；Linux release 与双客户端验证范围见 [在线居民](ONLINE_RESIDENTS.md)。

启动时专服从确定的干燥出生点建立实际地形局部网格；恢复时使用持久化网格原点，校验源点/仓库/地形版本一致。世界版本变化时拒绝启动，不能把旧状态强行投射到新地形。

## 接口与恢复

多区块 URL 前缀为 `/b/<block_id>`，以下均是专服 Bearer 凭据访问的私有 POST 接口：

| 路径 | 行为 |
|---|---|
| `/v1/internal/field/load` | 读取确认的殖民地与现场状态 |
| `/v1/internal/field/acquire` | 新建现场托管或由当前部署恢复检查点 |
| `/v1/internal/field/save` | 以 revision CAS 保存并原子结算新增交付 |
| `/v1/internal/field/task` | 在线模式校验活动玩家和所有权，以 task_revision CAS 保存采集／停止意图 |
| `/v1/internal/field/release` | 有效写入者提交最终检查点并退回抽象执行 |
| `/v1/internal/field/fallback` | 现场租约过期后从最后确认检查点退回抽象执行 |

所有写请求携带唯一 `command_id`。响应丢失后只能重试同一 ID、同一内容；改内容重用 ID 会拒绝。HTTP 重试期间 Godot 不推进现场模拟；三次有界尝试失败即停止专服。崩溃会丢弃尚未确认的现场移动，但已经确认的库存与托管物资不会丢失或重复入账。

退回主服务时，所有尚未交付的托管物资（含携带、预订、掉落计数）归还 `resources.scrap`，已交付不重复计入。抽象时钟移动到退回时间，不追算现场期间的抽象产出。在线完整需求/疲劳/战斗持久化尚未接入；不能把暂停期间跳过需求结算当成正式玩法平衡方案。

运维工具读取私有配置与世界身份文件：

```powershell
python -m tools.field_authority --config <server.private.json> --generation <当前部署代次> --world <world-identity.json> load
# 先停止现场写入进程；release 使用最后确认的检查点，存在并发保存时 CAS 会拒绝。
python -m tools.field_authority --config <server.private.json> --generation <当前部署代次> --world <world-identity.json> release
# 现场租约已过期而当前部署租约仍有效时，选择 fallback。
python -m tools.field_authority --config <server.private.json> --generation <当前部署代次> --world <world-identity.json> fallback
```

如果部署租约也已过期，需要先启动当前合法部署，再使用接口；这些接口不会绕过部署校验。旧非 online 现场模式仍关闭自动休眠；在线居民模式已支持最终居民／玩家快照的可恢复交接和 Go 休眠推进，协议与故障验收见 [居民活动／休眠](../r0-reliability/SLEEP_HANDOFF.md#resident-sleep)。

## 验证

```powershell
go -C server/go test ./...
python -m tools.verify_field_authority --godot "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe"
```

验证器创建临时测试殖民地、真实 HTTP 服务和真实 Godot 权威进程，使用上海地形：搬运交付 → 强制结束 Godot → 重新打开 SQLite → 新部署恢复同一检查点 → 再次保存 → 关闭 HTTP → 检查限时停止。凭据文件最终删除，状态、报告与日志保留在 `.cache/field-authority/<run>/`。它不访问正式殖民地，也不包含 Nakama 玩家登录、多客户端表现同步或 Docker 崩溃恢复验收。
