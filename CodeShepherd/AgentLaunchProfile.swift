import Foundation
import SwiftUI

struct AgentLaunchProfile: Codable, Equatable, Identifiable, Sendable {
    struct Reference: Codable, Equatable, Hashable, Sendable {
        let id: UUID
        let version: Int
    }

    var id = UUID()
    var version = 0
    var name: String
    var instructions = ""
    var prompt = ""
    var model = ""
    var provider = ""
    var endpoint: AgentProviderEndpoint?
    var fallback: AgentModelRoute?
    var effort = ""
    var restoredFrom: Int?

    var reference: Reference { Reference(id: id, version: version) }
    var versionLabel: String { "\(name) · v\(version)" }
    var primaryRoute: AgentModelRoute? {
        endpoint.map { AgentModelRoute(provider: provider, model: model, endpoint: $0) }
    }

    static let efforts = ["none", "minimal", "low", "medium", "high", "xhigh", "ultra"]

    func validate() throws {
        let values = [name, instructions, prompt, model, provider, effort]
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              model.isEmpty == provider.isEmpty,
              effort.isEmpty || Self.efforts.contains(effort) else { throw AgentLaunchProfileError.invalid }
        if let primaryRoute, !primaryRoute.canStore { throw AgentLaunchProfileError.invalid }
        if let fallback, (!fallback.canStore || primaryRoute == nil || primaryRoute == fallback) {
            throw AgentLaunchProfileError.invalid
        }
        guard values.allSatisfy({ EvaluationPrivacy.redact($0) == $0 })
        else { throw AgentLaunchProfileError.sensitive }
    }

    func threadSettings(route: AgentModelRoute? = nil) -> JSONObject {
        var settings: JSONObject = [:]
        if !instructions.isEmpty { settings["developerInstructions"] = instructions }
        if !model.isEmpty {
            settings["model"] = route?.model ?? model
            settings["modelProvider"] = route?.provider ?? provider
            settings["allowProviderModelFallback"] = false
        }
        return settings
    }

    func prompt(for task: String) -> String {
        prompt.isEmpty ? task : prompt + "\n\n" + task
    }
}

struct AgentProfileLaunch: Codable, Equatable, Sendable {
    let profile: AgentLaunchProfile.Reference
    let returnedModel: String?
    let returnedProvider: String?
    let selectedRoute: AgentModelRoute?
    let fallbackReason: String?

    init(profile: AgentLaunchProfile, response: JSONObject, route: AgentModelRoute? = nil,
         fallbackReason: String? = nil) throws {
        self.profile = profile.reference
        let model = response.string("model")
        let provider = response.string("modelProvider")
        returnedModel = model.map(EvaluationPrivacy.redact)
        returnedProvider = provider.map(EvaluationPrivacy.redact)
        selectedRoute = route
        self.fallbackReason = fallbackReason
        let requestedModel = route?.model ?? profile.model
        let requestedProvider = route?.provider ?? profile.provider
        if !requestedModel.isEmpty, model != requestedModel || provider != requestedProvider {
            throw AgentLaunchProfileError.modelMismatch(requestedModel: requestedModel, requestedProvider: requestedProvider,
                actualModel: returnedModel, actualProvider: returnedProvider)
        }
    }
}

struct AgentProfileLibrary {
    let revisions: [AgentLaunchProfile]
    let active: Set<AgentLaunchProfile.Reference>

    var applied: [AgentLaunchProfile] { revisions.filter { active.contains($0.reference) } }
}

enum AgentLaunchProfileError: LocalizedError {
    case invalid, sensitive, modelMismatch(requestedModel: String, requestedProvider: String,
                                          actualModel: String?, actualProvider: String?)

    var errorDescription: String? {
        switch self {
        case .invalid: "Enter a name and supply both model and provider, or leave both empty."
        case .sensitive: "Remove recognized credentials from the profile before saving."
        case let .modelMismatch(requestedModel, requestedProvider, actualModel, actualProvider):
            "Requested \(requestedModel) from \(requestedProvider). Codex reported \(actualModel ?? "no model") from \(actualProvider ?? "no provider")."
        }
    }
}

struct AgentLaunchProfilesView: View {
    @ObservedObject var operations: OperationsCoordinator
    var workspace: Workspace? = nil
    @State private var library = AgentProfileLibrary(revisions: [], active: [])
    @State private var selection: AgentLaunchProfile.Reference?
    @State private var draft: AgentLaunchProfile?
    @State private var reviewing = false
    @State private var working = false
    @State private var error: String?

