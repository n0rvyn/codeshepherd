import AppKit
import SwiftUI

@main
struct CodeShepherdApp: App {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var workspace = Workspace()
    @NSApplicationDelegateAdaptor private var lifecycle: AppLifecycle

    var body: some Scene {
        WindowGroup("CodeShepherd", id: "workspace") {
            WorkView(workspace: workspace)
                .frame(minWidth: 1050, minHeight: 660)
                .task {
                    lifecycle.workspace = workspace
                    lifecycle.reminders.bringForward = showWorkspace
                    lifecycle.reminders.attach(workspace)
                    lifecycle.shortcut.openPalette = showCommandPalette
                    lifecycle.shortcut.registerIfEnabled()
                    workspace.operations.start()
                    await workspace.open()
                }
        }
        .defaultSize(width: 1420, height: 850)
        .commands {
            CommandMenu("Navigate") {
                Button("Command Palette…") {
                    showCommandPalette()
                }.keyboardShortcut("k", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Button("CodeShepherd Help") { workspace.page = .setup }
            }
        }
        MenuBarExtra("CodeShepherd", systemImage: "square.3.layers.3d") {
            StatusPanel(workspace: workspace, showWorkspace: showWorkspace)
        }.menuBarExtraStyle(.window)
        Settings {
            TabView {
                AgentConfigurationCenter(workspace: workspace)
                    .tabItem { Label("Agent Configuration", systemImage: "gearshape") }
                WorkflowSettingsView()
                    .tabItem { Label("Workflow", systemImage: "chart.bar.xaxis") }
                SessionTurnJudgeSettings(workspace: workspace)
                    .tabItem { Label("Insight", systemImage: "text.magnifyingglass") }
                CommandPaletteShortcutSettings(shortcut: lifecycle.shortcut)
                    .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                ApprovalReminderSettings(reminders: lifecycle.reminders)
                    .tabItem { Label("Notifications", systemImage: "bell") }
            }
            .frame(width: 640, height: 480)
            .disclosureGroupStyle(Theme.disclosureGroup)
        }
    }

    private func showCommandPalette() {
        workspace.showingCommandPalette = true
        showWorkspace()
    }

    private func showWorkspace() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.title == "CodeShepherd" && $0.canBecomeKey && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "workspace")
        }
    }
}

@MainActor
private final class AppLifecycle: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace?
    let reminders = ApprovalReminders()
    let shortcut = CommandPaletteShortcut()

    func applicationWillFinishLaunching(_ notification: Notification) { reminders.install() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workspace else { return .terminateNow }
        Task {
            workspace.operations.stop()
            await workspace.saveBeforeQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
