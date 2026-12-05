import Foundation
import Darwin
import SQLite3

struct RunTemplate: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var version: Int
    var name: String
    var directory: String
    var prompt: String
    var profile: AgentLaunchProfile?
}

struct RunSchedule: Codable, Equatable, Identifiable, Sendable {
    enum Destination: Equatable, Sendable {
        case template(RunTemplate), workflow(WorkflowDefinition)

        var name: String {
            switch self {
            case .template(let template): template.name
            case .workflow(let workflow): workflow.name
            }
        }

        var version: Int {
            switch self {
            case .template(let template): template.version
            case .workflow(let workflow): workflow.version
            }
        }

        var title: String {
            switch self {
            case .template: "Template"
            case .workflow: "Workflow"
            }
        }
    }

    enum Rule: Codable, Equatable, Sendable {
        case once
        case daily(hour: Int, minute: Int, zone: String)

        func next(after date: Date) -> Date? {
            guard let (calendar, time) = dailyClock,
                  let day = calendar.dateInterval(of: .day, for: date),
                  let first = firstMatch(from: day.start, time: time, calendar: calendar) else { return nil }
            if first > date { return first }
            return firstMatch(from: day.end, time: time, calendar: calendar)
        }

        func isRepeatedOccurrence(_ date: Date) -> Bool {
            guard let (calendar, time) = dailyClock,
                  calendar.dateComponents([.hour, .minute, .second], from: date) == time,
                  let start = calendar.dateInterval(of: .day, for: date)?.start,
                  let first = firstMatch(from: start, time: time, calendar: calendar) else { return false }
            return first < date && calendar.timeZone.secondsFromGMT(for: first) != calendar.timeZone.secondsFromGMT(for: date)
        }

        private var dailyClock: (Calendar, DateComponents)? {
            guard case let .daily(hour, minute, zone) = self,
                  let timeZone = TimeZone(identifier: zone) else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            return (calendar, DateComponents(hour: hour, minute: minute, second: 0))
        }

        private func firstMatch(from dayStart: Date, time: DateComponents, calendar: Calendar) -> Date? {
            // Starting inside the repeated hour can return its second copy even with .first.
            calendar.nextDate(after: dayStart.addingTimeInterval(-1), matching: time, matchingPolicy: .strict,
                              repeatedTimePolicy: .first, direction: .forward)
        }
    }

    enum State: String, Codable, Sendable { case active, paused, finished, missed }

    var id: UUID
    var destination: Destination
    var rule: Rule
    var nextAt: Date?
    var state: State

    private enum CodingKeys: String, CodingKey { case id, template, workflow, rule, nextAt, state }

    init(id: UUID, destination: Destination, rule: Rule, nextAt: Date?, state: State) {
        self.id = id
        self.destination = destination
        self.rule = rule
        self.nextAt = nextAt
        self.state = state
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let template = try values.decodeIfPresent(RunTemplate.self, forKey: .template)
        let workflow = try values.decodeIfPresent(WorkflowDefinition.self, forKey: .workflow)
        let destination: Destination
        switch (template, workflow) {
        case (.some(let template), nil): destination = .template(template)
        case (nil, .some(let workflow)): destination = .workflow(workflow)
        default: throw OperationsError.invalidSchedule
        }
        try self.init(id: values.decode(UUID.self, forKey: .id), destination: destination,
                      rule: values.decode(Rule.self, forKey: .rule), nextAt: values.decodeIfPresent(Date.self, forKey: .nextAt),
                      state: values.decode(State.self, forKey: .state))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(rule, forKey: .rule)
        try values.encodeIfPresent(nextAt, forKey: .nextAt)
        try values.encode(state, forKey: .state)
        switch destination {
        case .template(let template): try values.encode(template, forKey: .template)
        case .workflow(let workflow): try values.encode(workflow, forKey: .workflow)
        }
    }
}

struct OperationRun: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case queued, creatingThread, ready, dispatching, running, completed, failed, interrupted
    }

    var id: UUID
    var template: RunTemplate
    var scheduleID: UUID?
    var scheduledAt: Date?
    var createdAt: Date
    var state: State
    var thread: String?
    var turn: String?
    var issue: String?
    var handoffs: [WorkflowHandoff]?
    var profileLaunch: AgentProfileLaunch?
}

struct RunResponse: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var thread: String
    var turn: String
    var text: String
}

struct RunEval: Codable, Equatable, Identifiable, Sendable {
    typealias Check = EvalTextCheck

    var id: UUID
    var version: Int
    var runID: UUID
    var response: RunResponse
    var check: Check
    var expected: String
}

struct RunEvalResult: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var evalID: UUID
    var evalVersion: Int
    var checkedAt: Date
    var passed: Bool
}

enum OperationsError: LocalizedError {
    case invalidTemplate, invalidSchedule, staleEdit, unavailableResponse, emptyExpectation, missingTurn

    var errorDescription: String? {
        switch self {
        case .invalidTemplate: "Enter a name, project folder, and prompt."
        case .invalidSchedule: "Choose a future time for the run."
        case .staleEdit: "This record changed. Reopen it to edit the latest version."
        case .unavailableResponse: "Choose a saved final response from this run."
        case .emptyExpectation: "Enter the text to check for."
        case .missingTurn: "Codex did not return the turn ID."
        }
    }
}

