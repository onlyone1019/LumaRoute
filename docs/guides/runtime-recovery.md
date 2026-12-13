# 配置提交与运行恢复维护指南

适用于 0.2.0。界面入口保留在 `Sources/LumaRoute/Stores/AppStore.swift`。所有写操作需要遵循同一个约定，只有持久化成功后才对外确认新配置。

## 责任边界

| 类型 | 持有的状态和操作 |
| --- | --- |
| AppStore | 用户操作入口、可观察界面状态、通知、前台操作任务和忙碌标志 |
| ConfigurationCoordinator | 配置修订号、已运行输入、单次撤销点、待提交元数据、完整重载与规则快速更新 |
| RuntimeCoordinator | 启动、关闭、服务安装与重连、内核及 GEO 版本切换、运行阶段 |
| NetworkRecoveryCoordinator | 网络路径、睡眠代次、待处理清理、重试快照、合并唤醒和切网 |
| SubscriptionManager | 订阅内容、组合成员、后台刷新任务及正在更新的订阅集合 |
| PreferenceCoordinator | 模式、选点、自动策略、代理快速开关及登录启动偏好 |
| RuntimeMonitor | 心跳、流量与日志流代次、连接进程缓存、节点和规则刷新 |
| LatencyTestManager | 测速批次和结果合并。每批并发上限 16，节点历史最多 10 个样本 |
| RuntimeData | 高频页面数据单独观察。日志每 150 毫秒合并，最多保留 2,000 条 |

协调器在 MainActor 上管理状态，以调用参数访问同一个 AppStore 和运行依赖。LocalStore 的异步接口负责串行 I/O，CoreRunner 负责生成、验证与运行，Helper 保留独立校验。增加测试宿主时使用 `script/store_build.py` 或枚举全部 Stores 源文件，并显式选择模拟 Helper。

## 添加配置操作

1. 服务授权嵌套在前台操作中时，只有取得执行权的一层可以释放 busy。前台操作通过 `perform` 取得执行权。后台下载先保留订阅标识和来源，下载结束再调用 `waitForSubscriptionCommit`。该方法返回时已占用 busy，必须在所有返回路径释放，随后重新检查源、订阅和配置代次。
2. 保存数据库值副本，使用 `ConfigurationRequest` 描述候选输入。指定 `waitsForCommit: true` 或 `persistNodeSources: false` 时，调用方负责在同一笔 SQLite 事务中提交返回的 `nodeSources` 和业务数据。通过 `saveSettingsAsync` 保存设置时也要传入缓存变更。
3. `install` 在修改内核前校验候选，冻结原配置内容、规则快照、策略及现场选点。提交成功调用 `confirm` 发布数据库、组顺序、节点身份及端点。准备工作过期时丢弃结果。规则、模式、系统代理和节点选择保留各自的快速路径。
4. 失败时调用 `rollback` 并传播错误。尚未生效或内核已自行回滚的操作不重复重载。已生效的候选用原快照恢复，通过控制接口核对选点和模式。恢复任务不继承外层下载取消。不得忽略恢复错误。
5. 无法确认时清除就绪状态，保留脱敏后的两次错误，停止本机内核或请求 Helper 停止并清理接管。Helper 只恢复自己持有的设置。清理失败保留所有权及重试记录。快速选点保存后同步更新恢复快照。服务安装后使用候选端口验证节点和版本，验证或保存失败同样执行补偿。自动恢复间隔为 1、3、6 秒，实际执行受心跳调度影响。耗尽后仍可清理网络，新的网络事件或「重新检查」可启动下一轮。异常恢复保持 TUN 和系统代理关闭，正常首次启动按启动设置执行。

## 首次启动与延迟授权

首次启动没有可回放的旧快照。内核确认运行后，选点恢复、节点缓存写入和最终提交都可能失败。此时清理已启动的内核，将当前重试标为 `interrupted` 并清除接管开关。只有尚未启动的普通故障可以继续按原接管设置重试。启动重试过程中保留已经消耗的次数。

等待管理员批准期间只记录本次操作涉及的 TUN 或系统代理开关。授权完成时基于最新设置合并，校验控制接口后再提交。超时、重试耗尽、运行中断和成功恢复备份都会清除待处理请求。备份恢复前的旧请求不能再次开启共享。

启动未完成时，`perform` 拒绝业务写入。需要独立读取本机数据的预览任务通过 `initializedStore()` 获取已初始化的存储。错误修复后可在概览重新检查。

`Tests/Fixtures/RuntimeFailureChecks.swift` 使用本地只读数据库，插入需要删除的过期缓存行以确保真实写入。分别验证服务首次应用和启动重试，另覆盖延迟批准、审批失效、恢复备份与物理损坏库。

## 复现与验收

使用已构建的原生 arm64 Release 产品，工作目录放在本次任务的独立子目录。测试脚本只使用合成配置、回环地址和隔离数据库。

```sh
p=.build/arm64/arm64-apple-macosx/release
core=dist/arm64/LumaRoute.app/Contents/Resources/mihomo
out=work/runtime-validation
python3 -B script/check_store_scenarios.py --case rollback --products "$p" --core "$core" --output "$out/transactions"
python3 -B script/check_runtime_stability.py --products "$p" --core "$core" --output "$out/stability"
python3 -B script/check_stream_recovery.py --products "$p"
python3 -B script/check_stream_recovery.py --products "$p" --preparation-check
python3 -B script/check_apply_recovery.py --products "$p"
python3 -B script/check_live_rules.py --products "$p" --output "$out/navigation" --extended --rows 6000
python3 -B script/check_store_scenarios.py --case bench --products "$p" --core "$core" --output "$out/bench"
python3 -B script/check_store_scenarios.py --case desktop --products "$p" --core "$core" --output "$out/desktop"
python3 -B script/check_store_scenarios.py --case soak --seconds 28800 --products "$p" --core "$core" --output "$out/soak"
```

`bench` 进行 10 次独立进程启动并测量节点与连接处理。`desktop` 使用相同的隔离数据，加载实际 RootView 和菜单栏控制器，记录从启动进程到内核可用、首帧可绘制的时间。`soak` 使用隐藏的菜单栏控制器，每 10 秒读取进程 RSS、CPU 和内核健康状态。模拟 Helper 与测试宿主同进程，不会安装或调用用户的特权服务。实际系统接管需在专用测试机验收。
