# CodeShepherd Insights 设计定稿

**设计决定**　Overview 按「现在需要我处理什么」「什么在反复失败」「等待集中在哪」排版。以用户可采取的下一步为排序依据。Explore 按问题组织指标和已有页面入口。对我这样的多会话用户，最想在开页五秒内决定先处理哪一条，第二步才查影响范围和原因。

这里的「用户级」指当前 CodeShepherd 能读到的已保存和已观测会话。它不是登录账号跨设备的全量统计，也不代表所有 Codex、Claude 或 OpenTelemetry 生产者的统一覆盖。基于本地代码、原生截图和竞品官方文档核对。竞品部分未做付费账号实测，文档中描述的资格与覆盖仍适用。

样稿：[可点击 HTML](../.build/insights-design/Insights.html) · [Overview](../.build/insights-design/Overview.png) · [证据弹层](../.build/insights-design/Evidence.png) · [当前已运行的真实样本](../.build/sessions-step-5/Insights.png)

## 1. 指标清单与分组

「已出现在产品」包含其他模块。右列区分已在用户级聚合、可从现有记录计算、以及仍需新证据的指标。

| 问题域 | 单会话和原始记录 | 用户级现状及可扩展指标 |
|---|---|---|
| **工作量与活动** | 会话状态、根会话与子 agent、已观测回合和消息、文件变更条目、交接、活跃回合计划步骤完成数。 | **可算**：按项目、运行时和日期去重的活跃根会话、回合数、使用工具的会话占比、有完整区间时的并发峰值。文件变更条目可重复，不能当作独立文件数、LOC 或交付数。 |
| **需要人介入** | 审批/问答原始请求与决策，发起、关闭及关闭依据。连接中可显示当前积压。Security 区分本地提交、服务端解决、随回合关闭、断开等阶段。 | **已有**：连接中开放的命令、文件、权限审批，按开始时间排列。**可算**：实时年龄、待回答数和类型、服务端确认关闭的分布、随回合关闭占比。若要叫「人类响应耗时」，仍须明确确认是人的决定。 |
| **可靠性与恢复** | 命令退出码、工具/MCP/Hook 和回合失败、可靠范围内的恢复对。同线程、同回合、同命令、失败结束后才开始的退出码 0 调用，可认作一次观察到的后续成功。 | **已有**：相同签名在 ≥2 个根会话出现，列受影响会话与发生次数。可点工具、Hook 或有错误的回合。**可算**：同范围分母下的失败率、近期新出现的签名、已确认恢复占比。失败率分母只用已分类调用，恢复率分母须有完整观察窗口；故障签名不能证明根因。 |
| **耗时与协调** | Agent 的回合时长并集、工具时长并集、确认关闭的审批等待；最长已完成主 agent 回合及占比；单回合总时长、回合内工具区间并集、剩余未归类时间；单工具耗时、Hook、交接与明确目标的等待。 | **已有**：按本地完成日累加已记录审批和子 agent 等待。**可算**：有测量的样本数、等待中位数和尾部、按项目/工具的集中度，条件满足时计算同会话覆盖并集。相互重叠的等待可以同时发生，累计值不可解释为墙钟损失。 |
| **用量、花费与资源** | 来源已报告的会话 token 总量和明细。Run History 可将严格匹配的回合遥测与会话级用量并列。托管 Codex 进程可见 CPU、RSS 和进程信息。 | **已有，在 FinOps/Telemetry**：Codex 与 OTLP 分源统计、输入/缓存/输出/推理及可用模态、版本化价格估算和独立 API Charges、缓存覆盖；按模型、项目标签、agent、日期等维度查看。连接中的 60 秒 token 增量是观察下界。CPU/RSS 是托管进程即时值，子进程 RSS 会重复计共享页。按项目筛选须按真实来源归属，不能直接合并两套项目名、账单或使用量。 |
| **输出、验证与风险** | 精确匹配的请求、最终回复、部分可识别的 XCTest/窗口验证证据、已登记的来源及输出字段关系。Evaluation 保存测量和实验。Security 有本地收据、能力类别及 MCP 完整性状态。规则记录命中和处理结果。 | **已有，分别在 Evaluation、Security、Runs 等**：评估结果、规则模式及测量、测试证据、批准收据与结果。**可算**：仅在同一评估定义、版本及可观测覆盖内对比分数；统计有验证证据的会话。全项目测试通过率、代码质量、成功交付、真实节省时间都需要独立的可验证来源。 |
| **高级遥测与覆盖** | 可归属的 trace/span、阶段时长、失败 span、检索调用与 top-k、嵌入维度、生成结束原因和 MCP/A2A 链路。相符的线程、回合、item 标识可以直接打开原始记录。 | **已有，在 Exported telemetry**：加权均值、API/工具/MCP/Hook 结局、兼容直方图的 p50/p95/p99 桶、首 token/首 item/首 chunk、每 token 解码时间、检索延迟。**可算**：逐来源展示覆盖，拆分首响应与生成尾部。上下文窗口字段值得验证，单个样本无法推导历史峰值，累计 token 也不能当上下文已用量。 |

