---
type: plan
status: complete
contract_version: 2
tags: [codeshepherd, session-evaluation, evidence-export]
refs: []
---

# Evaluation Evidence & Logs download

**Goal:** Save one redacted, provenance-aware JSON export for the selected Evaluation attempt.

**Architecture:** Snapshot the task and attempt already shown by Evidence & Logs. An export-only builder projects saved records into a versioned JSON document. The existing macOS JSON file exporter writes the document to the user-selected path.

**Tech Stack:** Swift, SwiftUI, Foundation JSON encoding, existing SQLite read APIs, and XcodeGen.

**Project context contract:** Missing.

**Threat model:** Included below.

**Pre-flight risks:**
- The sheet currently identifies the attempt by UUID but resolves criteria and numbering through the current task selection. Bind export to the owning task and selected attempt at all three inspector entry points.
- An invocation records the Evaluator input before request construction and response text after redaction. It has no serialized HTTP request, full provider response, or separate per-row validator trace.
- Approving a new destination replaces the task's pinned profiles and targets. Use the selected invocation's persisted revision and route. An unmatched current profile cannot stand in for the historical configuration.

## Impact Map

**User path:** Sessions → Evaluation → Evidence & Logs → Download Evidence & Logs → macOS Save dialog.

**Data path:** Saved task and attempt → attempt-scoped projection → export-only redaction → JSON save.

**Shared surfaces:** The existing Evidence & Logs sheet, EvaluationDocument, saved invocation/profile records, and existing request serialization for an optional reconstruction.

**Existing consumers:** The matrix criterion cell, attempt history inspector, and View Evidence & Logs button all open the same sheet.

**Must remain unchanged:** Evaluator, evidence collection, request budgets, validator, stored records, and automatic repair. Export performs no model call, evidence refresh, or database write.

**Regression checks:** Use an old attempt differing from the latest, a selected criterion, and a partial or failed evaluation. Verify whole-attempt export, record identity, disclosure of unavailable fields, and row equality before and after export.

## Threat Model

- Logs, diffs, model replies, prompts, and URLs can embed credentials or untrusted text. Encode them as data. Generate the default filename from the attempt ID and let the native Save dialog choose the destination.
- Build the entire document in memory and redact before handing any bytes to the exporter. Reuse the existing credential matcher, mask credential-keyed values in nested objects, and strip URL user info, query and fragment data from destination URLs. Sanitize embedded JSON at the value level so the resulting export stays valid JSON. Apply text redaction to non-JSON logs and replies. Include an export-redaction marker. Preserve reference equality with consistent aliases if any identifier needs redaction.
- Keep authorization headers, credentials, and runtime environment dumps outside the projection. If encoding or sanitizing fails, show the error in the sheet and offer no file. Use the system FileDocument save path and avoid app-managed intermediate files.

### Task 1: Assemble the selected attempt and label provenance

**Files:**
- Create: `CodeShepherd/SessionEvaluationExport.swift`.
- Modify: `CodeShepherd/OperationsStore.swift` for a read-only, role-and-revision profile lookup.
- Regenerate: `CodeShepherd.xcodeproj/project.pbxproj` with XcodeGen for the new source file.
- Test: `Tests/SessionEvaluationTests.swift`.

**Depends on:** None.

**Expected outcome:** The export is self-contained for the selected attempt and makes the source of each request, response, and validation field clear.

**Task Contract:**
- Expected behavior: Opening the exported JSON shows what the Evaluator saw, what the app saved, and which details have been reconstructed or are unavailable.
- Automated verify: Use stored fixtures with overlapping attempt IDs in different tasks, two specification revisions, a changed profile, and partial or absent invocation data.
- Real path verify: Create the export from a read-only snapshot of an existing historical attempt and compare it with the saved input, evidence, response and result records.
- Manual/device verify: Covered by Task 2.

**Steps:**
1. Define a versioned envelope with an export timestamp and distinct `persisted`, `reconstructed`, and `unavailable` sections. Use ISO 8601 timestamps and retain original IDs, ordering and references. Include the owning task and session IDs, origin, attempt metadata and complete evidence snapshot, matching specification revision, linked Evaluator invocations, any saved dispatch and human-feedback records tied to the attempt, and the saved execution status and timing for the linked turn when available. Label turn metadata as saved task context since it can be updated after the attempt. Exclude unrelated attempts and invocations.
2. Include the original saved Evaluator input without regeneration, the saved provider response text with its existing redaction, persisted verdicts and citations, and recorded validation outcomes including attempt and invocation issues, specification warnings, and unvalidated rows. Label unvalidated-row coverage as reconstructed from approved criterion IDs and saved rows. Leave per-row rejection reasons unavailable when the app only recorded a general issue. Include invocation, model, served model, schema, route, profile and prompt revisions, response ID, usage, and timestamps as saved. Keep timeout and legacy local-only attempts exportable with explicit unavailable fields.
3. Include a saved profile definition only when its role, provider, model and revision match the invocation. Prefer the matching pinned snapshot. A historical registry lookup is read-only, and its result is identified as a stored profile definition. Rebuild an application request envelope only if the invocation's schema has a compatible builder and its pinned runtime, destination and profile can be established. Label it reconstructed and include its source revisions. Keep the exact on-wire request, unredacted provider response, or unrecorded validation details unavailable. Do not reconstruct a verdict or rerun validation.
4. Apply export-only redaction across the complete projection, including nested request JSON, evidence, response text and errors. Test that the resulting JSON parses and that credential values are absent while record references still resolve.

**Verify:** Run `xcodebuild -project CodeShepherd.xcodeproj -scheme CodeShepherd -destination 'platform=macOS' -derivedDataPath .build/Xcode -only-testing:CodeShepherdTests/SessionEvaluationTests test`. Verify valid JSON, correct task/attempt ownership, complete evidence, partial results, historical compatibility, stable references, secret masking, and unchanged source records.

### Task 2: Add the download button to Evidence & Logs

**Files:**
- Modify: `CodeShepherd/SessionEvaluationView.swift`.
- Extend: `Tools/SessionEvaluationVerify.swift` only if required to drive and verify the existing sheet.

**Depends on:** Task 1

**Expected outcome:** Download Evidence & Logs appears beside Done and opens one native Save dialog for the displayed attempt.

**Task Contract:**
- Expected behavior: From the sheet, including when it was opened on a single criterion, the download saves the entire selected attempt to a JSON file.
- Automated verify: Run the focused macOS suite and use the existing Evaluation fixture to verify the saved file's attempt ID, evidence count, and response metadata.
- Real path verify: Open an older attempt through the matrix and through Evaluation History. Save a file using the native dialog and compare both exports against the same saved attempt.
- Manual/device verify: Inspect the rendered footer, confirm Done and Open in Workflow still work, then cancel Save and confirm the sheet stays open.

**Steps:**
1. Bind the inspection payload to its owning task and exact attempt at all existing entry points. Add one button to the footer and reuse the app's EvaluationDocument and fileExporter pattern. Suggest `evaluation-evidence-<attempt-id>.json`. Enable the action once the attempt has ended, including attempts that ended with errors.
2. Keep the sheet open during Save. Report a genuine export failure in the sheet and treat cancellation as a normal exit from the Save dialog.
3. Build and open the project-local review app. Verify the native Save path with isolated fixtures, including that choosing a criterion changes only what the sheet displays and preserves the full attempt in the file.

**Verify:** Run the focused test command from Task 1, then use the project-local review build and the Evaluation fixture to read back the user-selected JSON file. It must identify the older attempt, include evidence beyond the focused criterion, and leave the saved task and request counts intact.

## Decisions

None.
