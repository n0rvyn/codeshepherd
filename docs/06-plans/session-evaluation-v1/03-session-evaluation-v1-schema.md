# Code Shepherd — Session Evaluation V1 schema field contract

Logical field dictionary, not a migration or a literal provider JSON Schema. Reuse existing typed models and map these names to the implemented contract; only add missing semantics. Keep schemas read-only in profile settings. IDs and versions are engine-owned durable identities; model-generated draft IDs are validated and mapped before persistence.

## 1. Specification Generator input

| Field | Type | Meaning |
|---|---|---|
| original_intent | MessageRef[] | Selected real user messages, exact text (subject to labeled redaction), stable ID and chronological order |
| conversation_context | ContextRef[] | Relevant reference messages, including prior assigned messages if needed; not direct requirements |
| project_context | ContextRef[] | Relevant project context and explicitly authorized applicable constraints |
| previous_specification | Specification or null | Prior approved/draft revision for an update; null for new task |
| user_clarifications | MessageRef[] | Explicit clarifications/corrections with source IDs |

MessageRef includes message_id, text and sequence/order; ContextRef includes source_ref, content and authority/context classification. Excluded messages are not direct intent. Preserve original messages separately from generated summaries.

## 2. Specification Generator output

| Field | Type | Rules |
|---|---|---|
| interpreted_goal | string | Single coherent natural-language description, may contain multiple outcomes |
| explicit_requirements | string[] | Requirements grounded in designated user intent |
| assumptions | string[] | Inferences, not automatically approved requirements |
| clarification_required | boolean | True when material uncertainty blocks acceptance |
| clarification_questions | string[] | Focused questions; empty when none |
| success_criteria | Criterion[] | Flat list, no fixed count; draft may be incomplete while clarification is pending |

### Criterion

| Field | Type | Rules |
|---|---|---|
| id | string | Unique within task; preserve identity when meaning unchanged |
| assertion | string | One independently verifiable outcome or constraint |
| required | boolean | Whether required for overall success |
| source_refs | string[] | Valid designated intent/clarification references |
| validation_method | enum | deterministic, semantic, hybrid |
| evidence_requirements | string[] | What observations would establish the assertion |
| pass_condition | string | Sufficient affirmative evidence |
| fail_condition | string | Evidence demonstrating non-satisfaction |

For a finalized specification, require a nonempty goal and criteria, valid unique IDs, provenance, coherent conditions, and resolution of material ambiguities. Deterministic validation descriptions are not executable authorization; map to supported checks in the engine or report unavailable. Unknown semantics are defined globally in the evaluator instructions; no new field is required.

## 3. Evaluator input

| Field | Type | Meaning |
|---|---|---|
| original_intent | MessageRef[] | Task-bound original intent |
| interpreted_goal | string | Approved goal |
| specification_version | string or integer | Engine-owned approved revision identifier |
| success_criteria | Criterion[] | Applicable criteria requiring semantic or hybrid judgment |
| evidence_snapshot | Evidence[] | Current task/turn/version-bound evidence with provenance |
| verification_results | VerificationResult[] | Validated deterministic results, including applicability and limitations |
| evidence_limitations | string[] | Missing, conflicting, stale or unattributable evidence |

Evidence includes evidence_id, kind, source_ref, content or supplied representation, captured_at, and relevant turn/revision provenance. A reference without its necessary content is not sufficient evidence for a tool-free model. VerificationResult includes criterion_id, result/status, evidence_refs and limitations; engine determines validity and merges deterministic-only results.

## 4. Evaluator output

| Field | Type | Rules |
|---|---|---|
| specification_issues | string[] | Material conflicts or defects; empty if none; never silently change approved criteria |
| judgments | Judgment[] | Exactly one entry per requested criterion |

### Judgment

| Field | Type | Rules |
|---|---|---|
| criterion_id | string | Must match a requested criterion |
| verdict | enum | PASS, FAIL, UNKNOWN |
| rationale | string | Concise evidence-grounded explanation |
| evidence_refs | string[] | Only IDs present in current evidence; PASS requires affirmative supporting evidence |
| missing_evidence | string[] | Missing or conflicting observations; empty if none |
| corrective_feedback | string or null | Actionable scoped correction for FAIL when possible; null for PASS/UNKNOWN |

Validate exact coverage, references and semantic invariants; malformed/refused/truncated output is an invocation failure, not a task FAIL. Missing evidence is UNKNOWN, not Pending. Pending belongs to lifecycle state. No overall score or confidence field. Material specification issues block unsafe automatic action and require review.

## 5. Profile configuration (engine-managed contract)

| Field | Type | Ownership |
|---|---|---|
| profile_id, role | ID, enum | Engine; two typed roles |
| name, description | string | Editable |
| provider_route, model | reference/string | Editable, validated against supported provider configuration |
| system_instructions, user_prompt_template | string | Editable, versioned |
| reasoning_effort, temperature | optional enum/number | Editable only when supported |
| max_output_tokens | positive integer | Editable, provider-validated |
| output_schema_id, schema_version | ID/version | Read-only typed contract |
| profile_revision, prompt_version | version | Engine-generated on applied changes |

Test/Validate is an action, not a model output field. Credentials are not stored in these prompt fields.

## 6. Persistence and lifecycle (logical fields; reuse existing structures)

| Record | Fields / relationships |
|---|---|
| Evaluation task | evaluation_id, session/runtime binding, created_at, lifecycle status, approved specification revision, pinned profile revisions and destination, consent/activation state |
| Message membership | session_id, message_id, evaluation_id; unique direct ownership per session/message; reference context not subject to ownership uniqueness |
| Specification revision | evaluation_id, revision_id, original message references, generator output, user corrections, approval state, prior revision reference |
| Attempt | attempt_id, evaluation_id, specification revision, correlated turn ID, evidence snapshot reference, judgments and methods, automatic/manual designation, lifecycle status, timestamps |
| Feedback dispatch | stable dispatch ID, evaluation/attempt/version references, actionable FAIL feedback, delivery state and correlated repair turn |
| Budget ledger | evaluation_id, automatic attempts used, repair rounds used, model requests dispatched, approved allowance/renewals; immutable accounting across revisions and switches |
| Invocation receipt | evaluation/attempt or generation reference, actual model/provider/redacted route, prompt/profile/schema revision, request/response reference, usage, latency, cost and failure status where known |
| Human feedback | evaluation_id, attempt_id, specification revision, original task resolved: yes/no, timestamp; no record means unreviewed |
| View selection | selected evaluation ID scoped to session; separate from active workflow identity |

Overall completion is derived by Core Engine from required criteria and resolved blockers. Required UNKNOWN blocks automatic repair under the existing plan; only actionable FAIL feedback may be dispatched when eligible. Manual checks never restart automatic loops. No budget reset on view change, revision, pause or restart. Preserve historical outcomes as snapshots rather than claiming they describe current repository state.

Provider JSON Schema should use concrete object/array types, enums, nullable fields and required keys according to provider support; apply additional semantic and referential validation in application code. The tables above intentionally avoid guessing the current Swift/SQLite field names or provider dialect.
