# 地图选取 UI

## 入口

项目唯一正式入口为 `res://scenes/map/map_selection.tscn`。按 F5 启动项目后先进入地图选取，再按流程进入区块世界；其他 `.tscn` 仅作为内部流程或测试资源，不作为正式入口。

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

地图确认后进入 `res://scenes/world/colony_lobby.tscn`，身份验证、区块准备与准入统一访问宿主机 `127.0.0.1:8769`，再由准入服务访问 Docker 内部 `world-data:8766`。实际入场使用 `res://scenes/network/lifecycle_session.tscn`，不将任意选区改写为上海区块。

先按 [OSM 离线区块数据](../reference/world/OFFLINE_OSM.md) 准备目标区块输入；高程与地表覆盖仍在线。正式游戏不依赖宿主机 8766 网关，不需要把 Docker 的世界数据端口公开给客户端。

正式界面已删除只读地形预览、菜单建立据点及废料装卸按钮。进入现场后使用 F2 放置据点核心，扣除 B 键人物背包的 4 废料，施工完成才激活据点；取消施工退款回背包。物资随人物实体跨区，不经菜单搬运。详见 [据点建筑](../OUTPOST_CONSTRUCTION.md)。

确认后仍将区块编号、中心、边界和 `schema_version` 写入 `user://map-selection.json`，并发出 `selection_confirmed(block)`。选区记录中的 `playable_admission=false` 只表示选区本身不是入场许可，实际许可由正式准入链路提供。返回地图后恢复上次地图中心、缩放和高亮选区。

## 验证

```sh
Godot --headless --path . --script addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_map_selection.gd -gexit
```

测试覆盖上海编号、精确网格边界、经度环绕、覆盖纬度、无效坐标、投影往返、缩放锚点和界面状态。

新增测试覆盖自然地理图服务的 level/row/column 顺序、独立缓存目录、初始缩放、高层级父瓦片复用及经度环绕。地图测试 8/8 通过（55 项断言）；Godot 无界面运行地图场景成功解码并缓存 10 张 JPEG 瓦片。视觉效果仍需编辑器运行场景确认。
