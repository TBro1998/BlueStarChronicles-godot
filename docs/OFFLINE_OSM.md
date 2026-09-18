# 全球 OSM 离线区块数据

默认导入整个 `planet.osm.pbf`，自动使用游戏的 `grid-v1` 网格分块，不需要指定区块编号。仅替换 OSM 来源；高程 Terrarium 和 ESA WorldCover 仍在线。

## 运行（项目根目录，PowerShell）

```powershell
python -m pip install -r tools/requirements-osm.txt
python tools/extract_osm_blocks.py `
  --input "D:/maps/planet.osm.pbf" `
  --output server/data/osm `
  --index-dir "D:/osm-index"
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

构建打印阶段、每 10,000 个要素和每 1,000 个结果区块的进度。`--index-dir` 默认为 `.cache/osm-index`。Windows 下索引可能保持占用到进程退出；退出后可删除该目录中的本次 `osm-index-*`、`osm-global-*` 子目录。中间数据库目前不支持断点续建；重新运行会重新扫描。

无法组装的受支持 multipolygon、损坏几何或读取失败会阻止发布，不将不完整数据伪装为零统计。异常全球数据可能需要清理输入后重建。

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
python -m unittest discover -s tests -p test_local_osm.py -v
```

小型真实 PBF 验证默认无区块参数的全球构建、建筑/道路统计、水域关系、跨区块分配、游戏编号一致性、全球空区块与未完成库拒绝读取。未实际运行 88GB planet 性能验收。
