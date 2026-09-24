# M2：俯视管理模式居民闭环

> **当前状态：M2 已完成。** 下文保留实施时的测试与限制；历史 R0 阻塞已按用户决定解除。 见 [开发计划](../DEVELOPMENT_PLAN.md)。

## 2026-09-24 入口与操控体验跟进

本轮居民管理改动已完成，统一验收见 [M1 入口与操控完善](../m1-controls/README.md#entry-polish)。范围仍为 **2 玩家／3 居民**，不改任务权限、3 秒新鲜度、10 秒请求等待、库存或存档。

- 管理面板随 viewport 高度布局并滚动，长 ID 不撑宽列表，详情和权限文字换行；完整 ID 仍保留在管理页，选项 metadata 仍以稳定 ID 路由，不以短称发送命令。
- 世界空间只在管理模式显示当前选中居民的短标签，切换选择／退出管理同步隐藏；选中圈和定位逻辑保持不变。采集点等标记重合时仍可能靠近，不宣称完成最终美术排布。
- Windows 125% DPI、Forward+／Compatibility、实测客户区 960×640、1152×768、1600×900 的正常入口三模式矩阵通过；管理滚动到底可以看见加工／停止／防御按钮。只读旁观写按钮仍禁用，定位不移动角色。
- 正常入口原管理回归（列表、重复点击、携物停止、交付、恢复、离开返回）通过：`.cache/entry-polish/management-first/summary.json`。窗口与权限／失焦／身份返回结果位于 `matrix-final-pass/` 的矩阵子项和 `controls/summary.json`；前者尾部滚轮工具失败与其复测说明完整保留在 M1，不将整轮失败改成成功。
- 本项受测版本全量 GUT **98/98**（增加标签选择回归）、Python **183/183**、Go 非缓存全量通过。**之后的并行美术接入使最终 Python 合并回归为 182/183**：`art/batch_01` 专服预加载依赖未入打包清单。用户选择保留美术改动、由美术任务处理；不把当前工作区称为全绿，也不将之前图形截图冒称新美术验收。本机日志和收尾源码快照见 `.cache/entry-polish/`，不入库。未推进原殖民地数据。

## 范围与实现

本阶段固定在正常现场最多 **3 名居民、2 个客户端**。只整合现有 `gather_scrap` / `idle` 任务，不新增库存、客户端劳动时钟、直接接管居民或完整社会模拟。R0 仍未关闭；此次短验收不替代历史断连根因分析。

实现基于 `82f0233ec4300fb0c0840c0b69fd41f8ac31d67e`；具体受测源码 SHA-256 保存在本机归档 `docs/evidence/resident-management-m2/source-manifest.json`，不纳入版本控制。本轮未升级开发部署。

- `scripts/network/online_residents.gd`：管理面板展示居民列表、工作状态、携带废料、已确认库存／交付、区块余量、本批余量和批次说明。列表以居民 ID 保存选择，快照重排不会选错对象；居民移除或列表为空时安全退回。选中圈与定位只影响本地表现和既有受限相机，不改变角色控制权。
- 权限／连接状态与操作结果分开显示：所有者可写、旁观者只读、请求中、成功后等待任务版本、状态过期和断线均有文字说明。保留原有 3 秒视图新鲜度、10 秒请求确认等待，不扩大网络或租约超时。
- 实际信号与会话发送路径均防重；成功回执先到时，必须等到对应任务版本的权威快照才解锁按钮。失败显示服务端原因；超时显示“结果未知”，不伪装成功、不自动重发。模式切换不清空请求，不重复分配、不停止生产。
- `scripts/network/lifecycle_session.gd` 继续通过原来的可靠 ENet RPC 发送任务。专服 `FieldAuthority` 与 Go 的所有者检查、会话 epoch、任务版本、命令幂等和事件日志负责最终裁决。没有修改协议、权威模拟、库存结算、存档格式或正式容量。

批次说明从现有权威视图字段派生：有余量 → 可领取；无余量但仍有携物／采集 → 交付中；有区块资源和采集任务 → 等待补充；全员停工 → 恢复后补充；资源为零 → 耗尽。它不是另一套生产状态机。

## 自动化入口

```powershell
& 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64_console.exe' --headless --path . -s addons/gut/gut_cmdln.gd -gdir=res://tests/godot -gexit
python -m unittest discover -s tests
# 在 server/go 下执行：
go test -count=1 ./...

# 需隔离身份服务；数据库、身份、专服为工具本轮创建的临时实例。
python -m tools.verify_online_residents --godot 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe' --top-down --network-trace --exit-mode leave
python -m tools.verify_online_residents --godot 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe' --top-down --network-trace --exhaustion --exit-mode leave
```

新增 `tests/godot/test_resident_management.gd` 的 6 项、40 个断言覆盖选择稳定性／删除／空列表、旁观与过期／断线的实际发送门禁、回执与视图乱序、错误／超时／迟到回执、模式切换保持请求与选择、批次说明与只读快照。原有现场模拟测试验证携物停止后交付与释放未领取预订；Go 原有并发重复命令测试验证 8 个相同请求只产生一个事件，并验证旁观写入、过期版本、断开会话、代际恢复与日志重放。

## 正常入口图形验收方法

使用 `tools.normal_entry_sandbox` 创建空安装：独立身份、数据库、容器、卷和 `user://`，只恢复校验过的真实上海地理缓存。通过地图选择 `grid-v1/6029/2424`、认领殖民地、登记 3 名居民，两个独立客户端进入现场。

```powershell
python -m tools.normal_entry_sandbox --godot 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe' --seconds 1800
# 手动完成上述正常菜单操作后，传入该轮输出的 runtime.json：
python -m tools.verify_resident_management_ui --runtime '<sandbox>/runtime.json' --output '<新的验收目录>'
```

工具使用指定 PID 的窗口鼠标／键盘输入与数据库只读检查，不使用任务 RPC 测试钩子。坐标针对 sandbox 默认 1152×768 窗口、Windows 125% 缩放（截图 922×614）；不同缩放需要重新标定坐标。进入管理模式后检查旁观按钮、列表选择、重复分配、居民定位、行动移动与持续交付、模式切换、携物暂停、恢复、离开和返回。返回必须观察到玩家存档 `owner_epoch` 增长，不能只凭点击或居民数据未变判断成功。

## 结果与证据

验收日期：2026-09-23。版本库仅保留本文的测试方法、结果和失败说明。测试 JSON、截图、日志、快照、重放输出及临时脚本均为本机验证产物，不随 Git 分发。下表最后一列给出本机产物名称，位置见后文。

| 范围 | 本轮结果 | 本机验证产物（未入库） |
|---|---|---|
| Godot GUT 全量 | 71/71，2120 个断言；含新增管理 6 项／40 断言 | `gut-all.log`、`gut-management.log` |
| Python | 原全量 149/149；新增跨休眠守恒 2/2 | `python-tests.log`、`python-management.log` |
| Go | `go test -count=1 ./...` 通过，未重跑 race | `go-uncached.log` |
| 隔离原生专服＋双客户端 | 6 项通过：所有者分配、旁观 RPC 被 `owner_required` 拒绝、同检查点库存一致、携物与移动、离开／重连、完整日志重放 | `online-summary.json` |
| 有限资源 13 废料 | 7 项通过，跨完整／末尾部分批次耗尽、零余量后重连暂停、库存 13、日志重放 | `exhaustion-summary.json` |
| 正常入口 3 居民／双客户端 | 首轮完成逐人分配及重复点击；修正返回检查后的第二轮 11 项全部通过；所有者 session 3 返回截图与日志一致 | `normal-ui-summary.json`、`normal-ui-final-summary.json` 和返回截图 |
| 双人正常离开 → Linux 休眠 → 菜单唤醒 | 三人任务保持；旧容器停止，新 generation 启动；同身份恢复；库存从休眠 75 增至 102，废料全局总量始终 187526；睡前／醒后重放成功 | `sleep-corrected-summary.json` 和唤醒截图 |

正常入口使用未改变权威代码的 `bsc-block:m1-acceptance` / `bsc-admission:m1-acceptance` 镜像，客户端加载本轮工作区源码；镜像 digest 保存在本机版本摘要 `source-manifest.json`。原生隔离联网验收则直接运行本轮工程。正常客户端及唤醒专服日志已扫描，无 `ERROR:` / `SCRIPT ERROR:`；保留插件 UID 与 Compatibility 的既有警告。

本机验证产物位置（不纳入版本控制，克隆仓库不会包含）：

- `docs/evidence/resident-management-m2/`：已生成的摘要、版本信息、原始日志、快照和截图，本地文件继续保留。
- `.cache/m2/`：单元测试输出、正常 UI 验收及休眠核查原始产物。
- `.cache/online-residents/20260923-184328-72ddd4b0/`：隔离双客户端原始运行。
- `.cache/online-residents/20260923-185527-58a34324/`：有限资源耗尽原始运行。
- `.cache/normal-entry-sandbox/20260923-184300-5166f974/`：正常入口日志及测试数据库冷备。

截图复核覆盖三居民列表、所有者／旁观者权限、携物停止、定位、返回与唤醒。两张库存截图均为 54，取图时间不同、检查点分别为 361／362；严格同检查点一致性由隔离双客户端日志断言完成。复测应输出到新的 `.cache/` 子目录，保留失败记录；需共享原始产物时使用独立归档或 CI 产物存储。

本轮创建的 sandbox 容器、卷、网络与客户端结束后清理，未推进真实殖民地存档。

## 保留限制

- 本轮覆盖小规模正常入口与隔离回归，不宣称 R0 关闭、弱网／长测全部通过或居民容量扩展。
- 保留 M1 的占位体块、Compatibility 渲染限制和地形手感边界。3 名居民聚集时世界空间长 ID 标签会重叠；管理列表和详情可完整辨认居民。此阶段未制作正式美术。
- 列表定位受 M1 相机平移半径限制；离开管理模式回到玩家，不跟随远处居民无限移动，也不直接操控居民。
- 面板“已确认交付”是本次现场执行期的计数，休眠后会重新累计；“已入库废料”是跨执行期累计库存，两者不要求永远相等。
- 休眠辅助脚本首次错误地要求新 generation 的 epoch 继续增长，超时报错；实际新专服 epoch 从 1 开始，日志已显示成功重入。随后修正对照 generation，并修正只适用于初次执行期的库存等于交付计数假设，使用“区块余量＋累计库存＋现场托管物资”核对守恒。原始失败与修正通过报告均保留；新增 Python 回归覆盖跨执行期计数及丢失／重复物资拒绝。
- 首次 UI 自动化在菜单加载时误点只读预览，截图复核后已将该轮报告标为未通过，保留失败记录；修正工具等待准备并核对玩家 epoch 后重新验收。该记录不能作为返回通过证据。
