# 场景目录

场景按功能模块归档，与 `scripts/` 的模块划分对应。移动场景时应同步更新项目入口、脚本、验证工具与文档中的路径，并保留场景 UID。

| 目录 | 场景 | 用途 |
| --- | --- | --- |
| `map/` | `map_selection.tscn` | 项目默认入口，地图选区 |
| `world/` | `colony_lobby.tscn` | 殖民地大厅与联网入口 |
| `world/` | `block_world.tscn` | 只读区块地形预览 |
| `simulation/` | `field_simulation.tscn` | 本地现场居民与角色验证 |
| `preview/` | `shanghai_preview.tscn` | 固定上海地形预览 |
| `network/` | `lifecycle_session.tscn` | 联网生命周期与专服入口 |
| `network/` | `block_session.tscn` | 固定双人联网回归 |
| `network/` | `network_arena.tscn` | 静态碰撞角色联网实验 |

F5 从地图选区进入项目；独立预览或实验场景可在编辑器中打开后按 F6 运行。联网场景的配置和启动方式见 `docs/NETWORK_LIFECYCLE.md`、`docs/BLOCK_NETWORK.md` 和 `docs/NETWORK_ARENA.md`。
