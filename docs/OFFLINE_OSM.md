# 全球 OSM 离线区块数据

默认导入整个 `planet.osm.pbf`，自动使用游戏的 `grid-v1` 网格分块，不需要指定区块编号。仅替换 OSM 来源；高程 Terrarium 和 ESA WorldCover 仍在线。

## 运行（项目根目录，PowerShell）

```powershell
python -m pip install -r tools/requirements-osm.txt
python tools/extract_osm_blocks.py --input "data/planet-260914.osm.pbf" --output server/data/osm
```

`--input` 应当指向完整 planet 文件。默认全球模式把输入视为完整数据集：如果传区域 PBF，其余地区将被视为没有 OSM 要素，不能将该结果用于全球数据部署。脚本无法仅凭文件名自动证明 PBF 的全球完整性。

## 输出与游戏对应

```text
server/data/osm/blocks.sqlite3
```

- 全球网格：7200 列 × 3600 行 = 25,920,000 个 `0.05° × 0.05°` 区块。
- 编号、边界复用 `server/world_data/grid.py` 中的 `Block`，与地图选区一致。
- 每个要素自动分配到所有相交区块，再沿用原有裁剪、面积/长度计算与关系建筑去重规则。
- 有要素区块存入索引表；完整导入成功后的未存储区块等价于空区块，统计为零。无需生成两千多万个空 JSON。
- 数据库包含完整构建标记，只有完整库允许返回空区块；缺失或不完整库会报错。
- 游戏地面开放纬度范围仍为原规则，全球 OSM 数据覆盖不改变地图准入校验。

保存建筑占地面积、道路长度、加权道路长度、工业用地面积、钢铁资源估值，以及水体求解必须的裁剪后水系几何。不将原始节点、建筑或道路明细用于运行时。

每个非空区块携带 SHA-256 校验。来源文件名、大小、修改时间用于溯源，不是 planet 内容哈希。数据库保留 OpenStreetMap 署名信息。

## 构建过程和容量

1. libosmium 扫描 PBF、建立磁盘节点索引并组装 multipolygon。
2. 要素、区块归属、关系成员写入临时 SQLite，避免把全球要素/区块字典放入 Python 内存。
3. 逐区块读取要素，规范化并生成统计与水系结果。
4. 完成后封存数据库并替换输出文件；失败不替换原来的完整库。

单个区块的几何计算、libosmium 关系组装仍消耗内存，不能据此保证固定总内存。全球宽跨度几何可能涉及大量候选区块。88GB planet 的耗时、峰值内存和临时空间尚未实测；临时节点索引和要素数据库可能远大于原始 PBF，请选择有充足剩余空间的磁盘。

构建打印阶段、每 10,000 个要素和每 1,000 个结果区块的进度。默认自动断点续建，直接再次执行原命令即可，不需要 `--resume` 或额外工作目录参数。

- 固定要素库：`.cache/osm-index/osm-global/features.sqlite3`。`--index-dir` 仍可更改工作目录的父目录。
- 固定未完成输出：`server/data/osm/blocks.sqlite3.building`（跟随 `--output`）。每 1,000 个区块提交一次，恢复时跳过已提交的区块，未提交的一批会重新计算。
- 扫描期间中断：复用每 10,000 个要素提交的检查点。libosmium 仍需从头读取 PBF、重建节点索引和关系上下文，但已保存要素不再执行几何生成和网格分配。尚未提交的一批要素会重新处理。
- 扫描完成后中断：直接从要素库继续生成区块，不再扫描 PBF。完整发布后再次执行会直接提示已完成。
- 恢复时核对输入绝对路径、文件大小、修改时间和构建版本；不匹配会报错，避免混用数据。这不是输入文件的内容哈希。
- 工作目录和输出目录带进程锁，进程退出或被终止后操作系统会释放锁，避免两个进程同时写入。

需要恢复时保留 `osm-global` 和 `.building` 文件。要更换输入并从头构建，先停止进程，再删除 `osm-global` 目录和对应输出目录内的 `blocks.sqlite3.building`；已发布的 `blocks.sqlite3` 可保留，直到新构建成功后替换。临时 `nodes-*.idx` 不是恢复数据，下次扫描会清理；Windows 下这些文件可能保持占用到进程退出。

