# 全球 OSM 离线区块数据

默认导入整个 `planet.osm.pbf`，自动使用游戏的 `grid-v1` 网格分块，不需要指定区块编号。仅替换 OSM 来源；高程 Copernicus GLO-30 和 ESA WorldCover 仍在线。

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

- 全球网格：3600 列 × 1800 行 = 6,480,000 个 `0.1° × 0.1°` 区块。
- 编号、边界复用 `server/world_data/grid.py` 中的 `Block`，与地图选区一致。
- 几何要素自动分配到相交区块，进行裁剪、面积/长度计算；建筑 way 仅按代表节点归属单一区块计数。
- 有要素区块存入索引表；完整导入成功后的未存储区块等价于空区块，统计为零。无需生成两千多万个空 JSON。
- 数据库包含完整构建标记，只有完整库允许返回空区块；缺失或不完整库会报错。
- 游戏地面开放纬度范围仍为原规则，全球 OSM 数据覆盖不改变地图准入校验。

保存建筑数量及每个建筑 way 的代表坐标（供废墟生成）、道路长度、加权道路长度、工业用地面积、钢铁资源估值，以及水体求解必须的裁剪后水系几何。不保留建筑完整轮廓；v8 起只额外保存每栋建筑的最小外接旋转矩形与标注高度，仅供客户端废墟表现。

### 铺装道路版本（osm-blocks-v9-paved-roads）

v9 在 v8 基础上保留**铺装道路的线几何**，供客户端把道路画成裂开的路面。建筑、水系、计数和资源估值公式都不变。

- 保留的等级：`motorway`、`trunk`、`primary`、`secondary`、`tertiary`、`unclassified`、`residential`、`living_street`、`service` 与各 `*_link`。人行道、台阶、自行车道、公交站、红绿灯、人行横道等不保留。
- 只保留 `LineString`／`MultiLineString`，属性只剩 `highway` 一项，快照不因此膨胀。
- 道路仍照旧按里程与等级计入钢铁储量。
- 区块快照按内容哈希锁定，加入道路会改变 revision。已发布的锁定快照和挂在其 `base_revision` 上的水体解算**不会**自动更新，需要重新提取、重新锁定并重新求解水体。
- 未重新提取的旧图集没有道路线，客户端按没有道路处理，世界照常生成。

用新的输出目录和索引目录全量重建，不覆盖现有图集；完成后停掉 world-data，把旧图集改名留作备份、新图集改名为 `server/data/osm`，再启动。这样本机配置、Docker 挂载和工具默认路径都不用改：

```powershell
python tools/extract_osm_blocks.py --input "data/japan-260919.osm.pbf" --output server/data/osm-v9 --index-dir .cache/osm-index-v9 --repair-invalid --skip-unassembled-relations
docker stop bsc-block-world-data-1
Rename-Item server/data/osm osm-v8
Rename-Item server/data/osm-v9 osm
docker start bsc-block-world-data-1
```

只想试一个区块时，可以加 `--block grid-v1/3193/1254` 并输出到单独目录；单区块目录没有 `blocks.sqlite3`，不能直接给服务用，其他区块会因找不到文件而失败。

### 废墟占地版本（osm-blocks-v8-building-footprints）

v8 在 v7 基础上为每个建筑 way 附加两项**纯表现**属性，代表点、建筑 ID、计数和资源估值公式均不变：

- `ruin_footprint`：`{center: [lon, lat], length_m, width_m, angle_deg}`，由建筑节点在局部米制坐标下的最小外接旋转矩形求得；`angle_deg` 为长边自正东逆时针的角度（0～180）。少于 3 个不重合节点或共线时省略。
- `ruin_height_m`：依次读取 `height`、`building:height`、`building:levels × 3m`，支持 `m`/`ft`/`'` 单位；无标注时省略，客户端按建筑类型取默认高度。

服务端与权威执行器不读取这两项：挖掘距离仍以代表点 4m 为准，废墟 ID、余量与采集 RNG 均不受影响。必须使用新的索引目录和输出目录：

```powershell
python tools/extract_osm_blocks.py --input "data/planet-260914.osm.pbf" --output server/data/osm-footprints-v8 --index-dir .cache/osm-index-footprints-v8 --repair-invalid
```

切换与迁移注意事项同 v7。未重新导入的区块没有 `ruin_footprint`，客户端按建筑类型的默认尺寸围绕代表点生成废墟，仍可显示，但相邻建筑的拼接不按真实轮廓。

### 废墟位置版本（osm-blocks-v7-building-ruins）

v7 在原有建筑计数基础上保留建筑 way 的稳定 ID 和代表点，供区块生成可挖掘废墟。资源估值公式不变。必须使用新的索引目录和输出目录，不能复用 v6 的完成标记：

