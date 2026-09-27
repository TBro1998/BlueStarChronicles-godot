# 场景目录

项目只保留一个正式入口：

- `res://scenes/map/map_selection.tscn`：项目唯一 F5 主场景。

其余场景不是独立产品入口，而是由正式入口内部跳转使用，或供自动化回归测试使用：

- `world/colony_lobby.tscn`：地图确认后的殖民地流程。
- `network/lifecycle_session.tscn`：联网生命周期流程。
- `preview/shanghai_preview.tscn`：地形预览测试场景。
- `simulation/field_simulation.tscn`：本地模拟测试场景。
- `network/block_session.tscn`、`network/network_arena.tscn`：联网回归测试场景。

不要把上述内部或测试场景设置为项目主场景；统一从地图选择入口启动项目。正式界面不提供只读地形预览；原 `block_world` 场景及其本机网关客户端已移除。