旧版随机目录 `osm-global-*` / `osm-index-*` 不会自动迁移为检查点，可在旧进程退出后清理。本功能适用于默认全球模式；指定 `--block` / `--blocks-file` 的旧版小范围模式仍会重新提取。

无法组装的受支持 multipolygon、损坏几何或读取失败会阻止发布，不将不完整数据伪装为零统计。异常全球数据可能需要清理输入后重建。

### 无效多边形的显式修复

出现 `Invalid OSM geometry: way/...` 时，错误会附带几何校验原因（如 `Self-intersection`）。默认严格模式仍会停止；可显式加 `--repair-invalid`，使用 Shapely `make_valid` 修复无效多边形，仅保留有效的面分量。修复会逐条输出原始要素 ID 和原因；退化的线/点碎片不计入面积，完全退化而无有效面的几何仍报错。缺失节点或无法组装的关系不属于该选项的修复范围。

```powershell
python tools/extract_osm_blocks.py --input "data/japan-260919.osm.pbf" --output server/data/osm --index-dir .cache/osm-index-japan-repaired --repair-invalid
```

修复策略写入来源元数据和检查点身份，不能与原先严格模式的缓存混用，因此示例使用新的 `--index-dir`。若输出目录已有其他策略的 `blocks.sqlite3.building`，应使用新的输出目录或在停止构建后移走旧的未完成文件。以后恢复请使用同一条命令。此选项不改变覆盖语义：日本区域包在默认全球模式下仍会把日本之外当作空数据，只适用于限定在覆盖范围内的测试，不能用于全球部署。

### `invalid area (area_id=...)`

这表示 libosmium 的面转换失败，发生在 Shapely 修复之前。relation 的内部 area ID 为 `2 × relation ID + 1`。例如日本包中的 `area_id=38286463` 对应 relation `19143231`（Nagara Tunnel）：两个成员是端点不相连的开放道路，无法构成多边形。

提取器 `osm-blocks-v2` 仅处理输出需要的 relation 面：建筑、highway、工业用地和水系；仅含 `man_made=tunnel` 等设施标签的 relation 不参与最终输出，不再要求它们通过面组装校验。成员 way 仍正常处理，道路长度不会因此丢失。参与输出的损坏关系仍阻止发布，并在面转换异常中显示原始 relation ID。

从 v1 升级后需换一个新的 `--index-dir`（例如 `.cache/osm-index-japan-v2`），不能混用旧版本检查点。若已有旧版本的 `blocks.sqlite3.building`，停止构建后移走它或改用新输出目录。

## 服务端

`.cache/world-data/config.json`：

```json
"osm_directory": "server/data/osm"
```

默认值就是此路径；路径相对服务启动目录。重启服务：

```powershell
python -m server.world_data --config .cache/world-data/config.json --data-dir .cache/world-data --world-port 8766
```

服务端优先读取 `blocks.sqlite3`；未提供该库时兼容旧的 `grid-v1/列/行.json` 文件。已有锁定世界快照仍优先使用；重新导入 OSM 不会修改既有世界存档。高程与地表覆盖的联网逻辑不变。运行时不回退到 Overpass。

保留 `--block` 和 `--blocks-file` 作为旧版小范围测试兼容参数，传入时仅输出指定区块 JSON；正常全球导入不要传它们。

## 验证

```powershell
python -m unittest tests.test_local_osm tests.test_osm_resume -v
```

小型真实 PBF 验证默认无区块参数的全球构建、建筑/道路统计、水域关系、跨区块分配、游戏编号一致性、全球空区块与未完成库拒绝读取。恢复测试覆盖扫描中断、未提交事务回滚、跳过已保存要素、扫描完成后不再读取输入、区块生成中断后跳过已提交前缀、旧完整库保护、输入变化拒绝恢复及进程锁释放。未实际运行 88GB planet 性能验收。
