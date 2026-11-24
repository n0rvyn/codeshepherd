# CodeShepherd：Sessions Insight 与 Evaluation 单侧栏设计

日期：2026-11-23  
状态：**设计参考**。Evaluation 重构已列入[路线图](../ROADMAP.md)。图稿里的成功率、任务名、耗时和机器状态均为示意。

## 1. 左侧只留一栏

- 侧栏上半部保留主导航；用一条分隔线隔开下半部的上下文列表。不要再新增第二条侧栏。
- 进入 **Sessions**，下半部列出已发现的会话（讨论中语音转写的“三审子”指 Sessions）。
- 进入 **Evaluation**，下半部显示 Experiments、Datasets、Graders、Scores、Trace Extractor，以及已经存在的 **Checks**。图稿没画出 Checks 不表示要移除它。现有入口和路径均保留；是否将现有分段选择器移至上下文列表，留待后续审阅确认。
- 侧栏选项决定中间显示什么。页面内部可打开事件详情或回放，但不另设第二个导航栏。

## 2. Sessions：从 Insight 回到原始事件

在选中的 Session 详情内增加 **Insight**，与 **Workflow / Changes / Review** 并列。原来的 Workflow 时间线、图表和已有交互不改。Insight 聚合当前会话的提示词、技能、Hook、命令与结果；点击证据定位到对应的原始事件（能确认时带会话、轮次和事件标识），而不是只跳回会话首页。

区分已观察到、推断和没有证据。例如，缺少 Hook 记录不等于 Hook 未运行；读取技能文件也不等于技能已成功触发。Decision API 的建议（若未来接入）为待核实提示，不能混作已证实的事实，也不自动改规则或技能。

## 3. Evaluation：从一条用例到可复查的结果

| 图稿 | 步骤 | 设计要点 |
| --- | --- | --- |
| 00 · Session Insight（Library） | 会话内洞察 | 显示证据和状态，按下可定位原始事件。 |
| [01 · Experiment List](session-insight-evaluation-reference/CS-Flow-01-Experiment-List.png) | 实验目录 | 回到已有实验、配置和已保存的结果。 |
| [02 · Define Experiment](session-insight-evaluation-reference/CS-Flow-02-Define-Experiment.png) | 定义用例 | 确认输入、目标行为、通过条件和可用证据，再锁定 A/B 版本。 |
| [03 · Test Machines](session-insight-evaluation-reference/CS-Flow-03-Test-Machines.png) | 机器与运行配置 | 确认运行环境、模型和回合数。外部机器只登记并手动导入结果，不从这里远程启动。 |
| [04 · Run Progress](session-insight-evaluation-reference/CS-Flow-04-Run-Progress.png) | 运行进度 | 按机器、轮次和 A/B 显示实际进度，区分等待、缺证据和失败。 |
| [05 · Compare Results](session-insight-evaluation-reference/CS-Flow-05-Compare-Results.png) | 比较结果 | 展示每个用例的重复结果和分母，缺失证据不算失败或通过。 |
| [06 · Trial Replay](session-insight-evaluation-reference/CS-Flow-06-Trial-Replay.png) | 单次证据与回放 | 从一次运行的结果回到实际会话、事件与证据，不把回放当重跑。 |

A/B 在相同的用例、模型、运行时与其他配置下分别重复；只有明确选定的实验变量不同。单独报告不一致、不可比和未观察到的证据。最初发现问题的已知案例只作为回归用例，不能算作留出集，不能据此宣称对新场景有效。经过人工确认的源证据才进入用例；如日后引入模型建议，只生成待审草稿，不自动提交或应用。

## 4. 设计参考文件

Evaluation 的六张原图已存入 [session-insight-evaluation-reference](session-insight-evaluation-reference/)，表格可直接打开对应图片。Session Insight 的原图仍在私人 Library。后续工作以[路线图](../ROADMAP.md)为入口。

## 5. 私人 Library 原图索引

下列标识是原始文件引用。SHA-256 可用于核对本地副本。

- **CS-Flow-00-Session-Insight.png**
  - Library：`libfile_fde3_f-db701e92d5608191aa54c33320159bd9_b4b52b99ca808191b50ef85ff057c6c2`
  - SHA-256：`738f48ccea182ed9c44bf3017da5c0f2aaa7d864faae1e173a1f316342e39fb1`
- **CS-Flow-01-Experiment-List.png**
  - Library：`libfile_fde3_f-84a39df6b0808191b271f618f72abc16_b4b52b99ca808191b50ef85ff057c6c2`
  - SHA-256：`78c4242e9b07c73c106ec409d491d281efc513c08709b24b1ed581e0ae999551`
- **CS-Flow-02-Define-Experiment.png**
  - Library：`libfile_fde3_f-fb96da0ec17481918d0ebb00af326d10_b4b52b99ca808191b50ef85ff057c6c2`
  - SHA-256：`f736aab69db0d80f04a8be118e64908f94bbf84e43c142cd45a27870f3806bfa`
- **CS-Flow-03-Test-Machines.png**
  - Library：`libfile_fde3_f-80b5fd57bde88191b37f336c1e4f1d5b_b4b52b99ca808191b50ef85ff057c6c2`
  - SHA-256：`39aec5ec3b6746588c956642802766594af17a62f38d0baa46ab583060a08481`
- **CS-Flow-04-Run-Progress.png**
  - Library：`libfile_fde3_f-426f63d18f7c8191a238f90102712b65_b4b52b99ca808191b50ef85ff057c6c2`
  - SHA-256：`c8b37df8a4bff32e279ef4fe50c8eca4730f43a401f6b071b3b29e4134e9b694`
- **CS-Flow-05-Compare-Results.png**
  - Library：`libfile_fde3_f-9d217416911c8191b3498151aac858bb_b4b52b99ca808191b50ef85ff057c6c2`
  - SHA-256：`7f8046b843c5255df5b1453eded8512c837b27b165375535d0afb7fc403b72e7`
- **CS-Flow-06-Trial-Replay.png**
  - Library：`libfile_fde3_f-47e64a3cf7b4819195eded3ebe597059_b4b52b99ca808191b50ef85ff057c6c2`
  - SHA-256：`8f849ebc623e0a06b01c7b5da5341ac87e03372508efbd0d3d8ee26ece865b4a`
