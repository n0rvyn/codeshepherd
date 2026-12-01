import AppKit
import CoreGraphics

enum PreviewPreferences {
    static func seed(_ domain: String, from sources: [String]) -> Bool {
        let initializedKey = "codeShepherdPreviewPreferencesInitialized"
        let currentUser = kCFPreferencesCurrentUser
        let anyHost = kCFPreferencesAnyHost
        let target = domain as CFString
        guard CFPreferencesSynchronize(target, currentUser, anyHost) else { return false }

        func values(_ name: CFString) -> [String: Any] {
            CFPreferencesCopyMultiple(nil, name, currentUser, anyHost) as? [String: Any] ?? [:]
        }
        let stored = values(target)
        if stored[initializedKey] as? Bool == true { return true }

        var initial: [String: Any] = [:]
        for source in sources {
            initial.merge(values(source as CFString)) { _, latest in latest }
        }
        initial.merge(stored) { _, saved in saved }
        initial[initializedKey] = true
        CFPreferencesSetMultiple(initial as CFDictionary, nil, target, currentUser, anyHost)
        return CFPreferencesSynchronize(target, currentUser, anyHost)
    }
}

@main
enum OpenPreview {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        let appDomain = "com.norvyn.CodeShepherd"
        let previewDomain = appDomain + ".Preview"
        guard arguments.count >= 4 else {
            print("Usage: OpenPreview <preview-app> <profile-home> <codex-home> [previous-preview-domain ...]")
            exit(2)
        }
        let previousDomains = arguments.dropFirst(4)
        guard previousDomains.allSatisfy({ $0.hasPrefix(appDomain + ".") && $0 != previewDomain }) else {
            print("Previous preference domains must belong to CodeShepherd previews.")
            exit(2)
        }
        let bundleURL = URL(fileURLWithPath: arguments[1], isDirectory: true).standardizedFileURL
        guard Bundle(url: bundleURL)?.bundleIdentifier == previewDomain else {
            print("Build the review app with PRODUCT_BUNDLE_IDENTIFIER=\(previewDomain).")
            exit(2)
        }
        guard PreviewPreferences.seed(previewDomain, from: [appDomain] + previousDomains) else {
            print("Could not synchronize review preferences.")
            exit(3)
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.environment = ["CFFIXED_USER_HOME": arguments[2], "CODEX_HOME": arguments[3]]
        var launched: NSRunningApplication?
        var launchError: Error?
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { application, error in
            DispatchQueue.main.async {
                launched = application
                launchError = error
            }
        }

        let deadline = Date.now.addingTimeInterval(25)
        while launched == nil, launchError == nil, Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
        guard let launched, launched.bundleURL?.standardizedFileURL == bundleURL else {
            print(launchError?.localizedDescription ?? "Launch did not return the requested review bundle.")
            exit(5)
        }
        let pid = launched.processIdentifier
        print("PID \(pid) \(bundleURL.path)")
        while Date.now < deadline, !launched.isTerminated {
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] ?? []
            if let window = windows.first(where: {
                $0[kCGWindowOwnerPID as String] as? pid_t == pid &&
                $0[kCGWindowLayer as String] as? Int == 0 &&
                ($0[kCGWindowBounds as String] as? [String: Double])?["Width", default: 0] ?? 0 > 900
            }), let id = window[kCGWindowNumber as String] as? UInt32 {
                print("WINDOW \(id)")
                return
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
        }
        print("No main window was observed.")
        exit(6)
    }
}
