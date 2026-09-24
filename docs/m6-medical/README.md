# M6 医疗与复苏

> 当前状态：**M6 已完成实现及当前规模验收**（2 玩家／3 居民／1 完工仓台）。主题经用户选择；见 [开发计划](../DEVELOPMENT_PLAN.md)。

> 历史阶段记录：以下是 M6 当时的验收契约。当前规则已由 [M7 可重复据点防御](../m7-repeatable-defense/README.md) 替换：取消区块认领，医院以药材制医药，0 生命先倒地，死亡后回有效主星舰所在地重生；不再使用仓台消耗加工材料自救。

## 范围与状态契约

- 目标规模为正常入口 **2 玩家／3 居民／1 完工仓台**；不扩容、不增加新建筑或配方。
- 安全期（防御非 active）由当前殖民地所有者选择在线角色，在管理模式发起治疗或复苏。旁观者可接受医疗，不能主动消耗公共库存。所有者死亡后仍可使用管理面板，允许自救；所有者不在线时需要其返回后操作。
- 至少一个指定仓台已完工；仓台提供远程医疗服务，不要求死亡角色移动、不传送角色、不修改出生点或碰撞。医疗不占用生产订单。无完工仓台、无材料时仍可让居民继续回收／施工／加工；满血不扣料。
- 治疗：消耗 **1 加工材料**，存活且不足 100 生命的目标恢复 **50 生命**，最多 100。复苏：消耗 **1 加工材料**，仅限 0 生命的目标，恢复至 **50 生命**。战斗期间两者均拒绝，不提供战中复活或无敌时间。
- Go 唯一原子结算库存与生命，沿用 writer fence、活动身份、industry revision CAS、Journal 事务及命令收据。专服从准入身份获取 actor，目标必须在本 generation 活动；客户端不能提交费用、恢复量或生命。
- `industry` 保持 schema=1，新增可选 `medical_alloy_spent` 非负累计消耗字段，旧存档缺失按 0。沿用 `players` 保存生命和射击冷却。无独立医疗订单、无托管／退款窗口；成功则扣料和恢复同时提交，失败则均不改变。
- 守恒公式追加 **2 × medical_alloy_spent**，覆盖材料从生产库存转为医疗消耗；禁止重复结算。相同命令重试返回收据；相同旧 revision 的不同命令冲突，不因重复点击连续扣料。
- 进程重启、DB 重开、休眠／唤醒保留医疗消耗和生命；无离线治疗。提交结果不明确时沿用持久化重试及停服保护，不做客户端乐观回血。客户端与专服需配套升级（RPC 增加目标参数）。

## 验收案例

1. 正常入口完成回收、建造和生产后，防御受伤／死亡，等待战斗结束，通过管理按钮治疗／复苏，双端生命一致；复苏后能移动，离开返回和休眠恢复仍一致。
2. 满血、错误治疗类型、活动防御、缺料、未完工仓台、离线目标、旁观者、失活准入、旧 writer、过期 revision 拒绝且不扣料。
3. 并发相同命令只消费一次；成功命令重试、DB 重开重试与日志重放均一致；恢复量封顶，生产订单及其他玩家生命不变。
4. 旧档缺字段可继续运行；守恒计算包含累计医疗消耗，故意重复扣料／回血的错误样本能被相关测试发现。
5. Godot 检查目标选择、禁用原因、死亡时管理输入、复苏解除移动锁；Go/Python/GUT 与真实图形验收分别报告。

## 实现与使用

- 管理模式（按 **3**）向下滚动至“医疗与复苏”，在上方选择完工仓台、下方选择在线医疗对象；点击治疗或复苏。按钮标注费用与恢复量，禁用时说明危险、缺料、权限或满血原因。默认对象为自己，显示各角色生命和死亡状态。
- `server/go/internal/backend/industry.go` 实现原子扣料／恢复及累计消耗；`checkpoint.go` 对发起者和目标做活动准入校验。`medical_test.go` 覆盖旧档、拒绝不变性、封顶、8 并发重试、DB 重开及睡眠恢复。
- `scripts/network/lifecycle_session.gd` 增加 `heal`／`revive` 与明确 target；`industry_executor.gd` 保留医疗命令的客户端 revision，拒绝同一旧视图重复消费。沿用 `_request` 的同 command_id HTTP 重试，确认后更新双方生命与死亡锁。
- `scripts/network/industry_presentation.gd` 展示医疗对象、按钮和提示。名单使用独立副本排序，不能改变 `actor_ids` 与真实角色的一一映射；成员进出会更新选项。
- `tools/verify_construction_ui.py`、`verify_m5_ui.py` 的守恒口径计入累计医疗消耗，旧档默认 0；新增 `tools/verify_medical_ui.py` 复用正常入口与真实 OS 输入，诊断仅只读状态和控件坐标。

## 结果与限制

全量回归、Linux 专服构建与正常入口医疗／复苏／休眠恢复均通过；既有并行美术改动保留，结果对应实际合并工作区，不改写早期失败。

### 自动化与构建

基线提交 `e66d8ab2c4ac1ab9bf7b8f93a2f6df70642be5a8`，交付为工作区改动。未升级真实部署或写入真实存档。

| 检查 | 结果 | 本机证据 |
|---|---|---|
| Godot GUT 全量 | **104/104** | `.cache/m6-gut-release.log` |
| Python 全量 | **184/184** | `.cache/m6-python-final.log` |
| Go 非缓存全量 | 通过 | `.cache/m6-go.log` |
| Linux Go race 全量 | 通过 | `.cache/m6-go-race.log` |
| Linux 专服导出／镜像 | `bsc-block:m6-medical-final` 通过，含当前美术依赖 | `.cache/m6-block-build-final.log` |
| Linux Go 后端镜像 | `bsc-admission:m6-medical` 通过 | `.cache/m6-backend-build.log` |

