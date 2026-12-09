import Foundation
import UserNotifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private var center: UNUserNotificationCenter?
    private var denied = false

    var isSupported: Bool { Bundle.main.bundleIdentifier != nil }
    var isDenied: Bool { denied }

    func refreshStatus() {
        guard let center else { return }
        center.getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                self?.denied = settings.authorizationStatus == .denied
            }
        }
    }

    func setup() {
        guard isSupported, center == nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        self.center = center
        // Delay the request so LaunchServices registration settles on first run.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.requestAuthorization(retryAllowed: true)
        }
    }

    private func requestAuthorization(retryAllowed: Bool) {
        guard let center else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            DispatchQueue.main.async {
                self.handleAuthorization(granted: granted, error: error, retryAllowed: retryAllowed)
            }
        }
    }

    private func handleAuthorization(granted: Bool, error: Error?, retryAllowed: Bool) {
        guard let center else { return }
        if let error {
            Log.event("notification authorization error: \(error.localizedDescription)")
        } else {
            Log.event("notification authorization granted: \(granted)")
        }
        center.getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self else { return }
                self.denied = settings.authorizationStatus == .denied
                Log.event("notification settings status: \(Self.statusName(settings.authorizationStatus))")
                if settings.authorizationStatus == .notDetermined, retryAllowed {
                    self.scheduleAuthorizationRetry()
                }
            }
        }
    }

    private func scheduleAuthorizationRetry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            Log.event("retrying notification authorization once")
            self.requestAuthorization(retryAllowed: false)
        }
    }

    private static func statusName(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .notDetermined: return "notDetermined"
        case .provisional: return "provisional"
        case .ephemeral: return "ephemeral"
        @unknown default: return "unknown"
        }
    }

    func notify(title: String, body: String) {
        guard let center else {
            Log.event("notification skipped: app is not running from a bundle")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil)
        center.add(request) { error in
            if let error {
                Log.event("failed to post notification: \(error.localizedDescription)")
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}
