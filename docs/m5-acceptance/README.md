# M5 完整闭环验收与表现预算

> **当前状态：M5 本轮已收口，后续四玩家扩档已验收。** 原 2／3／1 完整闭环与跨平台证据保留；新增同机正常入口 **4 玩家／3 居民／1 完工仓台** 1800 秒混合长测、休眠返回及预算验证通过。8 玩家仍超带宽预算；40 人、公网、多主机和更大实体混合负载未验。见 [开发计划](../DEVELOPMENT_PLAN.md)。

## 四玩家扩档验收（2026-09-24）

基线提交 `ceb0bdf` 加本轮 ENet 传输压缩、四端验收工具与报告改动。**本轮完成 4／3／1 正常入口验收，不修改生产准入默认值。** 改动只为连接双方启用 ENet range coder，未改变 tick、预测、权限、碰撞、领域规则、同步字段或超时。客户端与专服须配套升级和回滚，不能混用压缩配置；未升级真实开发栈或存档。

最终运行 `.cache/capacity-compression/soak-third/`，隔离安装 `.cache/normal-entry-sandbox/20260924-121708-bb24c99f/`。四个 Windows D3D12 Forward+ 图形客户端、各自独立身份目录，经正常地图认领、登记三居民、分配劳动；专服为当前源码 Linux release。实际客户区 921／922×614，逻辑请求 1152×768，RTX 5080；同机 Ryzen 9 9950X3D 开发环境，未同时执行重负载构建。完整数字见 [容量报告](CAPACITY_PERFORMANCE.md#四人正常图形长测结果)。

- 1800.763 秒混合运行，158 点废料当量 187526 守恒；回收→仓台施工→连续加工→鼠标击毁敌机→复工，四轮模式／缩放／携物暂停恢复、三个旁观者分别独立移动、四次所有者返回。
- 三旁观者保持在线及生产连续；与所有者分别 858／856／864 组同版本投影一致，无运行错误。四人全员离开后休眠、再四人正常返回；仓台、防御胜利和所有者 70 生命保持。
- 所有性能预算检查通过：稳态最大窗口 physics／居民／寻路 p95 4.776／0.260／0.067ms；四客户端 frame p95 均 16.666ms，单帧峰值仍保留至 99.996ms。发送平均 81.272KB/s，最坏采样间隔 **125.223KB/s**，距 128KB/s 只剩约 2.2% 余量，不再直接扩档。
- 两次短测每档 1／2／4／8 人；4 人发送峰值由 126.992 降到 64.751KB/s，8 人压缩后最坏仍 308.635KB/s，明确失败，不选取第一轮较低数值冒充通过。同步可见关系 N×(N−1) 未因压缩消失。
- 隔离安装身份 dump、领域／角色／准入／调度冷备成功，冷备副本事件重放至 1067 通过；哈希在 `.cache/capacity-compression/backup-manifest.json`。测试容器、网络、具名卷已清理。

本轮最终源码 SHA-256 清单为 `.cache/capacity-compression/source-manifest-final.json`；运行汇总 `performance.json` 的 **25 项检查全部通过**。完整私有日志、截图和冷备只留在 `.cache`，不提交身份或数据库。

回归：Python **181/181**、Godot GUT **90/90（2610 断言）**、Go 非缓存全量通过。Linux release 镜像 `bsc-block:capacity-compressed` ID `sha256:503a2285451e68937e725b3492315b1451da1b905db88e02e9d46ebb37010028` 实际用于长测；Go backend ID `sha256:2758e4a2a49d9e5b91569a69c5ae798ad8b95d36ed7b71eaffe76f450cc56076`。本轮没有重新执行 race、Windows release 打包或公网测试。

弱网补充为**独立双人 Windows headless**，不是四人图形弱网长测：100ms 双向延迟、±40ms 抖动、3% 丢包、5% 乱序；seed 20260926 主动离开、20260927 断网恢复各 6 项通过，含旁观者持续生产、同身份返回、任务和携物保持及全日志重放。证据 `.cache/online-residents/20260924-124959-bdc66cb3/`、`20260924-125151-8bc66fe7/`。使用新建隔离身份服务，原始配置清理，未接触已有用户。

失败保留：`soak-first` 在窗口创建前查询 HWND 失败，新增 PID 作用域的有界等待；`soak-second` 在约 888 秒因“库存必须增加”的错误断言超时，实际交付与加工仍推进，改为同代次确认交付量和检查点增加。两轮没有被拼接或改判成功。最终 `soak-third` 全新空安装重跑全部流程；既存 SimpleGrass shader UID 回退警告保留，不宣称已修复。

```powershell
python -m tools.normal_entry_sandbox --godot E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe --players 4 --seconds 5400 --block-image bsc-block:capacity-compressed --backend-image bsc-admission:capacity-current --performance-probe
python -m tools.verify_m5_ui --runtime <新沙箱/runtime.json> --output <新证据目录> --seconds 1800
python -m tools.summarize_m5 --run <证据目录> --sandbox <沙箱目录> --output <新报告.json>
# 检查结果后向沙箱 control.txt 写入 finish，等待冷备和清理完成。
```

本轮只开放“已验收负载”的文档口径为 4／3／1；不同地形、窗口／渲染器、长时身份过期与八人以上同步仍需独立任务，不能把离线居民／建筑微基准合成在线容量。

## 下一轮容量诊断实现

本轮范围与预算见 [容量报告](CAPACITY_PERFORMANCE.md#下一轮容量分档契约实施前锁定)，从 `748a815` 接续。诊断测量与完整混合玩法验收分别记录；运行时准入、居民数量和领域规则未改。

- `tools/benchmark_capacity_suite.py` 顺序执行三轮居民、三轮建筑和两轮真实玩家分档，归档源码 SHA-256、日志、截图及各次失败。玩家测量使用独立 Nakama/PostgreSQL、临时领域数据库和具名卷，结束清理本轮资源。
- `tools/benchmark_capacity.py` 可显式指定本轮 Linux 专服／Go 镜像，记录镜像 ID；不再使用已有身份服务或隐式旧镜像标签。身份隔离与部分启动失败的清理有测试。
- `tools/assess_capacity.py` 按预先预算逐档判定；拒绝缺少指标、NaN、负数、采样间断、人数不稳、缺少重复和守恒失败。网络采用最坏采样间隔发送速率，居民采用三次最坏 p95，不能以均值或中位数隐藏超限；成功也不授予正式容量。
- `ConstructionSite.refresh` 复用每栋建筑的材质，状态与进度相同时不重复提交文字和渲染资源。新增回归验证同版本刷新、施工进度、完成状态、材质复用及碰撞身份；状态副本、碰撞版本屏障和恢复契约不变，无存档迁移。

本轮验证：Godot GUT **90/90（2610 断言）**、Python **178/178**、Go `go test -count=1 ./...` 通过；严格指标缺失检查最后修订后又运行容量定向 **10/10**。优化后 Linux release 导出／构建通过，镜像 `bsc-block:capacity-reviewed` ID `sha256:c5f18dee65433fc00e42a49a9b5bcdd19a6d4a6575ff93283eb537a0d9ed6a80`。测试与源码 SHA-256 位于 `.cache/capacity-round/reviewed/`。没有再次执行 race 或完整正常入口长测。

本轮结果：20 个诊断档 **17 个通过预算、3 个失败**（8 玩家带宽、128／256 地形居民）；建筑 64 档刷新最坏 p95 从 1.699ms 降到 0.591ms。正式完整玩法范围仍为 2／3／1，下一步是带宽定位和正常图形入口扩档。详细数据、失败和复现命令见 [容量报告](CAPACITY_PERFORMANCE.md)。

历史验收记录继续保留在下方；其 R0 阻塞措辞只代表当时状态。

## 开发前锁定（2026-09-23）

基线 `e350a2ff202c9ccce36ad4cbdcca9c5a3dc50b0d`（M4 已提交）；最终源码摘要随本机证据归档。范围为正常地图／殖民地入口、独立身份和空数据库、双 Windows 图形客户端、Linux release 专服、3 居民及 1 个完工仓台。禁止预置库存、测试 RPC、修改正式数据、增加准入容量或延长超时。

R0 历史旁观者断连仍无可验证根因。M5 的扩容档保持阻塞：本轮不运行更大规模，不声明 40 人通过，也不将已有微基准转换成正式上限。完整 M5 只有在 R0 关闭及后续分档验收后才能全部勾选。

### 预先固定的硬件和预算

- 开发机：AMD Ryzen 9 9950X3D，Windows 报告 16 逻辑处理器，约 61.6 GiB RAM；主 GPU NVIDIA RTX 5080，NVIDIA 查询总显存 16303 MiB（Windows AdapterRAM 的 32 位值不作为容量）。Godot 4.7.2；Docker/WSL2 Linux 6.18.33.2，16 CPU、约 31.34 GiB。非独占基准机。
- 两客户端各 1152×768 请求窗口尺寸；实际客户区和 DPI 在截图／报告中另记。正式目标视角俯角 55°、距离 16–44m，建造／管理平移半径 24m 不变。
- 正常入口完成 1800–3600 秒混合操作，至少 3 轮模式切换、移动、近远缩放、采集停止／恢复和所有者退出／返回；覆盖一次建造、连续多轮加工、一次真实鼠标防御及危险后复工。结束后双人离开、休眠、返回、守恒和事件重放。
- 稳态（每次入场 running 后前 10 秒单独报告）：服务端最大一秒窗口 physics p95 ≤8ms，resident step p95 ≤2ms，寻路 p95 ≤1ms；客户端最大窗口 frame p95 ≤33.34ms（30fps 底线）。同时报告峰值与异常，不能丢弃慢窗口。
- 每个客户端 working set ≤2 GiB、引擎报告 GPU 资源分配 ≤2 GiB；专服容器内存 ≤512 MiB。GPU 指标是 Godot 渲染资源估算，不冒称进程实际专用显存；可用时另采 NVIDIA 总显存使用量，注明含其它进程。
- 专服总发送 ≤128 KB/s；检查点提交最大窗口 p95 ≤100ms，单次超时按既有规则拒绝。指标超预算只表示本机目标未达，不增加超时或换引擎掩盖。
- 不修改地形高度、碰撞哈希、导航规则或授权视图；表现 LOD 只处理已有已授权实体。植被为公开地表分类的有界装饰，不是资源／敌情来源。

### 部署和回滚边界

只在 `bsc-normal-*` 唯一网络、容器、卷和独立 Godot 用户目录内执行。测试前锁定镜像 digest；结束先停止隔离服务，冷拷贝领域／准入／调度数据库，再清理本次资源。真实开发栈和身份不升级。M5 不新增存档 schema；回滚使用相同 M4 领域契约的镜像与完整冷备（含全部相关数据库），不能以旧镜像覆盖已产生 M4 行业状态的数据。R0 证据永久保留，失败运行不被成功运行覆盖。

## 实现入口与复现

- `scripts/world/presentation_budget.gd`：居民 36m 切换低面数胶囊，远处保留实体；居民、资源和建筑文字 38m 裁减，货物与施工臂 40m 裁减，2m 滞回避免边界闪烁。已授权敌机保持现有表现。建筑主体和全部碰撞常驻，不修改导航／经济。
- `GeographicTerrain` 显式固定 `mesh_size=32`、7 层 clipmap；CPU 高度场、哈希及共享碰撞不变。地表分类 10/20/30 的干地生成最多 128 个共享五边锥体装饰，56m 裁减；远处由地表颜色表达植被。没有给城市地表伪造森林，正常测试出生点为城市分类，植被分支另有自动测试，未声称真实森林图形长测。
- `runtime_metrics.gd`：仅 `BSC_PERFORMANCE_PROBE=1`／本地配置启用；双端一秒有界窗口、稳态标记、GPU 资源估算、绘制量、授权居民视锥数量、镜头距离与已接收领域版本。`FieldTerrainNavigation.find_path` 包裹真实寻路计时，不改路径或调度。没有新增公开诊断接口或请求更多敌情。
- `tools/verify_m5_ui.py`：正常地图认领、登记三人、分配、建造、配置、防御、四轮混合操作与休眠返回；所有玩法输入经 Windows 窗口，SQL 只读。每次必须新建证据目录，失败不会被覆盖。当前坐标固定 922×614 客户区，工具会把两测试窗口移至主屏并调整尺寸，以避免负坐标显示器上注入失效。
- `tools/summarize_m5.py`：按同一领域版本比较双端状态，统计最大窗口 p95、全部峰值、Docker 收发和内存；缺失指标、采样间断、版本不一致、日志错误或超预算均不能判通过。`m5_complete` 始终为 false，R0 未关闭前不得从当前档报告推导完整容量验收。

```powershell
python -m tools.prepare_docker --field
docker build -f .cache/docker-build/block.Dockerfile -t bsc-block:m5-acceptance .cache/docker-build
python -m tools.normal_entry_sandbox --godot E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe --seconds 4200 --block-image bsc-block:m5-acceptance --backend-image bsc-admission:m4-release --performance-probe
# 在另一终端使用上一步输出的 runtime.json；会实际移动/操作两个隔离窗口
python -m tools.verify_m5_ui --runtime <沙箱/runtime.json> --output <新证据目录> --seconds 1800
# 检查证据后向沙箱 control.txt 写入 finish，等待冷备和清理完成
python -m tools.summarize_m5 --run <证据目录> --sandbox <沙箱目录> --output <新的汇总.json>
```

后端镜像须包含当前 M4 代码；本轮固定既有 M4 release digest，未用旧版本领域规则。图形长测客户端为 Windows Godot 项目运行，专服为 Linux headless release 导出。另新增 `tools/prepare_windows.py`：仅复制发布地理包、显式解析 autoload 路径、独立用户目录、使用调用者校验的官方模板 SHA-256，生成未签名的 Windows release 验收包。模板 SHA-256 为 `d34d36f3be1a6c49c56525ae86469b92e4f417ddf0b43cf00dd80c385c4b0562`。导出包已实开正常地图并通过身份服务读取殖民地菜单；不把菜单启动声称为 Windows release 完整 30 分钟长测，不声称安装器／签名／公网发布。

## R0 复核与容量分档

本轮重新读取历史 `.cache/online-residents/20260921-092209-e3c13157/` 三端日志。专服在所有者释放后进入 barrier 3、participants=1，未记录旁观者安装新基线，随后释放旁观者并进入 barrier 4 空场；旁观者在 checkpoint 27 后仅记录 `Server disconnected`。缺少该时点 ENet 报文／帧间隔／确认时间，无法区分传输丢失、客户端阻塞或屏障顺序问题。未拿当前短测或长测替代根因，也未改超时。M5 探针已有完整时间戳和传输采样供后续复现。

| 档位 | 玩家／居民／完工建筑 | 准入结论 |
|---|---|---|
| 当前完整玩法档 | 2／3／1 | 仅按下方本机长测实绩发布；不是全地形或公网保证 |
| 后续玩家档 | 4、8 玩家，居民仍 3 | 等 R0 关闭后逐档完整混合测试，不能引用 2026-09-20 静止连接短测开放 |
| 后续实体档 | 先分别增加居民或建筑，再混合 | R0 未关闭，不运行、不改上限；每档重锁预算和守恒案例 |
| 目标档 | 40 玩家 | 待验；没有 AOI 优化或扩容完成声明 |

## 失败保留与定向修复

- 首轮工具拒绝 921×614 的 DPI 取整尺寸，第二次在负坐标显示器无法获得前台；未产生有效长测。改为仅移动明确 PID 的沙箱窗口到主屏、统一 922×614 实际客户区。保留 `.cache/m5/run-1/`、`run-2/`。
- `run-3` 实际完成 1800.29 秒、158 点守恒、四轮操作及休眠返回，但调度器清除休眠容器，完整服务端日志未提前保存。`performance-live.json` 正确判失败，不拼接不同时段代替完整性能证据。保留中途服务端快照与首轮冷备。
- `run-final` 的旁观客户端停留菜单，固定 y=383 点击未命中 y≈403 的“进入”；缺少双人准入断言，所有者退出后区块正常休眠。旧代次的 epoch 比较误报返回超时；并非历史 R0 故障。现用 `COLONY_UI_READY` 只读布局日志查找按钮中心，转换逻辑画布／实际像素，再发真实 OS 点击；双端 running／view／人数确认后才计时，监控异常会立即中止。`run-resume` 保留首次缺少画布缩放换算导致未认领的失败。
- 主动网络隔离 seed=20260927 时旁观者存活、重建基线、继续交付且返回／重放通过，但断网者 HUD 在 ENet 关闭后查询 authority，产生 `The multiplayer instance isn't currently active`。已改成从准入 `own_id` 读取权威生命，无需访问已关闭 transport；GUT 新增退出帧生命/禁用按钮回归。失败归档 `.cache/online-residents/20260924-083255-b3e1e13d/`，不能把这一可解释 HUD 错误等同于历史旁观者断连根因。
- Windows 首次 staging 误复制未跟踪 OSM 原始数据，及时停止并只删除生成目录里的副本；改成仅 `data/shanghai_preview` 白名单并加测试。首次干净 import 遇到 netfox autoload UID 解析依赖，改为和 Linux staging 一样使用显式路径；两次失败日志保留。原始 OSM 输入及主工程配置未改动。
- 2026-09-23 晚间弱网批次因进程终止／系统异常退出中断，结果为失败，未计入通过次数；Docker 停止后次日上午恢复隔离测试。

## 实际结果

自动化当前记录：Godot GUT 88/88（含断网 HUD 回归）；Python 全量 165/165；Go 非缓存全量与 Linux race 通过。日志位于 `.cache/m5/gut-hud.log`、`python-final-complete.log`、`go.log`、`go-race-cached.log`。原 Linux race 直接使用空 Go 镜像下载依赖停滞，停止后改用已有相同 Go 版本／缓存依赖的镜像运行当前挂载源码，不使用旧源码结果。

弱网补充是独立 **Windows headless** 执行，不替代正常菜单长测：lossy 双向 100ms、±40ms、3% 丢包、5% 乱序；菜单离开 seed=20260926、近同时退出 seed=20260928 通过。断网 seed=20260927 首次因 HUD 关闭帧报错失败，修复后同 seed 通过（`.cache/online-residents/20260924-083811-6de4f722/`）。三个场景都保留原始日志／proxy 统计／重放结果，R0 仍未关闭。基准期间同时进行导出／独立回归，属于非独占开发机采样，不冒称硬件认证。

正常入口最终运行 `.cache/normal-entry-sandbox/20260924-082211-b2ae41a4/`，操作与采样目录 `.cache/m5/run-verified/`，汇总 `.cache/m5/performance-verified.json`：**当前档全部检查通过，完整 M5 因 R0 未关闭保持未完成**。

| 检查 | 实际结果 |
|---|---|
| 正常入口墙钟／只读采样 | 1800.75 秒／158 点，最大采样间隔 12.20 秒 |
| 真实玩法 | 回收→设备建造 1 仓台→自动加工→鼠标击毁敌机→复工；4 轮移动、三模式、16/44m 缩放、携物停工/恢复及所有者返回 |
| 权威守恒 | 每点总废料当量 187526；预算 12→120，废料 0→68，加工材料 0→20；库存满后加工按契约等待 |
| 双端一致性 | 857 组相同领域版本无差异；旁观者逐秒连续性通过；日志无脚本/运行错误 |
| 服务端稳态最大窗口 p95 | physics 5.435ms、resident step 0.376ms、寻路 0.121ms |
| 提交耗时最大窗口 p95 | 居民 checkpoint 55.423ms、refill 41.785ms、玩家 checkpoint 64.744ms |
| 客户端稳态最大窗口帧 p95 | 所有者 17.738ms、旁观者 18.877ms；不是全程 p95 |
| 峰值／非稳态 | 稳态单帧最长约 138.2ms；全窗口 owner 最长 142.1ms；服务端非稳态 physics 最大 8.825ms，单独保留，不计入事先定义的稳态门槛 |
| 客户端内存 | owner 688→724 MiB，峰值 724 MiB；observer 684→688 MiB，峰值 688 MiB（取整）；多次场景重入有增长，不声明无限时长无泄漏 |
| GPU 资源与实体 | 引擎分配峰值约 216／226 MiB；渲染物体峰值 1002／938（含地形/UI，非游戏居民数），授权居民视锥峰值 3；owner 16m/44m 样本 27/36 |
| Linux 容器内存／带宽 | 258.3 MiB；平均发送 42.35 KB/s，最大采样间隔发送 53.78 KB/s；平均接收 14.72 KB/s，含 ENet+HTTP |
| 休眠／唤醒 | 行业冻结，建筑、防御胜利和 owner 70 生命不变；唤醒双方重新入场确认 |

截图包括 `defense/owner-won.png`、`defense/observer-won.png`、`cycle-{0..3}-near.png`／`far.png`、`awake-owner.png`／`awake-observer.png`。源头 server 日志在 `server-before-sleep.log` 和 `server-after-wake.log`，不再依赖被调度器回收的旧容器。原始 NVIDIA 全机显存采样也在 JSONL，含其它进程，未用作单个游戏的显存占用。

### 导出、恢复和最后修订边界

- 长测 Linux 镜像 `bsc-block:m5-acceptance` digest `f8bba3f90ab6507229a637364924089807a02066237de1ad969d707b520305eb`；M4 backend digest `2758e4a2a49d9e5b91569a69c5ae798ad8b95d36ed7b71eaffe76f450cc56076`。HUD 断网修复后复核 Linux `m5-reviewed` digest `af69e17c438b36a61ba2fc92a26a8a7c96bd312afbc1c98c0d75a09003866350`，成功导出。HUD 末次变化不影响经济、模拟、碰撞或协议；以 GUT、同 seed 断网、Windows release 入场定向验证，没有伪称原长测在此末次修订上重新全跑。
- 最终 Windows release 为 `.cache/m5/windows-reviewed/release/BlueStarChronicles.exe`（配套 PCK/DLL 必须一起保留，6 文件共 157.33 MiB）。`windows-release-manifest.json` 有每文件 hash；`windows-reviewed-menu.png`、`windows-reviewed-field.png` 验证真实菜单与两人现场只读角色。先正常离开原旁观者才让导出客户端进入，未超过当前两人容量；随后正常退出。此补充不计入此前 30 分钟指标。
- 首轮领域冷备在无网络 Linux 容器内恢复到可写临时副本，完整事件重放通过（`first-restored-replay.json`）。直接在只读 bind mount 打开 WAL 库失败记录保留，不能删除错误冒充直接只读可启动。身份 dump 在隔离 tmpfs PostgreSQL 恢复出 3 个用户（含系统用户），`identity-restore.json` 记录通过；该动作不触碰源库。
- 最终领域／调度／身份备份及清理结果见本机沙箱报告，6 个 SQLite 冷备文件校验值见 `backup-verification.json`；最终恢复副本重放至事件 1129 通过（`final-restored-replay.json`）。源代码 SHA-256、镜像、日志、截图和冷备归档到被忽略的 `docs/evidence/m5-acceptance/`，不提交身份及存档。测试网络、容器和卷已清理，未升级任何真实部署。
