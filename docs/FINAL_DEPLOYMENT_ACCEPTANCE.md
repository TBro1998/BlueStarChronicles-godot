# 当前版本部署收尾验收（2026-09-20）

## 已部署版本

业务镜像构建输入提交：`b01b76e0b28eb5f4ec9a244d9127bc7b6161f075`。

执行 `tools.prepare_docker`，构建 `bsc-admission:go-migration` 与
`bsc-scheduler:go-migration`，经 `tools.migrate_go_backend --apply` 停写、备份、
校验历史日志后替换准入和调度服务。未删除卷，未替换身份和世界数据服务。

## 本机结果

| 验收 | 结果 | 证据 |
|---|---|---|
| Go 镜像部署、无 Python 运行时、历史日志校验 | 通过 | `.cache/go-migration/20260920-110615-897cf42d/summary.json` |
| 真实 Nakama 准入 | 17 项通过 | `.cache/block-network/admission-live.json` |
| 双区块客户端、端口/代次隔离、跨块凭据拒绝 | 4 项通过 | `.cache/multiblock-verification/20260920-110656-1367e0a2/summary.json` |
| Godot 现场结算、杀进程、数据库重开恢复及 HTTP 中断停机 | 通过 | `.cache/field-authority/20260920-110723-c23121cf/summary.json` |
| 多区块栈休眠唤醒 | 5 项通过 | `.cache/sleep-verification/20260920-110936-965a7c36/summary.json` |
| 诊断与部署工具单测 | 12 项通过 | `.cache/final-deployment-tool-tests.log` |
| 固定 Linux Go 镜像移除 Python 后 race / vet / 无 CGO 构建 | 通过 | `.cache/final-no-python-go.log` |
| 已部署准入/调度 Go 应用 SIGKILL 后 Docker 自动恢复 | 两服务通过 | `.cache/final-deployed-go-crash.json` |

休眠脚本现在使用当前多区块路由、动态容器和对应 SQLite 文件；启动前检查所有
区块的活动会话，不切回旧单区块部署。运行方式：

```sh
python -m tools.verify_sleep --godot /path/to/godot --block grid-v1/6029/2424
```

验证范围为在线玩家与有效票据阻止休眠、最终快照并显式停容器、控制服务重启不唤醒、
16 个并发唤醒请求产生一个新分配、同身份恢复已提交位置。
**不代表在线居民可视化和完整居民活动/休眠交接已经完成。**

## 远端 CI

原提交的 [运行 35485641316](https://github.com/TBro1998/BlueStarChronicles/actions/runs/35485641316)
中 Go 测试/race/vet/构建步骤成功，但 Python 部署契约因干净检出缺少 Nakama SDK 失败。
原 workflow 未显式排除 Python，不能将其作为无 Python 环境证明。

修复将无 Python Go 验收隔离到固定摘要的 Linux 构建容器，并在另一个 job
安装固定提交的 Nakama SDK 与已校验摘要的 netfox 发行包后运行部署工具测试。
CI 的 Nakama 依赖安装不覆盖本机 SDK，也不改变已部署的业务镜像。
修复提交 `b3b2d0c` 已推送到 `fix/final-deployment-ci`，
[远端运行 35496341202](https://github.com/TBro1998/BlueStarChronicles/actions/runs/35496341202)
的 `go-without-python` 和 `deployment-tools` 两个 job 均成功。
远端证据归档于 `.cache/final-remote-ci.json` 与 `.cache/final-remote-ci-jobs.json`。
第一阶段验收完成；第二阶段在线居民闭环、第三阶段居民活动/休眠交接和容量测试仍待实现及独立验收。
