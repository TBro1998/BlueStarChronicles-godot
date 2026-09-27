# 砍树与收割

正式入口：地图选区 → 部署星舰／进入区块 → `1 行动`。只读地形预览不处理采集命令。

- 靠近树木至 4 米内，按 `G` 砍伐最近的树。累计三次后留下树桩，最后一击玩家的自有库存增加 3 木材。
- 靠近地表农作物至 4 米内，按 `H` 收割最近的一株，获得 1 小麦，作物消失。
- 两种操作共享一秒服务器时间冷却；按键一次操作一次，长按不会自动重复。
- 行动面板显示操作键、木材／小麦库存、最近目标的砍伐进度及服务器反馈；管理面板也显示木材。
- 采集需要存活角色及有效星舰／据点。服务器重新确认资源身份、距离和视线，无法隔墙或远程采集。
- 树木、作物由真实地表覆盖生成：林地树木较多，农田有作物；水下、陡坡与废墟占地不生成可采集植被。

## 状态与联机

资源使用 `类型:地块X:地块Z:候选编号` 稳定标识，与现有植被随机种子兼容。`resources.harvested` 记录累计命中次数，进入权威行业事务与 PostgreSQL 事件存档；多个玩家共享资源消耗，已耗尽资源不重复产出。离开渲染范围再回来时，新的植被实例会应用已确认状态。

首版不自动再生、不消耗工具耐久、不生成地面掉落；木材先存入自有库存，尚未新增消耗木材的配方。已有农田建筑的定时生产不受影响，`H` 收割的是地表植被作物。

## 验证

Godot GUT（植被 MultiMesh 断言需要真实渲染后端，不能使用 headless dummy renderer）：

```sh
godot --path . --rendering-method gl_compatibility --script addons/gut/gut_cmdln.gd \
  -gtest=res://tests/godot/test_harvesting.gd,res://tests/godot/test_top_down_modes.gd,res://tests/godot/test_industry.gd -gexit
```

后端数据库准备见 `server/go/README.md`，设置独立测试数据库后：

```sh
cd server/go
go test ./internal/backend -run 'Test(Harvest|Ruin)' -count=1
```

覆盖：三击结算、冷却、防重复采集、存活和资产权限、距离和遮挡拒绝、生成位置一致性、作物消失、树桩重载、存档重放和重试幂等、拒绝无关库存及资源篡改。