本地依据：[信号与覆盖](../docs/signals.md)、[会话标题、进度与工具摘要](../CodeShepherd/WorkView.swift)、[时长并集、最长回合、恢复与原始证据](../CodeShepherd/Workspace.swift)、[聚合和审批关闭逻辑](../CodeShepherd/InsightsView.swift)、[FinOps 归属和分组](../CodeShepherd/FinOpsReport.swift)、[规则与命中](../CodeShepherd/ExecutionRules.swift)。

### 必须先修正的两个测量边界

1. 当前历史筛选先按日期过滤，再检查是否 pending，会漏掉在范围之前开始、现在仍开的审批。设计中 **Pending approvals** 仅看在线原始请求，受项目范围约束，并标明 **Live · all dates**；日期只筛历史发现。
2. 当前跨会话等待包括有结束时间的审批，Agent 时长摘要只计服务端确认解决的审批。设计中 **Recorded waits** 的审批柱明确表示有起止的请求存续时间。证据层拆开关闭原因；能确认发出决定的，才进入「已确认决定耗时」。若归档只证明服务器关闭，请保留这一标签。

## 2. 能看出来什么

| 发现 | 可复核规则 | 用户下一步 |
|---|---|---|
| 一条审批挡在队首 | 开放且运行时连接，按开始时间排序。横条与最长待处理年龄同尺度，末端显示绝对时间。 | 打开原始请求，查看项目、命令或权限范围；由用户决定如何处理。 |
| 同一故障签名跨会话出现 | 展示去重根会话数、同范围观察的根会话数和发生次数。子 agent 归入根会话。命令沿用精确签名并显示退出码。 | 点单会话圆点看那场的原始活动，或展开所有出现记录。列表保留单次严重故障入口在 Sessions。 |
| 等待集中在某天 | 以本地完成日画双系列，明示统计的是记录区间加总。按来源分别展示样本与覆盖。 | 点当天的柱，在证据层排序并打开最长的原始记录。核对主要是审批存续还是 agent 等待。 |
| 某工具近期失败更频繁 | 有相同签名与匹配范围的分类分母，且两个等长窗口都有覆盖。显示两个窗口的样本数和分母；新信号只标首次观察。 | 打开前后各一例，检查版本、环境或调用区别。 |
| 工具重试之后恢复 | 先用现有同回合、串行、完全相同命令的规则配对，提供失败与成功两跳。 | 对照输入和输出，判断是否值得改脚本或配置。 |
| 看起来变慢其实换了流量或覆盖 | 同项目、运行时、类型或已知模型范围比较；同时显示调用量、可计时样本和覆盖。 | 缩小筛选范围；有明确后端时再拆首响应和生成速度。 |
| 用量上涨且能指向具体成因候选 | 有同源、可比较用量时区分会话/模型变化、缓存构成和价格修订；只能定位同现，不能写因果。 | 跳 FinOps 保留可匹配的筛选，查看原始价格版本和归属。 |