新增 3 项 GUT 用例覆盖医疗 UI 权限／缺料／危险、复苏后权威移动解锁、保留原始 revision 与 command_id；名单原地更新覆盖纳入 UI 用例。新增 1 项 Python 覆盖医疗消费守恒及重复计账检测。Go 覆盖真实 HTTP 权限／活动目标、8 并发同命令、CAS、治疗封顶、原订单和射击冷却不变、同命令重试、日志重放、SQLite 重开与休眠恢复。

复现命令：

```powershell
& 'E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64_console.exe' --headless --path . -s addons/gut/gut_cmdln.gd -gdir=res://tests/godot -gexit
python -m unittest discover -s tests
cd server/go
go test -count=1 ./...
```


### 正常入口图形验收（2026-09-24）

最终复测沙箱 `20260924-163936-a925189c` 使用隔离空业务库、独立身份、Linux `bsc-block:m6-medical-final`／`bsc-admission:m6-medical`；两客户端从正常地图进入 `grid-v1/6029/2424`。Windows Forward+，实际客户区 922×614；所有玩法状态均由正常按钮与键鼠操作产生，无库存／生命预置或测试 RPC。完整源文件校验及镜像 ID 见 `.cache/m6-source-manifest.json`。

- 正常认领、登记 3 居民、分配回收，在 `(21,17)` 完成仓台并连续加工；为准确核对医疗费用，停工并等在途批次交付，得到 4 加工材料。
- 发起防御后未射击，两角色均按每次 10 伤害降至 0，敌机在第 90 个权威步撤退。满血和战斗期间医疗按钮禁用，死亡所有者仍可管理。
- 所有者自救 **0→50**，实际行动输入移动超过 0.5m，再治疗 **50→100**；选择在线旁观者复苏 **0→50**。库存 **4→3→2→1**，累计医疗消耗 **0→1→2→3**；双客户端一致，旁观者操作按钮只读。
- 过程中的每次只读领域采样均检查废料当量守恒；医疗消耗纳入总量，不把已消费材料当作丢失。
- 主证据目录 `.cache/m6-ui-acceptance/`，包含 `actions.json`、`checks.json`、各阶段 JSON 与真实截图；`server-before-sleep.log` 保存休眠前专服轨迹。`summary.json` **19/19 项通过**：两人正常离开后休眠，再从正常入口返回，生命 100／50、累计消费 3、库存加工材料 1、订单与防御状态保持一致，双端无脚本／运行错误。全程守恒废料当量 **187526**。
- 沙箱已收尾，身份与领域数据冷备保留在其目录，测试容器／网络／卷清理。最终冷备重放记录 `.cache/m6-replay-acceptance.json`，**415 个事件序号处重放一致**，生命 100／50、医疗累计消费 3 保持。

复现图形流程（先用 `tools.normal_entry_sandbox` 启动带 `--performance-probe` 的上述版本）：

```powershell
python -m tools.verify_medical_ui --runtime <隔离沙箱/runtime.json> --output <新的证据目录>
```

`--recovery-only` 只检验已完成医疗后的休眠返回，单独报告范围，不能替代完整正常入口验收。此脚本的原生下拉菜单选择沿用 922×614 客户区尺度；其它 DPI／分辨率需调整。未宣称 M6 已完成四人混合长测、Linux 图形、所有地形或所有窗口尺寸验收；现有四人容量结论仍属于 M5。生命仍为当前殖民地领域状态，未扩展为跨区块全局医疗或重复防御。

### 失败与修正

- 第二个沙箱 `20260924-162121-ef02eca6` 已通过自救、移动、治疗和只读权限，但验证器用发往主窗口的 Home/End 操作原生下拉菜单，选择失败，`.cache/m6-ui-final/summary.json` 保留失败。改为预留向下展开空间并发送原生鼠标输入，实际选择截图 `.cache/m6-picker-check-bottom/selected-other.png`。该沙箱额外的旁观者复苏／治疗不在主验证器动作记录中，仅作为双端采样及事件日志补充（`.cache/m6-medical-timeline.json`、`m6-medical-events.json`），不冒充完整自动验收。
- 同一沙箱后续单独完成休眠恢复，`.cache/m6-ui-recovery/summary.json` 通过；冷备日志重放 `.cache/m6-replay-recovery.json` 通过。完整正常入口复测使用新的空沙箱，结果另列。
- 一次 Python 定向命令误列了不存在的 `tests.test_runtime_metrics`（实际是 Godot 测试）；失败输出 `.cache/m6-python-targeted.log` 保留，正确的守恒定向测试与最终 Python 全量通过。

- HTTP 医疗长流程测试首次超过测试夹具的服务租约而被 `lease_expired` 拒绝；补齐 heartbeat 和 field save 后通过，未放宽生产租约。
- GUT 复苏移动夹具首次错误地将 `ArenaActor` 放入要求 `BlockActor` 的数组，改用实际联机角色类型；失败日志 `.cache/m6-gut-targeted.log`，后续全量见最终记录。
- 首次真实双客户端加入发现医疗目标列表引用了活动 `actor_ids`：排序会改变角色身份映射，原地加入还导致列表越界。改为复制名单排序，增加原数组顺序不变、原地加入／退出的测试。失败沙箱 `20260924-161710-1a1b9a85`、`.cache/m6-ui/` 与 `.cache/m6-sandbox.log` 保留；不能用后续成功覆盖。
