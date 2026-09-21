# 地图选取 UI

## 入口

项目默认主场景为 `res://scenes/map/map_selection.tscn`，按 F6 可单独运行此场景，按 F5 运行项目也会进入地图选取。
原有 `res://scenes/preview/shanghai_preview.tscn` 保留，可单独运行；地图选取不会把任意选区路由到固定上海预览。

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

底图使用 Esri World Physical Map 自然地理图，从 `https://server.arcgisonline.com/ArcGIS/rest/services/World_Physical_Map/MapServer/tile/{z}/{y}/{x}` 在线获取 JPEG 瓦片，数据署名为 US National Park Service。影像仅用于地图背景，不改变 OSM 世界生成数据与区块编号；Web Mercator 不显示南北极点。

图源支持 Z0–Z8，全球原始精度约 1.24 公里／像素，美国本土约 500 米／像素。初始视角为 Z3；用户仍可放大到 Z17，Z8 以上裁切并放大 Z8 父瓦片，不增加真实地理细节，也不请求不存在的高层级瓦片。该服务已进入维护支持阶段，不再更新。

- 仅加载当前视口，交互稳定 180ms 后更新请求列表，最多同时发起 2 个请求。
- 使用应用 User-Agent，保留可点击的 Esri 影像署名与来源链接，悬停显示贡献方。
- 磁盘缓存位于独立的 `user://physical_tiles/`，不复用旧街道、卫星或晕渲瓦片；默认保留 1 天，有响应 max-age 时遵循该值。
- 影像服务的使用与分发须遵循 Esri 及影像提供方条款；公开可访问不等于无限制商用许可。
- 请求超时为 15 秒；失败不会无限自动重试，重试按钮重新发起当前视口失败请求。存在旧缓存时降级显示旧缓存。
- 内存纹理工作集设有清理阈值，不预下载地图包。

## 进入区块世界

地图选区确认后会进入 `res://scenes/world/block_world.tscn`，区块世界只接受本次会话中的合法 `grid-v1` 选区，不会把任意选择改写为上海区块。返回地图后会恢复上次地图中心、缩放和高亮选区。

先按 [OSM 离线区块数据](OFFLINE_OSM.md) 生成目标区块文件；OSM 不再从在线 Overpass 获取，高程与地表覆盖仍在线。启动内部数据服务时同时启动仅绑定本机的世界查看网关：

```sh
python -m server.world_data --data-dir .cache/world-data --world-port 8766
```

网关不接收或转发 `BSC_WORLD_TOKEN`，客户端只访问 `127.0.0.1:8766`。在线区块会依次显示地表获取、区块水体准备和本地地形碰撞状态；服务不可用、地理数据未锁定、水体未就绪或校验不一致时停留在错误状态，可返回地图或重试。

当前内置上海预览区块 `grid-v1/6029/2424` 使用仓库中的固定快照进行离线启动，其他区块需要先由世界数据服务取得锁定快照。`playable_admission` 仍固定为 `false`：这条流程是区块世界查看与地理数据准备，不是多人服务器准入或权威存档。


确认后将区块编号、中心、边界和 `schema_version` 写入 `user://map-selection.json`，并发出 `selection_confirmed(block)` 信号，随后进入 `res://scenes/world/block_world.tscn`。
记录中的 `playable_admission` 固定为 `false`。这不是权威存档，也不是服务器入场许可。

正式所有权、人口和资源情报尚未接入；界面明确显示未知状态，不填充模拟人数或资源。区块世界查看网关只负责地理数据准备，不负责玩家准入或权威存档。

## 验证

```sh
Godot --headless --path . --script addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_map_selection.gd -gexit
```

测试覆盖上海编号、精确网格边界、经度环绕、覆盖纬度、无效坐标、投影往返、缩放锚点和界面状态。

新增测试覆盖自然地理图服务的 level/row/column 顺序、独立缓存目录、初始缩放、高层级父瓦片复用及经度环绕。地图测试 8/8 通过（55 项断言）；Godot 无界面运行地图场景成功解码并缓存 10 张 JPEG 瓦片。视觉效果仍需编辑器运行场景确认。
