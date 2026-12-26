import SwiftUI

struct CommandPalette: View {
    @ObservedObject var workspace: Workspace
    let openLaunchProfiles: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var selected: String?
    @State private var trace: String?
    @State private var traceError: String?

    private struct Result: Identifiable {
        enum Destination {
            case module(WorkView.Module), session(String), agent(String), trace(String), lookup(String)
            case settings(SettingsSection?)
            case launchProfiles
        }

        let id: String
        let title: String
        let detail: String?
        let icon: String
        let destination: Destination
    }

    private var identifier: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var results: [Result] {
        let text = identifier
        let commands = WorkView.Module.allCases.filter { text.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(text) }
        var matches = commands.map {
            Result(id: "module-\($0.rawValue)", title: $0.rawValue, detail: nil, icon: $0.icon, destination: .module($0))
        }
        if text.isEmpty || "Settings".localizedCaseInsensitiveContains(text) {
            matches.append(Result(id: "settings", title: "Settings", detail: nil, icon: "gearshape",
                                  destination: .settings(nil)))
        }
        for section in [SettingsSection.runtime, .apiConfiguration, .evaluationProfiles, .decisionProfiles]
            where !text.isEmpty && section.rawValue.localizedCaseInsensitiveContains(text) {
            matches.append(Result(id: section.rawValue, title: section.rawValue, detail: "Settings", icon: section.icon,
                                  destination: .settings(section)))
        }
        if !text.isEmpty && "Launch Profiles".localizedCaseInsensitiveContains(text) {
            matches.append(Result(id: "launch-profiles", title: "Launch Profiles", detail: nil,
                                  icon: "slider.horizontal.3", destination: .launchProfiles))
        }
        guard !text.isEmpty else { return matches }
        let sessions = workspace.sessions.values.filter {
            [$0.title, $0.id, $0.alias, $0.conversationID].compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(text) }
        }.sorted {
            let left = $0.id.caseInsensitiveCompare(text) == .orderedSame
            let right = $1.id.caseInsensitiveCompare(text) == .orderedSame
            if left != right { return left }
            return ($0.updated ?? .distantPast, $0.id) > ($1.updated ?? .distantPast, $1.id)
        }
        matches.append(contentsOf: sessions.map {
            let isAgent = $0.parent != nil
            return Result(id: $0.id, title: $0.alias ?? $0.title, detail: $0.id,
                          icon: isAgent ? "person.crop.circle" : "text.bubble",
                          destination: isAgent ? .agent($0.id) : .session($0.id))
        })
        if let trace, trace == TraceContext.identifier(text, length: 32) {
            matches.insert(Result(id: "trace-\(trace)", title: "Open Trace", detail: trace,
                                  icon: "point.3.connected.trianglepath.dotted", destination: .trace(trace)), at: 0)
        }
        if sessions.isEmpty, workspace.connected, UUID(uuidString: text) != nil {
            matches.append(Result(id: "lookup-\(text)", title: "Look Up Session", detail: text,
                                  icon: "magnifyingglass", destination: .lookup(text)))
        }
        return matches
    }

    var body: some View {
        let matches = results
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a Trace ID, Agent, or Session", text: $query)
                    .textFieldStyle(.plain).font(.title3)
                    .focused($searchFocused)
                    .onSubmit { activateSelection(in: matches) }
                    .onKeyPress(.return) { activateSelection(in: matches); return .handled }
                    .onKeyPress(.upArrow) { move(-1, in: matches); return .handled }
                    .onKeyPress(.downArrow) { move(1, in: matches); return .handled }
                Button("Close", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            if matches.isEmpty {
                ContentUnavailableView("No Results", systemImage: "magnifyingglass",
                                       description: traceError.map { Text($0) })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    List(matches, selection: $selected) { item in
                        Button { open(item.destination) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                    if let detail = item.detail {
                                        Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            } icon: { Image(systemName: item.icon) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).tag(item.id).id(item.id)
                    }
                    .listStyle(.inset)
                    .onChange(of: selected) { _, id in if let id { scroll.scrollTo(id) } }
                    .onKeyPress(.return) { activateSelection(in: matches); return .handled }
                }
            }
        }
        .frame(width: 555, height: 340)
        .onAppear { searchFocused = true }
        .onChange(of: matches.map(\.id), initial: true) { _, ids in
            if let selected, ids.contains(selected) { return }
            selected = ids.first
        }
        .task(id: identifier) {
            trace = nil
            traceError = nil
            guard let id = TraceContext.identifier(identifier, length: 32) else { return }
            do {
                if try await workspace.telemetry.containsTrace(id), !Task.isCancelled { trace = id }
            } catch {
                if !Task.isCancelled { traceError = error.localizedDescription }
            }
        }
    }

    private func move(_ direction: Int, in items: [Result]) {
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == selected } ?? (direction > 0 ? -1 : items.count)
        selected = items[min(max(index + direction, 0), items.count - 1)].id
    }

    private func activateSelection(in items: [Result]) {
        if let match = items.first(where: { $0.id == selected }) ?? items.first { open(match.destination) }
    }

    private func open(_ destination: Result.Destination) {
        dismiss()
        switch destination {
        case .module(let module): workspace.page = module.destination
        case .launchProfiles: openLaunchProfiles()
        case .settings(let section):
            if let section { workspace.settingsSection = section }
            openSettings()
        case .session(let id): Task { await workspace.select(id) }
        case .agent(let id): workspace.openAgent(id)
        case .trace(let id): workspace.openTrace(.init(traceID: id))
        case .lookup(let id): Task { await workspace.openSessionIdentifier(id) }
        }
    }
}

struct StatusPanel: View {
    @ObservedObject var workspace: Workspace
    let showWorkspace: () -> Void

    private func metric(_ label: LocalizedStringKey, value: String) -> some View {
        LabeledContent(label) {
            Text(value).monospacedDigit().foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.StatusPanel.rowSpacing) {
            HStack {
                Text("CodeShepherd").font(.headline)
                Spacer()
                StatusBadge(title: workspace.connected ? "Connected" : "Offline",
                            tint: workspace.connected ? .green : .gray)
            }
            metric("Active Agents", value: workspace.liveAgentCount?.formatted() ?? "Unavailable")
            TimelineView(.periodic(from: .now, by: 1)) { time in
                metric("Observed Tokens / Min",
                       value: workspace.observedTokensLastMinute(at: time.date)?.formatted() ?? "No data")
                    .help("App Server token increases observed in the last minute.")
            }
            Divider()
            SubscriptionPanel(monitor: workspace.subscriptions)
            Divider()
            if !workspace.pending.isEmpty {
                Button {
                    workspace.page = .approvals
                    showWorkspace()
                } label: {
                    Text("Needs You (\(workspace.pending.count))").frame(maxWidth: .infinity)
                }.buttonStyle(SessionActionStyle()).sessionActionSurface()
            }
            HStack {
                Button(action: showWorkspace) {
                    Text("Open CodeShepherd").frame(maxWidth: .infinity)
                }.sessionActionSurface()
                SettingsLink {
                    Label("Settings…", systemImage: "gearshape").frame(maxWidth: .infinity)
                }.sessionActionSurface()
            }.buttonStyle(SessionActionStyle())
        }
        .padding(Theme.StatusPanel.inset)
        .frame(width: Theme.StatusPanel.width)
        .onAppear { workspace.subscriptions.refresh(force: true) }
    }
}