```powershell
python tools/extract_osm_blocks.py --input "data/planet-260914.osm.pbf" --output server/data/osm-ruins-v7 --index-dir .cache/osm-index-ruins-v7 --repair-invalid
```

生成完成后再将服务配置或 Docker 的 OSM 挂载切换到新目录。已有锁定快照不会自动更新；旧存档中已经初始化的 `resources.ruins` 也不会因替换 OSM 自动重新初始化。先用未生成过的区块测试，已有区块需要单独进行快照、部署身份和废墟状态的协调迁移，不能只删除一个缓存文件。

### 建筑仅统计 way（osm-blocks-v6-way-count）

- 只统计带有效 `building=*`（排除 `no` 和空值）的 way。建筑 relation、node 和仅带 `building:part` 的构件不计数。
- 不计算建筑占地面积，不要求建筑 way 闭合或组成有效面。取 way 中经度最小、同经度下纬度最小的节点作为代表位置。
- 使用 `Block.at` 将代表位置归属唯一网格，同一 way 跨区块或落在边界上不会重复计数。代表位置不是建筑中心；与区块相交但代表点在外的 way 不计入该区块。
- 不预扫描、不递归解析建筑 relation，也不根据 relation 成员关系去重。带建筑标签的成员 way 各自独立计数；只在 relation 上标建筑的对象会漏计，多个带建筑标签的 way 组成的真实建筑可能多计。`building_count` 表示建筑 way 数量，不是精确楼栋数。
- 建筑 way 缺失节点仍报错。建筑 relation 的缺失成员、自定义角色、node 成员和嵌套关系不再参与计数校验；但同时带水系、工业用地等标签的关系仍需通过对应几何校验。道路、工业用地和水系计算保留。
- 新资源模型为 `steel-v3-building-way-count-provisional`：`2 × building_count + 0.1 × 加权道路长度 + 0.01 × 工业用地面积`。每个建筑 way 的 2 游戏单位是待平衡系数，不是真实钢铁吨位。新产物不含 `building_area_m2`。
- 旧 `steel-v1-provisional` 面积模型、`steel-v2-building-count-provisional` 关系计数模型仍可读取，保留各自模型标记；已锁定快照不变，不自动迁移。

升级时使用新的缓存目录（如 `.cache/osm-index-japan-way-count`），不能复用面积版或关系计数版检查点。若输出目录已有旧版 `blocks.sqlite3.building`，应停止构建后移走该未完成文件或更换输出目录；已发布库可保留至新库成功替换。

```powershell
python tools/extract_osm_blocks.py --input "data/japan-260919.osm.pbf" --output server/data/osm --index-dir .cache/osm-index-japan-way-count-v6 --repair-invalid
```

`--repair-invalid` 现在主要用于水系、工业用地等几何，建筑计数本身无需此选项。区域包在默认全球模式下仍将区域外视为空数据。

每个非空区块携带 SHA-256 校验。来源文件名、大小、修改时间用于溯源，不是 planet 内容哈希。数据库保留 OpenStreetMap 署名信息。

## 构建过程和容量

1. libosmium 扫描 PBF、建立磁盘节点索引并组装水系等所需 multipolygon；不再建立建筑关系成员索引。
2. 要素、区块归属、所需关系组装状态写入临时 SQLite，避免把全球要素/区块字典放入 Python 内存。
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

默认情况下，无法组装的受支持 multipolygon、损坏几何或读取失败会阻止发布。允许丢失无法组装的关系时，可使用下方显式容错选项；其他错误仍会阻止发布。

### 无效多边形的显式修复

出现 `Invalid OSM geometry: way/...` 时，错误会附带几何校验原因（如 `Self-intersection`）。默认严格模式仍会停止；可显式加 `--repair-invalid`，使用 Shapely `make_valid` 修复无效多边形，仅保留有效的面分量。修复会逐条输出原始要素 ID 和原因；退化的线/点碎片不计入面积，完全退化而无有效面的几何仍报错。缺失节点或无法组装的关系不属于该选项的修复范围。

```powershell
python tools/extract_osm_blocks.py --input "data/japan-260919.osm.pbf" --output server/data/osm --index-dir .cache/osm-index-japan-repaired --repair-invalid
```

修复策略写入来源元数据和检查点身份，不能与原先严格模式的缓存混用，因此示例使用新的 `--index-dir`。若输出目录已有其他策略的 `blocks.sqlite3.building`，应使用新的输出目录或在停止构建后移走旧的未完成文件。以后恢复请使用同一条命令。此选项不改变覆盖语义：日本区域包在默认全球模式下仍会把日本之外当作空数据，只适用于限定在覆盖范围内的测试，不能用于全球部署。

### `invalid area (area_id=...)`

