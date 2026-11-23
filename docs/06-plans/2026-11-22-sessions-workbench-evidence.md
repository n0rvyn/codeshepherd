# Sessions 工作台验收对照

本轮需求来自当前目标。[NotebookLM 原文](../Discussion_with_NotebookLM.md)、[平台开发指南](2026-11-19-platform-dev-guide.md)和[上轮交接](HANDOFF-2026-11-20-1405.md)保留提案、产品决定和历史证据。下表标明证据适用的版本和场景。导航改动后的验收单独记录。

| NotebookLM 原文位置 | 当前产品入口或行为 | 验证证据 | 剩余差距 |
| --- | --- | --- | --- |
| [第 37–48、56–67 行 · 主导航、状态列表、检查器](../Discussion_with_NotebookLM.md#L37) | Observability → Sessions 默认打开，任务在 Browse Sessions 中。Workflow 右侧有 Inspector。 | **当前源码** · [WorkView](../../AgentTracter/WorkView.swift)、[Workspace](../../AgentTracter/Workspace.swift) | 默认界面的待处理和失败定位、任务摘要及三会话实测待补。 |
| [第 32、48、53 行 · 层级 Trace、实时状态、钻取](../Discussion_with_NotebookLM.md#L48) | Observability → Insights → Trace。精确项关联可返回 Sessions 的 Activity。 | **历史真实运行** · [Phase 1](2026-11-19-platform-dev-guide.md#phase-1-observability-and-shared-navigation)、[精确项验收](2026-11-19-platform-dev-guide.md#completion-audit) | 从选中任务进入自身 Trace 待补。无精确活动关联时仅提供会话入口。 |
| [第 4、32、48 行 · 耗时、p50/p95/p99、延迟热力图](../Discussion_with_NotebookLM.md#L48) | Observability → Insights → Latency → Histogram / Heatmap。按模型、工具和兼容桶展示。 | **历史真实 App Server + 测试数据** · [指标实测和热力图](2026-11-19-platform-dev-guide.md#progress-evidence) | 当前导航回归待验。发行版仅能分位统计实收样本。 |
| [第 4、32、48、53 行 · 首包、出字速度、请求错误率](../Discussion_with_NotebookLM.md#L53) | Insights 读取已上报时序和结果，独立标识无观测与零。 | **平台能力缺口** · [信号来源和限制](../signals.md) | 按已安装发布者实际字段呈现，不新增指标插点。首包观察不能替代出字速度。 |
| [第 32、48、53 行 · RAG、数据源、Top K、维度](../Discussion_with_NotebookLM.md#L32) | Trace 里选检索或嵌入 Span，显示其自身属性。 | **历史测试数据** · [独立接收和重开](2026-11-19-platform-dev-guide.md#completion-audit) | 测试使用独立生产者。生产检索服务需上报对应字段。 |
| [第 22、32、48、53 行 · 循环检测、手动中断、错误和结束原因](../Discussion_with_NotebookLM.md#L32) | FinOps → Rules；Workflow → Stop；Trace Inspector 显示上报的结束原因。 | **历史真实运行** · [Phase 2](2026-11-19-platform-dev-guide.md#phase-2-finops-and-execution-policies)、[接收证据](../signals.md) | 规则触发进入 Needs you，目标须尊重规则记录的身份。失败任务跳转待补。工具或推理计数受导出能力限制。 |
| [第 27、32、48、53 行 · Token、模态、推理和缓存](../Discussion_with_NotebookLM.md#L32) | FinOps → Usage source、Modality、Prompt Cache；会话标题目前显示有上报的总量。 | **历史测试数据** · [FinOps 验收](2026-11-19-platform-dev-guide.md#phase-2-finops-and-execution-policies)、[Token 信号](../signals.md) | 任务自己的用量入口和未知状态待补。缓存和推理属于子集，来源各自保留。 |
| [第 22、32、48、53 行 · 成本分账、估算、导出、实际收费](../Discussion_with_NotebookLM.md#L48) | FinOps → 分组、时间范围、价格、CSV、Reported Costs。 | **历史真实来源 + 测试数据** · [价格、报表及堆叠费用](2026-11-19-platform-dev-guide.md#phase-2-finops-and-execution-policies) | 当前导航回归待验。估算与导入的提供方费用各自保留，缓存图依据上报读写量。 |
| [第 22、32、48、53 行 · 额度、速率、降级](../Discussion_with_NotebookLM.md#L48) | FinOps → Rules；默认 Alert only，可对支持的会话授权 Stop 或模型切换。 | **历史真实运行** · [精确 turn、60 秒及外部附加](2026-11-19-platform-dev-guide.md#phase-2-finops-and-execution-policies) | **平台能力缺口** · [逐响应计费证据](2026-11-19-platform-dev-guide.md#completion-audit)显示服务模型和响应费用无法严格配对。规则入口迁移验收待补。 |
| [第 22、27、32、48、53、87 行 · 快照、版本、字段血缘](../Discussion_with_NotebookLM.md#L48) | Security → Source Evidence → List / Graph，突出显示确认的读操作和版本片段。 | **历史真实运行 + 测试数据** · [Phase 3](2026-11-19-platform-dev-guide.md#phase-3-security-provenance-and-audit)、[上轮签名窗口](HANDOFF-2026-11-20-1405.md#2-verified-behavior) | 由所选任务进入其证据待补。字段关联是已审核证据，必须保留来源和摘要核验。 |
| [第 22、27、32、53 行 · 身份委托、合规证明](../Discussion_with_NotebookLM.md#L53) | Security → Audit，记录 App Server 送来的授权类别与已提交的授予期限。 | **历史真实运行 + 平台能力缺口** · [审计范围](2026-11-19-platform-dev-guide.md#phase-3-security-provenance-and-audit) | OAuth 委托和监管合规依赖外部真实凭证上下文与流程，当前证据覆盖经过验证的动作和来源。 |
| [第 22、27、32、48、53 行 · 工具定义漂移](../Discussion_with_NotebookLM.md#L48) | Security → MCP Tool Integrity，保存审核批准的工具摘要基线并比较。 | **历史真实运行** · [目录比较和范围](2026-11-19-platform-dev-guide.md#phase-3-security-provenance-and-audit) | 当前导航回归待验。目录指纹证明检查点的差异，实时的第三方策略执行需运行时支持。 |
| [第 27、32、48、53、87 行 · 脱敏、筛选和工具入参](../Discussion_with_NotebookLM.md#L48) | Security → Audit，支持敏感数据类别筛选，保留同一收据时间线。 | **历史测试数据** · [四类输入与 SQLite 回读](2026-11-19-platform-dev-guide.md#completion-audit) | 当前导航回归待验。原始工具参数、系统提示和回答仍按现有持久化许可处理。 |
| [第 12、27、32、48、53 行 · Eval 遥测与精准绑定](../Discussion_with_NotebookLM.md#L48) | Evaluation → Scores 和 Trace Inspector，按已确认响应或 Span 关联。 | **历史测试数据 + App Server 回读** · [Phase 4](2026-11-19-platform-dev-guide.md#phase-4-evaluation-and-dataset-regression) | 当前导航回归待验。生产评分和精确生成身份依赖评分生产者。 |
| [第 22、27、32、48、53、87 行 · 四类测试集、Trace Extractor、CI](../Discussion_with_NotebookLM.md#L48) | Evaluation → Trace Extractor / Datasets / Graders；版本化案例及 CLI 回归。 | **历史真实运行 + 测试数据** · [提取、导出、回归与模型判分](2026-11-19-platform-dev-guide.md#phase-4-evaluation-and-dataset-regression) | 当前导航回归待验。生产内容只保存逐条确认的脱敏最终回复。外部生产 Judge 的调用另行授权。 |
| [第 10、32、48、53 行 · 子 Agent 交接和拓扑](../Discussion_with_NotebookLM.md#L48) | Multi-Agent → Topology；Sessions → Workflow 已按子 Agent 分道。 | **历史真实 App Server 重放** · [交接回读](2026-11-19-platform-dev-guide.md#phase-5-multi-agent-orchestration-and-scheduling) | 任务摘要与原交接检查器的直达待补。没有已报告接收者的事件保留原样。 |
| [第 10、32、48、53、84–87 行 · MCP、A2A、TRACEPARENT](../Discussion_with_NotebookLM.md#L53) | Insights → Check Propagation，查看已验证客户端和对端 Span。 | **历史测试数据** · [真实双进程、本地测试对端及缺边对照](2026-11-19-platform-dev-guide.md#phase-5-multi-agent-orchestration-and-scheduling) | 生产对端的传播要在该对端验证。只有标准属性名时保持未知。 |
| [第 22、27、32、48、53、87 行 · 审批、拒绝和继续](../Discussion_with_NotebookLM.md#L48) | Needs you → Multi-Agent → Approvals。支持原请求回复及审计，系统通知按收据打开同一请求或已解决记录。 | **历史真实 App Server + 模拟通知** · [审批](2026-11-19-platform-dev-guide.md#phase-3-security-provenance-and-audit)、[交接](HANDOFF-2026-11-20-1405.md#5-remaining-acceptance) | 三会话同屏、一次到场和审批后仍可查看原任务待补。用户本轮选择保留模拟通知验收。 |
| [第 19、32、48 行 · 调度、依赖、补跑语义](../Discussion_with_NotebookLM.md#L19) | Multi-Agent → Runs / Schedules / Workflows。既有一次性、每日、恢复与跳过错过的任务语义。 | **历史真实 App Server + 模拟唤醒** · [调度证据](2026-11-19-platform-dev-guide.md#phase-5-multi-agent-orchestration-and-scheduling) | 当前导航回归待验。用户本轮选择保留模拟睡眠／唤醒验收。 |
| [第 37、53 行 · 注册、配置、生命周期](../Discussion_with_NotebookLM.md#L53) | Agent Configuration → Session Runtime / MCP Servers；Runs → Templates 含版本化 Prompt、系统消息、模型与后备策略。 | **历史真实运行** · [Phase 6](2026-11-19-platform-dev-guide.md#phase-6-agent-configuration-and-lifecycle) | 当前导航回归待验。只编辑受支持范围，继续保存运行时回读。 |
| [第 4、10–12、53、84–87 行 · 协议与内容来源](../Discussion_with_NotebookLM.md#L53) | App Server JSON-RPC 控制 Codex。OTLP 供 Insights 和 FinOps 观察。 | **当前协议** · [信号表](../signals.md)；[安装版 schema](../../.build/sessions-workbench/schema/) | **平台能力缺口** · “原生全部上报”超出已观察结果。Claude Code 的本机 CLI 与 Agent SDK 是独立来源，工作台当前未接入。 |
| [第 59–85、87、95–108 行 · 原生界面、存储、接收和渲染](../Discussion_with_NotebookLM.md#L59) | SwiftUI / AppKit；SQLite WAL / FTS5；已认证 HTTP 和 gRPC；Workflow 保留全部可选历史。 | **历史真实运行 + 压测** · [性能基线](../performance.md)、[架构验收](2026-11-19-platform-dev-guide.md#shared-capability-and-architecture-acceptance) | **已批准延期** · Metal、GRDB、120 Hz。Intel 批量参数、固定环大小、热阈值与 Apple silicon 适配仍属提案，按实际负载校验。 |
| [第 87、95–119 行 · Universal、快捷键、状态菜单、系统通知](../Discussion_with_NotebookLM.md#L87) | 菜单栏状态、Command-K、可选全局快捷键、可选审批提醒、双架构包。 | **历史签名 Intel 运行** · [交接](HANDOFF-2026-11-20-1405.md#2-verified-behavior)、[性能和签名](../performance.md) | 当前源码完整测试、Intel 门禁和包产物待验。Apple silicon 实机待验。 |

## 入口回归清单

| 入口 | 需要重走的操作 | 当前轮结果 |
| --- | --- | --- |
| Sessions，Browse Sessions，Command-K | 搜索、Load more、原有历史、选中任务、New Session、Resume、Fork、Steer、Stop、Changes、Review | 待验 |
| Needs you，Multi-Agent → Approvals，通知收据 | 原审批、原问题、回复待确认、服务端解决、已解决审计、规则原步骤 | 待验 |
| Observability → Insights | 指标、Latency、Trace 钻取、返回会话活动、Local Collector、Check Propagation | 待验 |
| Multi-Agent | Runs、Templates、Schedules、Workflows、Topology 和原记录交叉跳转 | 待验 |
| FinOps | Usage source、归属、价格、CSV、Reported Costs、规则配置与日志 | 待验 |
| Security | Audit 类别、Source Evidence 图与列表、MCP Tool Integrity | 待验 |
| Evaluation | Scores、Trace Extractor、Datasets、Grader 记录 | 待验 |
| Agent Configuration，系统菜单 | Session Runtime、MCP Servers、现有快捷键、Help、Settings | 待验 |

支持入口随导航回归检查。当前源码里 **AgentTracter Help** 打开 Agent Configuration 的 Project Setup，系统菜单提供应用 About，Settings 已有 Workflow、Shortcuts 和 Notifications。[应用菜单源码](../../AgentTracter/AgentTracterApp.swift) · [历史支持记录](2026-11-19-platform-dev-guide.md#completion-audit)。公开反馈邮箱、商店 ID、更多作品目标的实际配置尚无本项目证据。
