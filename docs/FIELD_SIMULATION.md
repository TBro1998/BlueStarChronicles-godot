# 现场居民最小闭环

本阶段提供独立本地场景 `scenes/simulation/field_simulation.tscn`，以及实际区块世界中的居民实验入口。不调用 Python 主服务经济接口，避免现场和抽象生产重复结算。另有独立的可选 [权威专服执行与持久化](FIELD_AUTHORITY.md) 入口；它不改变本文地图实验的本地性质。

## 真实区块现场入口

1. 从默认地图进入所选区块，等待地形与碰撞准备完成。
2. 飞到平缓、干燥的陆地附近，点击 **在附近启动居民实验**。
3. 点击 **观察居民** 可切换飞行视角靠近居民；**居民实验：生成袭击者** 在仓库处生成敌人。
4. 点击 **停止居民实验** 清理实体及本地实验库存，然后可在新位置重启。离开区块也会随场景销毁。

`FieldTerrainNavigation` 使用真实 `WorldSamples` 水体/覆盖分类和 `GeographicTerrain` CPU 高度场建立 33×33、2 米间距的局部四方向网格（中心跨度 64 米）。保守排除水域及湿地、岸边 1 米内、超过 30° 的坡面和高度场有效边界之外；对每格周边以 0.5 米间隔检查走廊，选择与资源点连通的仓库。居民速度为 4 米/秒。

`FieldTerrainSite` 在物理步内使用真实地形射线检查生成点和每次移动落点，额外检查碰撞法线与高度变化。碰撞缺失则等待，模型也不会投影到不存在的地面。图形表现从碰撞落点获取高度，水平位置仍只有 GECS 组件一个权威来源。

这是局部静态地形导航，不是 NavigationAgent3D 导航网格，也不代表全区块任意路径。实际区块模式关闭实验场景 x=16 的模拟区块交接，避免把网格索引当成真实区块边界。仍使用独立实验库存，明确不记入在线经济。

### 真实地形验证

```powershell
# 六项地形/碰撞测试，包括内置上海真实样本
& "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_field_terrain.gd -gexit

# 必须有图形设备：完整区块加载、Terrain3D、交付、战斗、停止与重启
& "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --path . -s tools/verify_field_terrain.gd
```

Windows / Godot 4.7.2 / D3D12 实测通过：交付至少 1、击杀至少 1、物资总账保持 12、无模拟区块迁移。验证截图输出到 `.cache/field-terrain.png`。headless 测试使用实际高度场物理碰撞及真实上海地理输入；不能替代 Terrain3D 图形运行检查。

## 启动

```powershell
& "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --path . scenes/simulation/field_simulation.tscn
```

场景使用 **Phantom Camera 第三人称透视视角**，跟随金色胶囊玩家；相机通过插件内置 SpringArm 做遮挡避让。玩家使用 CharacterBody3D，地面和墙体有物理碰撞；离开平台掉落后会回到出生点。此角色是本地演示观察角色，不接管居民 AI 或在线身份。

- WASD：按相机朝向移动；Shift：奔跑；空格：跳跃。
- 按住鼠标右键并移动：环绕视角；松开右键或按 Esc：释放鼠标，操作实验按钮。
- 鼠标滚轮：调整镜头距离（2–9 米）。

场景自动生成三个居民，从左侧资源点取料，绕过墙体，跨越 x=16 的区块边界，将物资交付右侧仓库。按钮可生成袭击者、补货、暂停目标区块接收及重新开始。居民头顶显示生命、行为、携带量及所属区块。

## 已实现

- GECS Component 保存居民身份、世界位置、区块归属、生命、阵营、物资、预订和路径；GECS System 在唯一物理步入口驱动规则。
- LimboAI LimboHSM 使用 Work/Fight/Dead 状态，手动更新；行为回调调用领域方法，不持有另一本库存账。
- Godot AStarGrid2D 四方向绕障寻路；不可达时等待，不瞬移、不远程交货。
- 资源预订互斥、取料与交付；遇敌释放未领取预订，已携带货物保留；战斗结束恢复工作。
- 敌我目标查询、近战距离和网格邻接校验、攻击冷却、伤害及死亡。死亡携带物资计入 dropped，防止重复记账。
- 同进程两个相邻逻辑区块原子更新成员索引；实体、LimboAI 状态机、路径及货物不销毁重建，世界坐标连续；目标区块未就绪时边界等待。
- 非权威模式不推进规则或生成单位。

## 验证

第三人称回归测试：

```powershell
& "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_field_player.gd -gexit
```

居民规则回归测试：

```powershell
& "E:/Godot_v4.7.2/Godot_v4.7.2-stable_win64.exe" --headless --path . -s addons/gut/gut_cmdln.gd -gtest=res://tests/godot/test_field_simulation.gd -gexit
```

7 项测试涵盖搬运绕障及守恒、多人抢料、目标区块未就绪与恢复、组件及状态机身份保持、战斗中断恢复、死亡结算、不可达目标与非权威执行保护。使用已安装的 Godot 4.7.2、GECS 和 LimboAI 原生扩展验证 Windows headless；没有重新认定插件版本锁定、Linux 导出或容量验收。

## 边界

这是现场算法和插件集成的最小可玩验证，不是正式在线玩法完成声明。

- 没有跨专服网络重连、转移票据、持久化事务、幂等重试、故障恢复或跨服资产所有权交接。
- 已接入实际区块地形的局部网格与碰撞检查；尚无全区块路径、NavigationAgent3D、建筑碰撞体避障或动态地形重建。最大坡度和水面约束是采样近似，不是连续几何形式化保证。
- 网格中单位可以相互穿过；没有群体避障。独立场景用方块、真实区块用胶囊表现居民，没有动画资源。
- dropped 是死亡物资账目，尚无可再次拾取的地面物品实体。死亡实体保留供检查。
- 地图实验仍不接管 Python 经济；可选专服搬运执行权与存档恢复见 [现场权威与持久化](FIELD_AUTHORITY.md)。没有居民 netfox 投影、完整休眠交接、完整需求或多类型工作系统。
- 不包含母舰和地形修改。
