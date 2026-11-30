# Code Shepherd — Session Evaluation V1

## 1. 背景与目标

在现有 Session 详情页中增加第五个 Tab：**Evaluation**。现有 Workflow 展示 Hook、Command、Skill、Agent 等执行轨迹，Changes 展示变更，Review 展示审查结果，Insight 展示执行洞察。Evaluation 则回答：**用户的目标是否真正实现？证据是什么？下一步是什么？**

V1 仅实现单 Session 的评估与反馈闭环，复用原有 Codex / Claude Code Session 执行任务。暂不实现跨 Session 任务分组、复杂多 Agent 编排或自动任务路由。先通过真实使用验证标准生成质量、验收准确性、成本与延迟，再扩展到平台级任务管理。

## 2. 核心机制

### Phase 1 — Evaluation Specification Generation

通过独立于执行 Session 的 LLM 调用，从当前任务相关会话消息中提取目标，形成三层结构：

- **Original Intent**：用户原始表达，保留对应消息引用。可能来自首条 Prompt，也可能来自后续多轮对话；不能将模型总结冒充用户原话。
- **Interpreted Goal**：模型对目标的结构化理解，相当于 Readback（复述确认），明确目标、范围、约束及必要假设，不擅自添加需求。
- **Success Criteria**：将目标拆成独立可验证的验收断言（Assertions），形成 Checklist。每项包含稳定 ID、条件、是否必需、证据要求、验证方式。

存在影响验收的重大歧义时，向用户提出具体问题，在澄清后生成或更新标准。开放式目标可使用明确 rubric，但不得把语义判断假装成确定性测试。标准在验收前建立并版本化；执行 Agent 不得自行修改标准。用户改变任务目标时保留旧版本及历史，重新建立适用的验收基线。

### Phase 2 — Evidence Collection & Evaluation

原 Session 执行任务。收到明确的本轮结束事件后，独立评估服务收集证据并逐项检查标准；Session 结束不等于 Task 完成。

优先使用确定性程序（测试、退出码、Git Diff、外部状态查询等）；必要时使用低成本模型辅助证据提取、中级模型进行语义判断；复杂争议或失败归因才升级至更强模型。模型等级是路由策略，不要求每次都调用所有等级，也不预设供应商。

每项结果：

| Status | 含义 |
|---|---|
| Pending | 尚未验证 |
| Pass | 有充分证据证明满足条件 |
| Fail | 有证据证明未满足条件 |
| Unknown | 证据不足、冲突或无法可靠判断 |

每项记录证据引用、验证方式、结果理由、评估轮次及使用的 evaluator（如适用）。不能仅凭执行 Agent 声称成功而标记 Pass。评估重跑时重新验证所有适用断言，避免遗漏回归。

### Phase 3 — Feedback & Lifecycle Control

所有必需断言通过且无阻断项时，Harness 将任务标记 Completed。否则将失败项、相关证据、缺口和必要约束打包成结构化反馈 Prompt，通过现有或新增的 Session Messaging 接口（可采用 MCP）发回**原有绑定 Session**，由原 Agent 继续执行，而不是启动新的执行 Agent。

平台负责确定性的状态转换、最大重试次数、成本预算、暂停、人工升级及终止；Evaluator 不负责修复代码，也不自由发起多步任务。Unknown 优先补充证据，无法解决时请求人工介入，不应盲目要求执行 Agent 重试。

```mermaid
flowchart TD
  A[Extract original intent] --> B[Interpret goal and generate criteria]
  B --> C{Material ambiguity?}
  C -->|Yes| D[Clarify with user]
  D --> B
  C -->|No| E[Execute in bound session]
  E --> F[Collect evidence and evaluate]
  F --> G{All required criteria pass?}
  G -->|Yes| H[Completed]
  G -->|No| I{Can safely continue within budget?}
  I -->|Yes| J[Send structured feedback to same session]
  J --> E
  I -->|No| K[Blocked / Human review]
```

## 3. UI / UX

以随附 UI mockup 为视觉参考，遵循现有 Code Shepherd 的组件、导航及设计系统。图中虚构 Firefox 登录问题仅用于演示，不是实际数据或功能需求。优先信息层次和真实状态的一致性，而非像素级复刻。

### 3.1 Session navigation

`Workflow | Changes | Review | Insight | Evaluation`

Evaluation 默认显示当前任务最新状态，同时保留历史验收记录。

### 3.2 Evaluation Overview（顶部）

- 当前任务状态：Awaiting clarification、Executing、Evaluating、Retrying、Completed、Paused、Blocked 等。
- 已通过必需断言数 / 必需断言总数、验收轮次、是否需要人工介入。
- Evaluation Flow：以紧凑节点图展示 Intent → Criteria → Execution → Evaluation → Completed，并在失败时显示返回 Execution 的反馈路径。
- 进度数量不是质量评分；不要以一个综合分数掩盖关键失败项。

### 3.3 Intent & Goals（左侧）

三个可折叠区块：Original Intent（可跳转原始会话消息）、Interpreted Goal（结构化复述）、Success Criteria Checklist（当前每项状态）。

点击断言展开条件、验证方式、证据、失败原因、所属标准版本。若需澄清，在此提供用户入口。历史目标与标准版本不能被覆盖。

