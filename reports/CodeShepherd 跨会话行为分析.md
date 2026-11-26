# 用可复核证据发现跨会话行为

2026-11-25 · 路线图研究，留待后续评审

**建议在左栏 Insights → Overview 延伸现有跨会话分析，先看一种问题影响了多少场会话、集中在哪段时间，以及能点回哪些原始事件。** 当前页面已有项目与时间筛选、重复失败、等待记录和证据跳转。短板在于现有重复失败的分组条件和历史覆盖。一次本地抽查中，2,057 条命令只有 449 条具备严格匹配所需字段。两次抽查均未观察到各自核对的跨会话重复失败。后续先复核 MCP 或等待事件的记录覆盖和重复情况，再决定首个展示的模式。 [现有 Overview](../CodeShepherd/InsightsView.swift#L106) · [信号口径](../docs/signals.md)

## 业界做法把趋势连到原始记录

LangSmith Insights 在采样后的根运行上做分类，可按日浏览趋势并点进贡献记录，文档也说明分类和摘要产生模型费用。Arize Signal 把重复问题按影响范围和支持证据呈现，允许查看相关 span，并把干预建议留给后续验证。Langfuse 用 observation、trace 和 session 等层级对已知指标切片。对 CodeShepherd 的启示是先让每条发现有明确的统计范围和证据入口，再判断语义归类能否增加有用信息。 [LangSmith Insights](https://docs.langchain.com/langsmith/insights#read-an-insight) · [Arize Signal](https://arize.com/blog/debug-production-ai-agents-with-signal-tutorial/) · [Langfuse Dashboards](https://langfuse.com/docs/metrics/features/custom-dashboards)

| 分析方式 | 能回答的问题 | 代价与适用阶段 |
| --- | --- | --- |
| 结构化事件规则 | 已知事件在哪些会话出现，各有多少次 | 可逐条追溯。字段覆盖和匹配条件决定范围，适合先验证 |
| 人工标签 | 多条事件是否属于语义相近的问题 | 能利用任务上下文，投入随审阅量上升，适合抽查和校准 |
| 模型分类或解释 | 能否从描述中找到新主题，或解释多条证据 | 结果随模型和样本变化，存在费用与判分偏差，适合后续按需解释 |

模型评判研究记录了位置、冗长和偏好自身答案等偏差。首批计数、筛选和排序可以完全由记录生成。 [LLM-as-a-judge 研究](https://arxiv.org/abs/2306.05685)

## 现有聚合已经能定位需要补的字段

**Repeated failures** 以两条以上事件成组，同一根会话的重复事件也可以入组，并按受影响的根会话数排序。Shell 的现有分组可用可执行文件名归类，因此不同参数的命令能被归在一起。单会话的 **Command recovery** 已按同线程、完全相同的命令文本关联，要求失败完成后才开始后续成功，工作目录未参与匹配。跨会话可复用历史读取、根会话归属和证据跳转。 [重复失败分组](../CodeShepherd/InsightsView.swift#L965) · [根会话聚合](../CodeShepherd/InsightsView.swift#L1020) · [单会话恢复](../CodeShepherd/WorkView.swift#L1593) · [历史合并与跳转](../CodeShepherd/Workspace.swift#L1663)

本地只读抽查覆盖 CodeShepherd 项目最近修改的 **12 个根会话、30 份可用历史**。2,057 条命令中，449 条同时有命令、工作目录、有效起止时间和明确退出码，约占 **21.8%**。其中 44 条退出码非零。按完整命令和目录匹配，样本里没有发现同一命令在两个根会话失败，也没有找到失败后同操作再成功的配对。同一方法在对照数据中检出了已知的跨根会话失败和后续成功，并排除了重叠调用和不同工作目录的误配。

随后单独读回时，样本已增至 31 份历史，记录中有 145 次 MCP 调用，均保留服务器、工具名和最终状态，2 次报告失败。3 个服务器与工具的组合出现在多个根会话，样本内未观察到同一组合在多个根会话失败。这两次读取支持优先检查字段覆盖，也限定了结论只适用于这一个项目的抽查窗口。

## 先验证一条发现，再确定图表

优先在现有 **Overview** 的项目和时间筛选下试算一种记录明确的候选，例如同一 MCP 服务器与工具在多个根会话报错，或可测的审批等待集中在某段时间。显示**受影响根会话数 / 记录到该操作的根会话数**，同时列出事件次数、覆盖范围和原始证据。按项目、运行时分别统计。Shell 仅在更多历史具备命令、目录和结局时进入候选。MCP 的工具名可聚合同类症状，参数和执行前提仍需核实。先后顺序只支持陈述观察到的后续结果，归因需要生产者给出的关联或直接验证。 [OpenTelemetry 对因果关联和不完整 trace 的定义](https://opentelemetry.io/docs/specs/otel/trace/data-model/#partial-and-incomplete-traces) · [Google SRE 关于症状、原因和延迟口径的说明](https://sre.google/sre-book/monitoring-distributed-systems/#the-four-golden-signals)

**Recorded waits** 的现有口径保留每条记录的时长。若展示单场会话被等待覆盖的实际时长，同一根会话内须对兼容区间取并集，并对缺失时间单独标注。跨会话累计等待应使用明确的累计口径。分位数应由原始观测或兼容直方图聚合。 [现有等待统计](../docs/signals.md) · [Prometheus 直方图与分位数](https://prometheus.io/docs/practices/histograms/#overview)

候选规则通过后，再用不同项目和运行时的历史交叉核对。用已知样本验证同根重复计一次、同名程序不同参数或目录不误合并、并发等待不重复计入覆盖时间、缺失数据与观测到的零可区分。由人抽查首批发现是否能打开正确的原始事件并得出同一统计结果。研究独立于 Evaluation，后续语义解释可以由用户按需触发。

## 单会话 Insight 的布局建议

**Where time went** 的明细行用缩进淡线分开，右侧留出数值和箭头空间，主比例条仍承担图表表达。**Activities** 用可点击的总数查看明细。**Tool calls** 值得做带 Shell、MCP 和其他工具分布的卡，MCP 属于调用总数。**Subagents** 先作为紧凑入口，能展示并发、状态或等待时才值得占一张卡。**Hook health** 保留现有图表。
