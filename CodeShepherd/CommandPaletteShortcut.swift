import Carbon
import SwiftUI

@MainActor
final class CommandPaletteShortcut: ObservableObject {
    private static let preference = "globalCommandPaletteShortcut"
    nonisolated private static let signature: OSType = 0x41545243 // ATRC

    @Published private(set) var enabled: Bool
    @Published private(set) var status: OSStatus?
    var openPalette: (() -> Void)?

    private let defaults: UserDefaults
    private let keyCode: UInt32
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var identifier: UInt32 = 0

    init(defaults: UserDefaults = .standard, keyCode: UInt32 = UInt32(kVK_ANSI_K)) {
        self.defaults = defaults
        self.keyCode = keyCode
        enabled = defaults.bool(forKey: Self.preference)
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Self.preference)
        if value {
            registerIfEnabled()
        } else {
            unregister()
        }
    }

    func registerIfEnabled() {
        guard enabled, hotKey == nil else { return }
        guard let target = GetApplicationEventTarget() else {
            status = OSStatus(eventInternalErr)
            return
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(target, Self.callback, 1, &spec,
                                            Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { status = installed; return }
        identifier &+= 1
        let result = RegisterEventHotKey(keyCode, UInt32(cmdKey),
                                        EventHotKeyID(signature: Self.signature, id: identifier),
                                        target, OptionBits(kEventHotKeyExclusive), &hotKey)
        if result == noErr {
            status = nil
        } else {
            unregister()
            status = result
        }
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
        status = nil
    }

    nonisolated private static let callback: EventHandlerUPP = { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        guard GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
              key.signature == signature else { return OSStatus(eventNotHandledErr) }
        let shortcut = Unmanaged<CommandPaletteShortcut>.fromOpaque(context).takeUnretainedValue()
        let identifier = key.id
        DispatchQueue.main.async { [weak shortcut] in
            guard let shortcut, shortcut.hotKey != nil, shortcut.identifier == identifier else { return }
            shortcut.openPalette?()
        }
        return noErr
    }
}

struct CommandPaletteShortcutSettings: View {
    static let enterSendsChatKey = "sessionChatEnterSends"

    @ObservedObject var shortcut: CommandPaletteShortcut
    @AppStorage(CommandPaletteShortcutSettings.enterSendsChatKey) private var enterSendsChat = false

    var body: some View {
        Form {
            Section("Live activity") {
                Picker("Enter key", selection: $enterSendsChat) {
                    Text("New line").tag(false)
                    Text("Send message").tag(true)
                }
                Text(enterSendsChat ? "⇧↩ inserts a new line." : "⌘↩ sends the message.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Use ⌘K in other apps", isOn: Binding(get: { shortcut.enabled }, set: shortcut.setEnabled))
                .help("While CodeShepherd is running, ⌘K brings it forward and opens Command Palette.")
            if let status = shortcut.status {
                LabeledContent("Global Shortcut",
                               value: status == eventHotKeyExistsErr ? "⌘K is already registered" : "Unavailable (\(status))")
                Button("Retry") { shortcut.registerIfEnabled() }
            }
        }
        .formStyle(.grouped)
    }
}