### 3.4 Evaluation Matrix（中央，核心可视化）

纵轴为 Success Criteria，横轴为每次 evaluation attempt。每格显示 Pass / Fail / Unknown / Pending，使用颜色与图标和文字共同编码：绿色通过、红色失败、琥珀色未知、灰色待验证。高亮最新轮次，点击格子查看该轮对应证据。

示例（同一标准版本）：

| Criterion | Attempt 1 | Attempt 2 | Attempt 3 |
|---|---|---|---|
| Firefox login works | Fail | Pass | Pass |
| Chrome login unaffected | Pass | Pass | Pass |
| Related tests pass | Fail | Fail | Pass |
| No new console errors | Unknown | Pass | Pass |
| Changes remain in scope | Pass | Pass | Pass |

该矩阵使用户一眼发现修复、持续失败、未知及回归。长列表和多轮次支持滚动、固定标题/断言列或按需展开。标准版本变化时显式区分，不将不可比较的历史列混为一谈。

### 3.5 Evaluation History（中央下方）

时间线展示每轮验收、结果统计、发送给原 Session 的反馈、反馈投递结果、后续执行和最终状态。可展开查看反馈 Prompt、证据引用和时间戳。历史记录与矩阵来自同一数据源。

### 3.6 Visualization & Actions（右侧）

可选环形图展示当前各状态数量，折线展示相同标准版本下每轮通过数量（示例 2/5 → 4/5 → 5/5）。两者仅用于辅助阅读，不是综合质量评分；不要重复占据核心矩阵空间。

操作：Re-evaluate、Edit Success Criteria（新版本）、Pause / Resume Auto-loop、View Evidence & Logs。按当前状态启用或禁用操作。默认自动验收与有限重试，保留人工干预能力。

## 4. Platform-level Evaluation / Quality Assurance

独立于 Session Evaluation 的主导航 Evaluation 下可设置 Quality Assurance 子页。V1 优先实现 Session 闭环，同时保留 QA 所需的数据和入口；是否在同一迭代交付完整 QA 页面，取决于现有系统能力，不能用虚构统计数据代替实际实现。

对标准生成器及评估器进行 Meta-Evaluation：

- 随机抽检：估计总体质量。
- 分层抽检：按 Coding、Research、Design 等任务类型观察差异。
- 风险驱动审核：重大歧义或高风险任务提高审核比例，必要时人工确认。
- 独立模型抽检与人工审核结合；用人工审核样本校准模型审核。
- 分别监测目标理解、标准正确性与充分性、可验证性，以及 Evaluator 的误通过、误拒绝和 Unknown。记录样本量、抽样策略、标准版本、模型版本和不确定性。质量阈值待真实数据校准，不把讨论中的示例阈值当作已确定需求。

## 5. Implementation guidance for Codex

先只读检查现有 Session 页面、组件库、事件流、消息发送能力、数据模型和权限边界，提交实现计划和需确认的问题，再开始修改。优先复用已有架构，不为 V1 引入通用多 Agent 编排框架。

建议最小数据实体（名称仅为建议，适配现有 schema）：Task / Evaluation Specification（含来源消息与版本）、Criterion、Evaluation Attempt、Criterion Result、Evidence Reference、Feedback Dispatch。每个 Task 绑定原 Session；一段 Session 可能包含多个不同目标，不能把整个会话永久等同于单一 Task。V1 可先支持一个活动 Task，但需明确任务边界。

验收触发与反馈投递需可追踪、幂等，避免重复结束事件触发重复评估或发送重复 Prompt。只有确认消息投递成功才记录 Sent；持久化轮次及状态，支持恢复。具体存储、事件名、接口及预算默认值根据代码库确定，不在本规格中假定。

## 6. V1 acceptance checks

- [ ] Session 页面新增 Evaluation Tab，原有四个 Tab 保持正常。
- [ ] 原始目标、模型理解和结构化断言分开显示，原始目标可追溯到消息。
- [ ] 重大歧义可请求用户澄清，标准可版本化。
- [ ] 独立 evaluator 在本轮结束后按断言验收，证据可查看，支持四种断言状态。
- [ ] Matrix、Checklist、Overview、History 使用一致的真实结果，并能反映回归。
- [ ] 未完成任务可向原绑定 Session 投递结构化反馈，并在下一轮重新验收。
- [ ] 全部必需标准通过才完成；Unknown、预算耗尽、暂停、投递失败等有明确处理路径。
- [ ] 重复事件不产生重复反馈；评估或消息失败不误报完成。
- [ ] 使用真实测试或可明确标记的 fixture 验证上述流程，不用静态 UI mockup 冒充功能实现。

## 7. V1 验证与后续

先以真实单 Session 任务试用，比较无闭环 baseline 与有闭环的结果，采用相同任务、独立人工抽查及必要的重复试验。记录成功率、误判、回归、重试次数、成本、延迟与用户干预频率。只有在标准与验收质量可接受、额外开销合理后，再考虑 Session 分组、任务路由和平台级编排。

本规格基于讨论与 UI 概念图；尚未检查实际代码库或验证真实运行数据。具体技术选型与 QA 交付边界仍需在实现前确认。
