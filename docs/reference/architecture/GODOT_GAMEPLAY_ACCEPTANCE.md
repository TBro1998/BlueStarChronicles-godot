# Godot 玩法迁移：正常入口与容量验收

本轮使用独立 Docker 安装、空游戏数据库、两个真实地理区块及两个 Windows 图形客户端。只恢复已校验的地理缓存；星舰、居民、背包通过正常菜单建立。未修改当时的现有部署或玩家存档。后续 2026-09-27 的实际开发部署升级、两人／两区块分段冒烟与失败复验单独记录在[开发部署升级记录](../deployment/POSTGRESQL.md#开发部署升级2026-09-27)，不改写本页原独立验收事实。

## 已验证路径

- 地图选择、星舰部署、居民登记、进入现场、正常菜单装载 4 废料。
- 现场输入目标经纬度，等待目标专服就绪后出发。
- 目标已有另一玩家；入场后双方 ENet baseline 为 2 人。
- 随身 4 废料随完整角色 profile 转移；源仓库留在原区块；携带资产合并后 consumed 且内容清空。
- 准入服务中断约 5 秒后恢复；两区专服报告 `ADMISSION_DEGRADED` → `ADMISSION_RECOVERED`，没有重新分配在场角色。
- 杀死并重启目标专服；两个正常客户端回菜单后重连，新 generation 下恢复两人现场。
- 经相同正常交互返回源区块；两次携带资产均消费，随身仍为 4 废料；休眠后的源区块被正常唤醒。
- 两个区块数据库日志重放一致，已额外导出实际 PostgreSQL 游戏数据库备份。

修复租约重试后的实机复验：`.cache/gameplay-migration/ui-accepted/admission-recovered.json` 和 `.cache/gameplay-migration/ui-accepted-resume/summary.json`。目标被杀后首次过早重连拿到旧 generation，准入正确拒绝；新专服注册完成后正常菜单重试恢复两人，再次往返仍保留 4 废料。验收脚本已增加等待新专服 `LIFE_REGISTERED` 的条件，避免把注册前重连视为恢复失败。

初轮证据：`.cache/gameplay-migration/ui-final/summary.json`；截图包括 `new-client.png`、`target-two-players.png`、`roundtrip.png`；原始日志和故障记录位于 `.cache/gameplay-migration/live-evidence/`。这些证据针对当前两人/两区块流程，不表示任意人数或广域网网络条件均已验证。

## 实机发现并修复

目的地弹窗的自动换行标签在初始宽度未分配时把最小高度撑大，确认按钮落到窗口之外。设置标签最小宽度和明确的弹窗初始尺寸后，在 922×614 实际客户区中按钮完整可见；新增 GUT 高度/按钮边界回归。

重复整套验收时还暴露了快速连接拒绝的重试问题：固定三次重试可能在约 1.5 秒耗尽，虽然现场租约仍有效也会关闭专服。现在暂停模拟并在现场/部署租约与 10 秒上限内重试同一请求；不根据本地重试延长租约，持续故障仍按期限关闭。失败报告保留于 `.cache/gameplay-migration/ui-repeat/summary.json`，不能作为通过证据。

同时修复验收沙箱备份遗漏：Go 迁移 PostgreSQL 后，复制 `/state` 不能备份权威游戏数据。现在清理独立卷前必须成功导出 `game-backup.dump`，失败则保留卷。

## 可重复验收

```sh
python -m tools.normal_entry_sandbox --godot <Godot路径> \
  --extra-world <第二个已校验的地理payload.json> --seconds 2400 \
  --block-image bsc-block:godot-gameplay-accepted \
  --backend-image bsc-admission:godot-gameplay-complete --performance-probe

# 另一个终端；沙箱从两个新地图页面开始
python -m tools.verify_player_travel_ui --runtime <沙箱runtime.json> --output <新输出目录>
```

工具使用 OS 鼠标/键盘输入，数据库检查只读；故障注入只针对名称为 `bsc-normal-*` 的验收环境。地图点击适用于已有上海与第二测试区块组合，窗口由现有 `dimensions()` 工具规范化；此限制不应被当成任意地图坐标的通用 UI 自动化。

## 新 worker 容量基线

Windows amd64、Ryzen 9 9950X3D；Godot 4.7.2；PostgreSQL 18.6 在本机 Docker。worker 预热后运行，包含 JSON 编解码和 IPC。独立操作三轮、每轮 2 秒：

| 操作 | 每次耗时范围 |
|---|---:|
| 现场采集快照规则 | 1.65–1.69 ms |
| 菜单部署规则 | 1.46–1.47 ms |
| 旧模型三居民 240 步追赶 | 1.97–1.98 ms |
| Godot + 日志事务提交 | 4.65–4.73 ms |

完整 HTTP、Godot worker 和 PostgreSQL 写入，单区块最多一个在途请求，各区块连续同时写入，每区块 15 次：

| 区块数 | p50 | p95 |
|---:|---:|---:|
| 1 | 7.27 ms | 9.29 ms |
| 2 | 12.52 ms | 13.19 ms |
| 4 | 24.35 ms | 26.07 ms |
| 8 | 50.46 ms | 56.55 ms |
| 16 | 99.52 ms | 106.2 ms |
| 32 | 201.6 ms | 211.2 ms |

所有请求成功且各区块重放一致。单 journal 和 worker 仍串行，饱和吞吐约 157 请求/秒；本测试不承诺支持无限区块，也不改变三居民/现场人数上限。p95 明显低于现场 2 秒 HTTP 超时和持久化期限，但扩容时仍需结合建筑/战斗负载与生产硬件重新测量。

```sh
# 已配置 BSC_TEST_DATABASE_URL / BSC_GAMEPLAY_GODOT / BSC_GAMEPLAY_PROJECT
cd server/go
go test ./internal/backend -run '^$' -bench '^BenchmarkGodot(Gameplay|JournalFieldSave)$' -benchtime=2s -count=3
go test ./internal/backend -run '^$' -bench '^BenchmarkGodotFieldHTTPBlocks$' -benchtime=15x
```

原始结果：`.cache/gameplay-migration/worker-capacity.log`、`worker-block-capacity.log`。