actor OperationsStore {
    struct Snapshot {
        var templates: [RunTemplate] = []
        var schedules: [RunSchedule] = []
        var runs: [OperationRun] = []
        var evals: [RunEval] = []
        var results: [RunEvalResult] = []
    }

    private let directory: URL
    private var database: Database?
    private var schedulerLease: FileHandle?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL) { self.directory = directory }

    func acquireScheduler() throws -> Bool {
        if schedulerLease != nil { return true }
        let db = try open()
        let url = directory.appending(path: "scheduler.lock")
        let descriptor = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let reason = errno
            if reason == EWOULDBLOCK { return false }
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
        // A prior process could have left an empty Codex thread. No turn can have started here.
        let unprepared: [OperationRun] = try rows(db, "SELECT payload FROM runs WHERE state = 'creatingThread'")
        for prior in unprepared {
            var run = prior
            run.state = .queued
            _ = try update(run, from: prior)
        }
        schedulerLease = handle
        return true
    }

    func snapshot() throws -> Snapshot {
        let db = try open()
        return try Snapshot(
            templates: rows(db, "SELECT payload FROM templates AS t WHERE version = (SELECT MAX(version) FROM templates WHERE id = t.id) ORDER BY rowid DESC"),
            schedules: rows(db, "SELECT payload FROM schedules ORDER BY rowid DESC"),
            runs: rows(db, "SELECT payload FROM runs ORDER BY rowid DESC"),
            evals: rows(db, "SELECT payload FROM evals AS e WHERE version = (SELECT MAX(version) FROM evals WHERE id = e.id) ORDER BY rowid DESC"),
            results: rows(db, "SELECT payload FROM eval_results ORDER BY rowid DESC")
        )
    }

    func saveTemplate(_ draft: RunTemplate) throws -> RunTemplate {
        var template = draft
        template.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        template.directory = draft.directory.trimmingCharacters(in: .whitespacesAndNewlines)
        template.prompt = draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.name.isEmpty, !template.directory.isEmpty, !template.prompt.isEmpty else {
            throw OperationsError.invalidTemplate
        }
        let db = try open()
        try db.transaction {
            try requireLatest(db, table: "templates", id: draft.id, version: draft.version)
            if let profile = template.profile {
                guard try savedProfile(profile.reference, in: db) == profile else { throw OperationsError.staleEdit }
                let active = try activeProfile(profile.id, in: db)
                if active != profile.reference {
                    let previous: [RunTemplate] = try rows(db, "SELECT payload FROM templates WHERE id = ? AND version = ?",
                                                           [.text(draft.id.uuidString), .integer(Int64(draft.version))])
                    guard previous.first?.profile == profile else { throw OperationsError.staleEdit }
                }
            }
            template.version += 1
            try db.query("INSERT INTO templates VALUES (?, ?, ?)", [
                .text(template.id.uuidString), .integer(Int64(template.version)), try encode(template)
            ])
        }
        return template
    }

    func agentProfiles() throws -> AgentProfileLibrary {
        let db = try open()
        let revisions: [AgentLaunchProfile] = try rows(db, "SELECT payload FROM agent_profile_versions ORDER BY rowid DESC")
        let applied: [AgentLaunchProfile] = try rows(db, """
            SELECT version.payload FROM agent_profile_versions AS version
            JOIN agent_profile_applied AS applied ON applied.id = version.id AND applied.version = version.version
            """)
        return AgentProfileLibrary(revisions: revisions, active: Set(applied.map(\.reference)))
    }

    func saveAgentProfile(_ draft: AgentLaunchProfile) throws -> AgentLaunchProfile {
        var revision = draft
        revision.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        revision.model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
        revision.provider = draft.provider.trimmingCharacters(in: .whitespacesAndNewlines)
        revision.restoredFrom = nil
        try revision.validate()
        let db = try open()
        return try db.transaction {
            try requireLatest(db, table: "agent_profile_versions", id: draft.id, version: draft.version)
            return try insertProfile(revision, after: draft.version, in: db)
        }
    }

    func applyAgentProfile(_ selected: AgentLaunchProfile.Reference,
                           expected: AgentLaunchProfile.Reference?, restore: Bool) throws -> AgentLaunchProfile {
        let db = try open()
        return try db.transaction {
            guard try activeProfile(selected.id, in: db) == expected,
                  var revision = try savedProfile(selected, in: db)
            else { throw OperationsError.staleEdit }
            if restore {
                guard let expected, selected.version < expected.version else { throw OperationsError.staleEdit }
                var latest = selected.version
                try db.query("SELECT MAX(version) FROM agent_profile_versions WHERE id = ?", [.text(selected.id.uuidString)]) {
                    latest = Int(sqlite3_column_int64($0, 0))
                }
                revision.restoredFrom = selected.version
                revision = try insertProfile(revision, after: latest, in: db)
            } else if let expected, selected.version < expected.version {
                throw OperationsError.staleEdit
            }
            try db.query("""
                INSERT INTO agent_profile_applied VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET version = excluded.version
                """, [.text(revision.id.uuidString), .integer(Int64(revision.version))])
            return revision
        }
    }

    private func activeProfile(_ id: UUID, in db: Database) throws -> AgentLaunchProfile.Reference? {
        var reference: AgentLaunchProfile.Reference?
        try db.query("SELECT version FROM agent_profile_applied WHERE id = ?", [.text(id.uuidString)]) {
            reference = .init(id: id, version: Int(sqlite3_column_int64($0, 0)))
        }
        return reference
    }

    private func savedProfile(_ reference: AgentLaunchProfile.Reference, in db: Database) throws -> AgentLaunchProfile? {
        let saved: [AgentLaunchProfile] = try rows(db, "SELECT payload FROM agent_profile_versions WHERE id = ? AND version = ?",
                                                    [.text(reference.id.uuidString), .integer(Int64(reference.version))])
        return saved.first
    }

    private func insertProfile(_ value: AgentLaunchProfile, after previous: Int, in db: Database) throws -> AgentLaunchProfile {
        guard previous < Int.max else { throw OperationsError.staleEdit }
        var revision = value
        revision.version = previous + 1
        try db.query("INSERT INTO agent_profile_versions VALUES (?, ?, ?)",
                     [.text(revision.id.uuidString), .integer(Int64(revision.version)), try encode(revision)])
        return revision
    }

    func schedule(template: RunTemplate, rule: RunSchedule.Rule, first: Date, now: Date = .now) throws -> RunSchedule {
        try schedule(destination: .template(template), rule: rule, first: first, now: now)
    }

    func schedule(destination: RunSchedule.Destination, rule: RunSchedule.Rule, first: Date, now: Date = .now) throws -> RunSchedule {
        let db = try open()
        switch destination {
        case .template(let template): try requireSaved(template, in: db)
        case .workflow(let workflow): try requireSaved(workflow, in: db)
        }
        guard first > now, first.timeIntervalSinceReferenceDate.isFinite else { throw OperationsError.invalidSchedule }
        if case let .daily(hour, minute, zone) = rule,
           !(0..<24 ~= hour && 0..<60 ~= minute && TimeZone(identifier: zone) != nil) {
            throw OperationsError.invalidSchedule
        }
        let schedule = RunSchedule(id: UUID(), destination: destination, rule: rule, nextAt: first, state: .active)
        try write(schedule, in: db)
        return schedule
    }

    func setSchedulePaused(_ paused: Bool, id: UUID, now: Date = .now) throws {
        let db = try open()
        try db.transaction {
            let values: [RunSchedule] = try rows(db, "SELECT payload FROM schedules WHERE id = ?", [.text(id.uuidString)])
            guard var schedule = values.first else { return }
            if paused, schedule.state == .active {
                schedule.state = .paused
            } else if !paused, schedule.state == .paused {
                if schedule.nextAt.map({ $0 <= now }) == true {
                    schedule.nextAt = schedule.rule.next(after: now)
                }
                schedule.state = schedule.nextAt == nil ? .missed : .active
            } else { return }
            try write(schedule, in: db)
        }
    }

    @discardableResult
    func claimDue(through now: Date, after availableSince: Date) throws -> Bool {
        let db = try open()
        var changed = false
        try db.transaction {
            let due: [RunSchedule] = try rows(db, "SELECT payload FROM schedules WHERE due <= ? ORDER BY due",
                                              [.number(now.timeIntervalSinceReferenceDate)])
            for var schedule in due {
                guard let occurrence = schedule.nextAt else { continue }
                let missed = occurrence <= availableSince || schedule.rule.isRepeatedOccurrence(occurrence)
                if !missed {
                    switch schedule.destination {
                    case .template(let template):
                        let run = OperationRun(id: UUID(), template: template, scheduleID: schedule.id,
                                               scheduledAt: occurrence, createdAt: now, state: .queued)
                        try insert(run, into: db)
                    case .workflow(let definition):
                        let execution = try startWorkflow(definition, in: db, now: now)
                        try db.query("INSERT INTO workflow_occurrences VALUES (?, ?, ?)", [
                            .text(schedule.id.uuidString), .number(occurrence.timeIntervalSinceReferenceDate),
                            .text(execution.id.uuidString)
                        ])
                    }
                }
                // Use the actual occurrence for normal repeats and advance beyond a gap on recovery.
                schedule.nextAt = schedule.rule.next(after: missed ? now : occurrence)
                if schedule.nextAt == nil { schedule.state = missed ? .missed : .finished }
                try write(schedule, in: db)
                changed = true
            }
        }
        return changed
    }

    func enqueue(_ template: RunTemplate, now: Date = .now) throws -> OperationRun {
        let db = try open()
        try requireSaved(template, in: db)
        let run = OperationRun(id: UUID(), template: template, createdAt: now, state: .queued)
        try insert(run, into: db)
        return run
    }

    func unfinishedRuns() throws -> [OperationRun] {
        try rows(open(), "SELECT payload FROM runs WHERE state IN ('queued', 'ready', 'dispatching', 'running') ORDER BY rowid")
    }

    func workflowDefinitions() throws -> [WorkflowDefinition] {
        try rows(open(), """
            SELECT payload FROM workflow_definitions AS w
            WHERE version = (SELECT MAX(version) FROM workflow_definitions WHERE id = w.id)
            ORDER BY rowid DESC
            """)
    }

    func saveWorkflow(_ draft: WorkflowDefinition) throws -> WorkflowDefinition {
        let db = try open()
        guard draft.version >= 0, draft.version < Int.max else { throw WorkflowOperationError.invalidDefinition }
        _ = try draft.orderedSteps()
        var definition = draft
        try db.transaction {
            try requireLatest(db, table: "workflow_definitions", id: draft.id, version: draft.version)
            for step in draft.steps { try requireSaved(step.template, in: db) }
            definition.version += 1
            try db.query("INSERT INTO workflow_definitions VALUES (?, ?, ?)", [
                .text(definition.id.uuidString), .integer(Int64(definition.version)), try encode(definition)
            ])
        }
        return definition
    }

    func startWorkflow(_ definition: WorkflowDefinition, now: Date = .now) throws -> WorkflowExecution {
        let db = try open()
        return try db.transaction {
            try requireSaved(definition, in: db)
            return try startWorkflow(definition, in: db, now: now)
        }
    }

    private func requireSaved(_ definition: WorkflowDefinition, in db: Database) throws {
        let saved: [WorkflowDefinition] = try rows(db, "SELECT payload FROM workflow_definitions WHERE id = ? AND version = ?",
                                                   [.text(definition.id.uuidString), .integer(Int64(definition.version))])
        guard saved.first == definition else { throw OperationsError.staleEdit }
    }

    private func startWorkflow(_ definition: WorkflowDefinition, in db: Database, now: Date) throws -> WorkflowExecution {
        let id = UUID()
        try db.query("INSERT INTO workflow_executions (id, definition, started) VALUES (?, ?, ?)", [
            .text(id.uuidString), try encode(definition), .number(now.timeIntervalSinceReferenceDate)
        ])
        let execution = WorkflowExecution(id: id, definition: definition, started: now, attempts: [])
        return try advance(execution, in: db, now: now)
    }

    func workflowExecutions(schedule: UUID? = nil) throws -> [WorkflowExecution] {
        let db = try open()
        var ids: [UUID] = []
        let sql = schedule == nil ? "SELECT id FROM workflow_executions ORDER BY rowid DESC" :
            "SELECT workflow_id FROM workflow_occurrences WHERE schedule_id = ? ORDER BY occurrence DESC"
        let args: [Database.Value] = schedule.map { [.text($0.uuidString)] } ?? []
        try db.query(sql, args) { row in
            if let id = UUID(uuidString: Database.text(row, 0)) { ids.append(id) }
        }
        return try ids.map { try workflow($0, in: db) }
    }

    func advanceWorkflows(now: Date) throws -> Bool {
        let db = try open()
        var pending = false
        try db.query("SELECT EXISTS(SELECT 1 FROM workflow_dirty)") { pending = sqlite3_column_int($0, 0) != 0 }
        guard pending else { return false }
        return try db.transaction {
            var ids: [UUID] = []
            try db.query("""
                SELECT d.workflow_id FROM workflow_dirty d JOIN workflow_executions w ON w.id = d.workflow_id
                WHERE w.closed = 0
                """) { row in
                if let id = UUID(uuidString: Database.text(row, 0)) { ids.append(id) }
            }
            for id in ids {
                _ = try advance(workflow(id, in: db), in: db, now: now)
                try db.query("DELETE FROM workflow_dirty WHERE workflow_id = ?", [.text(id.uuidString)])
            }
            return !ids.isEmpty
        }
    }

    func retryWorkflowStep(workflow id: UUID, step stepID: UUID, prior priorID: UUID,
                           now: Date = .now) throws -> OperationRun {
        let db = try open()
        return try db.transaction {
            let execution = try workflow(id, in: db)
            guard execution.stopped == nil,
                  let step = execution.definition.steps.first(where: { $0.id == stepID }),
                  execution.latest(stepID) == priorID else { throw WorkflowOperationError.cannotRetry }
            let prior = try workflowRun(priorID, in: db)
            guard prior.state == .failed || prior.state == .interrupted else { throw WorkflowOperationError.cannotRetry }
            for dependency in step.dependencies {
                guard let run = execution.latest(dependency), try workflowRun(run, in: db).state == .completed
                else { throw WorkflowOperationError.cannotRetry }
            }
            return try appendAttempt(step, execution: execution, handoffs: prior.handoffs ?? [], in: db, now: now)
        }
    }

    func stopWorkflowScheduling(_ id: UUID, now: Date = .now) throws {
        try stopWorkflow(id, interruptActive: false, now: now)
    }

    func interruptWorkflow(_ id: UUID, now: Date = .now) throws {
        try stopWorkflow(id, interruptActive: true, now: now)
    }

    private func stopWorkflow(_ id: UUID, interruptActive: Bool, now: Date) throws {
        let db = try open()
        try db.transaction {
            let execution = try workflow(id, in: db)
            let attempts = try execution.attempts.map { try workflowRun($0.run, in: db) }
            let active = attempts.filter { $0.state == .running || $0.state == .dispatching }
            guard execution.interruptRequested == nil,
                  execution.stopped == nil || (interruptActive && !active.isEmpty)
            else { throw WorkflowOperationError.cannotStop }
            var hasUnfinishedStep = false
            for step in execution.definition.steps {
                guard let run = execution.latest(step.id), try workflowRun(run, in: db).state == .completed else {
                    hasUnfinishedStep = true
                    break
                }
            }
            guard hasUnfinishedStep else { throw WorkflowOperationError.cannotStop }
            try db.query("""
                UPDATE workflow_executions SET stopped = COALESCE(stopped, ?), closed = 1 WHERE id = ?
                """, [.number(now.timeIntervalSinceReferenceDate), .text(id.uuidString)])
            for run in attempts {
                if [.queued, .creatingThread, .ready].contains(run.state) {
                    var stopped = run
                    stopped.state = .interrupted
                    stopped.issue = "Workflow scheduling was stopped before this turn started."
                    _ = try update(stopped, from: run)
                }
            }
            try db.query("DELETE FROM workflow_dirty WHERE workflow_id = ?", [.text(id.uuidString)])
            try db.query("""
                DELETE FROM workflow_capture WHERE run_id IN (SELECT run_id FROM workflow_attempts WHERE workflow_id = ?)
                """, [.text(id.uuidString)])
            if interruptActive {
                try db.query("INSERT INTO workflow_interrupt_requests VALUES (?, ?)",
                             [.text(id.uuidString), .number(now.timeIntervalSinceReferenceDate)])
                for run in active {
                    try db.query("INSERT INTO workflow_interrupts (run_id) VALUES (?)", [.text(run.id.uuidString)])
                }
            }
        }
    }

    func hasWorkflowInterruption(_ run: UUID) throws -> Bool {
        var requested = false
        try open().query("SELECT 1 FROM workflow_interrupts WHERE run_id = ?", [.text(run.uuidString)]) { _ in
            requested = true
        }
        return requested
    }

    func dueWorkflowInterruptions(before cutoff: Date) throws -> [OperationRun] {
        try rows(open(), """
            SELECT r.payload FROM workflow_interrupts i JOIN runs r ON r.id = i.run_id
            WHERE r.state = 'running' AND (i.sent IS NULL OR i.sent <= ?)
            """, [.number(cutoff.timeIntervalSinceReferenceDate)])
    }

    func markWorkflowInterruptionSent(_ run: UUID, at time: Date) throws {
        try open().query("UPDATE workflow_interrupts SET sent = ? WHERE run_id = ?",
                         [.number(time.timeIntervalSinceReferenceDate), .text(run.uuidString)])
    }

    private func workflow(_ id: UUID, in db: Database) throws -> WorkflowExecution {
        var execution: WorkflowExecution?
        try db.query("""
            SELECT w.definition, w.started, w.stopped, i.requested, o.schedule_id, o.occurrence
            FROM workflow_executions w LEFT JOIN workflow_interrupt_requests i ON i.workflow_id = w.id
            LEFT JOIN workflow_occurrences o ON o.workflow_id = w.id WHERE w.id = ?
            """, [.text(id.uuidString)]) { row in
            let definition = try decoder.decode(WorkflowDefinition.self, from: Database.blob(row, 0))
            let started = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 1))
            let stopped = sqlite3_column_type(row, 2) == SQLITE_NULL ? nil :
                Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 2))
            let interrupt = sqlite3_column_type(row, 3) == SQLITE_NULL ? nil :
                Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 3))
            let schedule = sqlite3_column_type(row, 4) == SQLITE_NULL ? nil : UUID(uuidString: Database.text(row, 4))
            let occurrence = sqlite3_column_type(row, 5) == SQLITE_NULL ? nil :
                Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 5))
            execution = WorkflowExecution(id: id, definition: definition, started: started, stopped: stopped,
                                          interruptRequested: interrupt, scheduleID: schedule, scheduledAt: occurrence, attempts: [])
        }
        guard var execution else { throw WorkflowOperationError.invalidDefinition }
        try db.query("""
            SELECT step_id, run_id FROM workflow_attempts WHERE workflow_id = ? ORDER BY rowid
            """, [.text(id.uuidString)]) { row in
            guard let step = UUID(uuidString: Database.text(row, 0)), let run = UUID(uuidString: Database.text(row, 1))
            else { throw WorkflowOperationError.missingRun }
            execution.attempts.append(.init(step: step, run: run))
        }
        return execution
    }

    private func workflowRun(_ id: UUID, in db: Database) throws -> OperationRun {
        let runs: [OperationRun] = try rows(db, "SELECT payload FROM runs WHERE id = ?", [.text(id.uuidString)])
        guard let run = runs.first else { throw WorkflowOperationError.missingRun }
        return run
    }

    func pendingWorkflowOutputs() throws -> [OperationRun] {
        try rows(open(), """
            SELECT r.payload FROM workflow_capture c JOIN runs r ON r.id = c.run_id WHERE r.state = 'completed'
            """)
    }

    private func workflowOutputSource(_ id: UUID, in db: Database) throws -> (UUID, WorkflowDefinition.Step)? {
        var parent: UUID?
        var step: UUID?
        try db.query("""
            SELECT a.workflow_id, a.step_id FROM workflow_attempts a JOIN workflow_executions w ON w.id = a.workflow_id
            WHERE a.run_id = ? AND w.closed = 0
            """, [.text(id.uuidString)]) { row in
            parent = UUID(uuidString: Database.text(row, 0))
            step = UUID(uuidString: Database.text(row, 1))
        }
        guard let parent, let step else { return nil }
        let definition = try workflow(parent, in: db).definition
        guard definition.steps.contains(where: { $0.sharedOutputs.contains(step) }),
              let source = definition.steps.first(where: { $0.id == step }) else { return nil }
        return (parent, source)
    }

    func recordWorkflowOutput(_ response: RunResponse, for runID: UUID) throws {
        let db = try open()
        try db.transaction {
            let run = try workflowRun(runID, in: db)
            guard run.state == .completed, run.thread == response.thread, run.turn == response.turn,
                  let (workflow, step) = try workflowOutputSource(runID, in: db)
            else { throw WorkflowOperationError.missingOutput }
            let handoff = WorkflowHandoff(run: run, step: step, response: response)
            if let prior = try workflowOutput(runID, in: db) {
                guard prior == handoff else { throw WorkflowOperationError.missingOutput }
                return
            }
            try db.query("INSERT INTO workflow_outputs VALUES (?, ?)", [.text(runID.uuidString), try encode(handoff)])
            try db.query("DELETE FROM workflow_capture WHERE run_id = ?", [.text(runID.uuidString)])
            try db.query("INSERT OR IGNORE INTO workflow_dirty VALUES (?)", [.text(workflow.uuidString)])
        }
    }

    private func workflowOutput(_ id: UUID, in db: Database) throws -> WorkflowHandoff? {
        let values: [WorkflowHandoff] = try rows(db, "SELECT payload FROM workflow_outputs WHERE run_id = ?",
                                                [.text(id.uuidString)])
        return values.first
    }

    private func advance(_ previous: WorkflowExecution, in db: Database, now: Date) throws -> WorkflowExecution {
        guard previous.stopped == nil else { return previous }
        var execution = previous
        var latest: [UUID: UUID] = [:]
        for attempt in previous.attempts { latest[attempt.step] = attempt.run }
        let states = try latest.mapValues { try workflowRun($0, in: db).state }
        let ordered = try execution.definition.orderedSteps()
        if states.count == ordered.count, states.values.allSatisfy({ $0 == .completed }) {
            try db.query("UPDATE workflow_executions SET closed = 1 WHERE id = ?", [.text(execution.id.uuidString)])
            return execution
        }
        for step in ordered where states[step.id] == nil && step.dependencies.allSatisfy({ states[$0] == .completed }) {
            let handoffs = try ordered.filter { step.sharedOutputs.contains($0.id) }.compactMap { source in
                try latest[source.id].flatMap { try workflowOutput($0, in: db) }
            }
            guard handoffs.count == step.sharedOutputs.count else { continue }
            let run = try appendAttempt(step, execution: execution, handoffs: handoffs, in: db, now: now)
            execution.attempts.append(.init(step: step.id, run: run.id))
        }
        return execution
    }

    private func appendAttempt(_ step: WorkflowDefinition.Step, execution: WorkflowExecution, handoffs: [WorkflowHandoff], in db: Database,
                               now: Date) throws -> OperationRun {
        let run = OperationRun(id: UUID(), template: step.template, createdAt: now, state: .queued,
                               handoffs: handoffs.isEmpty ? nil : handoffs)
        try insert(run, into: db)
        try db.query("INSERT INTO workflow_attempts VALUES (?, ?, ?)",
                     [.text(execution.id.uuidString), .text(step.id.uuidString), .text(run.id.uuidString)])
        if execution.definition.steps.contains(where: { $0.sharedOutputs.contains(step.id) }) {
            try db.query("INSERT INTO workflow_capture VALUES (?)", [.text(run.id.uuidString)])
        }
        return run
    }

    func update(_ run: OperationRun, from prior: OperationRun) throws -> Bool {
        precondition(run.id == prior.id)
        let db = try open()
        let updated = try db.query("UPDATE runs SET state = ?, payload = ? WHERE id = ? AND payload = ?", [
            .text(run.state.rawValue), try encode(run), .text(run.id.uuidString), try encode(prior)
        ])
        return updated == 1
    }

    func saveEval(run: OperationRun, response: RunResponse, check: RunEval.Check,
                  expected: String, revision: RunEval? = nil) throws -> RunEval {
        guard !expected.isEmpty else { throw OperationsError.emptyExpectation }
        let db = try open()
        var value = RunEval(id: revision?.id ?? UUID(), version: revision?.version ?? 0, runID: run.id,
                            response: response, check: check, expected: expected)
        try db.transaction {
            let persisted: [OperationRun] = try rows(db, "SELECT payload FROM runs WHERE id = ?", [.text(run.id.uuidString)])
            guard let source = persisted.first, source.state == .completed,
                  source.thread == response.thread, source.turn == response.turn,
                  revision.map({ $0.runID == source.id && $0.response == response }) ?? true else {
                throw OperationsError.unavailableResponse
            }
            try requireLatest(db, table: "evals", id: value.id, version: value.version)
            value.version += 1
            try db.query("INSERT INTO evals VALUES (?, ?, ?)", [
                .text(value.id.uuidString), .integer(Int64(value.version)), try encode(value)
            ])
        }
        return value
    }

    func evaluate(_ value: RunEval, now: Date = .now) throws -> RunEvalResult {
        let db = try open()
        let saved: [RunEval] = try rows(db, "SELECT payload FROM evals WHERE id = ? AND version = ?",
                                        [.text(value.id.uuidString), .integer(Int64(value.version))])
        guard let version = saved.first, version == value else { throw OperationsError.staleEdit }
        let result = RunEvalResult(id: UUID(), evalID: version.id, evalVersion: version.version,
                                   checkedAt: now, passed: version.check.matches(version.response.text, expected: version.expected))
        try db.query("INSERT INTO eval_results VALUES (?, ?)", [.text(result.id.uuidString), try encode(result)])
        return result
    }

    private func requireSaved(_ value: RunTemplate, in db: Database) throws {
        let saved: [RunTemplate] = try rows(db, "SELECT payload FROM templates WHERE id = ? AND version = ?",
                                            [.text(value.id.uuidString), .integer(Int64(value.version))])
        guard saved.first == value else { throw OperationsError.staleEdit }
    }

    func evaluationLibrary() throws -> EvaluationLibrary {
        let db = try open()
        return try EvaluationLibrary(
            datasets: evaluationRevisions(db, table: "evaluation_datasets"),
            graders: evaluationRevisions(db, table: "evaluation_graders"),
            candidates: evaluationRevisions(db, table: "evaluation_candidates"),
            comparisons: rows(db, "SELECT payload FROM evaluation_comparisons ORDER BY rowid DESC")
        )
    }

    func evaluationExperiments() throws -> [EvaluationExperiment] {
        try rows(open(), "SELECT payload FROM evaluation_experiments ORDER BY rowid DESC")
    }

    func evaluationExperiment(_ id: UUID) throws -> EvaluationExperiment.Saved {
        try evaluationExperiment(id, in: open())
    }

    private func evaluationExperiment(_ id: UUID, in db: Database) throws -> EvaluationExperiment.Saved {
        let key: [Database.Value] = [.text(id.uuidString)]
        let definitions: [EvaluationExperiment] = try rows(db, "SELECT payload FROM evaluation_experiments WHERE id = ?", key)
        guard let experiment = definitions.first else { throw EvaluationExperimentError.attemptUnavailable }
        let attempts: [EvaluationExperiment.Attempt] = try rows(db, """
            SELECT payload FROM evaluation_experiment_attempts
            WHERE experiment = ? AND payload IS NOT NULL ORDER BY rowid
            """, key)
        var unfinished = false
        try db.query("""
            SELECT 1 FROM evaluation_experiment_attempts WHERE experiment = ? AND payload IS NULL LIMIT 1
            """, key) { _ in unfinished = true }
        return .init(experiment: experiment, attempts: attempts, hasUnfinishedAttempt: unfinished)
    }

    func saveEvaluationExperiment(_ experiment: EvaluationExperiment) throws {
        try experiment.validate()
        let db = try open()
        try db.transaction {
            let dataset: EvaluationDataset = try evaluationRevision(db, table: "evaluation_datasets",
                id: experiment.dataset.id, version: experiment.dataset.version)
            let grader: EvaluationGrader = try evaluationRevision(db, table: "evaluation_graders",
                id: experiment.grader.id, version: experiment.grader.version)
            guard dataset == experiment.dataset, grader == experiment.grader else { throw OperationsError.staleEdit }
            let written = try db.query("INSERT OR IGNORE INTO evaluation_experiments VALUES (?, ?)",
                                       [.text(experiment.id.uuidString), try encode(experiment)])
            guard written == 1 else { throw EvaluationExperimentError.attemptUnavailable }
        }
    }

    func claimEvaluationAttempt(_ id: UUID, example: UUID, arm: EvaluationExperiment.Attempt.Arm) throws -> UUID {
        let db = try open()
        return try db.transaction {
            let saved = try evaluationExperiment(id, in: db)
            guard !saved.hasUnfinishedAttempt, let definition = saved.experiment.dataset.cases.first(where: { $0.id == example })
            else { throw EvaluationExperimentError.attemptUnavailable }
            let byArm = Dictionary(uniqueKeysWithValues: saved.attempts.filter { $0.example == example }.map { ($0.arm, $0) })
            guard byArm[arm] == nil else { throw EvaluationExperimentError.attemptUnavailable }
            switch arm {
            case .baseline:
                break
            case .repeatBaseline:
                guard byArm[.baseline] != nil else { throw EvaluationExperimentError.attemptUnavailable }
            case .candidate:
                let before = saved.experiment.judge(byArm[.baseline], example: definition).verdict
                let repeatBefore = saved.experiment.judge(byArm[.repeatBaseline], example: definition).verdict
                guard before != .unverified, repeatBefore == before,
                      byArm[.baseline]?.effectiveConfigurationDigest == byArm[.repeatBaseline]?.effectiveConfigurationDigest
                else { throw EvaluationExperimentError.baselineUnstable }
            }
            let attempt = UUID()
            try db.query("""
                INSERT INTO evaluation_experiment_attempts (id, experiment, example, arm) VALUES (?, ?, ?, ?)
                """, [.text(attempt.uuidString), .text(id.uuidString), .text(example.uuidString), .text(arm.rawValue)])
            return attempt
        }
    }

    func finishEvaluationAttempt(_ attempt: EvaluationExperiment.Attempt, experiment id: UUID) throws {
        let db = try open()
        try db.transaction {
            let saved = try evaluationExperiment(id, in: db)
            guard saved.experiment.accepts(attempt) else { throw EvaluationExperimentError.attemptUnavailable }
            let changed = try db.query("""
                UPDATE evaluation_experiment_attempts SET payload = ?
                WHERE id = ? AND experiment = ? AND example = ? AND arm = ? AND payload IS NULL
                """, [try encode(attempt), .text(attempt.id.uuidString), .text(id.uuidString),
                      .text(attempt.example.uuidString), .text(attempt.arm.rawValue)])
            guard changed == 1 else { throw EvaluationExperimentError.attemptUnavailable }
        }
    }

    func promotionDraft(check id: UUID, version: Int) throws -> EvaluationDataset.Example {
        let db = try open()
        let saved: [RunEval] = try rows(db, "SELECT payload FROM evals WHERE id = ? AND version = ?",
                                       [.text(id.uuidString), .integer(Int64(version))])
        let results: [RunEvalResult] = try rows(db, "SELECT payload FROM eval_results")
        guard let check = saved.first,
              results.contains(where: { $0.evalID == id && $0.evalVersion == version && !$0.passed })
        else { throw EvaluationDatasetError.unavailable }
        let runs: [OperationRun] = try rows(db, "SELECT payload FROM runs WHERE id = ?", [.text(check.runID.uuidString)])
        guard let run = runs.first else { throw EvaluationDatasetError.unavailable }
        let identity = try encoder.encode([check.response.thread, check.response.turn,
                                           check.response.id, check.response.text])
        let source = EvaluationDataset.Example.Source(run: run.id, check: id, checkVersion: version,
            responseIdentity: EvaluationPrivacy.digest(String(decoding: identity, as: UTF8.self)))
        return EvaluationDataset.Example(label: EvaluationPrivacy.redact(run.template.name),
            input: EvaluationPrivacy.redact(run.template.prompt), original: EvaluationPrivacy.redact(check.response.text),
            expected: EvaluationPrivacy.redact(check.expected), check: check.check, reviewed: false, source: source)
    }

    func saveEvaluationDataset(_ draft: EvaluationDataset) throws -> EvaluationDataset {
        try writeEvaluationRevision(draft, table: "evaluation_datasets") { value, _ in
            try value.validateDraft()
        }
    }

    func saveEvaluationGrader(_ draft: EvaluationGrader) throws -> EvaluationGrader {
        try writeEvaluationRevision(draft, table: "evaluation_graders") { value, _ in try value.validate() }
    }

    func saveEvaluationCandidate(_ draft: EvaluationCandidate) throws -> EvaluationCandidate {
        try writeEvaluationRevision(draft, table: "evaluation_candidates") { value, db in
            let dataset: EvaluationDataset = try evaluationRevision(db, table: "evaluation_datasets",
                                                                     id: value.dataset, version: value.datasetVersion)
            try value.validate(for: dataset)
        }
    }

    func compareEvaluation(dataset: EvaluationDataset, grader: EvaluationGrader,
                           baseline: EvaluationCandidate, candidate: EvaluationCandidate) throws -> EvaluationComparison {
        let db = try open()
        let savedDataset: EvaluationDataset = try evaluationRevision(db, table: "evaluation_datasets",
                                                                       id: dataset.id, version: dataset.version)
        let savedGrader: EvaluationGrader = try evaluationRevision(db, table: "evaluation_graders",
                                                                    id: grader.id, version: grader.version)
        let savedBaseline: EvaluationCandidate = try evaluationRevision(db, table: "evaluation_candidates",
                                                                         id: baseline.id, version: baseline.version)
        let savedCandidate: EvaluationCandidate = try evaluationRevision(db, table: "evaluation_candidates",
                                                                          id: candidate.id, version: candidate.version)
        guard savedDataset == dataset, savedGrader == grader, savedBaseline == baseline, savedCandidate == candidate
        else { throw OperationsError.staleEdit }
        let result = try EvaluationComparison.run(dataset: dataset, grader: grader, baseline: baseline, candidate: candidate)
        try db.query("INSERT INTO evaluation_comparisons VALUES (?, ?)", [.text(result.id.uuidString), try encode(result)])
        return result
    }

    func judgeReports(grader: EvaluationGrader) throws -> [EvaluationJudgeReport] {
        try rows(open(), """
            SELECT payload FROM evaluation_judge_reports WHERE grader_id = ? AND grader_version = ? ORDER BY rowid DESC
            """, [.text(grader.id.uuidString), .integer(Int64(grader.version))])
    }

    func verifyJudgeInput(_ input: EvaluationJudgeInput) throws {
        let db = try open()
        let dataset: EvaluationDataset = try evaluationRevision(db, table: "evaluation_datasets",
            id: input.dataset.id, version: input.dataset.version)
        let grader: EvaluationGrader = try evaluationRevision(db, table: "evaluation_graders",
            id: input.grader.id, version: input.grader.version)
        let candidate: EvaluationCandidate = try evaluationRevision(db, table: "evaluation_candidates",
            id: input.candidate.id, version: input.candidate.version)
        let savedInput = try EvaluationJudgeInput(dataset: dataset, grader: grader, candidate: candidate, example: input.example)
        guard input == savedInput else { throw OperationsError.staleEdit }
    }

    func recordJudgeReport(input: EvaluationJudgeInput, first: EvaluationJudgeMeasurement,
                           second: EvaluationJudgeMeasurement) throws -> EvaluationJudgeReport {
        try verifyJudgeInput(input)
        let db = try open()
        let report = try EvaluationJudgeReport(input: input, first: first, second: second)
        let attempts = [first.id.uuidString, second.id.uuidString].sorted()
        let changed = try db.query("""
            INSERT INTO evaluation_judge_reports (id, grader_id, grader_version, first_attempt, second_attempt, payload)
            VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(first_attempt, second_attempt) DO NOTHING
            """, [.text(report.id.uuidString), .text(input.grader.id.uuidString), .integer(Int64(input.grader.version)),
                  .text(attempts[0]), .text(attempts[1]), try encode(report)])
        guard changed == 1 else { throw EvaluationDatasetError.judgeDuplicate }
        return report
    }

    func importEvaluation(_ package: EvaluationPackage) throws {
        try package.validate()
        let db = try open()
        try db.transaction {
            try insertEvaluationRevision(package.dataset, into: db, table: "evaluation_datasets")
            for grader in package.graders {
                try insertEvaluationRevision(grader, into: db, table: "evaluation_graders")
            }
            for candidate in package.candidates {
                try insertEvaluationRevision(candidate, into: db, table: "evaluation_candidates")
            }
        }
    }

    private func evaluationRevisions<T: EvaluationRevision>(_ db: Database, table: String) throws -> [T] {
        try rows(db, "SELECT payload FROM " + table + " ORDER BY rowid DESC")
    }

    private func evaluationRevision<T: EvaluationRevision>(_ db: Database, table: String, id: UUID, version: Int) throws -> T {
        let versions: [T] = try rows(db, "SELECT payload FROM " + table + " WHERE id = ? AND version = ?",
                                     [.text(id.uuidString), .integer(Int64(version))])
        guard let value = versions.first else { throw EvaluationDatasetError.unavailable }
        return value
    }

    private func writeEvaluationRevision<T: EvaluationRevision>(_ draft: T, table: String,
        validate: (T, Database) throws -> Void) throws -> T {
        let db = try open()
        guard draft.version >= 0, draft.version < Int.max else { throw EvaluationDatasetError.invalid }
        var value = draft
        try db.transaction {
            try requireLatest(db, table: table, id: value.id, version: value.version)
            value.version += 1
            try validate(value, db)
            try insertEvaluationRevision(value, into: db, table: table)
        }
        return value
    }

    private func insertEvaluationRevision<T: EvaluationRevision>(_ value: T, into db: Database, table: String) throws {
        let key: [Database.Value] = [.text(value.id.uuidString), .integer(Int64(value.version))]
        let stored: [T] = try rows(db, "SELECT payload FROM " + table + " WHERE id = ? AND version = ?", key)
        if let existing = stored.first {
            guard existing == value else { throw EvaluationDatasetError.conflictingImport }
            return
        }
        try db.query("INSERT INTO " + table + " VALUES (?, ?, ?)", key + [try encode(value)])
    }

    private func requireLatest(_ db: Database, table: String, id: UUID, version: Int) throws {
        var latest = 0
        try db.query("SELECT COALESCE(MAX(version), 0) FROM " + table + " WHERE id = ?", [.text(id.uuidString)]) {
            latest = Int(sqlite3_column_int64($0, 0))
        }
        guard latest == version else { throw OperationsError.staleEdit }
    }

    private func write(_ schedule: RunSchedule, in db: Database) throws {
        let due = schedule.state == .active ? schedule.nextAt?.timeIntervalSinceReferenceDate : nil
        try db.query("""
            INSERT INTO schedules VALUES (?, ?, ?) ON CONFLICT(id)
            DO UPDATE SET due = excluded.due, payload = excluded.payload
            """, [.text(schedule.id.uuidString), due.map(Database.Value.number) ?? .null, try encode(schedule)])
    }

    private func insert(_ run: OperationRun, into db: Database) throws {
        try db.query("INSERT INTO runs VALUES (?, ?, ?, ?, ?)", [
            .text(run.id.uuidString), run.scheduleID.map { .text($0.uuidString) } ?? .null,
            run.scheduledAt.map { .number($0.timeIntervalSinceReferenceDate) } ?? .null,
            .text(run.state.rawValue), try encode(run)
        ])
    }

    func priceVersions() throws -> [FinOpsRate] {
        try rows(open(), """
            SELECT payload FROM (
                SELECT payload, effective, model, authentication FROM prices
                UNION ALL SELECT payload, effective, model, authentication FROM modality_prices
            ) ORDER BY effective DESC, model, authentication
            """)
    }

    func securityAudit() throws -> [SecurityAuditEvent] {
        try rows(open(), "SELECT payload FROM security_audit ORDER BY rowid DESC")
    }

    func recordMCPCheck(_ snapshot: MCPIntegritySnapshot) throws {
        try open().query("INSERT INTO mcp_integrity_snapshots VALUES (?, ?, ?)", [
            .text(snapshot.id.uuidString), .text(snapshot.scope.key), try encode(snapshot)
        ])
    }

    func lastMCPCheck(scope: MCPIntegrityScope?) throws -> MCPIntegritySnapshot? {
        let db = try open()
        let predicate = scope == nil ? "" : " WHERE scope = ?"
        let checks: [MCPIntegritySnapshot] = try rows(db, "SELECT payload FROM mcp_integrity_snapshots" +
            predicate + " ORDER BY rowid DESC LIMIT 1", scope.map { [.text($0.key)] } ?? [])
        return checks.first
    }

    func mcpBaseline(_ scope: MCPIntegrityScope) throws -> MCPIntegritySnapshot? {
        let choices: [MCPIntegritySnapshot] = try rows(open(), """
            SELECT snapshots.payload FROM mcp_integrity_approvals AS approvals
            JOIN mcp_integrity_snapshots AS snapshots ON snapshots.id = approvals.snapshot_id
            WHERE snapshots.scope = ? ORDER BY approvals.rowid DESC LIMIT 1
            """, [.text(scope.key)])
        return choices.first
    }

    func approveMCPBaseline(_ id: UUID) throws {
        let db = try open()
        let choices: [MCPIntegritySnapshot] = try rows(db, "SELECT payload FROM mcp_integrity_snapshots WHERE id = ?",
                                                       [.text(id.uuidString)])
        guard choices.first?.canApprove == true else { throw MCPIntegrityError.incomplete }
        try db.query("INSERT INTO mcp_integrity_approvals(snapshot_id, approved) VALUES (?, ?)", [
            .text(id.uuidString), .number(Date.now.timeIntervalSinceReferenceDate)
        ])
    }

    func appendSecurityEvent(_ event: SecurityAuditEvent) throws {
        try open().query("""
            INSERT INTO security_audit(receipt, phase, payload) VALUES (?, ?, ?)
            ON CONFLICT(receipt, phase) DO NOTHING
            """, [.text(event.receipt.uuidString), .text(event.phase.rawValue), try encode(event)])
    }

    func evidenceSnapshots() throws -> [SourceEvidence] {
        try rows(open(), "SELECT payload FROM evidence_versions ORDER BY rowid DESC")
    }

    func evidenceReads() throws -> [EvidenceRead] {
        try rows(open(), "SELECT payload FROM evidence_reads ORDER BY rowid DESC")
    }

    func evidenceLinks() throws -> [EvidenceFieldLink] {
        try rows(open(), "SELECT payload FROM evidence_links ORDER BY rowid DESC")
    }

    func evidenceLibrary() throws -> EvidenceLibrary {
        let db = try open()
        return try db.transaction(write: false) {
            try EvidenceLibrary(snapshots: evidenceSnapshots(), reads: evidenceReads(), links: evidenceLinks())
        }
    }

    func saveEvidenceLink(read id: UUID, response: RunResponse, pointer: String) throws -> EvidenceFieldLink {
        let db = try open()
        let read = try verifiedEvidenceRead(id, in: db)
        let link = try EvidenceFieldLink(read: read, response: response, pointer: pointer)
        let changed = try db.query("""
            INSERT INTO evidence_links(read_id, response_id_digest, response_digest, pointer, payload)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(read_id, response_id_digest, response_digest, pointer) DO NOTHING
            """, [.text(read.id.uuidString), .text(link.response), .text(link.responseDigest),
                  .text(pointer), try encode(link)])
        guard changed == 1 else { throw SourceEvidenceError.duplicate }
        return link
    }

    func verifyEvidenceSource(for link: EvidenceFieldLink) throws {
        let db = try open()
        try db.transaction(write: false) {
            let read = try verifiedEvidenceRead(link.read, in: db)
            guard read.thread == link.thread, read.turn == link.turn else {
                throw SourceEvidenceError.unavailable
            }
        }
    }

    private func verifiedEvidenceRead(_ id: UUID, in db: Database) throws -> EvidenceRead {
        let reads: [EvidenceRead] = try rows(db, "SELECT payload FROM evidence_reads WHERE id = ?", [.text(id.uuidString)])
        guard let read = reads.first, read.id == id, read.status == .returned else {
            throw SourceEvidenceError.unavailable
        }
        let snapshot = try evidenceSnapshot(read.evidence)
        guard snapshot.excerptDigest == read.resultDigest else { throw SourceEvidenceError.integrity }
        return read
    }

    func saveEvidence(file: EvidenceFile, source: UUID, title: String, first: Int, last: Int) throws -> SourceEvidence {
        let db = try open()
        return try db.transaction {
            var latest = 0
            try db.query("SELECT COALESCE(MAX(version), 0) FROM evidence_versions WHERE source = ?",
                         [.text(source.uuidString)]) { row in
                latest = Int(sqlite3_column_int64(row, 0))
            }
            let snapshot = try SourceEvidence(file: file, source: source, version: latest + 1,
                                              title: title, first: first, last: last)
            try db.query("INSERT INTO evidence_versions VALUES (?, ?, ?, ?)", [
                .text(snapshot.id.uuidString), .text(source.uuidString), .integer(Int64(snapshot.version)), try encode(snapshot)
            ])
            return snapshot
        }
    }

    func evidenceSnapshot(_ id: UUID) throws -> SourceEvidence {
        let list: [SourceEvidence] = try rows(open(), "SELECT payload FROM evidence_versions WHERE id = ?",
                                              [.text(id.uuidString)])
        guard let snapshot = list.first, snapshot.id == id else { throw SourceEvidenceError.unavailable }
        guard snapshot.excerptIsIntact else { throw SourceEvidenceError.integrity }
        return snapshot
    }

    func prepareEvidenceRead(_ id: UUID, thread: String, turn: String, call: String) throws -> (SourceEvidence, EvidenceRead) {
        let snapshot = try evidenceSnapshot(id)
        let read = EvidenceRead(evidence: snapshot, thread: thread, turn: turn, callID: call)
        let changed = try open().query("""
            INSERT INTO evidence_reads(id, thread, turn, call_digest, payload)
            VALUES (?, ?, ?, ?, ?) ON CONFLICT(thread, turn, call_digest) DO NOTHING
            """, [.text(read.id.uuidString), .text(thread), .text(turn), .text(read.callDigest), try encode(read)])
        guard changed == 1 else { throw SourceEvidenceError.duplicate }
        return (snapshot, read)
    }

    func finishEvidenceRead(_ pending: EvidenceRead) throws {
        var delivered = pending
        delivered.status = .returned
        try open().query("UPDATE evidence_reads SET payload = ? WHERE id = ?",
                         [try encode(delivered), .text(pending.id.uuidString)])
    }

    func finOpsAttribution() throws -> [FinOpsAttribution] {
        try rows(open(), "SELECT payload FROM finops_attribution ORDER BY session")
    }

    func finOpsBills() throws -> [FinOpsBillingSnapshot] {
        try rows(open(), "SELECT payload FROM finops_bills ORDER BY imported DESC")
    }

    func saveFinOpsBill(_ snapshot: FinOpsBillingSnapshot) throws {
        try open().query("""
            INSERT INTO finops_bills(id, imported, payload) VALUES (?, ?, ?) ON CONFLICT(id) DO NOTHING
            """, [.text(snapshot.id), .number(snapshot.importedAt.timeIntervalSinceReferenceDate), try encode(snapshot)])
    }

    func saveFinOpsAttribution(_ input: FinOpsAttribution) throws {
        guard !input.session.isEmpty else { return }
        let record = input.trimmed
        try open().query("""
            INSERT INTO finops_attribution(session, payload) VALUES (?, ?)
            ON CONFLICT(session) DO UPDATE SET payload = excluded.payload
            """, [.text(record.session), try encode(record)])
    }

    func savePrice(_ rate: FinOpsRate) throws {
        guard rate.isValid else { throw FinOpsRateError.invalid }
        if let scope = rate.modalityScope {
            let saved = try open().query("""
                INSERT INTO modality_prices(id, model, authentication, provider, modality, effective, payload)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(model, authentication, provider, modality, effective) DO NOTHING
                """, [.text(rate.id.uuidString), .text(rate.model), .text(rate.authentication),
                      .text(scope.provider), .text(scope.modality),
                      .number(rate.effectiveAt.timeIntervalSinceReferenceDate), try encode(rate)])
            guard saved == 1 else { throw FinOpsRateError.duplicate }
            return
        }
        let saved = try open().query("""
            INSERT INTO prices(id, model, authentication, effective, payload) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(model, authentication, effective) DO NOTHING
            """, [.text(rate.id.uuidString), .text(rate.model), .text(rate.authentication),
                  .number(rate.effectiveAt.timeIntervalSinceReferenceDate), try encode(rate)])
        guard saved == 1 else { throw FinOpsRateError.duplicate }
    }

    func executionRules() throws -> [ExecutionRule] {
        try rows(open(), "SELECT payload FROM execution_rules ORDER BY rowid")
    }

    func executionHits() throws -> [ExecutionRuleHit] {
        try rows(open(), "SELECT payload FROM execution_hits ORDER BY rowid DESC")
    }

    func saveExecutionRule(_ draft: ExecutionRule, replacing prior: UUID?) throws {
        guard draft.isValid else { throw ExecutionRuleError.invalid }
        let db = try open()
        let changed: Int32
        let values: [Database.Value] = [.text(draft.revision.uuidString), try encode(draft), .text(draft.id.uuidString)]
        if let prior {
            changed = try db.query("UPDATE execution_rules SET revision = ?, payload = ? WHERE id = ? AND revision = ?",
                                   values + [.text(prior.uuidString)])
        } else {
            changed = try db.query("INSERT OR IGNORE INTO execution_rules(revision, payload, id) VALUES (?, ?, ?)", values)
        }
        guard changed == 1 else { throw ExecutionRuleError.changed }
    }

    func claimExecutionHit(_ hit: ExecutionRuleHit) throws -> Bool {
        let db = try open()
        let inserted = try db.query("""
            INSERT INTO execution_hits(id, rule_id, thread, turn, payload)
            SELECT ?, id, ?, ?, ? FROM execution_rules WHERE id = ? AND revision = ?
            ON CONFLICT(rule_id, thread, turn) DO NOTHING
            """, [.text(hit.id.uuidString), .text(hit.thread), .text(hit.turn), try encode(hit),
                  .text(hit.rule.id.uuidString), .text(hit.rule.revision.uuidString)])
        return inserted == 1
    }

    func finishExecutionHit(_ hit: ExecutionRuleHit) throws {
        try open().query("UPDATE execution_hits SET payload = ? WHERE id = ?",
                         [try encode(hit), .text(hit.id.uuidString)])
    }

    func sessionEvaluationProfiles() throws -> [SessionEvaluationProfile] {
        try rows(open(), """
            SELECT payload FROM session_evaluation_profiles AS p WHERE version = (
                SELECT MAX(version) FROM session_evaluation_profiles WHERE role = p.role)
            """)
    }

    func sessionEvaluationProfile(role: SessionEvaluationRole, version: Int) throws -> SessionEvaluationProfile? {
        let profiles: [SessionEvaluationProfile] = try rows(open(), """
            SELECT payload FROM session_evaluation_profiles WHERE role = ? AND version = ?
            """, [.text(role.rawValue), .integer(Int64(version))])
        return profiles.first
    }

    func saveSessionEvaluationProfile(_ draft: SessionEvaluationProfile) throws -> SessionEvaluationProfile {
        try draft.validate()
        let db = try open()
        return try db.transaction {
            let revisions: [SessionEvaluationProfile] = try rows(db, """
                SELECT payload FROM session_evaluation_profiles WHERE role = ? ORDER BY version DESC LIMIT 1
                """, [.text(draft.role.rawValue)])
            guard draft.version == (revisions.first?.version ?? 0) else { throw SessionEvaluationError.stale }
            var value = draft
            value.version += 1
            try db.query("INSERT INTO session_evaluation_profiles VALUES (?, ?, ?)",
                         [.text(value.role.rawValue), .integer(Int64(value.version)), try encode(value)])
            return value
        }
    }

    func sessionEvaluations(session: String? = nil) throws -> [SessionEvaluation] {
        if let session {
            return try rows(open(), "SELECT payload FROM session_evaluations WHERE session = ? ORDER BY rowid DESC",
                            [.text(session)])
        }
        return try rows(open(), "SELECT payload FROM session_evaluations ORDER BY rowid DESC")
    }

    func sessionEvaluationAutomation() throws -> [SessionEvaluation.Automation] {
        try rows(open(), "SELECT payload FROM session_evaluation_automation")
    }

    func saveSessionEvaluationAutomation(_ value: SessionEvaluation.Automation) throws {
        try open().query("""
            INSERT INTO session_evaluation_automation VALUES (?, ?)
            ON CONFLICT(session) DO UPDATE SET payload = excluded.payload
            """, [.text(value.session), try encode(value)])
    }

    func sessionDeliveryChecks() throws -> [SessionEvaluation.DeliveryCheck] {
        try rows(open(), "SELECT payload FROM session_delivery_checks")
    }

    func reserveSessionDeliveryCheck(_ check: SessionEvaluation.DeliveryCheck) throws -> Bool {
        let db = try open()
        return try db.query("INSERT OR IGNORE INTO session_delivery_checks VALUES (?, ?, ?)",
                            [.text(check.session), .text(check.originalTurn), try encode(check)]) == 1
    }

    func saveSessionDeliveryCheck(_ check: SessionEvaluation.DeliveryCheck) throws {
        try open().query("UPDATE session_delivery_checks SET payload = ? WHERE session = ? AND turn = ?",
                         [try encode(check), .text(check.session), .text(check.originalTurn)])
    }

    func viewedSessionEvaluationResults() throws -> Set<UUID> {
        var viewed: Set<UUID> = []
        try open().query("SELECT attempt_id FROM session_evaluation_result_views") { row in
            if let id = UUID(uuidString: Database.text(row, 0)) { viewed.insert(id) }
        }
        return viewed
    }

    func markSessionEvaluationResultsViewed(_ attemptIDs: Set<UUID>) throws {
        let db = try open()
        try db.transaction {
            for id in attemptIDs {
                try db.query("INSERT OR IGNORE INTO session_evaluation_result_views VALUES (?)", [.text(id.uuidString)])
            }
        }
    }

    func createSessionEvaluation(_ value: SessionEvaluation, replacing prior: SessionEvaluation?) throws -> SessionEvaluation {
        let db = try open()
        return try db.transaction {
            if var prior {
                guard prior.session == value.session else { throw SessionEvaluationError.stale }
                prior.archived = true
                prior.cancelUnsentRepair()
                _ = try writeSessionEvaluation(prior, db: db)
            }
            let existing: [SessionEvaluation] = try rows(db,
                "SELECT payload FROM session_evaluations WHERE session = ? AND active = 1", [.text(value.session)])
            guard existing.isEmpty else { throw SessionEvaluationError.stale }
            try validateEvaluationSources(value, db: db)
            try db.query("INSERT INTO session_evaluations VALUES (?, ?, 1, ?, ?)",
                         [.text(value.id.uuidString), .text(value.session), .integer(Int64(value.revision)), try encode(value)])
            return value
        }
    }

    func saveSessionEvaluation(_ edited: SessionEvaluation) throws -> SessionEvaluation {
        let db = try open()
        return try db.transaction {
            try validateEvaluationSources(edited, db: db)
            return try writeSessionEvaluation(edited, db: db)
        }
    }

    func reserveSessionEvaluationRepair(_ dispatch: SessionEvaluation.Dispatch, for task: UUID, revision: Int) throws -> SessionEvaluation {
        let db = try open()
        return try db.transaction {
            let records: [SessionEvaluation] = try rows(db,
                "SELECT payload FROM session_evaluations WHERE id = ? AND revision = ? AND active = 1",
                [.text(task.uuidString), .integer(Int64(revision))])
            guard var value = records.first, let attempt = value.attempts.last,
                  attempt.id == dispatch.attempt, value.canRepair(attempt),
                  value.watchedTurn == attempt.turn, dispatch.version == attempt.version,
                  dispatch.state == .reserved else { throw SessionEvaluationError.stale }
            guard value.remainingRequests > 0 else { throw SessionEvaluationError.exhausted }
            value.dispatches.append(dispatch)
            value.issue = nil
            return try writeSessionEvaluation(value, db: db)
        }
    }

    private func validateEvaluationSources(_ value: SessionEvaluation, db: Database) throws {
        let siblings: [SessionEvaluation] = try rows(db,
            "SELECT payload FROM session_evaluations WHERE session = ?", [.text(value.session)])
        let identifiers = Set(value.sources.map(\.id))
        let prior = siblings.first { $0.id == value.id }
        let scope = value.sourceScope ?? .newMessages
        let additions = identifiers.subtracting(prior?.sources.map(\.id) ?? [])
        guard identifiers.count == value.sources.count,
              prior.map({
                  $0.origin == value.origin && ($0.sourceScope ?? .newMessages) == scope &&
                      Set($0.sources.map(\.id)).isSubset(of: identifiers)
              }) ?? true,
              scope == .fullSession || !siblings.contains(where: { task in
                  task.id != value.id && task.origin == value.origin &&
                      task.sources.contains { additions.contains($0.id) }
              }) else { throw SessionEvaluationError.stale }
    }

    private func writeSessionEvaluation(_ edited: SessionEvaluation, db: Database) throws -> SessionEvaluation {
        var value = edited
        value.revision += 1
        let changed = try db.query("""
            UPDATE session_evaluations SET active = ?, revision = ?, payload = ? WHERE id = ? AND revision = ?
            """, [.integer(value.archived ? 0 : 1), .integer(Int64(value.revision)), try encode(value),
                  .text(value.id.uuidString), .integer(Int64(edited.revision))])
        guard changed == 1 else { throw SessionEvaluationError.stale }
        return value
    }

    private func encode<T: Encodable>(_ value: T) throws -> Database.Value {
        .blob(try encoder.encode(value))
    }

    private func rows<T: Decodable>(_ db: Database, _ sql: String, _ parameters: [Database.Value] = []) throws -> [T] {
        var values: [T] = []
        try db.query(sql, parameters) { values.append(try decoder.decode(T.self, from: Database.blob($0, 0))) }
        return values
    }

    private func migrateEvidenceLinks(_ db: Database) throws {
        func hasResponseIdentity() throws -> Bool {
            var found = false
            try db.query("PRAGMA table_info(evidence_links)") { row in
                if Database.text(row, 1) == "response_id_digest" { found = true }
            }
            return found
        }
        guard try !hasResponseIdentity() else { return }
        try db.transaction {
            guard try !hasResponseIdentity() else { return }
            try db.execute("""
                CREATE TABLE evidence_links_with_identity (
                    read_id TEXT NOT NULL, response_id_digest TEXT NOT NULL, response_digest TEXT NOT NULL,
                    pointer TEXT NOT NULL, payload BLOB NOT NULL,
                    PRIMARY KEY(read_id, response_id_digest, response_digest, pointer));
                INSERT INTO evidence_links_with_identity(rowid, read_id, response_id_digest, response_digest, pointer, payload)
                    SELECT rowid, read_id, json_extract(CAST(payload AS TEXT), '$.response'),
                           response_digest, pointer, payload FROM evidence_links;
                DROP TABLE evidence_links;
                ALTER TABLE evidence_links_with_identity RENAME TO evidence_links;
                """)
        }
    }

    private func open() throws -> Database {
        if let database { return database }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = directory.appending(path: "operations.sqlite3")
        let db = try Database(url: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try db.execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS templates (id TEXT, version INTEGER, payload BLOB NOT NULL, PRIMARY KEY(id, version));
            CREATE TABLE IF NOT EXISTS agent_profile_versions (id TEXT, version INTEGER, payload BLOB NOT NULL,
                PRIMARY KEY(id, version));
            CREATE TABLE IF NOT EXISTS agent_profile_applied (id TEXT PRIMARY KEY, version INTEGER NOT NULL,
                FOREIGN KEY(id, version) REFERENCES agent_profile_versions(id, version));
            CREATE TABLE IF NOT EXISTS schedules (id TEXT PRIMARY KEY, due REAL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS schedules_due ON schedules(due);
            CREATE TABLE IF NOT EXISTS runs (id TEXT PRIMARY KEY, schedule_id TEXT, occurrence REAL, state TEXT NOT NULL,
                payload BLOB NOT NULL, UNIQUE(schedule_id, occurrence));
            CREATE INDEX IF NOT EXISTS runs_state ON runs(state);
            CREATE TABLE IF NOT EXISTS evals (id TEXT, version INTEGER, payload BLOB NOT NULL, PRIMARY KEY(id, version));
            CREATE TABLE IF NOT EXISTS workflow_definitions (
                id TEXT NOT NULL, version INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(id, version));
            CREATE TABLE IF NOT EXISTS workflow_executions (
                id TEXT PRIMARY KEY, definition BLOB NOT NULL, started REAL NOT NULL, stopped REAL,
                closed INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS workflow_occurrences (
                schedule_id TEXT NOT NULL REFERENCES schedules(id), occurrence REAL NOT NULL,
                workflow_id TEXT NOT NULL UNIQUE REFERENCES workflow_executions(id), PRIMARY KEY(schedule_id, occurrence));
            CREATE TABLE IF NOT EXISTS workflow_attempts (
                workflow_id TEXT NOT NULL REFERENCES workflow_executions(id),
                step_id TEXT NOT NULL, run_id TEXT NOT NULL UNIQUE REFERENCES runs(id));
            CREATE INDEX IF NOT EXISTS workflow_attempts_parent ON workflow_attempts(workflow_id);
            CREATE TABLE IF NOT EXISTS workflow_outputs (run_id TEXT PRIMARY KEY REFERENCES runs(id), payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS workflow_capture (run_id TEXT PRIMARY KEY REFERENCES runs(id));
            CREATE TABLE IF NOT EXISTS workflow_interrupt_requests (
                workflow_id TEXT PRIMARY KEY REFERENCES workflow_executions(id), requested REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS workflow_interrupts (run_id TEXT PRIMARY KEY REFERENCES runs(id), sent REAL);
            CREATE TRIGGER IF NOT EXISTS workflow_interrupt_finished AFTER UPDATE OF state ON runs
            WHEN NEW.state IN ('completed', 'failed', 'interrupted') AND OLD.state <> NEW.state BEGIN
                DELETE FROM workflow_interrupts WHERE run_id = NEW.id;
            END;
            CREATE TABLE IF NOT EXISTS workflow_dirty (workflow_id TEXT PRIMARY KEY REFERENCES workflow_executions(id));
            CREATE TRIGGER IF NOT EXISTS workflow_step_completed AFTER UPDATE OF state ON runs
            WHEN NEW.state = 'completed' AND OLD.state <> NEW.state BEGIN
                INSERT OR IGNORE INTO workflow_dirty
                    SELECT w.id FROM workflow_attempts a JOIN workflow_executions w ON w.id = a.workflow_id
                    WHERE a.run_id = NEW.id AND w.closed = 0;
            END;
            CREATE TRIGGER IF NOT EXISTS workflow_step_terminated AFTER UPDATE OF state ON runs
            WHEN NEW.state IN ('failed', 'interrupted') AND OLD.state <> NEW.state BEGIN
                DELETE FROM workflow_capture WHERE run_id = NEW.id;
            END;
            CREATE TABLE IF NOT EXISTS eval_results (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS session_evaluation_profiles (
                role TEXT NOT NULL, version INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(role, version));
            CREATE TABLE IF NOT EXISTS session_evaluations (
                id TEXT PRIMARY KEY, session TEXT NOT NULL, active INTEGER NOT NULL,
                revision INTEGER NOT NULL, payload BLOB NOT NULL);
            CREATE UNIQUE INDEX IF NOT EXISTS session_evaluation_active ON session_evaluations(session) WHERE active = 1;
            CREATE TABLE IF NOT EXISTS session_evaluation_result_views (attempt_id TEXT PRIMARY KEY NOT NULL);
            CREATE TABLE IF NOT EXISTS session_evaluation_automation (session TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS session_delivery_checks (
                session TEXT NOT NULL, turn TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY (session, turn));
            CREATE TABLE IF NOT EXISTS evaluation_datasets (id TEXT, version INTEGER, payload BLOB NOT NULL, PRIMARY KEY(id, version));
            CREATE TABLE IF NOT EXISTS evaluation_graders (id TEXT, version INTEGER, payload BLOB NOT NULL, PRIMARY KEY(id, version));
            CREATE TABLE IF NOT EXISTS evaluation_candidates (id TEXT, version INTEGER, payload BLOB NOT NULL, PRIMARY KEY(id, version));
            CREATE TABLE IF NOT EXISTS evaluation_comparisons (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS evaluation_experiments (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS evaluation_experiment_attempts (
                id TEXT PRIMARY KEY, experiment TEXT NOT NULL REFERENCES evaluation_experiments(id),
                example TEXT NOT NULL, arm TEXT NOT NULL, payload BLOB, UNIQUE(experiment, example, arm));

            CREATE TABLE IF NOT EXISTS evaluation_judge_reports (
                id TEXT PRIMARY KEY, grader_id TEXT NOT NULL, grader_version INTEGER NOT NULL,
                first_attempt TEXT NOT NULL, second_attempt TEXT NOT NULL, payload BLOB NOT NULL,
                UNIQUE(first_attempt, second_attempt));
            CREATE INDEX IF NOT EXISTS evaluation_judge_grader ON evaluation_judge_reports(grader_id, grader_version);
            CREATE TABLE IF NOT EXISTS prices (id TEXT PRIMARY KEY, model TEXT NOT NULL, authentication TEXT NOT NULL,
                effective REAL NOT NULL, payload BLOB NOT NULL, UNIQUE(model, authentication, effective));
            CREATE TABLE IF NOT EXISTS modality_prices (id TEXT PRIMARY KEY, model TEXT NOT NULL,
                authentication TEXT NOT NULL, provider TEXT NOT NULL, modality TEXT NOT NULL,
                effective REAL NOT NULL, payload BLOB NOT NULL,
                UNIQUE(model, authentication, provider, modality, effective));
            CREATE TABLE IF NOT EXISTS finops_attribution (session TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS finops_bills (id TEXT PRIMARY KEY, imported REAL NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS security_audit (receipt TEXT NOT NULL, phase TEXT NOT NULL, payload BLOB NOT NULL,
                PRIMARY KEY(receipt, phase));
            CREATE TABLE IF NOT EXISTS mcp_integrity_snapshots (id TEXT PRIMARY KEY, scope TEXT NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS mcp_integrity_scope ON mcp_integrity_snapshots(scope);
            CREATE TABLE IF NOT EXISTS mcp_integrity_approvals (snapshot_id TEXT NOT NULL, approved REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS evidence_versions (id TEXT PRIMARY KEY, source TEXT NOT NULL,
                version INTEGER NOT NULL, payload BLOB NOT NULL, UNIQUE(source, version));
            CREATE TABLE IF NOT EXISTS evidence_reads (id TEXT PRIMARY KEY, thread TEXT NOT NULL,
                turn TEXT NOT NULL, call_digest TEXT NOT NULL, payload BLOB NOT NULL, UNIQUE(thread, turn, call_digest));
            CREATE TABLE IF NOT EXISTS evidence_links (read_id TEXT NOT NULL, response_id_digest TEXT NOT NULL,
                response_digest TEXT NOT NULL, pointer TEXT NOT NULL, payload BLOB NOT NULL,
                PRIMARY KEY(read_id, response_id_digest, response_digest, pointer));
            CREATE TABLE IF NOT EXISTS execution_rules (id TEXT PRIMARY KEY, revision TEXT NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS execution_hits (id TEXT PRIMARY KEY, rule_id TEXT NOT NULL, thread TEXT NOT NULL,
                turn TEXT NOT NULL, payload BLOB NOT NULL, UNIQUE(rule_id, thread, turn));
            """)
        try migrateEvidenceLinks(db)
        encoder.outputFormatting = .sortedKeys
        database = db
        return db
    }
}
