# 地图选取 UI

## 入口

项目默认主场景为 `res://scenes/map_selection.tscn`，按 F6 可单独运行此场景，按 F5 运行项目也会进入地图选取。
原有 `res://scenes/shanghai_preview.tscn` 保留，可单独运行；地图选取不会把任意选区路由到固定上海预览。

## 操作

- 鼠标左键拖动底图，单击选定 `0.05° × 0.05°` 地理区块。
- 滚轮或加减按钮缩放，支持 Z3 到 Z17；滚轮缩放保持鼠标指向位置。
- 定位按钮回到当前选区，无选区时回到上海初始视角。
- 地图获得焦点后，方向键平移、加减键缩放、Enter / Space 选择视口中心。
- 缩放达到 Z11 后显示网格，选区始终高亮。
- 小于 820 像素宽时，详情栏移到地图下方。详情可滚动，确认按钮和结果信息固定显示。

## 数据与边界

`MapCoordinates` 实现 Web Mercator 显示坐标与 `grid-v1` 地理网格换算。编号遵循 `server/world_data/grid.py` 的原点和半开区间约定。
地面覆盖范围按完整区块边界检查 `[-60°, 82.75°]`，范围外禁用确认。
“范围内”只代表纬度覆盖，不代表数据已取得、陆地判定成功或准入通过。

底图从 `https://tile.openstreetmap.org/{z}/{x}/{y}.png` 在线获取：

- 仅加载当前视口，交互稳定 180ms 后更新请求列表，最多同时发起 2 个请求。
- 使用应用 User-Agent，保留可点击的 OpenStreetMap 署名。
- 磁盘缓存位于 `user://osm_tiles/`，保留至少 7 天，响应 max-age 更长时采用更长值。
- 请求超时为 15 秒；失败不会无限自动重试，重试按钮重新发起当前视口失败请求。存在旧缓存时降级显示旧缓存。
- 内存纹理工作集设有清理阈值，不预下载地图包。

## 确认与后续接入

确认后将区块编号、中心、边界和 `schema_version` 写入 `user://map-selection.json`，并发出 `selection_confirmed(block)` 信号。
记录中的 `playable_admission` 固定为 `false`。这不是权威存档，也不是服务器入场许可。

正式路由、所有权、人口和资源情报尚未接入；界面明确显示未知状态，不填充模拟人数或资源。
玩家 UI 不实例化内部 `WorldDataClient`，不读取服务端 `BSC_WORLD_TOKEN`。后续应由公共网关执行校验与入场。

## 验证

```sh
Godot --headless --path . --script addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_map_selection.gd -gexit
```

测试覆盖上海编号、精确网格边界、经度环绕、覆盖纬度、无效坐标、投影往返、缩放锚点和界面状态。

本机验证时 OSM 直连超时（Godot 和 curl 均复现），因此真实在线瓦片显示与缓存命中仍需在可访问该服务的网络下验收。
