import CNCCore
import Foundation

/// Tells whoever is near the plotter that a job has stopped and waits for them.
@MainActor
protocol PenChangeAnnouncing: AnyObject {
    /// A job that will stop for a pen is starting: the moment to ask to be allowed to notify.
    func prepare()
    func announce(_ alert: PenChangeAlert)
    /// The wait is over, however it ended.
    func withdraw()
}

#if os(iOS)
import UIKit
import UserNotifications

private enum PenChangeNotice {
    static let category = "penlift.pen-change"
    static let continueAction = "penlift.pen-change.continue"
    static let request = "penlift.pen-change.waiting"
}

/// Posts the pen-change notification on iPhone and iPad, with a Continue button.
///
/// A plot runs only while Penlift is on screen, so the notification usually arrives as a
/// banner with a sound over the app itself, for someone who is not looking at the phone.
/// It stays in Notification Centre and on the lock screen until the plot goes on.
@MainActor
final class PenChangeNotifier: NSObject, PenChangeAnnouncing, UNUserNotificationCenterDelegate {
    static let shared = PenChangeNotifier()

    /// Runs when Continue is pressed on the notification, once the app is on screen.
    var onContinue: (() -> Void)?

    private var center: UNUserNotificationCenter { .current() }

    /// Called once at launch: a press on Continue can be what starts the app.
    func install() {
        center.delegate = self
        // `.foreground`: Continue opens Penlift, since a plot cannot run behind another app.
        let proceed = UNNotificationAction(identifier: PenChangeNotice.continueAction, title: "Continue", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: PenChangeNotice.category, actions: [proceed], intentIdentifiers: [])
        ])
    }

    func prepare() {
        center.getNotificationSettings { [center] settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func announce(_ alert: PenChangeAlert) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.categoryIdentifier = PenChangeNotice.category
        // One notice at a time: a second pen change replaces the first.
        center.add(UNNotificationRequest(identifier: PenChangeNotice.request, content: content, trigger: nil))
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    func withdraw() {
        center.removeDeliveredNotifications(withIdentifiers: [PenChangeNotice.request])
        center.removePendingNotificationRequests(withIdentifiers: [PenChangeNotice.request])
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Penlift is on screen while it plots, so the banner and sound must show over it.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        // Tapping the notice itself only opens the app. Continue is the one way to move the pen.
        guard response.actionIdentifier == PenChangeNotice.continueAction else { return }
        await continueOnceActive()
    }

    /// The press can arrive before the app is back on screen and has checked the link.
    private func continueOnceActive() async {
        for _ in 0..<50 where UIApplication.shared.applicationState != .active {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard UIApplication.shared.applicationState == .active else { return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        onContinue?()
    }
}
#endif