**我会挑战两个默认假设。** 图越多，扫一眼反而越慢。首页三种图各回答一个不同问题，其他图在 Explore。还有，失败次数、输出量、长回合和工具数都不能当作工作质量或生产力。审批多也可能是合适的控制策略。若真正关心「工作是否交付」，用可归属的通过测试、批准的评估或合并记录验证。 [Anthropic 自治研究](https://www.anthropic.com/research/measuring-agent-autonomy) · [OpenAI 价值评估指南](https://learn.chatgpt.com/docs/enterprise/usage-insights#assessing-value)

## 3. 竞品对照

| 样本 | 官方资料展示的能力 | 设计取舍 |
|---|---|---|
| **AgentsView**，最接近的本地会话分析 | Activity 看重叠、活跃/空闲和并发，Quality/Session Health 看错误、重复、恢复等。Friction Log 聚合错误和干预，并连接到会话证据。生成式报告另有入口。 | 已有成熟的摩擦分析和证据跳转，不能把这两点当独家卖点。借鉴「影响范围 → 证据」，缩短到原请求或色块的距离。 [Guide](https://www.agentsview.io/guide/) · [Quality](https://www.agentsview.io/docs/quality/) |
| **c9watch**，最接近的 Mac 工作台 | 工作中、需要关注、空闲，待批准/待回答的细节、最新消息和摘要、通知与原终端入口，按工具说明覆盖。 | 实时状态贴着动作。离线请求不能列为可操作。 [Features](https://github.com/minchenlee/c9watch#features) |
| **OpenSearch Agent Health**，本地 coding-agent analytics | 项目、成本、活动、效率、工具、进阶等页，汇总可下钻到会话。 | 大目录适合探索层，默认页按用户决定优先。 [Coding Agent Analytics](https://github.com/opensearch-project/agent-health/blob/main/docs/CODING_AGENT_ANALYTICS.md) |
| **Claude Code**，直接运行时竞品 | `/insights` 总结近期本机工作方式、摩擦和可尝试功能。通过配置的模型提供商生成报告并消耗用量。OTLP 另有 active time、工具决策来源、token/成本等；团队 PR 归因依赖 GitHub 集成。 | 用摩擦和行动来组织结果。CodeShepherd 默认报告可以只做本地可复核计算。 [Usage patterns](https://code.claude.com/docs/en/costs#analyze-your-usage-patterns) · [Monitoring](https://code.claude.com/docs/en/monitoring-usage#metrics) · [PR attribution](https://code.claude.com/docs/en/analytics#pr-attribution) |
| **OpenAI Personal Analytics** | 符合资格的组织使用者可查询工作/Codex 用量、任务类型、模型、技能等。Usage & billing 另显示使用和额度。 | 用量、额度和交付结果需要各自范围与测量依据。 [OpenAI Help](https://help.openai.com/en/articles/20001478-reviewing-work-and-codex-usage-and-using-personal-analytics-in-chatgpt-desktop) |
| **GitHub Copilot、Cursor** | 团队采用、Agent/编辑、接受和模型等统计，另有 PR 生命周期或云 agent 的创建/PR/合并，Cursor 还有 Conversation Insights 分类。 | PR 阶段拆分值得借鉴。当前本地 diff 不足以复制交付归因；使用量也不必做团队排行。 [GitHub Copilot metrics](https://docs.github.com/en/copilot/reference/metrics-data) · [Cursor analytics](https://cursor.com/docs/account/teams/analytics) |
| **ccusage、CodexBar** | ccusage 从本机日志按周期或会话算 token 和费用估计；CodexBar 侧重额度、重置和节奏。 | 消费和额度都重要，但已测用量与剩余订阅是不同问题。放在 FinOps/使用量入口。 [ccusage](https://ccusage.com/guide/codex/) · [CodexBar](https://github.com/steipete/CodexBar/blob/main/docs/ui.md) |
| **Datadog、Braintrust**，最强的发现组织参考 | Datadog Insights 交付影响、跨 traces 的重复问题、证据及验证方式。Braintrust Patterns 提供有证据的反复行为，Monitor 可由图点到 traces。 | 一条发现对应影响、证据和下一步。当前资料只支持签名重复时，不把标题写成已确认的根因或预计节省。 [Datadog Insights](https://docs.datadoghq.com/llm_observability/investigate/insights/) · [Braintrust Patterns](https://www.braintrust.dev/blog/active-observability-loop-patterns) · [Braintrust Monitor](https://www.braintrust.dev/blog/monitor) |
| **LangSmith、Langfuse、Phoenix、Sentry** | 前三者提供按 scope 的时延、用量、工具和评估统计，LangSmith 支持独立配置比率分子分母。Sentry 会话接口单列首末 span 墙钟与生成时长求和。 | 比率带分母、工具与模型指标不混加、质量分数有评价范围，聚合耗时跟墙钟分清。 [LangSmith](https://docs.langchain.com/langsmith/dashboards) · [Langfuse](https://langfuse.com/docs/metrics/overview) · [Phoenix](https://arize.com/docs/phoenix/tracing/llm-traces/metrics) · [Sentry](https://docs.sentry.io/api/explore/list-an-organizations-ai-conversations/) |

## 4. 定稿与样稿验收口径

| 方案 | 优点 | 代价与判断 |
|---|---|---|
| **指标先行** | 熟悉，可摆更多图、适合固定监控。 | 要用户从几组数字自行判断下一步；容易重复 FinOps、Security、Evaluation。留作 Explore 的能力。 |
| **发现先行，图和原证据紧邻** | 首屏就能处理、判断是否反复、看等待集中在哪。点图带回原记录。 | 每张图都要保证分母、测量范围和导航正确。选择这个方案。 |
| **生成式周报** | 可处理自然语言模式并给出总结。 | 需要模型、传输范围约定、成本和可证伪的证据标准。后续需要时做单独的明示动作。 |

- **入口和筛选**　侧栏 Insights，页内 Overview / Explore。初次打开默认 **Last 7 days · All projects**，顶部给出已观察根会话数和 Data coverage。实时卡明确不按日期切割。筛选在证据往返间保留。
- **Overview**　待审批横条 → 重复故障会话点阵与记录数 → 审批与子 agent 等待趋势。次序固定；同组内按待处理年龄或受影响会话数排序。第一次只有一个日期时标真实日期，没有测量时写缺口。总 token、成本、CPU 或质量分只在它们能支持一个具体发现时出现在首页。
- **证据和下一步**　点审批直达原请求，点失败点进入对应会话的原工具/回合，点历史柱先列当天贡献记录再打开原始条目。保留来源范围、样本数、可测比例和关闭理由。在证据不够时保留「未知」。
- **Explore**　按表中问题域浏览，进入既有 Sessions、FinOps、Evaluation、Security、Exported telemetry。作用域无法精确映射时在目的地显示真实作用域。
- **验收**　覆盖超出时间筛选的开放审批、两场根会话重复、同根子 agent 去重、一次无响应的随回合关闭、重叠等待不误作墙钟、无测量与真实零、筛选往返、历史无实时动作，并验证所有原始证据可达。沿用 Workflow 现有性能门槛。
- **样稿边界**　样稿提供筛选和证据层演示，值为明确标注的示例。原生窗口已有的真实记录见上方单独截图。样稿只用于设计评审，生产界面以之后的原生实现为准。
