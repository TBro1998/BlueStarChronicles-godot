# 内陆水体求解：当前实现与验收边界

`inland-water-v1` 已提供**受约束的内陆水体输入求解、独立生成修订、跨区块共享参数及 Godot 固体/液体分离采样**。它不是完整水文模拟，也没有完成潮汐河口、海岸和任意河网的求解。上海真实区块仍未通过整块水体生成验收，详见下方诊断。

## 输入与生成修订

- 输入必须来自已经锁定的在线快照。调用 `Pipeline.solve_water(block, context_ids)`；不隐式请求上游，不改写旧快照，不重置资源。最多提供目标区块及其 8 个直接邻区。
- 原始快照 revision 继续决定高程、分类、OSM 与资源。新的 `water_revision` 是独立 SHA-256 修订，绑定 `base_revision`、输入邻区修订、求解器版本、参数、网格及未解决问题。区块恢复时必须显式保存和加载这两个 revision；没有“自动采用最新水体”的路径。
- `water_profiles` 以 OSM 要素 ID 保存首次求得的不可变参数与来源；相邻区块复用同一份参数。裁剪几何、标签或求解器版本冲突会拒绝，不覆盖旧值。不同 OSM ID 的同一水系尚无全局统一 ID，交汇冲突只能检测并阻止，不能声称已完成全河网一致性。
- `water_solutions` 按生成修订保存完整结果和诊断。即使区块整体被阻止，也会保存局部候选参数供诊断及后续邻区复用；这些记录不等于整个区块获准生成。
- 内部鉴权接口 `GET /v1/water/{64位revision}` 读取指定结果。求解是显式服务端方法/验证工具，不由玩家 HTTP 请求任意触发。

## 支持的求解

| 输入 | 当前规则 |
|---|---|
| 完整 lake/pond/reservoir/basin 面 | 岸边原始高程取 25% 分位数作为统一游戏水位；10%～90% 分位差超过 8 m 拒绝。保留岛屿内环 |
| 独立 river/stream/canal/ditch/drain 线 | 岸边高程、滑动中位数与单调下行约束；逆坡修正超过 8 m 或坡度超过 0.2 时拒绝。方向由高程确定，不宣称为实测流向 |
| 河道宽度 | 优先数值米制 `width`；否则 river 默认 12 m，其余默认 4 m，写明游戏默认值 |
| 湖底/河床 | 湖泊默认 2 m、河道默认 1.5 m 的程序化目标水深，2 m 岸边过渡。只向下修整地形；原始地形更深时保留，不声称真实水深 |
| 跨区块同一要素 | 需要邻区快照拼接后获得完整且不贴邻域外边界的几何，或已有共享完整参数。复用相同投影、水位和河道纵剖面 |
| WorldCover 80 | 必须由已求解水体 footprint 覆盖，否则报告未分类永久水体；不猜测海洋或湖泊 |
| WorldCover 90/95 | 作为湿地/红树林生态类别，不自动等同开阔水面 |
| 地下涵洞 | 明确记录为地下水道跳过项，不在地表画河 |

求解限制：最多 9 个区块、256 个水体要素、每个水体 2,048 个采样、河段最长 50 km，输出最多 601 × 601 高程节点对齐的网格。局部坐标以每个共享水体的固定投影定义。水位来自源 DEM 的游戏估计，未校正为统一海洋潮位基准。

## 明确阻止的情况

- 海岸线、潮汐水体：需要海陆拓扑和高程/潮位基准，不能用 DEM 负值或零米水面代替。
- 水体碰到输入邻域外边界：需要更多已经锁定的邻区或已有共享参数，不能沿区块边界补闭合。
- 面状河流、未注明 water 类型的水面：当前未实现面—中心线配对及可靠水体类型判定。
- 季节性水体、带 `fixme` 的源、无效宽度、复杂河网拓扑：需要独立模型/数据处理。
- 小于当前采样网格可表达范围的水体：明确拒绝，不静默丢弃。
- 不同水体 footprint 相交且水位差超过 0.25 m：几何层与采样层都检测；目前不自动做河网汇流求解。
- 未被可靠解释的 WorldCover 永久水体、来源或共享参数冲突。

这些情况下 `ready=false`，工具退出码为 2；成功加载诊断不能当作水体生成验收通过。已有旧快照中的 `water_solver_not_implemented` 保持原样，只有显式加载同一 base revision 且 `ready=true` 的水体修订才可以解除该旧占位阻塞。

## Godot 接入

1. `WorldSamples.configure(base_envelope)` 加载原始快照。
2. `WorldDataClient.water_solution(water_revision)` 取得明确指定的生成修订。
3. `WorldSamples.configure_water(envelope)` 验证版本、base revision、BlockId、ready、数组维度/数值与深度。未解决结果返回 `ERR_UNAVAILABLE`。
4. `GeographicVoxelGenerator.configure(samples)` 使用 `ground_at()` 生成修整后的固体地形，地表分类仍在 DATA5，液体 SDF 在 DATA6。
5. `GeographicWaterGenerator` 可消费同一采样对象，把液体 SDF 输出到独立的 CHANNEL_SDF，供另一个**有区块边界、关闭碰撞**的 `VoxelLodTerrain` 提取水面。水体不并入固体碰撞。

`height_at()` 始终返回原始高程；`ground_at()` 返回游戏河床/湖底；`water_sdf_at()` 在水面以下、河床以上及水域内部为负。生成器配置后采样对象被封存，不允许重新应用水体修订。

目前提供生成器模块与 headless 验证，没有创建可视水面场景、着色器、游泳/浮力、水流或挖掘后的流体模拟。水面生成与完整流体系统是不同的后续工作。

## 运行与验证

不访问上游的回归（本轮 41 项 Python 测试、26 项 Godot 采样/生成检查通过；HTTP 联调覆盖干地、未解决水体拒绝、已求解湖泊三条路径）：

```bash
python -m unittest discover -s tests -v
godot --headless --path . --script res://tools/verify_world_data.gd
python tools/verify_world_bridge.py --godot /path/to/godot
```

对真实已锁定区块求解并经 HTTP 交给真实 Godot 验证：

```bash
python tools/verify_water.py --godot /path/to/godot \
  --longitude 121.4737 --latitude 31.2304
# 有已锁定邻区时可重复追加 --context grid-v1/列/行
```

结果写入 `.cache/world-online-validation/water-report.json`，源快照和资源不变；恢复检查同时验证原快照、余量与指定水体结果。退出码 0 为已支持的输入通过生成验收，2 为已正确诊断但仍被阻止，其他非零值为验证错误。

上海实测：可得到 21 个局部候选水体参数，但整块 `water_inputs_blocked`。主要缺口是黄浦江/苏州河等跨界几何，缺少类型或中心线配对的面水体、季节性水体、过小水体及 27,060 个未能可靠归属的永久水体分类像素。原始 snapshot revision、187,526.011 钢铁余量未变，Godot 正确拒绝应用未解决结果。没有为获得通过结果而删除这些水域、重置快照或猜测水位。
