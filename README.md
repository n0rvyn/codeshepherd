# CodeShepherd

**Codex and Claude Code in one native macOS app.**

Start new sessions, reopen saved ones, and handle pending requests from the same window. Follow agent activity in **Workflow**, inspect timing and token usage in **Insights**, and check outputs against saved criteria in **Evaluation**.

## Install

CodeShepherd runs on macOS 15 or later on Apple silicon and Intel.

### Direct download

[Download the latest release](https://github.com/n0rvyn/codeshepherd/releases/latest), unzip it, and move `CodeShepherd.app` to Applications. The app is signed and notarized.

### Homebrew

```sh
brew tap n0rvyn/codeshepherd https://github.com/n0rvyn/codeshepherd.git
brew install n0rvyn/codeshepherd/codeshepherd
```

## Get started

Install and sign in to the agent CLI you plan to use. In CodeShepherd, use **New Session** to select a runtime and project. If the Codex executable is in a nonstandard location, set its path in **Settings → Runtime → Codex**.

In **Sessions**, right-click a session and choose **Mark as Closed** when you finish the work. The local **Closed** mark survives restarts. You can still search and read the history in its original place. Right-click and choose **Reopen Session** to clear the mark. Neither action archives the session or changes the running turn.

- **Sessions** opens by default and reconnects to the local Codex App Server in the background. The session list keeps saved history and puts tasks waiting on you and recent failures first. Use **New Session** to start a task. Select a session to see its Workflow, Changes, Review, and available usage. **Session evidence** opens traces or source excerpts scoped to that session and its subagents. Live activity from external sessions requires a reachable control socket.
- **Session tabs** stay in opening order. Click a tab or use Control+Tab and Control+Shift+Tab to cycle in either direction. Hover for the full title or double-click the active title to rename an eligible session. Closing a tab keeps the session running and preserves its draft while the app is open. Select it in the sidebar to reopen it.
- **Changes** counts files with remaining edits in this session and its subagents. Open a file to compare its first reported state with the latest edits. Reverting the edits removes the file from the list. **Turn history** keeps the original patches and combined diffs. An **Incomplete** entry means the available patches could not be combined reliably.
- **Review** opens the most recent review. Choose **Start review** to review the working tree, a base branch or a commit. The page shows progress and the final report, with selectable finding text and file references when supplied. Expand **Previous reviews** to revisit older runs.
- After a restart, CodeShepherd reconnects to an independent server or starts a new managed server for the same Codex executable and home. Quitting can interrupt a managed turn. Check the original session for **Interrupted** and use **Send** to follow up. Reconnecting never resends the original message. For older caches without a connection record, CodeShepherd checks the local socket first. If it is missing, an unfinished selected local Codex session triggers managed recovery.
- A blue dot marks a session whose turn finished while you were away. Opening the session clears the dot. Switching sessions preserves each session’s selected tab, inspector, timeline controls, open sections, and reading position. Running sessions start with **Follow Live** enabled. Change the default in **Settings → Workflow**.
- In **Workflow → Live activity**, **Send** starts a turn and **Steer turn** sends to the running Codex turn. Use **Your messages** to show or hide your own messages. Click a message to open its details, drag over its text to select it, or click a link to open it. **Answer Question** opens the pending question beside the feed and keeps your draft available.
- In **Workflow → Vertical**, filter Live activity by **Agent output**, **Tools**, or **Requests**. Open **All agents** to choose an agent or toggle **Your messages**. Search activity text and command output with the magnifying glass. Expand a shell command for a preview or answer a pending question directly in the list.
- **Insights → Overview** starts with the last seven days of observed activity. Open approvals show their current age across dates for the selected project. Each failure dot opens a matching record from one affected session. Select a day in **Recorded waits** to see its requests and subagent waits. **Explore** links to detailed views and archived telemetry.
- **New Session** takes a runtime, project folder, and task. Codex also supports a goal and starts a local App Server if needed. Claude Code uses the installed Claude Code CLI. Saved Claude Code sessions appear in **Sessions**, and their transcripts and reported usage load when opened. For interactive terminal sessions, `claude agents --json` supplies the current status when supported by the CLI. **Needs you** handles requests from Claude Code runs that CodeShepherd starts.
- Open **Settings** from the sidebar, the CodeShepherd menu, the menu-bar status panel, or with **⌘,**. In **Runtime**, select Codex or Claude Code to manage its connection and check its model catalog. The Codex page also opens MCP Servers and Session Runtime. Open **Launch Profiles** from the command palette.
- In **API Configuration**, add a Responses-compatible endpoint and its model IDs, or manage the Keychain credentials for a connection listed under **From Codex**. **Insight** uses an API connection selected from this list.
- In **Settings → Runtime → Claude Code**, use **Add Gateway** to save a named Base URL, model IDs, and an optional default model. **New Session** lists the subscription and each gateway in **Runtime**. Use **Remove** next to **Subscription** to hide it for new sessions, or **Add Subscription** to restore it. A session keeps its selected runtime and model when it resumes. Claude Code runtimes share the same tool configuration.
- **Multi-Agent → Runs** keeps versioned templates, one-time and daily schedules, and run history. Schedules run while the app is open and the Mac is awake. Missed occurrences are skipped. On a daylight-saving transition, a daily schedule keeps only the first instance of a repeated local time and skips a nonexistent time. A schedule retains the template version it was created with.
- Open a run’s **Session** to follow the live activity and answer requests in **Needs you**. Run History distinguishes App Server session token counts, turn-linked telemetry, and exporter-wide averages. Select a final response to save an eval, then rerun the exact-match or contains check offline.
- **Needs you** shows requests from connected sessions and rules triggered since launch. Select a request to answer the original question, permission request, or command in **Multi-Agent → Approvals** and see the server-confirmed outcome. Select a rule to inspect the exact turn. Dismissing a rule from **Needs you** leaves its entry in the FinOps journal.
- **Approvals** separates pending requests and history. Under **Settings → Decision Profiles**, choose the projects and approval types, configure an optional LLM request, and add exact rules. The editor previews the rendered system and user messages, output schema, and selected project excerpts. Remote connections receive project excerpts only after you enable them for that endpoint. Exact rules take priority. With a model profile active, opening an eligible request can return a model recommendation. Clicking an action sends your decision to the original request.
  In the saved profile, `projectContext.remoteDestinations` contains `{ "connectionId": "…", "endpoint": "…" }` entries. Both values must match before the app includes project excerpts in a remote request. Changing a connection’s endpoint requires enabling excerpts for the new endpoint.
- Open a trace through **Session evidence → Session Traces** for the span waterfall, correlated events, and span inspector. Open a session link to inspect its work. **Latency…** switches between **Histogram** and **Heatmap** for each measured model or tool.
- **FinOps → Usage source** switches between Codex and OpenTelemetry counters. The totals, filters, model details, and CSV follow the selected source. OpenTelemetry estimates show **Unavailable** until a compatible tariff is supported.
- **Prompt Cache**, below the FinOps group rows, compares reported cache reads and writes using the current source and filters. It distinguishes measured zero from an unreported count.
- **FinOps → Rules** can trigger at a threshold of tokens observed in the last 60 seconds of each matching active turn. Choose the scope and threshold. New rules default to **Alert only**.
- In **Workflow → Horizontal**, drag the divider below the waterfall to resize it. Double-click the divider to restore 150 pt. **Full session** folds the plot into its navigator. Drag across the navigator to zoom and double-click to see the full range. Expand **Subagents** for separate lanes.
- Select a mark to find its activity. Select a row's time or command for details. In Horizontal, click a message to show timing and actions beneath it. Click again to collapse. Local images appear in replies and open in Preview. Expand a tool row to inspect its arguments, output, or file changes and copy the result. **Needs you** cycles through pending requests even while filters are active. Answer in the row. The speech bubble jumps to the latest matching agent reply. Scroll up to read history and use **Latest** to resume following.
- In **Workflow → Vertical**, pinch over the chart to zoom around that point. Scroll vertically to move the timeline and activity cards together. Scroll up to pause Follow Live and browse earlier activity. Option-scroll over the time ruler to pan a zoomed range, or drag along the ruler to inspect a range. Scroll the agent columns sideways to reveal additional lanes.
- Use **Horizontal / Vertical** beside **Filters** to switch the Workflow layout. In Vertical, select a card, its line, or its chart mark to open the Inspector. **Earlier** opens earlier history, **Filters** controls which categories appear, and **Settings → Workflow** changes the category colors. See the [Vertical Waterfall interaction rules](docs/vertical-waterfall.md) for the target behavior of the vertical view.

The managed process exports to an authenticated listener bound to loopback using process-specific arguments. The app stores normalized telemetry and indexed totals in `~/Library/Application Support/AgentTracter/telemetry.sqlite3`. It imports the earlier JSONL file incrementally and leaves that file in place. The session snapshots in the adjacent `Sessions` directory exclude pending requests. An existing process keeps its own exporter configuration. See [Signal coverage](docs/signals.md).

Open **Insights → Explore → Local Collector** to start an authenticated gRPC listener on loopback or copy HTTP JSON, HTTP Protobuf, or gRPC exporter settings.

## Evaluate two versions

Open **Evaluation → Experiments** and select a reviewed dataset and grader. Choose the artifact type, add the baseline and candidate, and select a local model provider. Version Changes shows the saved source differences. Check the baseline on a sample, review the repeated result, and run the candidate. The case inspector shows why a result improved, regressed, tied, or could not be verified. Open a native event to see the exact saved fields. Experiment history and evidence reopen from the local operations database.

For an advisory Python `PreToolUse` hook, choose **Hook → Responses API** to compare the registered script against an empty hook manifest. This runs in CodeShepherd’s isolated fixture runner and uses the connection and model selected in **Settings → Insight**. Manage its credentials in **Settings → API Configuration**. A reviewed case takes JSON such as `{"prompt":"Read {{workspace}}/source.txt first.","command":"ls"}` and expects the relative path `source.txt`. Add at least two shared fixture files. The command is synthetic hook input. The model selects a fixture path, and the evidence shows separately whether the hook ran and whether a reminder was sent.

In **Settings → API Configuration → Add API**, choose **OpenAI** or **xAI** and enter a connection name and API key. Each preset supplies its Responses API address and a default model. Choose **Custom** to enter your own Responses URL and model IDs. Saved APIs are available in evaluation profiles and Insight without a Codex connection.

**Local Hook Replay** runs without a provider. A first-edit case uses `{"kind":"firstEdit","prompt":"/fix-bug; fix the label","initial":"Broken","edited":"Ready"}` and expects the disposable file’s contents after the attempt. A Stop case uses `{"kind":"stop","reply":"Original reply","rewrite":"Revised reply"}` and expects the reply displayed after the scripted continuation. These cases compare hook and fixture behavior. The Skill case can also check the final reply after recording a skill read or invocation. For Codex AGENTS.md, **Isolated user** stages the imported rule in the experiment’s temporary Codex home.

The run confirmation shows the selected provider and the test content. A local endpoint can be a fixture or a separately configured provider gateway. A gateway that forwards the inference can incur provider costs. Experiments use an isolated project and only the selected configuration. Existing Evaluation checks, datasets, graders, scores and Trace Extractor remain available.


## Build

Open `CodeShepherd.xcodeproj` in Xcode and run the CodeShepherd scheme.

```sh
xcodebuild -project CodeShepherd.xcodeproj -scheme CodeShepherd \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath .build/Xcode \
  DEVELOPMENT_TEAM= CODE_SIGN_IDENTITY=- build
```

The resulting bundle is at `.build/Xcode/Build/Products/Debug/CodeShepherd.app`. The Xcode project can be regenerated from `project.yml` with XcodeGen when its file list changes. The app target builds directly in Xcode.

### Session Evaluation

Configure **Specification Generator** and **Evaluator** in **Settings → Evaluation Profiles**. Each profile can select a Codex or Claude Code runtime or a Responses connection. Manage those connections under **Settings → Runtime** and **Settings → API Configuration**. The profiles reuse saved authentication. A profile test sends a small fixture using the selected connection.

In **Sessions**, open **Automation** in the session header. Turn on **Auto Evaluation** and review the two model destinations. **Automation On** means automation is enabled. Click the status on the left, such as **Evaluation passed** or **Feedback sent**, to open that session’s **Evaluation** details. The Automation menu remains available in the details view and when automation is off.

When the main agent delivers the task, CodeShepherd generates success criteria from the user’s request and checks them against recorded evidence. An interrupted turn does not start an evaluation. Unclear requirements and source attachments that need approval open a review in **Evaluation**.

For a Codex Goal, the check starts when Codex reports the goal complete. In an ordinary Codex conversation, CodeShepherd checks delivery in a temporary side conversation using history through the completed turn. The **Automation** row under the reply shows the status and expands to show the check and its answer. Only a confirmed delivery starts specification generation. The check uses a model request. Its question and answer stay out of the original conversation. If the side check fails or a newer turn starts, the result cannot trigger evaluation. For app-managed Claude Code conversations, Auto Evaluation uses the live SDK’s side question (the equivalent of `/btw`) after the foreground reply. The question uses the same runtime and consumes an additional model request. It creates no message or fork. A failed check leaves delivery unconfirmed.

When implementation needs your approval, filing a separate issue or refining a prompt leaves **Waiting for your approval** in place. Expand **Automation** to see what finished and what still needs your decision. The check looks for an explicit go-ahead such as “Proceed” or “按计划执行”. If it cannot match the wording to the pending work, it keeps waiting. A request for a plan alone can reach **Plan ready**. A delivery check never grants permission to start work.

Turn on **Auto Feedback** separately to let CodeShepherd send an actionable correction or request for missing evidence to the original Codex or app-managed Claude Code session. It waits for the conversation to be ready and checks the follow-up against the same criteria. Turn off **Auto Evaluation** to stop new automatic checks and unsent feedback in that session.

To start manually, open **Sessions → Evaluation**, select the original messages, and generate a specification. Review the interpreted goal and success criteria, then choose **Confirm specification**. The Evaluator judges all criteria independently using recorded evidence from the session. Later evidence can supersede earlier results. Later user messages are available through **New Evaluation**.

When regenerating a specification, CodeShepherd uses the current session history and saved task records. For missing turns within the selected context, it can reuse redacted references from the same task’s last generator request to the same destination. These references help identify what the user meant. They do not establish that the work succeeded.

**Prepare specification** lists local attachments under their selected source messages. Supported images and redacted UTF-8 text go to the indicated destinations. Evaluation records missing, unsupported or changed files as limitations. If a relative path has no session folder or resolves outside it, both agents receive an exclusion notice without the file contents.

The Evaluator can also receive images referenced in assistant replies by Markdown links or standalone paths, including paths in fenced code blocks. Files must be in the session project or, for a local Codex thread, directly in its own `$CODEX_HOME/generated_images/<thread-id>/` folder. Only explicitly referenced images go to an approved image-capable Evaluator. Other threads’ generated images and unrelated external files are excluded.

Select an **Unknown** cell in the Evaluation Matrix or open **View Evidence & Logs** to see what evidence the Evaluator found missing and any suggested check. Viewing these details does not send a request. When Auto Evaluation and Auto Feedback are both enabled, an eligible automatic check can ask the original agent to collect evidence. Manual re-evaluation never sends that follow-up.

Each task starts with five model requests and permits at most three automatic attempts and two automatic repair rounds. Timed-out specification requests leave the app’s request allowance available. HTTP specification requests use a five-minute idle limit. To retry the current timed-out request, choose **Retry** on its row in **Resources → Resource details**. The task preserves earlier criterion versions, delivery receipts and usage across relaunch. Manual re-evaluation uses the same model allowance and leaves the retry loop stopped. A required criterion with no actionable evidence check, or an unconfirmed feedback delivery, requires human review. **Human Feedback** records an optional Yes/No label separately from the evaluator verdict.

**Resources** shows model requests, tokens, cost, and duration. **Resource details** breaks down evaluation requests and original-session repairs. Claude Code repair cost is an estimate when two consecutive SDK totals establish the cost of that turn. Missing or unattributable measurements stay unavailable.

When a pinned connection changes, open **Review Destinations** in Evaluation to approve the updated profiles for the same task. Its saved criteria, attempts, and budgets remain available. Evaluation uses Workflow command results and patches reported by file tools. A reported path without a patch is recorded as a limitation, and a tool patch covers only that operation. Saved evaluations retain their recorded Git evidence.

Build the `CodeShepherdVerify` scheme and use these probes with new, project-local output directories:

```sh
"$verify" session-evaluation-render .build/evaluation-renders
"$verify" session-automation-header "$(mktemp -d .build/automation-header.XXXXXX)"
python3 Tools/SessionEvaluationFixture.py "$verify" attachments .build/evaluation-attachments
python3 Tools/SessionEvaluationFixture.py "$verify" opening-goal .build/evaluation-opening-goal
python3 Tools/SessionEvaluationFixture.py "$verify" codex .build/evaluation-codex
python3 Tools/SessionEvaluationFixture.py "$verify" claude .build/evaluation-claude
python3 Tools/SessionEvaluationFixture.py "$verify" claude-side .build/evaluation-claude-side
```

The Python probes use isolated execution sessions and a labeled evaluator fixture. For the Claude probe, point `AGENTTRACTER_CLAUDE_BRIDGE` at the prepared bridge and set `AGENTTRACTER_CLAUDE_NODE` to the locally working Node executable if needed.

With a signed-in Codex connection that advertises `gpt-6-luna`, run `"$verify" session-evaluation-luna .build/evaluation-luna`. The probe uses an isolated CSV fixture with three planned check outcomes. It sends real execution and evaluation requests, confirms feedback delivery in the original session, and renders the saved results.

For a project-local review build, pass `PRODUCT_BUNDLE_IDENTIFIER=com.norvyn.CodeShepherd.Preview` to the build command. Give each running build its own copied data profile and use the same review bundle identifier across builds so settings carry forward. The launcher seeds the review preferences once from the regular app. Previous review preference domains can be passed after the three paths, oldest first, for the initial import.

```sh
xcrun swiftc -parse-as-library Tools/OpenPreview.swift -o .build/open-preview
.build/open-preview .build/review/CodeShepherd.app .build/review/home "${CODEX_HOME:-$HOME/.codex}"
```

Use the path of the copied review bundle and its data profile in place of the example paths. Seed ordinary review builds from the regular app's data. Keep verification fixture databases and homes separate from review builds.

## Claude Code setup

The standard Xcode project builds without the Claude adapter. To build with it locally, install the [Claude Code CLI](https://code.claude.com/docs/en/setup), Node.js 20 or later with npm, and XcodeGen. From the repository root, run:

```sh
bash Tools/PrepareClaudeCode.sh
open .build/ClaudeCodeRuntime/Project/CodeShepherd.xcodeproj
```

Build the **CodeShepherd** scheme in that generated project. The preparation script downloads the pinned Claude Agent SDK from npm and the generated project copies it into your local build. The app still uses the `claude` and `node` executables installed on your Mac. If they are installed outside the app's search paths, set `AGENTTRACTER_CLAUDE` and `AGENTTRACTER_CLAUDE_NODE` to their absolute paths in the Xcode scheme's Run environment.

1. Open **Settings → Runtime → Claude Code**. Choose **Add Gateway…**, give it a name and enter the provider's **Base URL**. For a direct Anthropic API connection, use `https://api.anthropic.com` and select `ANTHROPIC_API_KEY`. For a gateway, use the URL and authentication type supplied by its operator.
2. Enter the credential in the secure field, set any provider-specific model IDs, and select **Save**. CodeShepherd stores the gateway configuration in macOS Keychain.
3. Choose **Check Setup** and select the saved connection to check its model catalog. In **New Session**, choose the same connection under **Runtime**. API and gateway usage is billed by the selected provider.

**Subscription** selects the locally installed Claude Code CLI as the session runtime. The Agent SDK starts that executable on the user's Mac. Claude Code handles sign-in and authenticates against Anthropic using its own local account configuration. Any subscription usage is attributed to that account. CodeShepherd provides the session interface and handles tool approval prompts.

Anthropic documents the conditions for running its unmodified CLI in a product and for users signing in through Claude Code. The TypeScript Agent SDK bundled by the optional build has its own license. See [Claude Code terms](https://code.claude.com/docs/en/legal-and-compliance#can-customers-offer-claude-code-in-their-products) and the [SDK license](https://github.com/anthropics/claude-agent-sdk-typescript/blob/main/LICENSE.md).

## Release

1. Run `bash Tools/BumpVersion.sh <major.minor.patch>` to set the next app version, increment the build number, and regenerate the Xcode project. Commit `project.yml` and the generated project together on `main`, and push the version commit to `n0rvyn/codeshepherd`.
2. On the reference Mac, start from that clean commit with `gh` authenticated for this repo. Set `CODESHEPHERD_SIGNING_IDENTITY` to the existing Developer ID Application identity and `CODESHEPHERD_NOTARY_PROFILE` to the Notary Keychain profile. For an existing App Store Connect API key, use `CODESHEPHERD_NOTARY_KEY` for its absolute path, `CODESHEPHERD_NOTARY_KEY_ID` for its ID, and `CODESHEPHERD_NOTARY_ISSUER` for the issuer ID of a team key.
3. Run `bash Tools/PublishRelease.sh <release-notes.md>` with the release notes stored outside the checkout. The command runs `Tools/Release.sh` and the [Workflow performance gate](docs/performance.md), signs and notarizes the universal app, and verifies the ZIP before publishing it and its checksum to GitHub. It compares the public download with the local archive before updating `Casks/codeshepherd.rb` on `main`.

The build-only command remains `bash Tools/Release.sh`. Its benchmark logs and renders are under `.build/releases/`. The publishing command keeps the signed package, matching debug symbols, and notarization evidence under `.build/distribution/v<version>/`. If publishing is interrupted after preparation, rerun from the same version commit with those files in place. After the cask update, run `git pull --ff-only` to pick up the cask commit.

For the acceptance probes, compile the native views and client into the offscreen verification tool.

```sh
xcodebuild -project CodeShepherd.xcodeproj -scheme CodeShepherdVerify \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath .build/Verify build
verify="$PWD/.build/Verify/Build/Products/Debug/CodeShepherdVerify"
"$verify" existing
"$verify" live
"$verify" sessions /tmp/agenttracter-new-fixture
AGENTTRACTER_CODEX="$PWD/Tools/SessionChatFixture.py" "$verify" compact-activity .build/compact-activity-fixture
AGENTTRACTER_CODEX="$PWD/Tools/SessionChatFixture.py" "$verify" live-activity .build/live-activity-fixture
AGENTTRACTER_CODEX="$PWD/Tools/SessionChatFixture.py" "$verify" session-chat .build/session-chat-fixture
# Check double Return with delayed replies, then with an isolated Codex CLI and loopback provider.
CODESHEPHERD_VERIFY_COMPOSER_ONLY=1 AGENTTRACTER_CODEX="$PWD/Tools/SessionChatFixture.py" \
  "$verify" waterfall-navigation .build/composer-return
# Check matching and excluded submissions while reading older cards in Vertical.
for query in waterfall history; do
  CODESHEPHERD_VERIFY_SEARCH="$query" CODESHEPHERD_VERIFY_COMPOSER_ONLY=1 \
    AGENTTRACTER_CODEX="$PWD/Tools/SessionChatFixture.py" \
    "$verify" waterfall-navigation ".build/composer-search-$query" || break
done
CODESHEPHERD_VERIFY_DOUBLE_RETURN=1 python3 Tools/ConnectionRecoveryFixture.py "$verify" "$verify" managed
# Use a previous verifier as the first argument to check cache migration.
python3 Tools/ConnectionRecoveryFixture.py "$verify" "$verify" managed
python3 Tools/ConnectionRecoveryFixture.py "$verify" "$verify" existing
"$verify" subprocess-disconnect "$(mktemp -d .build/disconnect.XXXXXX)/run" "$PWD/Tools/SubprocessDisconnectFixture.py"
"$verify" goal
"$verify" operations /tmp/agenttracter-operations-fixture
"$verify" runs-render /tmp/agenttracter-runs-render
"$verify" trace /tmp/agenttracter-trace-fixture
"$verify" platform-render /tmp/agenttracter-platform-render
"$verify" prompt approval
"$verify" prompt option
approval_fixture="$(mktemp -d "$PWD/.build/approvals.XXXXXX")"
cp Tools/ApprovalFixture.py "$approval_fixture/app-server"
"$verify" approvals-render "$approval_fixture/render" "$approval_fixture/app-server"
profile_fixture="$(mktemp -d "$PWD/.build/decision-profile.XXXXXX")"
cp Tools/ApprovalFixture.py "$profile_fixture/app-server"
CODESHEPHERD_APPROVAL_MODEL_FIXTURE=1 "$verify" decision-profile-render "$profile_fixture/render" "$profile_fixture/app-server"
"$verify" parallel
CODEX_HOME="$(mktemp -d)" "$verify" render .build/CodeShepherd-preview.png
CODEX_HOME="$(mktemp -d)" "$verify" waterfall-render .build/waterfall-preview
```

`live` runs one short model turn. `sessions` runs two short turns and verifies offline restore and incremental refresh in a new fixture directory. The prompt and parallel checks use isolated test sessions with a harmless printf command, a sample choice, and simple arithmetic across two agents. `operations` exercises a due schedule, a real approval and subagent, local eval, recovery and a second manual run. The offscreen renders open no visible window and use example data. The waterfall run checks live selection, timing, handoffs, hooks, skill reads, and the Insights drill-down. To render Insights using copied local data, run `"$verify" insights-cache-render <cache-copy-directory> <png>` with a copy containing the `Sessions` directory and a consistent `telemetry.sqlite3` snapshot. Run the CodeShepherd scheme’s tests for event routing, schedule and eval persistence, and telemetry aggregation.

## Verification on the development Mac

- The native Unix client attached to the running App Server daemon (0.170.0) and reconnected while preserving the current session selection.
- The SwiftUI views rendered offscreen with real pending command and option requests. Replies went through the same workspace actions as the controls. Codex resolved both requests and continued their original turns.
- The installed CLI (0.169.1) produced two overlapping subagent runs. The session later reopened with three agent lanes and persisted activity, and its test history forked into a new session.
- A real Codex turn produced numeric OTLP metrics, event logs, and spans. A session-linked record opened the original session. Project Setup used the connected session’s MCP state when available and server configuration otherwise.
- The locally signed Release bundle builds for Intel and Apple silicon. The [performance baseline](docs/performance.md) records release results and the live-window check.

## Workflow schedules

In **Multi-Agent → Workflows**, select a saved workflow and choose **Schedule → Run Once** or **Run Daily**. Each occurrence uses the definition revision shown when you save the schedule. Review occurrences in **Runs → Schedules** and open the matching workflow run from there. Schedules skip occurrences due while CodeShepherd is closed or the Mac is asleep.

## Evaluation in CI

Compare saved outputs offline with the same exact-match and contains checks used in the app. Pass each saved grader and output revision as `UUID/version`.

```sh
bash Tools/EvalGate.sh dataset.json "$GRADER" "$BASELINE" "$CANDIDATE"
```

In **Evaluation → Datasets**, export a selected revision as JSON or CSV. Both file formats include its reviewed cases, grader versions, and saved outputs. The CSV has one row per record, preserves quoted multiline text, and uses a reversible apostrophe prefix to protect formula-like text when opened in a spreadsheet. The CI command accepts either file extension.

The command writes case IDs and verdicts as JSON. It returns 0 when all candidate outputs pass, 1 for a failed check or missing candidate output, and 2 for invalid input. It reads the supplied package locally and makes no model calls.

### Model judge repeatability

In **Evaluation → Graders**, save a **Model Judge** with the exact provider, model revision, and rubric. Select a reviewed case and a saved output version, then choose **Export Judge Input**. Run that unchanged request twice through your evaluator after approving any provider charges. Import one JSON array containing both measurements. Each object uses `id` (a distinct UUID per attempt), `inputDigest` (copied from the request), `provider`, `model`, `score` (finite JSON number), `label`, and optional `explanation`. The provider and model must match the saved definition. CodeShepherd records both measurements and shows the score difference and label agreement.

## Performance

See [Performance baseline](docs/performance.md) for release budgets and the benchmark command. Build, profile, and personal Xcode state files are ignored by Git.

## Upgrading from AgentTracter

This project was previously named AgentTracter. The App keeps its existing bundle identifier and Application Support paths so it can reopen saved sessions, telemetry and preferences. Existing `AGENTTRACTER_*` overrides and telemetry field names continue to work.

## Issues and license

Report bugs through [GitHub Issues](https://github.com/n0rvyn/codeshepherd/issues). Remove credentials, session contents and local paths from reports you make public.

CodeShepherd's original source is available under the [MIT License](LICENSE). The generated OpenTelemetry bindings retain the [upstream license](CodeShepherd/OTLPBindings/OpenTelemetry-LICENSE.txt). External runtimes and dependencies are subject to their own terms.
