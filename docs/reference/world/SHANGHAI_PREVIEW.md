# 上海体素区块预览设计

状态：**预览已迁到与正式会话同一个 1 米体素世界（`VoxelWorldNode` + `VoxelSurface`），157 视点自动检查全过、无超时；人工复核 2 个水域视点失败、155 个待复核，正式视觉验收未通过**。地形方案见 [体素世界](VOXEL_WORLD.md)；Terrain3D 高度场已被取代，只留作历史记录与本地实验室。

## 锁定输入

- 区块：`grid-v1/3014/1212`，约 9516.835 × 11131.949 米；X 向东，Z 向南，Y 为米制高程。
- 源快照：`618cc8539bd72c3154b0184b9f236b87ce4d3f14bdf6550fda354ba9f0580309`。
- 静态水体：`827488bf4228ea8ab417410c1a656f8732df92b6b89b82d4dacef4b8671fda9c`。
- `data/shanghai_preview/` 保存规范 JSON 和 76 个水域的检查点清单。启动时验证文件 SHA-256、区块 ID、源修订和 `game-static-water-v1`。
- 输入提取工具 `python tools/export_shanghai_preview.py` 只读取已锁定数据库修订；不补取数据、不重新求解、不改变余额。

## 场景与观察操作

打开 `res://scenes/preview/shanghai_preview.tscn`，通过 F6 单独运行；项目 F5 入口为地图选取。

- 飞行观察：鼠标右键转向，W/A/S/D 平移，Q/E 升降，Shift 加速，Esc 释放鼠标。
- 水域选择：76 个水域各提供近景、远景和附近干地检查点。
- 步行检查：只在干地且碰撞就绪时允许落地。
- 水面不作为固体地板。`WATER` 方块已关闭网格碰撞（见下文「本轮的三个语义修正」），
  否则物理射线会停在水面而视觉表面在河床，玩家看起来能站在水上。

## 地形与水面

**地形就是会话里那一个节点。** 预览构建 `VoxelWorldGenerator` + `VoxelWorldStream` + `VoxelWorldNode`，
与 `BlockSession` 两端完全同一套代码，流式半径 `VIEW_BLOCKS = 4`（4 × 32 m 网格块）。
这不是为了复用代码：一个测高度场的预览在测一条没有玩家站立的表面，数字再好看也没有意义。

**水面仍是 `GeographicWaterMesh`。** 水是锁定解算出来的静态面，不是体素；生成器只在它下面填 `WATER` 方块。
两者读同一份修订，所以预览不会与部署的区块漂移。