    private var selected: AgentLaunchProfile? { library.revisions.first { $0.reference == selection } }
    private var applied: AgentLaunchProfile? { library.applied.first { $0.id == selection?.id } }

    var body: some View {
        GroupBox("Launch Profiles") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if !library.revisions.isEmpty {
                        Picker("Version", selection: $selection) {
                            Text("Select a profile").tag(Optional<AgentLaunchProfile.Reference>.none)
                            ForEach(library.revisions, id: \.reference) { version in
                                Text(version.versionLabel + (library.active.contains(version.reference) ? " (Applied)" : ""))
                                    .tag(Optional(version.reference))
                            }
                        }
                        .disabled(draft != nil || reviewing)
                    }
                    Spacer()
                    Button("New Profile", systemImage: "plus") {
                        draft = AgentLaunchProfile(name: "")
                    }
                    .disabled(draft != nil || reviewing)
                }
                if let draft {
                    ProfileRevisionEditor(draft: draft, workspace: workspace, cancel: { self.draft = nil }, save: save)
                } else if let selected {
                    if let restored = selected.restoredFrom {
                        LabeledContent("Restored from", value: "v\(restored)")
                    }
                    if reviewing {
                        review(selected)
                    } else {
                        values(selected)
                        HStack {
                            if selected.reference != applied?.reference {
                                Button("Review Changes…") { reviewing = true }
                            }
                            if library.revisions.first(where: { $0.id == selected.id }) == selected {
                                Button("New Revision") { draft = selected }
                            }
                        }
                    }
                } else {
                    Text("Applied versions are available in run templates.").foregroundStyle(.secondary)
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(working)
        }
        .task { await reload() }
    }

    private func fields(_ profile: AgentLaunchProfile?) -> [(label: String, value: String)] {
        [("Name", profile?.name ?? ""), ("Model", profile?.model ?? ""), ("Provider", profile?.provider ?? ""),
         ("Endpoint", profile?.endpoint?.label ?? ""), ("Fallback", profile?.fallback?.label ?? ""),
         ("Reasoning effort", profile?.effort ?? ""), ("System instructions", profile?.instructions ?? ""),
         ("Prompt prefix", profile?.prompt ?? "")]
    }

    private func values(_ profile: AgentLaunchProfile) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(fields(profile), id: \.label) { field in
                if !field.value.isEmpty {
                    LabeledContent(field.label) { Text(field.value).textSelection(.enabled) }
                }
            }
        }
    }

    private func review(_ chosen: AgentLaunchProfile) -> some View {
        let current = applied
        let changes = zip(fields(current), fields(chosen)).filter { $0.0.value != $0.1.value }
        let restore = current.map { chosen.version < $0.version } ?? false
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(current.map { "v\($0.version)" } ?? "No applied version") → v\(chosen.version)").font(.headline)
            if changes.isEmpty { Text("The configuration values are identical.").foregroundStyle(.secondary) }
            ForEach(changes, id: \.0.label) { old, new in
                VStack(alignment: .leading, spacing: 3) {
                    Text(old.label).font(.headline)
                    LabeledContent("Current", value: old.value.isEmpty ? "Empty" : old.value)
                    LabeledContent("Selected", value: new.value.isEmpty ? "Empty" : new.value)
                }.textSelection(.enabled)
            }
            HStack {
                Button(restore ? "Restore as New Version" : "Apply Version") {
                    perform {
                        try await operations.applyAgentProfile(chosen.reference, expected: current?.reference, restore: restore)
                    }
                }
                .buttonStyle(.borderedProminent)
                Button("Cancel") { reviewing = false }
            }
        }
    }

    private func save(_ value: AgentLaunchProfile) {
        perform { try await operations.saveAgentProfile(value) }
    }

    private func perform(_ action: @escaping () async throws -> AgentLaunchProfile) {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let revision = try await action()
                await reload()
                selection = revision.reference
                draft = nil
                reviewing = false
            } catch { self.error = error.localizedDescription }
        }
    }

    private func reload() async {
        do {
            library = try await operations.agentProfiles()
            if selection == nil { selection = library.revisions.first?.reference }
        }
        catch { self.error = error.localizedDescription }
    }
}

private struct ProfileRevisionEditor: View {
    @State var draft: AgentLaunchProfile
    let workspace: Workspace?
    let cancel: () -> Void
    let save: (AgentLaunchProfile) -> Void
    @State private var choosing: RouteSlot?

