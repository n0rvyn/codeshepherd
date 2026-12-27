# Signal coverage

The inventory lists the methods in Codex CLI **0.180.0**, generated with `codex app-server generate-json-schema --experimental --out <directory>` and grouped by their use in CodeShepherd. Runtime coverage depends on the connected server and the features a session uses.

## App Server usage policy

- **Sessions → Insight** counts observed hook invocations by outcome and displays timed invocations in their recorded time buckets. Skill requests and distinct confirmed instruction-file reads are separate measures. The session record does not independently expose skill preload, load or trigger stages. Workspace output counts use distinct paths from completed file changes and completed image generations with a reported `savedPath`. Arbitrary shell-created files and historical images without saved-path evidence are outside that coverage. **Explain** sends the selected chart’s aggregate counts and relative time buckets to the configured Insight model. It keeps event details and file paths local and can open an example from a cited metric in Workflow.

- Thread and turn events supply status, parent relationships, and live controls. Item start and completion events supply activity, duration, tool details, file changes, and review findings.
- **Sessions → Changes** uses file edits in the selected thread and its subagents. Codex CLI 0.177.4 reports `FileUpdateChange` with a path, kind and diff. Adds and deletes carry file contents. Updates carry unified hunks and an optional `move_path`. A `turn/diff/updated` snapshot replaces the previous snapshot for that turn. Its parsed files supplement paths missing from structured changes. Failed, declined and in-progress edits do not count as applied edits. The cache retains edit order and observation dates for turn-only diffs. No working tree scan is used. Missing patches and conflicting context remain available for inspection in turn history.
- **Sessions → Review** requests inline delivery with `review/start`. The response, `enteredReviewMode`, `exitedReviewMode` and turn status identify each run. The exit report takes precedence over duplicate agent messages. Explicit priority headings are shown separately, with free-form text preserved. An interrupted, failed or missing result is distinct from a clean review.
- **Sessions → Workflow** nests automatic approval reviews under their recorded parent in a **Guardian review** lane. Codex 0.171.0 can omit the parent in the state-database-only `thread/list` response. CodeShepherd uses the reported Guardian source to identify the review and reads that exact thread with `thread/read` to recover a missing parent ID.
- **Sessions** skips ephemeral Codex threads with `threadSource: "thread_title"` and ignores their subsequent events. CodeShepherd checks metadata with `thread/read` before attaching to an already-loaded thread. On connection, it hides an empty cached **Untitled session** with a recorded missing rollout only after the server also reports that exact thread as unavailable. Its saved cache records remain available for later checks.
- Pending server requests supply Needs you approvals and questions. The resolve event closes the matching request, including when someone responds from another client. The inspector marks a request resolved after that event and displays the status of its original turn when available. A turn ending can also close a request. Locally evaluated rule hits open the exact recorded thread and turn.
- Asynchronous Codex questions arrive as structured `agentMessage.questions` items. **Needs you** opens the question inline in the original session’s **Live activity**. Answers use Codex’s question ID and go to the same thread through `turn/steer` or `turn/start`. A matching reply from another client also closes the question. After the original turn ends, unanswered questions stay available for five minutes by default. Change that window in **Settings → Workflow → Questions**. Expiry closes the answer controls and keeps the question in session history.
- Security stores a local receipt and allowlisted approval phases. A reply sent through the app, an exact server resolution, a turn ending and a disconnect remain distinct. The journal excludes raw commands, grant payloads, hostnames and free-text answers.
- **Sessions → Workflow** uses a horizontal local-time axis for the messages, main agent, and subagent lanes. Chart marks link to the corresponding rows in Live activity. Turn and item intervals come from their observed start and end. A connected live turn can extend to Now. Shell exit codes and reported tool durations survive cache restore. Activity without a timestamp remains selectable from **Time not recorded**. Dense blocks show the primary item, with nearby activity and routine hooks available in the same panel. Request waits open the matching receipt.
- The Inspector preserves reported hook messages and tool diagnostics with the saved activity. **Live activity** identifies non-routine hooks and shows their outcome. Hook-to-tool links require a matching item ID in the same thread and turn. A session error opens from the warning button beside the session actions. **Project** skill discovery errors and observed skill requests and reads describe different events.
- **Selected turn** uses exact thread and turn IDs for the zoomed chart, request, and final reply. Its tool-time split merges overlapping measured intervals inside the turn. Time outside recorded calls is unclassified. Same-second Hook groups report the recorded entries and leave their order unspecified. Verifiable XCTest and window-list output can link back to the exact tool item. **Follow Live** shows incoming activity in a rolling list without replacing the selected turn or Inspector selection.
- **Full session** marks failures and approval or answer requests with small triangles on the existing time-range control. The outlined rectangle shows the visible time range. The selected turn is highlighted in the main timeline. Click the track to move the visible time range. The activity blocks in the agent lanes open the original records.
- The longest completed main-agent turn shows its share of recorded completed main-agent turn time. Selecting a wait connects the activity to its recorded recipients. Selecting a failed shell command or its later successful attempt highlights the corresponding pair in the same thread and turn.
- Drag across the activity lanes to select a range. The selection rectangle moves with the pointer. Releasing shows overlapping tools, Hooks, handoffs, agent waits and human requests below. Click a record to locate its activity in the main timeline and open its inline details. The lower panel appears for a selected range or turn.
- Selecting an agent shows the union of its observed turn intervals, tool intervals and approval waits as separate measurements. Tool intervals and approval waits can overlap. Missing or synthetic end times do not supply a measured duration. Handoff links use the reported sending and receiving threads, so users can jump between observed starts, waits and returns.
- Hook notifications use the reported start and measured duration. Each invocation remains selectable when Codex reuses the same handler ID in a turn. Older saved records derive their end from the recorded start and measured duration when both are available. The notification supplies no tool item ID. A skill read requires a successful command with a structured read action for a file named `SKILL.md`. This records the file read and contributes to the underlying tool call time.
- Session Insight groups repeated shell commands by exact command text and recorded working directory. With no recorded directory it groups matching commands within their own thread. File reads count distinct command executions that completed with exit code 0 and reported the same file through `commandActions[].path`. Relative paths require the command's recorded `cwd`. Older cached history can have partial file-action coverage.
- Session Insight's **Where time went** partitions elapsed time from the first timed turn's start to the last timed turn's end across the main agent and its subagents. Tool and server-resolved human-wait intervals are clipped to their owning turns. Concurrent intervals share elapsed seconds. When a turn is missing a boundary, the chart labels gaps **Outside timed turns**.
- **Insights → Overview** covers saved and currently observed activity across sessions. The default history scope is the last seven days. **Pending approvals** includes unresolved approvals on connected runtimes across dates for the selected project. **Repeated failures** groups two or more matching occurrences, including repeats within one session. Each dot represents an affected root session and the occurrence list opens the individual activities. Subagent failures count toward their root. **Recorded waits** sums measured request lifetimes and subagent waits by local completion date, including overlaps. Click a day to see its contributing records and the available approval closure reasons. **Explore** opens analysis modules and the separately scoped exported metrics, traces and records.
- Security can record the requested and submitted filesystem and network capability categories plus the submitted grant duration. The local notification points to the receipt, and selection checks that the original request is still current.
- The Security audit filters receipts by credential, email address, file path, and network destination. Credential and email patterns run on supported transient request text and submitted answers. File paths and destinations come from structured approval fields. The journal saves category names and shows every phase of a matching receipt. Historical records created before classification appear under All categories.
- The approval inspector joins file changes to their exact thread, turn, and item. **Decline with Guidance** is available when the request supports a decline that continues the turn. While the approval is pending, the app queues guidance with `turn/steer.expectedTurnId`. After Codex confirms the exact turn, the app submits the decline to the original request. If Codex fails to confirm the guidance, the app keeps the approval available for a decision. Guidance text is excluded from the approval audit.
- MCP Tool Integrity checks the current App Server catalog, compares per-field digests with an operator-approved snapshot for the same scope and records reported availability and authentication categories.
- **Agent Configuration → MCP Servers** reads configured names, transport and enabled state from `config/read`. **Test Connection** explicitly requests initialization and discovery for one enabled server with `mcpServerStatus/list.serverName`. The app stores neither the raw discovery response nor authentication values. **Confirm and Register** adds one new HTTP or stdio entry to the reviewed Codex user configuration using `config/batchWrite.expectedVersion`. After acknowledgement it verifies the effective entry with `config/read` and requests `config/mcpServer/reload`. New entries start disabled unless the operator enables them in the reviewed draft. An HTTP bearer token is referenced by environment variable name.
- Source Evidence uses scoped client tool calls for explicitly shared excerpt versions. Each recorded read identifies its exact thread and turn and includes the result digest. A field link requires a returned read and the original final response from the same thread and turn. It records the response identity separately from the body digest, so distinct responses with identical text can each retain their field links. **Verify Output** checks the archived excerpt and recorded read before matching the final response and linked field. **Verify File** compares a selected file against the archived version.
- **Source Evidence → Graph** shows source versions, recorded reads and linked output fields. Selecting a field follows its exact response identity and shows the linked excerpts with their saved version and line range. Unconfirmed deliveries and failed digest checks supply no verified output edge.
- Sessions stores rendered history independently of live server state. Incremental history stops at a turn covered by a prior persisted-history read. A live turn completion supplies status. Older caches without a verified checkpoint are backfilled when the session opens. CodeShepherd restores no actionable approvals from disk and matches replies to the request received on the current connection.
- Background discovery stays offline while the expected Unix socket path is absent. It continues checking every three seconds and starts the normal App Server handshake when the socket appears. Explicit connection attempts and path or permission errors use the normal connection diagnostics.
- On an existing connection, an active `thread/status/changed` notification prompts an immediate subscription attempt for the thread. Periodic discovery still covers late connections and unsuccessful subscription attempts. Live rules require observable events for a verified turn. A new external thread can appear in the loaded-thread list before App Server can resume it, and turns that finish before live attachment supply no replayed usage events for a rolling rule. [App Server thread lifecycle](https://learn.chatgpt.com/docs/app-server#threads)
- Session diffs come from file changes and combined diff notifications. Per-session token totals come from App Server. Insights findings use session activity, while exported metrics remain available in **Exported telemetry**.
- The menu bar percentages and sidebar circle use the same ordered selection and plan readings. Each shows the lowest remaining share among a provider's current main windows. An unavailable reading keeps its position as a dash in the menu bar. Hiding percentages leaves the status panel and the quota readers active.
- The status panel also shows observed active agents and increases in App Server token totals over the last minute. The first token sample establishes a baseline for each thread. Counter resets establish a new baseline. A disconnected server and a minute without paired samples have explicit unavailable states.
- FinOps rules also offer **Observed tokens in the last 60 seconds** for each matching live turn. This uses the receipt times of positive increases from `thread/tokenUsage/updated` and ignores duplicate, decreasing, and other-turn counters. An attached turn begins with the first observed total as its baseline and reports a lower bound. The rolling rule measures tokens independently of tariff or reported charges.
- **Insights → Explore → Process Usage** samples the App Server that CodeShepherd launched and its live process descendants when the disclosure is open. macOS supplies the process parent, start time, CPU counters and resident bytes. CPU is measured over consecutive samples for the same process identity with 100% representing one logical CPU. Each row reports that process's resident bytes. Short-lived processes can exit between reads, and shared memory can appear in multiple rows. A connection to an existing App Server has no managed-process measurements. Samples are transient.
- **Insights → Explore → Active Traces** lists traces with an exported span linked to a currently active Codex turn. The span must identify the same turn and exact thread or unambiguous conversation alias. The count covers observed links. An active turn can have zero linked trace exports. When the turn ends or the server disconnects, the live association clears and the saved trace remains available.
- FinOps rules evaluate token and completed-tool notifications against the exact live thread and turn. When attaching to an already-running session, the app uses the current App Server subscription and verified in-progress turn. The first known token reading establishes a lower bound for a turn that started before attachment. Matching newly created sessions request experimental raw response events when a rule counts model responses without tool progress. That check keeps response identities in memory and writes only the rule outcome and its measured count to the local journal.
- Runs journals a dispatch before `turn/start`. On reopen, it uses the acknowledged turn ID or the exact persisted user-message `clientId` to recover the turn. An unresolved dispatch remains pending confirmation.
- **Run History → Turn telemetry** uses the same thread and conversation rules as **Active Traces**. A metric needs the exact turn and at least one session identifier. All supplied thread IDs and conversation aliases must identify that run. For an older metric with only a saved session value, that value must still identify one session. Measured zero remains visible.
- Launch Profiles keep immutable app-owned revisions. A saved template pins the selected applied revision. Runs and schedules keep that snapshot. Restoring a revision creates a new applied revision. For new profiled runs, CodeShepherd sends instructions as `thread/start.developerInstructions`, uses the profile's prompt prefix and optional reasoning effort in `turn/start`, and records the model and provider returned by `thread/start`. An explicit provider and model disable Codex provider fallback and must match its response before a turn starts.
- New Session uses the Codex model catalog for the project's configured provider. Explicit model and reasoning effort are sent in `thread/start` and checked against its response before submission. Claude Code choices come from the SDK's `supportedModels()`; explicit choices are passed to the SDK for the initial and resumed turns of app-created sessions.
- The Claude bridge separates a foreground result from the lifetime of its SDK connection. A result clears the active turn. If Claude still has background tasks, the next message streams into the same connection. Background task notifications carry the turn that started the task. When the connection closes, the session can resume through a new SDK query.
- The Claude bridge matches saved transcripts from the Agent SDK to active interactive sessions reported by `claude agents --json` using the native session ID. This read-only observation refreshes with the session list. The app uses its existing SDK events for sessions it starts.
- Session Evaluation reads Codex patches from completed file-change items. For managed Claude Code, it pairs the SDK user message's structured `tool_use_result` with the successful file tool's ID and path. It records the returned patch or new-file contents for in-project edits, and retains path-only evidence when the SDK omits the patch. These records describe individual tool operations.
- **Queue** holds follow-up messages in the app and sends them in order after successful turns. Stopping or failing a turn pauses the queue. **Send now** and the composer's **Ctrl+X, Ctrl+S** shortcut send the queued messages in order, followed by the draft. The app removes queued messages as the bridge confirms input handoff. If the turn ends before handoff, the bridge publishes the terminal event before rejecting the stale request so the app can resume the same conversation. The bridge uses Claude's echoed user message IDs to keep the session open while results are pending. Workflow displays these messages in the standard cards with **You · Queue** or **You · Steer** as the sender.
- Codex slash suggestions in New Session and the Live activity composer share the current working directory's enabled `skills/list` entries. The app refreshes the catalog on `skills/changed` or reconnection. Completion works at the caret and expands a plugin short name to `/plugin:skill`.
- New Session, Send and Steer resolve leading and inline skill names against that catalog. For example, with a unique match, `/issue file this` sends `$dev-workflow:issue file this` plus a structured `skill` item containing the exact name and path. Repeated mentions share one item. An existing `$dev-workflow:issue` stays intact. A full name takes precedence over a short alias. Ambiguous aliases require a choice. The marker records the invocation and grants no additional permissions.
- Built-in Codex slash commands are reserved. A leading `/goal` uses `thread/goal/set` with user origin. Claude Code follows its own submission path without Codex skill conversion.
- When Codex acknowledges a skill submission with a turn ID, CodeShepherd caches the redacted catalog description locally. Session Evaluation matches the session, turn, message text, skill name and path before using that description for the Specification Generator. A plugin upgrade or disconnect therefore preserves the original purpose. Messages without a snapshot still use an exact catalog match or the purpose recorded by an earlier generation of the same task. The app never infers a missing purpose from a matching name alone.
- Session Evaluation saves an acknowledged opening Codex goal as a selectable source. For older sessions, it uses the rollout path from `thread/read` and requires a goal update before the first execution and a goal-triggered first turn. This preserves the opening objective when the current goal has since changed.
- Auto Evaluation reads `thread/goal/get` on a completed candidate turn and handles `thread/goal/updated` when the completion update arrives afterwards. Only `complete` can qualify a Goal. An ordinary Codex turn needs a final answer and a successful side check. A separate RPC connection uses `thread/fork` with the original `threadId`, inclusive `lastTurnId`, `ephemeral: true` and `excludeTurns: true`. The server retains the inherited history without sending the transcript back to the client. Only the fork receives the status prompt. The client rejects approval requests, discards results with tool activity and unsubscribes after the check. The receipt associates the side result with the original turn. A disconnected or superseded check cannot advance evaluation. Legacy in-thread receipts retain their original recovery path.
- For a successful managed Claude Code foreground result, the bridge keeps the original SDK Query available for one `turn/sideQuestion` scoped to the session ID and foreground turn ID. It calls `askSideQuestion` (`side_question`, the native `/btw` control request). The response belongs to that reply's Automation row. There is no user message, fork, or separate turn ID. A new turn cancels the prior question. The bridge releases an unused opportunity after 15 seconds and cancels an outstanding question after 120 seconds. Synthetic, unavailable, stale or failed answers cannot start evaluation. The original reply remains the source of delivery evidence.
- Ordinary checks require a status and explanation. A `WAITING` receipt carries the original turn and prerequisite across later checks in the same session, origin and automation period. To resolve it the agent appends a JSON line with `action`, `pendingTurn`, `message`, `decision` and `result`. Approval, cancellation or replacement must identify the pending turn and quote the deciding words within an exact user message from the checked turn. Previously approved work can finish later with `completed`. Delivery of guarded work also requires a result excerpt from that turn's final answer. The app checks quote provenance. The agent interprets intent and the evaluator checks actual evidence. Cancellation or replacement starts a new scope for automatic criteria.
- **Choose from Codex** saves a reviewed provider, catalog model and endpoint. If Codex exposes an environment credential reference, the picker displays its name. The credential value stays in Codex's environment. The app validates each reviewed route with `modelProvider/list` and the provider-scoped `model/list`. A missing provider, changed endpoint, missing catalog model or unsupported reasoning effort can select an explicitly reviewed fallback before any turn starts. An unconfirmed response stops validation. Run History shows the selected endpoint and the reason for using the fallback. The app checks the selected endpoint again immediately before dispatch. Existing revisions with a manually entered pair use exact model and provider readback.
- Eval cases snapshot only the explicitly selected final-answer item of the recorded root turn. Checks rerun locally from that versioned snapshot.
- An isolated Codex 0.170.0 run kept the provider's message item ID in both the live final-answer item and the reopened App Server history. The provider's response ID appeared only in the opt-in raw completion notifications. Raw item notifications reported the item and turn, while raw completion notifications reported the response and turn. Neither payload contained both IDs. In a turn that made two provider requests, the tool item and final-answer item preceded their respective completion notifications. Restarting App Server restored the final item but replayed neither raw notification. The captured OTLP traces carried exact turn scope on some spans and contained neither provider ID. [Two responses and restart](../.build/platform/trace-response-identity/two-responses-restart.log) · [Raw events disabled](../.build/platform/trace-response-identity/raw-disabled.log)
- The installed Codex 0.170.0 surfaced a provider's `openai-model` header through `model/rerouted` with thread and turn identifiers. In a synthetic turn with two consecutive responses, the provider supplied different served models. App Server emitted just the first reroute and separately reported both response IDs and counts. OTLP `codex.turn.token_usage` and the Responses request span still named the requested model. Those signals support estimates keyed to the exported model and cannot establish the chargeable model for each response. [Installed wire readback](../.build/platform/response-cost-evidence/same-turn.XzaCXQ/readback.log) · [Codex SSE reader](https://github.com/openai/codex/blob/main/codex-rs/codex-api/src/sse/responses.rs) · [Reroute schema](https://github.com/openai/codex/blob/main/codex-rs/app-server-protocol/schema/typescript/v2/ModelReroutedNotification.ts).
- Item deltas duplicate fields in the final item except for intermediate streaming. Workflow uses the final snapshot to avoid interleaving partial output. User messages in the root session appear in their own lane. Raw reasoning, audio, authentication material, account events, configuration internals, and unrelated transport events stay outside the workflow. Legacy approval requests are excluded because this client initializes v2.
- Explicit settings, auth, filesystem, process, project administration, plugin installation, and other commands outside the shipped workflow remain operations of their owning clients.

## Subscription data outside the App Server

Claude Code uses its local subscription CLI even without the optional Node session adapter. The experimental stream-json control request `get_usage` matches Claude Agent SDK 0.3.330. It requests `skip_behaviors`, disables session persistence, hooks, tools and MCP servers, and sends no user messages. Parse only a matching control response. Utilization is a percentage from 0 to 100 and reset timestamps are ISO 8601. Missing windows, unsupported versions and absent plan data never imply a full allowance. No session token estimate or gateway bill substitutes for a plan reading.

The optional OpenAI organization cost reader uses a separately verified Admin key. It reads daily USD costs for the selected UTC billing interval. It does not export credentials, quota responses or cost records to session telemetry.

## OpenTelemetry usage policy

The authenticated IPv4 loopback receiver accepts OTLP HTTP JSON and binary Protobuf on the same port at `/v1/traces`, `/v1/metrics`, and `/v1/logs`. From **Insights → Explore → Local Collector**, explicitly start a separate gRPC port for the three standard OTLP Export services. The collector panel copies exporter settings only on request. A stopped gRPC listener drops its endpoint and a restart generates a new bearer token. The managed Codex process continues to use HTTP JSON.

Both transports accept identity and gzip encoding and use the same allowlist and SQLite archive. A successful response follows the SQLite transaction. A write failure returns HTTP 503 or gRPC `UNAVAILABLE` so the exporter can retry. Each transport enforces the OTLP 64 MiB request-size recommendation. gRPC uses SwiftNIO's Transport Services backend on the system Network framework.

**Find signals** indexes the existing normalized name, session identifier, and allowed dimensions with SQLite FTS5 trigrams. It preserves literal substring, case normalization, signal type, and pagination. An archive with pending index work, as well as a query shorter than three code points, uses literal SQLite search. Older archives build their index in background batches with a persisted SQLite checkpoint. When the index is caught up, new records and index entries commit together.

The checked-in Swift bindings under `CodeShepherd/OTLPBindings` were generated from OpenTelemetry Proto v1.11.1 at `b3f75588eb23c5fca62264edd05d382de49beb1a` using protoc 36.2 and SwiftProtobuf 1.39.0. The app includes the schema license, and Xcode resolves the runtime from `Package.resolved`. Regular builds compile the generated Swift files.

[OTLP wire specification](https://opentelemetry.io/docs/specs/otlp/) · [OpenTelemetry Proto v1.11.1](https://github.com/open-telemetry/opentelemetry-proto/releases/tag/v1.11.1) · [gRPC Swift NIO Transport 2.7.0](https://github.com/grpc/grpc-swift-nio-transport/releases/tag/2.7.0)

[SQLite FTS5 trigram tokenizer](https://www.sqlite.org/fts5.html#the_trigram_tokenizer)

| Data | Use |
| --- | --- |
| Turn end-to-end duration and time to first token | Average duration, weighted by observed sample count |
| Turn token breakdown | Input, cached input, output, and reasoning counts shown independently |
| API, tool, MCP and hook outcomes | Failure counts and the proportion of classified requests or calls that failed. The denominator adds reported successful and failed counts for each metric independently. Unknown or skipped outcomes are visible as unclassified and excluded from the rate. An observed zero count has no rate until the denominator is positive. API status codes 200–399 and 400–599 classify outcomes when the explicit success field is absent. |
| Other emitted sums, counts, gauges, histograms and summaries | Searchable telemetry with timestamp, name, unit, allowed dimensions and available numeric values |
| Logs and spans | Searchable event names and timing, with a session link when Codex supplies an exact session or conversation identifier |
| Cumulative metric points | Keep only the newest snapshot per series when calculating totals |
| Missing or undecodable data | Show No data. Zero requires observed samples |
| Run-specific metrics | Require an exact session or conversation identifier and an exact turn identifier. Display exporter-wide averages under their own scope |
| FinOps token estimates | Group `codex.turn.token_usage` by the exact exporter dimensions, accounting type, and exported time window. Apply a saved rate version for that model and account type. Keep known counts from unpriced windows. When dated windows for the same exporter scope overlap after cumulative snapshot deduplication, preserve the raw samples and omit the ambiguous counts from the report and estimates. |
| OpenTelemetry GenAI tokens | Preserve `gen_ai.token.modality` on inference usage counters and `gen_ai.token.type` on legacy token histograms. The read-only usage query accepts monotonic counters with a known stream, complete dimensions, and valid windows. It retains exact integer counts, deduplicates identical windows, and keeps cache and reasoning subsets distinct. Older records lacking counter metadata stay searchable. The current Codex estimate uses its own usage export. [OpenTelemetry inference token metrics](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/gen-ai-token-metrics.md) |
| FinOps attribution | Match exact thread IDs or unambiguous conversation aliases to local session labels. Keep unidentified and conflicting sources visible as unassigned. CSV filters use the window end and preserve each window's UTC bounds, known zero, unavailable values, and price revision. |
| Raw bodies and private dimensions | Exclude prompts, agent text, tool results, credential values, and arbitrary exporter fields from normalized storage |
| Credential patterns in allowed metadata | Apply the shared credential detector to signal names, string dimensions and metric units before persistence. Remove the session or turn attribution group if one of its identifiers is redacted. Discard nonnumeric cumulative start values and keep redacted streams from overlapping histogram aggregation. These checks apply to incoming signals. |
| Conflicting attribution | Preserve the signal and its trace identity while removing an attribution group when session or turn IDs contradict each other. This covers repeated keys, explicit thread or turn aliases, and conflicting resource and signal values. Identical repeated IDs remain usable. |
| Instrumented final item identity | An opt-in producer can declare an App Server item ID as `agenttracter.response.item_id` on the span that carries `gen_ai.response.id`. The app reconciles all item claims for the span and checks the explicit scope and the App Server final item. The field carries an identifier only. Without a consistent claim the app can still enumerate final replies from an independently verified turn for review. |
| Trace activity navigation | The Trace Waterfall accepts an explicit App Server item identifier in `agenttracter.activity.item_id`. It also recognizes the verified final item identity above. **Open Activity** selects the existing Sessions item only when the claims agree and the session, turn and item match. **Open Session** from the Inspector or a Telemetry row resolves the original thread and conversation claims before navigation. If the claims identify different sessions, the user stays on the current view. |
| Histogram distributions | **Latency** shows the observed containing bucket for p50, p95 and p99. It groups explicit histograms only when their resource instance, instrumentation scope, dimensions, units and bounds match. It deduplicates export windows, combines non-overlapping delta windows, and uses the latest cumulative snapshot per independent reset. Records without enough stream identity remain individually visible. Exponential histograms retain available counts and sums. |
| Trace identities | Preserve valid OTLP IDs, parent IDs, link ID pairs, span status codes, and exported timestamps. Deduplicate spans by trace and span ID in the waterfall. Retain historical rows even when they have no stored trace ID |
| Structured evaluation scores | Show `gen_ai.evaluation.result` in Evaluation → Scores. Retain the metric name, finite numeric score, label, credential-redacted explanation, error class, and explicit response ID. Navigate to the exact emitted trace/span pair or a unique span with the same response ID. Leave missing, conflicting, or ambiguous associations visible without a navigation action. |
| MCP and A2A Trace Continuity | Correlate marked spans by `agenttracter.propagation.exchange_id` (UUID), `agenttracter.propagation.protocol` (`MCP` or `A2A`) and `agenttracter.propagation.side` (`client` or `server`). A receiver must supply the exact parent pair or an explicit link to the caller. The exchange marker associates the two observations for diagnosis and does not prove trace propagation. |

### FinOps estimates and API charges

```mermaid
flowchart LR
    C[Codex token windows] --> CP[Reviewed Codex prices]
    O[OpenTelemetry token windows] --> OP[Reviewed provider and modality prices]
    CP --> E[Estimated cost for selected source]
    OP --> E
    B[Provider billing export] --> A[API Charges]
```

OpenTelemetry estimates match the reported provider, response model, account type, modality, and an effective price version. The report flags incomplete counter windows, positive counts without a matching tariff, and windows that cross a price change. Reasoning tokens are already part of output usage. **Group by → Modality** changes the breakdown for OpenTelemetry. [OpenTelemetry token metrics](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/gen-ai-token-metrics.md) · [OpenAI pricing](https://developers.openai.com/api/docs/pricing)

For an OpenTelemetry scope with provider `openai` and modality `text`, **Check Official Prices** includes the published text-token tiers and any text rows in modality-specific tables for the exact model. The confirmed version retains its provider and modality scope. OpenAI's standard text-token tables do not supply rates for audio, images, video, or other providers.

**Latency** has separate measurements for Codex turn duration, first token and first model item, and the OpenTelemetry metrics for first data chunk, server time per output token and retrieval. All display in milliseconds. **Median Decode Rate** inverts the p50 bucket of the server's seconds per output token after the first token. The interval keeps its open or closed endpoints and appears only when the histogram supports a positive bound. A measurement without explicit buckets shows **No Histogram Data**. For the managed Codex child process, the app supplies an OTLP resource instance ID when none is already configured. An existing daemon keeps its own exporter configuration.

**Telemetry → Retrieval** shows spans with the explicit `gen_ai.operation.name=retrieval` attribute. It shows the exported status, provider or service, and measured duration when present. **Requested up to** is the exported `top_k`. Query text and returned document payloads remain outside normalized telemetry. **Failed Spans** selects explicit error statuses and spans with an error class unless the exporter explicitly marked the span successful. Both filters reuse the first stored record for each exact trace and span ID. **Open Trace** selects that span in the waterfall and inspector.

The Inspector shows `gen_ai.data_source.id` on a retrieval span when it carries a usable identifier. It shows the positive `gen_ai.embeddings.dimension.count` reported on the selected embedding or retrieval span. These attributes stay on the span that emitted them and can be searched after SQLite reopen. They describe the operation and its reported configuration. Source Evidence still requires its own recorded read and response association. [OpenTelemetry retrieval](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/retrieval.md) · [Embedding attributes](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/client-embeddings.md)

The Trace Inspector also shows the span's `gen_ai.response.finish_reasons` when the exporter supplies a well-formed string array. Recognized values retain their reported order, and unrecognized values become `[unrecognized]` without storing the original text. Missing, malformed, or duplicate attributes supply no reason. Generation finish reasons and the span's operation status remain independent. [OpenTelemetry finish reasons](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/gen-ai-spans.md)

[Codex telemetry catalog](https://learn.chatgpt.com/docs/config-file/config-advanced#observability-and-telemetry)

[OpenTelemetry client inference metrics](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/client-inference.md) · [OpenTelemetry model server metrics](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/gen-ai-metrics.md#metric-gen_aiservertime_per_output_token) · [OpenTelemetry retrieval conventions](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/retrieval.md)

[OpenTelemetry evaluation event](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/gen-ai-events.md#event-gen_aievaluationresult)

[W3C Trace Context](https://www.w3.org/TR/trace-context/)

**Check Propagation** connects to an HTTPS or localhost HTTP endpoint supplied by the user. It sends `traceparent` and `X-AgentTracter-Exchange` with each diagnostic request. MCP also receives `traceparent` in `params._meta`. A controlled peer copies the exchange UUID into its server span and exports that span with the actual parent or link. The Inspector compares the emitted identities independently of the HTTP or JSON-RPC result. The diagnostic records an operation and outcome, with the endpoint URL and response body excluded. The sheet offers **Open Client Span** after the local trace store confirms the write and displays an error if the write fails.

[MCP 2026-07-28 release](https://blog.modelcontextprotocol.io/posts/2026-07-28/) · [A2A JSON-RPC protocol binding](https://a2a-protocol.org/v1.0.0/specification/#9-json-rpc-protocol-binding)

## Generated App Server inventory

### Server notifications used by CodeShepherd

- `account/rateLimits/updated` schedules a full read. The installed 0.180.0 schema describes a sparse update, so missing fields in it cannot clear other buckets.
- `account/updated` invalidates outstanding reads and clears the previous account's snapshot before reloading.
- `configWarning` records the summary, path and details for configuration diagnostics.
- `error`
- `hook/completed`
- `hook/started`
- `item/completed`
- `item/fileChange/patchUpdated` replaces the change list on an existing file edit with the same thread, turn and item IDs. The edit keeps its original status.
- `item/started`
- `mcpServer/startupStatus/updated` adds a runtime issue for a failed server startup with a thread ID.
- `model/rerouted` records the served model in Evaluation Experiments. A mismatch invalidates the recorded configuration.
- `serverRequest/resolved`
- `skills/changed` invalidates cached Codex skill catalogs.
- `thread/archived`
- `thread/closed`
- `thread/deleted`
- `thread/goal/cleared` clears the completed goal turn for that thread.
- `thread/goal/updated` tracks goal completion for Auto Evaluation.
- `thread/name/updated`
- `thread/started`
- `thread/status/changed`
- `thread/tokenUsage/updated`
- `turn/completed`
- `turn/diff/updated`
- `turn/plan/updated` supplies completed and total plan steps for the exact thread and turn in Sessions. The workbench keeps counts in memory and leaves plan text to the existing activity display.
- `turn/started`

Multi-Agent → Topology uses `subAgentActivity.agentThreadId` for observed starts, interactions, interruptions and completions and `collabAgentToolCall.senderThreadId` and `receiverThreadIds` for explicit calls. The parent thread can also come from the child's thread source. An empty receiver list remains empty. Agent status and messages use only the corresponding recipient's reported state. Historical sessions can be resumed for readback of paginated thread items without submitting a turn. The session cache preserves those handoffs for offline reopen.

An explicit **Share final response** dependency adds a second text item to `turn/start.input` with the selected step labels and credential-redacted final responses. The workflow stores the upstream run, thread, turn and response identifiers for inspection. Credential-redacted response content goes to the downstream agent, and the source identifiers remain local.

### Other server notifications

- `account/gatewayOAuth/changed`
- `account/login/completed`
- `app/list/updated`
- `autoApprovalReview/strictReviewRequired`
- `command/exec/outputDelta`
- `deprecationNotice`
- `externalAgentConfig/import/completed`
- `externalAgentConfig/import/progress`
- `fs/changed`
- `fuzzyFileSearch/sessionCompleted`
- `fuzzyFileSearch/sessionUpdated`
- `guardianWarning`
- `item/agentMessage/delta`
- `item/autoApprovalReview/completed`
- `item/autoApprovalReview/started`
- `item/commandExecution/outputDelta`
- `item/commandExecution/terminalInteraction`
- `item/fileChange/outputDelta`
- `item/mcpToolCall/progress`
- `item/plan/delta`
- `item/reasoning/summaryPartAdded`
- `item/reasoning/summaryTextDelta`
- `item/reasoning/textDelta`
- `mcpServer/event/stream/notification`
- `mcpServer/oauthLogin/completed`
- `model/safetyBuffering/updated`
- `model/verification`
- `modelProvider/authRecoveryCompleted`
- `modelProvider/authRecoveryStarted`
- `process/exited`
- `process/outputDelta`
- `project/changed`
- `remoteControl/status/changed`
- `thread/attachment/updated`
- `thread/compacted`
- `thread/environment/connected`
- `thread/environment/disconnected`
- `thread/prediction/updated`
- `thread/project/updated`
- `thread/queue/changed`
- `thread/readState/changed`
- `thread/realtime/closed`
- `thread/realtime/error`
- `thread/realtime/item/completed`
- `thread/realtime/item/started`
- `thread/realtime/item/transcript/delta`
- `thread/realtime/itemAdded`
- `thread/realtime/outputAudio/delta`
- `thread/realtime/sdp`
- `thread/realtime/started`
- `thread/realtime/transcript/delta`
- `thread/realtime/transcript/done`
- `thread/reverted`
- `thread/sample/textDelta`
- `thread/search/partial`
- `thread/section/changed`
- `thread/settings/updated`
- `thread/unarchived`
- `turn/moderationMetadata`
- `warning`
- `windows/worldWritableWarning`
- `windowsSandbox/setupCompleted`

### Server requests handled by Needs you

- `item/commandExecution/requestApproval`
- `item/fileChange/requestApproval`
- `item/permissions/requestApproval`
- `item/tool/requestUserInput`
- `mcpServer/elicitation/request`

For a Codex `cua_repl` empty app consent form, the inspector reads the
`computer-use` connector's `mcp_tool_call` request metadata. When `_meta.persist`
lists supported scopes, it sends the selected reply to the original elicitation ID.

| Button | When offered | Action | Content | Response metadata |
| --- | --- | --- | --- | --- |
| Allow | Always | `accept` | `{}` | None |
| Allow for this session | List contains `session` | `accept` | `{}` | `_meta.persist = "session"` |
| Always allow | List contains `always` | `accept` | `{}` | `_meta.persist = "always"` |
| Cancel | Always | `cancel` | `null` | `_meta.codex_approval_cancellation_reason = "user"` |

Only an explicit button press requests extended access. Decision Profiles can
suggest only the single-call action or cancellation for these requests. Computer
Use manages the lifetime of the grant. CodeShepherd does not store permissions.
Legacy empty forms without recognized scope metadata retain **Allow** and
**Decline** (`decline` with null content). Other MCP forms and URL requests keep
their existing reply behavior.

### Evidence tool requests

- `item/tool/call` is handled only for the unnamespaced `agenttracter_read_evidence` tool. Workspace checks the granted evidence ID, live turn and connection before returning a snapshot. These calls do not create a **Needs you** prompt.

### Server requests handled by other clients or outside this workflow

- `account/chatgptAuthTokens/refresh`
- `applyPatchApproval`
- `attestation/generate`
- `execCommandApproval`

### App Server commands used by CodeShepherd

- `account/rateLimits/read` supplies the sidebar and menu bar from a shared Codex reading. Use the attached connection when available, otherwise open a temporary stdio session with the configured executable. Interpret `windowDurationMins` on each returned window independently. A primary window can cover seven days. The legacy `rateLimits` mirrors a bucket in `rateLimitsByLimitId`. Model-specific or reserve pools never replace the main allowance.
- `config/batchWrite`
- `config/mcpServer/reload`
- `config/read`
- `experimentalFeature/list` checks whether the thread supports live model switching.
- `hooks/list`
- `initialize`
- `mcpServerStatus/list`
- `model/list`
- `modelProvider/list`
- `review/start`
- `skills/list`
- `thread/archive`
- `thread/fork`
- `thread/goal/get` checks goal status for Auto Evaluation.
- `thread/goal/set`
- `thread/items/list`
- `thread/list`
- `thread/loaded/list`
- `thread/name/set`
- `thread/read`
- `thread/resume`
- `thread/start`
- `thread/timeline/list`
- `thread/turns/list`
- `thread/unarchive`
- `thread/unsubscribe` releases the evaluation thread after a reply or error.
- `turn/interrupt`
- `turn/settings/update` applies a model switch to the active turn when supported.
- `turn/start`
- `turn/steer`

### App Server commands outside the shipped workflow

- `account/bedrock/checkGovCloudRequirements`
- `account/bedrock/discover`
- `account/bedrock/setup`
- `account/gatewayOAuth/cancel`
- `account/gatewayOAuth/login`
- `account/gatewayOAuth/read`
- `account/gcp/setup`
- `account/login/cancel`
- `account/login/start`
- `account/logout`
- `account/organizationMessages/dismiss`
- `account/rateLimitResetCredit/consume`
- `account/read`
- `account/securitySetup/read`
- `account/sendAddCreditsNudgeEmail`
- `account/usage/read`
- `account/voiceSettings/read`
- `account/voiceSettings/write`
- `account/workspaceMessages/read`
- `accountSession/add`
- `accountSession/list`
- `accountSession/switch`
- `app/installed`
- `app/list`
- `app/read`
- `collaborationMode/list`
- `command/exec`
- `command/exec/resize`
- `command/exec/terminate`
- `command/exec/write`
- `config/value/write`
- `configRequirements/read`
- `environment/add`
- `environment/info`
- `environment/status`
- `experimentalFeature/enablement/set`
- `externalAgentConfig/detect`
- `externalAgentConfig/import`
- `externalAgentConfig/import/readHistories`
- `externalAgentConfig/import/recordHistory`
- `feedback/save`
- `feedback/upload`
- `fs/copy`
- `fs/createDirectory`
- `fs/createUniqueDirectory`
- `fs/getMetadata`
- `fs/readDirectory`
- `fs/readFile`
- `fs/remove`
- `fs/unwatch`
- `fs/watch`
- `fs/writeFile`
- `fuzzyFileSearch`
- `fuzzyFileSearch/sessionStart`
- `fuzzyFileSearch/sessionStop`
- `fuzzyFileSearch/sessionUpdate`
- `marketplace/add`
- `marketplace/remove`
- `marketplace/upgrade`
- `mcpServer/event/stream/start`
- `mcpServer/event/stream/stop`
- `mcpServer/oauth/login`
- `mcpServer/resource/read`
- `mcpServer/tool/call`
- `memory/reset`
- `memory/status`
- `mock/experimentalMethod`
- `modelProvider/capabilities/read`
- `modelProvider/config/write`
- `modelProvider/default/set`
- `permissionProfile/list`
- `plugin/install`
- `plugin/installed`
- `plugin/list`
- `plugin/read`
- `plugin/reconcile`
- `plugin/search`
- `plugin/share/checkout`
- `plugin/share/delete`
- `plugin/share/list`
- `plugin/share/save`
- `plugin/share/updateTargets`
- `plugin/skill/read`
- `plugin/uninstall`
- `process/kill`
- `process/resizePty`
- `process/spawn`
- `process/writeStdin`
- `project/create`
- `project/delete`
- `project/import`
- `project/list`
- `project/move`
- `project/read`
- `project/update`
- `remoteControl/client/list`
- `remoteControl/client/revoke`
- `remoteControl/disable`
- `remoteControl/enable`
- `remoteControl/pairing/start`
- `remoteControl/pairing/status`
- `remoteControl/status/read`
- `rollout/compress`
- `server/diagnostics`
- `skills/config/write`
- `skills/extraRoots/set`
- `thread/approveGuardianDeniedAction`
- `thread/attachment/add`
- `thread/attachment/list`
- `thread/attachment/remove`
- `thread/attachmentOwner/list`
- `thread/backgroundTerminals/clean`
- `thread/backgroundTerminals/list`
- `thread/backgroundTerminals/terminate`
- `thread/compact/start`
- `thread/decrement_elicitation`
- `thread/delete`
- `thread/environment/attach`
- `thread/goal/clear`
- `thread/guardianReview`
- `thread/images/read`
- `thread/increment_elicitation`
- `thread/inject_items`
- `thread/items/read`
- `thread/memory/read`
- `thread/memoryMode/set`
- `thread/metadata/list`
- `thread/metadata/update`
- `thread/prediction/request`
- `thread/prepareApprovedPlan`
- `thread/queue/add`
- `thread/queue/delete`
- `thread/queue/list`
- `thread/queue/reorder`
- `thread/queue/start`
- `thread/queue/update`
- `thread/readState/update`
- `thread/realtime/appendAudio`
- `thread/realtime/appendSpeech`
- `thread/realtime/appendText`
- `thread/realtime/list`
- `thread/realtime/listVoices`
- `thread/realtime/start`
- `thread/realtime/stop`
- `thread/revert`
- `thread/sample`
- `thread/sample/cancel`
- `thread/search`
- `thread/search/cancel`
- `thread/search/stream`
- `thread/search/stream/cancel`
- `thread/searchOccurrences`
- `thread/section/move`
- `thread/settings/update`
- `thread/shellCommand`
- `threadSection/create`
- `threadSection/delete`
- `threadSection/list`
- `threadSection/update`
- `userVerification/cancel`
- `userVerification/delete`
- `userVerification/enroll`
- `userVerification/status`
- `userVerification/verify`
- `windowsSandbox/readiness`
- `windowsSandbox/setupStart`

## Historical schema comparison

The earlier CLI 0.169.1 and daemon 0.170.0 reported these counts.

- ClientRequest: CLI 184, daemon 184.
- ServerNotification: CLI 86, daemon 86.
- ServerRequest: CLI 11, daemon 11.

## Evaluation Experiments

Experiments use a separate disposable client. Codex opens an isolated stdio App Server process. Claude Code uses the installed CLI's machine-readable JSON stream. Neither adapter requests OpenTelemetry export. The same absolute fixture path, reviewed case input, model and provider are used for both revisions. Each attempt records its native effective configuration and its own session identity.

| Behavior | Evidence used | Unknown conditions |
| --- | --- | --- |
| Codex instruction scope | `thread/start.instructionSources` and the exact file staged at the reported workspace | An absent or out-of-scope file |
| Claude Code instruction scope | Native `InstructionsLoaded` callback input with the reported project file, workspace and session. AGENTS.md additionally requires the exact enclosing CLAUDE.md and `include` reason. | A missing callback or a different scope |
| Prompt output | Codex's final-answer item or Claude Code's successful result | No unique final response or a changed runtime configuration |
| Skill activation | Exact catalog match and a completed Skill tool call in Claude Code, or a confirmed successful read of the selected skill file in Codex | Codex does not provide complete negative activation coverage. Neither adapter treats discovery alone as a call. |
| Hook and tool outcome | Native hook lifecycle evidence joined to a unique matching action and its outcome | A missing or ambiguous join. The installed Codex lifecycle event gives a category without a numeric exit status. |

The reporter stores a redacted copy of selected native event fields with each attempt. The case inspector opens those fields and keeps unknown values distinct from measured zero or a confirmed block. Hook execution follows the runtime's trust policy. For up-to-date field definitions, see the [App Server protocol](https://learn.chatgpt.com/docs/app-server) and [Claude Code streamed hook response](https://code.claude.com/docs/en/agent-sdk/typescript#sdkhookresponsemessage).

### Session Evaluation lifecycle

Session Evaluation listens to settled Codex `turn/completed` notifications and managed Claude SDK foreground results through Workspace. Session automation additionally requires a successful terminal event and a main-agent final reply. The generator identifies a quoted delivery in that reply before proposing criteria. For an automatic feedback turn, the evaluator checks the new handoff and reuses the existing criteria. A connection drop, imported transcript, or Idle status alone does not start an attempt. Recovery reads only a turn already associated with an evaluation. Workspace retains the actual user-message and tool-event identities.

The side check judges the full active request from the conversation, including work deferred for approval or another prerequisite. A completed side request only satisfies its own scope. **Plan ready** indicates that the requested planning artifacts are ready for review. Evaluation advances only after **Delivery confirmed** for ordinary Codex and managed Claude Code turns.

A Codex feedback receipt records the new turn ID returned by `turn/start`. If the reply was lost, recovery looks for the persisted `clientUserMessageId` in turn history. Managed Claude passes a stable input UUID through the existing bridge. Bridge acceptance is separate from delivery confirmation, which requires a correlated SDK result or the matching user message in retained runtime history. Uncertain delivery is never sent again automatically.

Evidence snapshots use completed Workflow command results and reported file changes, supplemented by read-only Git comparisons against the task's baseline when attribution is available. A finished turn and the agent's final response are context. A missing native shell exit code, missing observation, or conflicting evidence stays Unknown. Evaluation prompts are structured requests with no execution tools.

Automatic feedback uses the original session and a saved dispatch ID. It waits while user input or the runtime blocks delivery, rechecks readiness when the blocker clears, and only reuses a reservation that has no send receipt. An actionable Unknown can request a specific missing observation without changing the success criteria.

Evaluation Profiles reference the configured provider or runtime. Each Codex request opens an independent ephemeral App Server thread using the selected model and provider, an empty working directory, no tool environment, and a structured response schema. The Claude bridge uses a new non-persistent SDK session with strict MCP settings and an empty tool list. Direct API profiles send structured Responses API requests. The evaluation stores the selected route, the returned model identity, and the usage fields that the runtime provides.