这表示 libosmium 的面转换失败，发生在 Shapely 修复之前。relation 的内部 area ID 为 `2 × relation ID + 1`。例如日本包中的 `area_id=38286463` 对应 relation `19143231`（Nagara Tunnel）：两个成员是端点不相连的开放道路，无法构成多边形。

当前计数版仅对工业用地和水系 relation 要求面组装；道路长度只从 highway way 的线几何计算，因此 `highway=multipolygon` relation（例如 relation `6995652`）不再要求面组装。建筑 relation 也不计数。仅含 `building` 或 `man_made=tunnel` 等、不参与工业/水系输出的 relation 不再要求通过面组装校验。成员道路仍正常处理。

默认情况下，必须构面的损坏关系仍阻止发布，并在面转换异常中显示原始 relation ID。升级缓存要求见上方建筑计数说明。

### 允许丢失无法组装的关系

明确接受部分水域或工业用地几何缺失时，添加 `--skip-unassembled-relations`：

```powershell
python tools/extract_osm_blocks.py --input "data/japan-260919.osm.pbf" --output server/data/osm --index-dir ".cache/osm-index-japan-skip-unassembled" --repair-invalid --skip-unassembled-relations
```

此选项跳过面转换失败的 relation，以及扫描结束后仍未组装成功的相关 multipolygon（包括缺失成员、没有产生面回调的关系）。日志输出被跳过的 relation ID，来源元数据记录 `relation_policy=skip-unassembled-v1` 和 `skipped_relation_count`。成员 way 仍按原有规则独立处理，不会随关系一起删除。缺失节点、无法修复的已生成几何和读取错误仍会报错。

这是有损导入，不代表源数据完整：缺失关系可能导致水系缺漏、工业面积和资源统计偏低。必须使用新的缓存目录，不能复用严格关系校验策略的检查点。如果输出目录已有旧策略的 `blocks.sqlite3.building`，先停止构建并移走该未完成文件，或换用新的输出目录；已发布的 `blocks.sqlite3` 无需删除。以后用同一条命令即可恢复。

## 服务端

`.cache/world-data/config.json`：

```json
"osm_directory": "server/data/osm"
```

默认值就是此路径；路径相对服务启动目录。重启服务：

```powershell
python -m server.world_data --config .cache/world-data/config.json --data-dir .cache/world-data
```

服务端优先读取 `blocks.sqlite3`；未提供该库时兼容旧的 `grid-v1/列/行.json` 文件。已有锁定世界快照仍优先使用；重新导入 OSM 不会修改既有世界存档。高程与地表覆盖的联网逻辑不变。运行时不回退到 Overpass。

### Docker 正常入场链路

地图选区后的殖民地入口通过 Go 准入服务访问 Docker `world-data`，不是上述宿主机服务。`server/docker/multi.yml` 将 `server/data/osm` 只读挂载到容器 `/app/server/data/osm`；容器入口同样使用 `LocalOSM`，默认 `osm_directory=server/data/osm`（相对 `/app`）。缺失目录不自动创建，缺失或未完成的数据不会回退到 Overpass。

修改 Python 入口后必须重新暂存、构建并重建世界数据容器，单独重启旧镜像无效。在项目根目录执行：

```powershell
python -m tools.prepare_docker --field
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml -f server/docker/scheduled.yml -f server/docker/multi.yml build world-data
docker compose --env-file .cache/docker-private/compose.env -f server/docker/compose.yml -f server/docker/scheduled.yml -f server/docker/multi.yml up -d --no-deps --force-recreate --wait world-data
```

重建会中断尚未完成的准备请求，客户端可刷新重试；保留 `world-data`、`world-payloads` 卷，不删除存档或重置既有锁定快照。高程 GeoTIFF 位于独立卷 `world-tiles`（容器 `/state/tiles`），`--with-data` 删除 `world-data` 时不会带走，重新准备区块无需再下载栅格。旧在线任务缓存中的高程、地表覆盖仍可复用，未锁定的 OSM 中间结果不参与离线生成。

保留 `--block` 和 `--blocks-file` 作为旧版小范围测试兼容参数，传入时仅输出指定区块 JSON；正常全球导入不要传它们。

## 验证

```powershell
python -m unittest tests.test_local_osm tests.test_osm_resume -v
```

小型真实 PBF 验证默认无区块参数的全球构建、建筑/道路统计、水域关系、跨区块分配、游戏编号一致性、全球空区块与未完成库拒绝读取。恢复测试覆盖扫描中断、未提交事务回滚、跳过已保存要素、扫描完成后不再读取输入、区块生成中断后跳过已提交前缀、旧完整库保护、输入变化拒绝恢复及进程锁释放。未实际运行 88GB planet 性能验收。