    private enum RouteSlot: String, Identifiable {
        case primary, fallback
        var id: String { rawValue }
        var title: String { self == .primary ? "Choose Model and Endpoint" : "Choose Fallback" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $draft.name)
            if let route = draft.primaryRoute {
                LabeledContent("Model and Endpoint", value: route.label)
                if let fallback = draft.fallback { LabeledContent("Fallback", value: fallback.label) }
            } else {
                HStack {
                    TextField("Model", text: $draft.model)
                    TextField("Provider", text: $draft.provider)
                }
            }
            if workspace != nil {
                HStack {
                    Button(draft.primaryRoute == nil ? "Choose from Codex…" : "Change Model and Endpoint…") { choosing = .primary }
                    if draft.primaryRoute != nil {
                        Button(draft.fallback == nil ? "Choose Fallback…" : "Change Fallback…") { choosing = .fallback }
                        if draft.fallback != nil { Button("Remove Fallback") { draft.fallback = nil } }
                        Button("Use Codex Default") {
                            draft.model = ""
                            draft.provider = ""
                            draft.endpoint = nil
                            draft.fallback = nil
                        }
                    }
                }
            }
            Picker("Reasoning effort", selection: $draft.effort) {
                Text("Codex Default").tag("")
                ForEach(AgentLaunchProfile.efforts, id: \.self) { Text($0).tag($0) }
            }
            editor("System instructions", text: $draft.instructions)
            editor("Prompt prefix", text: $draft.prompt)
            HStack {
                Button("Save Revision") { save(draft) }.buttonStyle(.borderedProminent)
                Button("Cancel", action: cancel)
            }
        }.textFieldStyle(.roundedBorder)
            .sheet(item: $choosing) { slot in
                if let workspace {
                    ProfileModelPicker(workspace: workspace, title: slot.title,
                                       route: slot == .primary ? draft.primaryRoute : draft.fallback) { newRoute in
                        if slot == .primary {
                            draft.model = newRoute.model
                            draft.provider = newRoute.provider
                            draft.endpoint = newRoute.endpoint
                            if draft.fallback == newRoute { draft.fallback = nil }
                        } else {
                            draft.fallback = newRoute
                        }
                        choosing = nil
                    }
                }
            }
    }

    private func editor(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            TextEditor(text: text).frame(minHeight: 68).accessibilityLabel(title)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
        }
    }
}

private struct ProfileModelPicker: View {
    @ObservedObject var workspace: Workspace
    let title: String
    let route: AgentModelRoute?
    let choose: (AgentModelRoute) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var providers: [AgentProviderChoice] = []
    @State private var models: [AgentModelChoice] = []
    @State private var providerID = ""
    @State private var modelID = ""
    @State private var loading = true
    @State private var error: String?

    private var provider: AgentProviderChoice? { providers.first { $0.id == providerID } }
    private var selection: AgentModelRoute? {
        guard let endpoint = provider?.endpoint, models.contains(where: { $0.id == modelID }) else { return nil }
        return AgentModelRoute(provider: providerID, model: modelID, endpoint: endpoint)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.title2.bold())
            Picker("Provider", selection: $providerID) {
                Text("Select a provider").tag("")
                ForEach(providers) { value in Text(value.name + " · " + value.id).tag(value.id) }
            }
            if let provider {
                LabeledContent("Endpoint", value: provider.endpoint?.label ?? "Unavailable for review")
                if let variable = provider.environmentVariable {
                    LabeledContent("Credential environment variable", value: variable)
                }
                Picker("Model", selection: $modelID) {
                    Text("Select a model").tag("")
                    ForEach(models) { value in Text(value.name == value.id ? value.id : value.name + " · " + value.id).tag(value.id) }
                }.disabled(models.isEmpty)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Use Selection") { if let selection { choose(selection) } }.disabled(selection == nil || loading)
            }
        }
        .padding(22)
        .frame(width: 560)
        .task {
            defer { loading = false }
            do {
                providers = try await workspace.configuredProviders()
                if let route, providers.contains(where: { $0.id == route.provider }) { providerID = route.provider }
                if providers.isEmpty { error = "Codex reported no configured providers." }
            } catch { self.error = error.localizedDescription }
        }
        .task(id: providerID) {
            let selected = providerID
            models = []
            modelID = ""
            guard !selected.isEmpty else { return }
            loading = true
            error = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                let choices = try await workspace.configuredModels(provider: selected)
                guard !Task.isCancelled, selected == providerID else { return }
                models = choices
                if let route, route.provider == selected, choices.contains(where: { $0.id == route.model }) { modelID = route.model }
                if choices.isEmpty { error = "Codex listed no models for this provider." }
            } catch {
                if !Task.isCancelled, selected == providerID { self.error = error.localizedDescription }
            }
        }
    }
}
