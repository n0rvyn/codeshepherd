import AppKit
import SwiftUI
import UserNotifications

@MainActor
final class ApprovalReminders: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var enabled: Bool
    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    @Published private(set) var error: String?

    private let defaults: UserDefaults
    private static let preference = "approvalRemindersEnabled"
    private var center: UNUserNotificationCenter?
    private weak var workspace: Workspace?
    private var pendingOpen: UUID?
    private var requests: Set<UUID> = []
    var bringForward: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.preference)
        super.init()
    }

    func install() {
        guard center == nil else { return }
        let value = UNUserNotificationCenter.current()
        value.delegate = self
        center = value
    }

    func attach(_ workspace: Workspace) {
        self.workspace = workspace
        workspace.approvalReminders = self
        if let receipt = pendingOpen {
            pendingOpen = nil
            open(receipt)
        }
    }

    func refreshAuthorization() async {
        guard let center else { return }
        authorization = await center.notificationSettings().authorizationStatus
    }

    func enable() async {
        guard let center else { return }
        error = nil
        do {
            let granted = try await center.requestAuthorization(options: [.alert])
            await refreshAuthorization()
            setEnabled(granted)
            if granted {
                for request in workspace?.pending ?? [] { remind(request) }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func disable() {
        setEnabled(false)
        remove(Array(requests))
        requests.removeAll()
        guard let center else { return }
        Task { [weak self] in
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            guard let self else { return }
            let receipts = (pending + delivered.map(\.request)).compactMap { Self.approvalReceipt(in: $0) }
            remove(receipts.filter { !self.requests.contains($0) })
        }
    }

    private func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Self.preference)
    }

    func remind(_ request: HumanRequest) {
        guard enabled, let center, requests.insert(request.receipt).inserted else { return }
        let receipt = request.receipt
        let input = request.method == "item/tool/requestUserInput"
        Task { [weak self] in
            guard let self else { return }
            await refreshAuthorization()
            guard enabled, [.authorized, .provisional].contains(authorization), isCurrent(receipt) else {
                requests.remove(receipt)
                return
            }
            do {
                try await center.add(Self.payload(receipt: receipt, input: input))
                if !enabled || !isCurrent(receipt) { clear(receipt) }
            } catch {
                requests.remove(receipt)
                self.error = error.localizedDescription
            }
        }
    }

    private func isCurrent(_ receipt: UUID) -> Bool {
        guard let workspace, let request = workspace.pending.first(where: { $0.receipt == receipt }) else { return false }
        return workspace.canReply(to: request)
    }

    func clear(_ receipt: UUID) {
        requests.remove(receipt)
        remove([receipt])
    }

    private func remove(_ receipts: [UUID]) {
        guard !receipts.isEmpty else { return }
        let ids = receipts.map(\.uuidString)
        center?.removePendingNotificationRequests(withIdentifiers: ids)
        center?.removeDeliveredNotifications(withIdentifiers: ids)
    }

    static func payload(receipt: UUID, input: Bool) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = input ? "Codex needs an answer" : "Codex approval needed"
        content.body = "Open CodeShepherd to review the request."
        content.userInfo = ["approvalReceipt": receipt.uuidString]
        return UNNotificationRequest(identifier: receipt.uuidString, content: content, trigger: nil)
    }

    nonisolated static func approvalReceipt(in request: UNNotificationRequest) -> UUID? {
        guard let raw = request.content.userInfo["approvalReceipt"] as? String,
              let receipt = UUID(uuidString: raw), request.identifier == receipt.uuidString else { return nil }
        return receipt
    }

    private func open(_ receipt: UUID) {
        guard let workspace else {
            pendingOpen = receipt
            return
        }
        workspace.openApprovalReminder(receipt)
        bringForward?()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let receipt = Self.approvalReceipt(in: response.notification.request) else { return }
        await open(receipt)
    }
}

struct ApprovalReminderSettings: View {
    @ObservedObject var reminders: ApprovalReminders

    var body: some View {
        Form {
            Section("Approval Reminders") {
                if reminders.enabled {
                    Button("Turn Off Approval Reminders") { reminders.disable() }
                } else {
                    Button("Enable Approval Reminders") { Task { await reminders.enable() } }
                }
                if reminders.authorization == .denied {
                    Text("Allow CodeShepherd notifications in System Settings.")
                        .foregroundStyle(.secondary)
                }
                if let error = reminders.error {
                    Text(error).foregroundStyle(.secondary)
                }
            }
        }.formStyle(.grouped)
            .task { await reminders.refreshAuthorization() }
    }
}