**可读半径止于约 144 m。** 插件把 `set_lod_distance` 钳在 128 m（`lod_count`、`mesh_block_size` 都改不动），
`voxel_bounds` 又是 9.5 km × 128 m × 11.1 km，所以半径 2 就已触顶。实测 `view_blocks` 2/3/4 的可读半径
**都是 144 m**，细节见 [体素世界·性能实测](VOXEL_WORLD.md#性能实测headlesstoolsbenchmark_voxel_worldgd)。
结论直接写在这里：**这一版预览看不到 650 m 远景**。巡检视点因此改成 near 38 m / far 80 m，
收进可读半径内，而不是靠伪造覆盖蒙混。

## 就绪判定

策略串 `voxel-streaming-v1`。一个点「就绪」要同时满足：

1. 该点在几何覆盖范围内（`VoxelWorldNode.covers()`）；
2. 该点所在数据块的 `debug_get_data_block_info().loading_state == 2`（真的落地了）；
3. 该列读得到真实柱顶（不是流式期间的空读）。

**不用 `is_area_meshed()` 做判据**：它在半径外也返回 true，会把「没生成」说成「已就绪」。
`VoxelSurface.height_at()` 只缓存命中、不缓存未命中——一次流式期间的 `-INF` 被缓存下来，
就会把「还没到」冻结成「这里永远没地面」。

## 验收路线与报告

完整路线 157 项：76 个水域的近／远景共 152 项、四角视点、一次干地落地检查；
路线长度随数据包的 `water_probes` 长度变化，不写死。超时预算 12 s，超时记失败；未完成巡检不能宣告通过。

报告（schema 4）至少包含：

- 区块、源／水体修订、体素地形修订、`backend = godot_voxel`、`generator_version = voxel-osm-1m-v1`；
- 格网间距（1 m）、`view_blocks`、`mesh_block_size`、视距（near/far）、窗口尺寸；
- 每个视点的就绪耗时、`frame_ms_p95`、引擎静态内存与显存、诊断时间线；
- 视点覆盖、截图证据、超时原因、人工复核状态与说明；
- `playable_admission=false`，预览通过不等于正式联网准入。

## 运行与本轮验证

```bash
godot --path . res://scenes/preview/shanghai_preview.tscn
# 自动巡检需图形窗口；输出到 user://preview-inspections/<run>/
godot --path . res://scenes/preview/shanghai_preview.tscn -- --inspect-preview
godot --path . res://scenes/preview/shanghai_preview.tscn -- --inspect-preview-focus
python -m tools.review_preview_inspection /path/to/report.json --contact-sheets
```

报告检查器返回 0 表示自动及逐图复核均通过，2 表示自动检查通过但有待复核截图，1 表示失败。
当前仍返回 2：155 张截图没有人工签收，不伪造审核记录。

本轮环境 Windows、Godot 4.7.2、Forward+ / D3D12、RTX 5080，截图 1152 × 648。

- 完整报告：`user://preview-inspections/2026-10-20T13-34-08-3570/report.json`（157 PNG + 14 张 contact sheet）。
- **157/157 视点完成，0 超时**；`review.json` 的 `automated_checks_passed = true`、`errors = []`、`full_route = true`。
- 就绪耗时中位 **1.18 s**（0.75–1.59 s）；帧时间 P95 中位 **18.78 ms**（16.85–20.52 ms，19041 个采样）；
  引擎静态内存中位 **316 MiB**（283–324 MiB）。
- 重点水域路线（10 视点）约 1.3 s 全部稳定，检查器通过。

### 判为失败的视点（未修）

1. **`water-57-near`**：1 m 方块岸与粗粒度水面多边形之间有阶梯状缝隙／光晕。
   水面是锁定解算的静态网格，地形是方块，两者边界不可能像素级吻合。修法只有两条：
   按方块柱裁水面顶点，或把水面也方块化。都不在本轮。
2. **`shore-return`**：水面上出现长条白带，相机半沉在水里。原因是该处水面网格**低于**地形表面，
   地形方块顶盖住了水面但水面仍被画在前。属于水面与地形的深度／高度关系，不是流式问题。

其余 155 个视点保持 `pending`。按仓库口径，自动检查全过不等于美术签收，也不等于可玩，
`playable_admission` 保持 **false**。

## 本轮的三个语义修正

迁到体素时踩到的坑，记在这里因为它们都是「读得到但读错」，比崩溃更难发现：

1. **射线会跳过一个格子**：`raycast` 不返回射线起点所在／正好压在上面的那个体素。
   从 `hit.position.y` 重新打射线会每跳一次丢一块——湖床整个消失，表面读数比碰撞低 1 m。
   改为命中后用 `get_voxel` 沿柱向下走，`MAX_SKIPS` 提到 24。
2. **水有碰撞就站得住**：`WATER` 方块带碰撞盒时，物理射线停在水面（y=6）而视觉表面在河床（y=2），
   玩家能走进湖里站在水上。改为 `set_mesh_collision_enabled(0, false)`（按表面下标）。
3. **港湾河床在 y=0 以下**：只查 y=0 的 `covers()` 会把已加载的岸边列判成「未覆盖」。
   `covers()` 改为按 OSM 地面高程那个数据块再查一次。
