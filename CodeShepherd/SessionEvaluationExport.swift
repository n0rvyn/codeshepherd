import Foundation

enum SessionEvaluationExport {
    private static let timestampFormat = Date.ISO8601FormatStyle.iso8601.year().month().day()
        .time(includingFractionalSeconds: true).timeZone(separator: .omitted)

    private struct TaskContext: Encodable {
        let id: UUID
        let session: String
        let origin: SessionOrigin
        let started: Date
        let revision: Int
    }

    private struct TurnContext: Encodable {
        let turn: String
        let status: String
        let ended: Date
        let deliveryIDs: [UUID]
        let executionTokens: Int?
        let executionCost: Decimal?
        let executionCostEstimated: Bool?
        let executionDuration: TimeInterval?
        let gitLimitation: String?

        init(_ terminal: SessionEvaluation.Terminal) {
            turn = terminal.turn
            status = terminal.status
            ended = terminal.ended
            deliveryIDs = terminal.deliveryIDs
            executionTokens = terminal.executionTokens
            executionCost = terminal.executionCost
            executionCostEstimated = terminal.executionCostEstimated
            executionDuration = terminal.executionDuration
            gitLimitation = terminal.gitLimitation
        }
    }

    private struct ProfileRecord: Encodable {
        let invocationID: UUID
        let source: String
        let profile: SessionEvaluationProfile
    }

    private struct Persisted: Encodable {
        let task: TaskContext
        let attempt: SessionEvaluation.Attempt
        let specification: SessionEvaluation.Specification?
        let specificationSources: [SessionEvaluation.Source]
        let evaluatorInvocations: [SessionEvaluation.Invocation]
        let evaluatorProfiles: [ProfileRecord]
        let savedTurnContext: TurnContext?
        let repairDispatches: [SessionEvaluation.Dispatch]
        let humanFeedback: [SessionEvaluation.Outcome]
    }

    static func invocations(for task: SessionEvaluation, attemptID: UUID) -> [SessionEvaluation.Invocation] {
        task.invocations.filter { $0.role == .evaluator && $0.attempt == attemptID }
    }

