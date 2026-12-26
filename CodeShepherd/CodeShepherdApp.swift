import AppKit
import SwiftUI

@main
struct CodeShepherdApp: App {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @StateObject private var workspace = Workspace()
    @State private var menuBarInserted = true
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
                    await workspace.startSessionEvaluation()
                    await workspace.open()
                    workspace.startSubscriptions()
                }
        }
        .defaultSize(width: 1420, height: 850)
        .commands {
            WorkspaceFileCommands { openWindow(id: "workspace") }
            CommandMenu("Navigate") {
                Button("Command Palette…") {
                    showCommandPalette()
                }.keyboardShortcut("k", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Button("CodeShepherd Help") {
                    workspace.settingsSection = .runtime
                    openSettings()
                }
            }
        }
        MenuBarExtra(isInserted: $menuBarInserted) {
            StatusPanel(workspace: workspace, showWorkspace: showWorkspace)
        } label: {
            SubscriptionMenuLabel(monitor: workspace.subscriptions)
        }.menuBarExtraStyle(.window)
        Settings {
            SettingsCenter(workspace: workspace, shortcut: lifecycle.shortcut, reminders: lifecycle.reminders)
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

private struct WorkspaceFileCommands: Commands {
    @FocusedValue(\.openNewSession) private var openNewSession
    let openNewWindow: () -> Void

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session…") {
                openNewSession?()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(openNewSession == nil)

            Button("New Window", action: openNewWindow)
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