    static func make(task: SessionEvaluation, attemptID: UUID,
                     profileRevisions: [Int: SessionEvaluationProfile] = [:], exportedAt: Date = .now) throws -> Data {
        guard let attempt = task.attempts.first(where: { $0.id == attemptID }), attempt.ended != nil else {
            throw SessionEvaluationError.unavailable
        }
        let specification = task.specifications.first { $0.version == attempt.version }
        let sourceIDs = Set((specification?.sourceIDs ?? []) + (specification?.criteria.flatMap(\.sources) ?? []))
        var seenSources: Set<String> = []
        let sources = (task.sources + (task.clarifications ?? []) + (task.referenceSources ?? []) + task.pendingSources)
            .filter { sourceIDs.contains($0.id) && seenSources.insert($0.id).inserted }
        let invocations = invocations(for: task, attemptID: attemptID)
        var profiles: [ProfileRecord] = []
        var requests: [JSONObject] = []
        var unavailable: JSONObject = [
            "exactOnWireRequests": "The app did not save the serialized transport request or headers.",
            "originalProviderResponses": "The app saved response text after redaction, without the full provider envelope.",
            "perRowValidationTrace": "Only saved verdict rows and recorded issues are available."
        ]

        if specification == nil { unavailable["specification"] = "The matching specification revision is absent." }
        if invocations.isEmpty { unavailable["evaluatorInvocations"] = "No Evaluator invocation was saved for this attempt." }

        for invocation in invocations {
            let invocationID = invocation.id.uuidString
            var missing: JSONObject = [:]
            let pinned = task.evaluator
            let target = task.evaluatorTarget
            if matches(pinned, invocation) {
                profiles.append(.init(invocationID: invocation.id, source: "taskPinnedProfile", profile: pinned))
            } else if let historic = profileRevisions[invocation.profileVersion], matches(historic, invocation) {
                profiles.append(.init(invocationID: invocation.id, source: "storedProfileRevision", profile: historic))
            } else {
                missing["profile"] = "No matching saved profile definition."
            }

            if matches(pinned, invocation), pinned.version == invocation.promptVersion,
               invocation.schemaVersion == SessionEvaluation.judgmentSchemaVersion,
               invocation.runtime == (target.runtime ?? .api), invocation.provider == target.provider,
               invocation.route == target.destination,
               let body = try? SessionEvaluationDecision.makeRequest(profile: pinned, input: invocation.input, target: target),
               let request = try? JSONSerialization.jsonObject(with: body) {
                requests.append(["invocationID": invocationID, "profileVersion": invocation.profileVersion,
                                 "promptVersion": invocation.promptVersion, "applicationRequest": request])
            } else {
                missing["applicationRequest"] = "A compatible request builder and matching pinned destination could not be established."
            }
            if invocation.output == nil { missing["responseText"] = "No response text was saved for this invocation." }
            if invocation.attachments?.isEmpty == false {
                missing["attachmentContents"] = "Attachment contents were not retained in the saved application request."
            }
            if !missing.isEmpty { unavailable[invocationID] = missing }
        }

        let turn = task.terminals.last { $0.turn == attempt.turn }.map(TurnContext.init)
        let persisted = Persisted(task: .init(id: task.id, session: task.session, origin: task.origin,
                                               started: task.started, revision: task.revision),
                                  attempt: attempt, specification: specification, specificationSources: sources,
                                  evaluatorInvocations: invocations, evaluatorProfiles: profiles, savedTurnContext: turn,
                                  repairDispatches: task.dispatches.filter {
                                      $0.attempt == attemptID || $0.id == attempt.repairDispatchID
                                  },
                                  humanFeedback: task.outcomes.filter { $0.attempt == attemptID })
        var reconstructed: JSONObject = ["evaluatorRequests": requests]
        if let specification {
            let saved = Set(attempt.results.map(\.criterion))
            reconstructed["criterionIDsWithoutSavedVerdicts"] = specification.criteria.map(\.id).filter { !saved.contains($0) }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(timestampFormat))
        }
        let record = try JSONSerialization.jsonObject(with: encoder.encode(persisted))
        let timestamp = exportedAt.formatted(timestampFormat)
        let envelope: JSONObject = [
            "format": "codeshepherd.evaluation-evidence", "schemaVersion": 1, "exportedAt": timestamp,
            "redactionApplied": true,
            "recordNotes": [
                "evaluatorInvocations.input": "Original saved Evaluator input, with export redaction.",
                "evaluatorInvocations.output": "Saved raw response text, with storage and export redaction.",
                "attempt": "Saved evidence, verdicts and attempt-level validation issues.",
                "savedTurnContext": "Saved task context, which can change after the attempt.",
                "reconstructed": "Generated during export from saved records. No validation was rerun."
            ],
            "persisted": record, "reconstructed": reconstructed, "unavailable": unavailable
        ]
        var redactor = Redactor()
        return try JSONSerialization.data(withJSONObject: redactor.redact(envelope), options: [.prettyPrinted, .sortedKeys])
    }

    private static func matches(_ profile: SessionEvaluationProfile, _ invocation: SessionEvaluation.Invocation) -> Bool {
        profile.role == invocation.role && profile.version == invocation.profileVersion &&
            profile.provider == invocation.provider && profile.model == invocation.model
    }

    private struct Redactor {
        private var aliases: [String: String] = [:]

        private static let urlPattern = try? NSRegularExpression(pattern: #"(?i)\bhttps?://[^\s<>"'\x60]+"#)
        private static let credentialKeys: Set<String> = [
            "authorization", "proxyauthorization", "cookie", "setcookie", "apikey", "xapikey", "password", "passphrase",
            "secret", "clientsecret", "accesstoken", "refreshtoken", "idtoken", "authtoken", "token", "privatekey",
            "credential", "credentials", "credentialenvironment"
        ]

        mutating func redact(_ value: Any) throws -> Any {
            switch value {
            case let object as JSONObject:
                var clean: JSONObject = [:]
                for (key, item) in object {
                    let keyName = key.lowercased().filter { $0.isLetter || $0.isNumber }
                    let isCredential = Self.credentialKeys.contains(keyName) ||
                        ["apikey", "password", "accesstoken", "authtoken", "secret", "privatekey"].contains {
                            keyName.hasSuffix($0)
                        }
                    let safeKey = redactText(key)
                    let exportedKey = safeKey == key ? key : redactedAlias(key)
                    clean[exportedKey] = isCredential ? "[redacted]" : try redact(item)
                }
                return clean
            case let items as [Any]:
                return try items.map { try redact($0) }
            case let string as String:
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
                   let parsed = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) {
                    let options: JSONSerialization.WritingOptions = [.sortedKeys]
                    let original = try JSONSerialization.data(withJSONObject: parsed, options: options)
                    let sanitized = try JSONSerialization.data(withJSONObject: redact(parsed), options: options)
                    return original == sanitized ? string : String(decoding: sanitized, as: UTF8.self)
                }
                return redactText(string)
            default:
                return value
            }
        }

        private mutating func redactText(_ original: String) -> String {
            var text = original
            if let urlPattern = Self.urlPattern {
                let matches = urlPattern.matches(in: original, range: NSRange(original.startIndex..., in: original))
                for match in matches.reversed() {
                    guard let range = Range(match.range, in: original),
                          var url = URLComponents(string: String(original[range])),
                          url.user != nil || url.password != nil || url.query != nil || url.fragment != nil else { continue }
                    url.user = nil
                    url.password = nil
                    url.query = nil
                    url.fragment = nil
                    guard let clean = url.string else { continue }
                    text.replaceSubrange(range, with: clean)
                }
            }
            let redacted = EvaluationPrivacy.redact(text)
            // A value made entirely of a credential can also be a reference ID.
            return redacted == "[redacted]" && redacted != original ? redactedAlias(original) : redacted
        }

        private mutating func redactedAlias(_ value: String) -> String {
            if let alias = aliases[value] { return alias }
            let alias = "[redacted-" + UUID().uuidString.lowercased() + "]"
            aliases[value] = alias
            return alias
        }
    }
}
